-- 8115 Dependant verification.
--
-- Before a spouse, partner or child is covered, HR checks proof (a marriage or birth certificate, for example).
-- One check record per dependant: waiting, verified or not accepted, with what proof was seen and a note.
-- Simple rules flag the ones to look at first:
--   covered      the dependant is on an approved or pending enrolment
--   no birth date  a child with no birth date cannot be age-checked
--   age 26+      a child aged 26 or over (the common age limit for child cover)
--   unchecked    covered but not verified
-- The proof itself is not stored here (keep the document in Staff documents); only what was seen and by whom.
--
-- Reused, not rebuilt: comp.dependants, comp.enrollment_dependants, comp.enrollments, comp.require_hr, hr.person_name.

create table if not exists comp.dependant_checks (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  dependant_id uuid not null unique references comp.dependants(id) on delete cascade,
  status text not null default 'waiting' check (status in ('waiting', 'verified', 'rejected')),
  evidence text check (length(evidence) <= 200),
  note text check (length(note) <= 500),
  checked_by uuid references auth.users(id) on delete set null,
  checked_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists dependant_checks_tenant_idx on comp.dependant_checks (tenant_id, status);

alter table comp.dependant_checks enable row level security;
drop policy if exists dependant_checks_hr_read on comp.dependant_checks;
create policy dependant_checks_hr_read on comp.dependant_checks for select to authenticated using (
  exists (select 1 from public.tenant_members m where m.tenant_id = dependant_checks.tenant_id
            and m.user_id = auth.uid() and m.role in ('owner', 'admin')));
revoke all on comp.dependant_checks from public, anon;
grant select on comp.dependant_checks to authenticated;

create or replace function comp.bn8115_dependants(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_child_age_limit constant int := 26;
  v_out jsonb;
begin
  perform comp.require_hr(p_tenant);
  with d as (
    select d.id, d.employee_id, d.name, d.relationship, d.birth_date,
           case when d.birth_date is not null then extract(year from age(current_date, d.birth_date))::int end age_years,
           exists (select 1 from comp.enrollment_dependants ed join comp.enrollments en on en.id = ed.enrollment_id
                    where ed.dependant_id = d.id and en.status in ('approved', 'pending')
                      and (en.coverage_end is null or en.coverage_end >= current_date)) covered,
           c.status, c.evidence, c.note, c.checked_at
      from comp.dependants d left join comp.dependant_checks c on c.dependant_id = d.id
     where d.tenant_id = p_tenant),
  f as (
    select d.*, coalesce(d.status, 'waiting') st,
      to_jsonb(array_remove(array[
        case when d.covered and coalesce(d.status, 'waiting') <> 'verified' then 'Covered on a plan but not verified yet.' end,
        case when d.relationship = 'child' and d.birth_date is null then 'Child with no birth date, so age cannot be checked.' end,
        case when d.relationship = 'child' and d.age_years >= c_child_age_limit
             then format('Child is %s, at or over the usual age limit of %s for child cover.', d.age_years, c_child_age_limit) end,
        case when d.status = 'rejected' and d.covered then 'Proof was not accepted but they are still covered.' end], null)) flags
    from d)
  select jsonb_build_object(
    'totals', jsonb_build_object('all', count(*), 'covered', count(*) filter (where covered),
      'verified', count(*) filter (where st = 'verified'), 'to_check', count(*) filter (where jsonb_array_length(flags) > 0)),
    'rows', coalesce(jsonb_agg(jsonb_build_object('id', id, 'employee', hr.person_name(employee_id), 'name', name,
        'relationship', relationship, 'birth_date', birth_date, 'age', age_years, 'covered', covered, 'status', st,
        'evidence', evidence, 'note', note, 'checked_at', checked_at, 'flags', flags)
      order by jsonb_array_length(flags) desc, covered desc, name), '[]'::jsonb))
  into v_out from f;
  return v_out;
end $$;

create or replace function comp.bn8115_check(p_tenant uuid, p_dependant uuid, p_status text, p_evidence text default null, p_note text default null)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform comp.require_hr(p_tenant);
  if p_status not in ('waiting', 'verified', 'rejected') then raise exception 'Choose waiting, verified or not accepted'; end if;
  if not exists (select 1 from comp.dependants d where d.id = p_dependant and d.tenant_id = p_tenant) then
    raise exception 'Dependant not found' using errcode = 'P0002';
  end if;
  if p_status = 'verified' and nullif(btrim(coalesce(p_evidence, '')), '') is null then
    raise exception 'Say what proof you saw before marking as verified';
  end if;
  insert into comp.dependant_checks (tenant_id, dependant_id, status, evidence, note, checked_by, checked_at)
  values (p_tenant, p_dependant, p_status, nullif(btrim(left(p_evidence, 200)), ''), nullif(btrim(left(p_note, 500)), ''), auth.uid(), now())
  on conflict (dependant_id) do update set status = excluded.status, evidence = excluded.evidence, note = excluded.note,
    checked_by = excluded.checked_by, checked_at = excluded.checked_at;
end $$;

revoke all on function comp.bn8115_dependants(uuid), comp.bn8115_check(uuid, uuid, text, text, text) from public, anon;
grant execute on function comp.bn8115_dependants(uuid), comp.bn8115_check(uuid, uuid, text, text, text) to authenticated;
