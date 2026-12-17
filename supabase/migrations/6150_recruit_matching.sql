-- 6150: Video interview bookings for recruiting.
-- Stores an interview for one applicant and a panel of employees, with a meeting link the team pastes in.
-- The link is stored, never generated. Booking runs in one function under a per-tenant lock, so two
-- bookings cannot take the same applicant or interviewer at the same time.
-- Tenant-scoped, with RLS through public.tenant_members. Additive only.
-- Undo: drop function hr.recruit_book_interview(uuid, uuid, uuid, uuid[], timestamptz, timestamptz, text);
--       drop table hr.recruit_interviews;

create table if not exists hr.recruit_interviews (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  applicant_id uuid not null references hr.applicants(id) on delete cascade,
  job_id uuid references hr.jobs(id) on delete set null,
  -- Employee ids. An array cannot hold a foreign key, so the booking function checks each one.
  panel_ids uuid[] not null check (cardinality(panel_ids) between 1 and 10),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  meeting_link text not null check (char_length(meeting_link) between 8 and 500 and meeting_link like 'https://%'),
  status text not null default 'booked' check (status in ('booked', 'cancelled')),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (ends_at > starts_at),
  check (ends_at - starts_at between interval '15 minutes' and interval '4 hours')
);

create index if not exists recruit_interviews_tenant_time_idx on hr.recruit_interviews (tenant_id, starts_at);
create index if not exists recruit_interviews_applicant_idx on hr.recruit_interviews (applicant_id);
create index if not exists recruit_interviews_panel_idx on hr.recruit_interviews using gin (panel_ids);

alter table hr.recruit_interviews enable row level security;

drop policy if exists recruit_interviews_read on hr.recruit_interviews;
create policy recruit_interviews_read on hr.recruit_interviews
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid()));

drop policy if exists recruit_interviews_insert on hr.recruit_interviews;
create policy recruit_interviews_insert on hr.recruit_interviews
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'manager')));

-- Cancelling is an update. There is no delete policy, so bookings cannot be deleted by the app.
drop policy if exists recruit_interviews_update on hr.recruit_interviews;
create policy recruit_interviews_update on hr.recruit_interviews
  for update to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'manager')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'manager')));

revoke all on hr.recruit_interviews from public, anon;
grant select, insert, update on hr.recruit_interviews to authenticated;

-- Books one interview. Runs as the caller, so the row policies apply. Raises P0001 with a plain message
-- when the booking is not allowed.
create or replace function hr.recruit_book_interview(
  p_tenant uuid,
  p_applicant uuid,
  p_job uuid,
  p_panel uuid[],
  p_starts timestamptz,
  p_ends timestamptz,
  p_link text
)
returns hr.recruit_interviews
language plpgsql
set search_path to ''
as $$
declare
  v_row hr.recruit_interviews;
  v_count integer;
begin
  -- One booking at a time per tenant, so the overlap check below cannot race with another booking
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('recruit_interviews:' || p_tenant::text, 0));

  if p_ends - p_starts < interval '15 minutes' or p_ends - p_starts > interval '4 hours' then
    raise exception 'Interviews must last between 15 minutes and 4 hours' using errcode = 'P0001';
  end if;

  if p_panel is null or cardinality(p_panel) < 1 or cardinality(p_panel) > 10 then
    raise exception 'Choose at least one interviewer (up to 10)' using errcode = 'P0001';
  end if;

  select count(*) into v_count from hr.applicants where id = p_applicant and tenant_id = p_tenant;
  if v_count = 0 then
    raise exception 'Choose an applicant from your company' using errcode = 'P0001';
  end if;

  if p_job is not null then
    select count(*) into v_count from hr.jobs where id = p_job and tenant_id = p_tenant;
    if v_count = 0 then
      raise exception 'Choose a job from your company' using errcode = 'P0001';
    end if;
  end if;

  select count(distinct e.id) into v_count
  from hr.employees e
  where e.tenant_id = p_tenant and e.id = any(p_panel);
  if v_count <> (select count(distinct x) from unnest(p_panel) as x) then
    raise exception 'Choose interviewers from your team' using errcode = 'P0001';
  end if;

  if exists (
    select 1 from hr.recruit_interviews i
    where i.tenant_id = p_tenant
      and i.status = 'booked'
      and tstzrange(i.starts_at, i.ends_at, '[)') && tstzrange(p_starts, p_ends, '[)')
      and (i.applicant_id = p_applicant or i.panel_ids && p_panel)
  ) then
    raise exception 'The applicant or someone on this panel already has an interview at that time' using errcode = 'P0001';
  end if;

  insert into hr.recruit_interviews (tenant_id, applicant_id, job_id, panel_ids, starts_at, ends_at, meeting_link, created_by)
  values (p_tenant, p_applicant, p_job, p_panel, p_starts, p_ends, p_link, auth.uid())
  returning * into v_row;

  return v_row;
end;
$$;

revoke all on function hr.recruit_book_interview(uuid, uuid, uuid, uuid[], timestamptz, timestamptz, text) from public, anon;
grant execute on function hr.recruit_book_interview(uuid, uuid, uuid, uuid[], timestamptz, timestamptz, text) to authenticated;
