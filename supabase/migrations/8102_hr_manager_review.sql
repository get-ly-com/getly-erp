-- 8102: Hiring manager review queue.
-- Each job's hiring manager gets one list of applicants waiting on them (screening, interview, offer)
-- and records a decision: move forward, hold, or not a fit, with a reason. Owners and admins see every job.
-- Rule-based nudge: waiting 3+ days in a stage = "needs you soon", 7+ days = "overdue".
-- Additive only. Undo: supabase/rollback/8102_hr_manager_review_down.sql

create table if not exists hr.manager_decisions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  applicant_id uuid not null references hr.applicants(id) on delete cascade,
  stage text not null,
  decision text not null check (decision in ('advance', 'hold', 'decline')),
  reason text check (reason is null or length(reason) <= 1000),
  decided_by uuid not null,
  decided_at timestamptz not null default now()
);
create index if not exists manager_decisions_applicant_idx on hr.manager_decisions (applicant_id, decided_at desc);
create index if not exists manager_decisions_tenant_idx on hr.manager_decisions (tenant_id);

alter table hr.manager_decisions enable row level security;
revoke all on hr.manager_decisions from public, anon, authenticated;

-- True when the current user is this job's hiring manager (by user id or by their employee record).
create or replace function hr.is_job_hiring_manager(p_job uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (
    select 1 from hr.jobs j where j.id = p_job and j.hiring_manager_id is not null and (
      j.hiring_manager_id = auth.uid()
      or j.hiring_manager_id in (select e.id from hr.employees e where e.user_id = auth.uid())));
$$;

create or replace function hr.manager_queue(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  v_all boolean;
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()) then
    raise exception 'Not found';
  end if;
  v_all := hr.is_manager(p_tenant);
  return json_build_object(
    'sees_all', v_all,
    'applicants', coalesce((select json_agg(x order by x.days_waiting desc) from (
      select a.id, a.full_name, a.stage, j.id as job_id, j.title as job,
        greatest(0, current_date - coalesce(a.stage_changed_at, a.created_at)::date) as days_waiting,
        case when current_date - coalesce(a.stage_changed_at, a.created_at)::date >= 7 then 'overdue'
             when current_date - coalesce(a.stage_changed_at, a.created_at)::date >= 3 then 'soon'
             else 'new' end as urgency,
        (select json_build_object('decision', d.decision, 'reason', d.reason, 'by', hr.member_name(d.decided_by), 'at', d.decided_at)
           from hr.manager_decisions d where d.applicant_id = a.id and d.stage = a.stage
           order by d.decided_at desc limit 1) as last_decision
      from hr.applicants a join hr.jobs j on j.id = a.job_id
      where a.tenant_id = p_tenant and a.stage in ('screening', 'interview', 'offer')
        and (v_all or hr.is_job_hiring_manager(j.id))
      limit 300) x), '[]'::json));
end;
$$;

create or replace function hr.record_manager_decision(p_tenant uuid, p_applicant uuid, p_decision text, p_reason text)
returns json language plpgsql security definer set search_path to '' as $$
declare
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
begin
  if not (hr.is_manager(p_tenant) or hr.is_job_hiring_manager(person.job_id)) then
    raise exception 'Only this job''s hiring manager, owners or admins can decide';
  end if;
  if p_decision not in ('advance', 'hold', 'decline') then
    raise exception 'Pick move forward, hold or not a fit';
  end if;
  if p_decision = 'decline' and nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Say briefly why this person is not a fit';
  end if;
  insert into hr.manager_decisions (tenant_id, applicant_id, stage, decision, reason, decided_by)
  values (p_tenant, person.id, person.stage, p_decision, nullif(btrim(p_reason), ''), auth.uid());
  return json_build_object('success', true);
end;
$$;

revoke all on function hr.is_job_hiring_manager(uuid) from public, anon, authenticated;
revoke all on function hr.manager_queue(uuid), hr.record_manager_decision(uuid, uuid, text, text) from public, anon;
grant execute on function hr.manager_queue(uuid), hr.record_manager_decision(uuid, uuid, text, text) to authenticated;

notify pgrst, 'reload schema';
