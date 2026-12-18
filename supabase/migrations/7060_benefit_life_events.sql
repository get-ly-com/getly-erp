-- 7060 Benefits: life events.
--
-- Already live and reused, not rebuilt (checked on the live DB and origin/master first):
--   comp.benefit_plans, comp.coverage_tiers, comp.enrollment_windows, comp.enrollments, comp.dependants,
--   comp.enrollment_dependants, comp.benefit_waivers; comp.save_benefit_plan, comp.enrolment_window_save,
--   comp.enrolment_admin, comp.enrolment_decide, comp.my_benefits, comp.my_enrol, comp.my_dependant_save,
--   comp.window_eligible; payroll hook hr.apply_benefit_deductions + hr.benefit_costs (approved enrolments
--   already become deductions on draft pay runs).
--
-- What this adds:
--   comp.life_events            staff report marriage, a new child, a move (or other); HR approves or rejects.
--   Approval opens a 30-day change window for that person only (change_until).
--   comp.life_event_report      staff: report an event (own record only).
--   comp.life_event_withdraw    staff: withdraw an event still waiting.
--   comp.life_event_decide      HR: approve (opens the window) or reject.
--   comp.life_events_admin      HR: list of events.
--   comp.my_life_events         staff: my events, and, while a window is open, the plans I may change.
--   comp.life_event_enrol       staff: choose a plan/tier/dependants during the change window. Goes to HR as a
--                               pending enrolment, like normal open enrolment.
--   Trigger on comp.enrollments: when an enrolment is approved, any other approved cover for the same person and
--   plan ends the day before the new cover starts. Payroll then uses the new cost from that date.
-- Deterministic only. No AI.

create table if not exists comp.life_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  employee_id uuid not null references hr.employees(id) on delete cascade,
  kind text not null check (kind in ('marriage', 'new_child', 'move', 'divorce', 'death', 'other')),
  event_date date not null,
  note text check (length(note) <= 500),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'withdrawn')),
  change_until date,
  decided_by uuid references auth.users(id) on delete set null,
  decided_at timestamptz,
  decision_note text check (length(decision_note) <= 500),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists life_events_tenant_idx on comp.life_events (tenant_id, status);
create index if not exists life_events_employee_idx on comp.life_events (employee_id);

alter table comp.life_events enable row level security;
drop policy if exists life_events_read on comp.life_events;
create policy life_events_read on comp.life_events for select to authenticated using (
  hr.is_manager(tenant_id) or employee_id = hr.my_employee_id(tenant_id));
revoke all on comp.life_events from public, anon;
grant select on comp.life_events to authenticated;

alter table comp.enrollments add column if not exists life_event_id uuid references comp.life_events(id) on delete set null;

-- The open change window for an employee, if any (latest approved event still open).
create or replace function comp.life_event_open(p_tenant uuid, p_employee uuid)
returns comp.life_events language sql stable security definer set search_path = '' as $$
  select le.* from comp.life_events le
   where le.tenant_id = p_tenant and le.employee_id = p_employee and le.status = 'approved'
     and current_date between le.event_date and le.change_until
   order by le.change_until desc limit 1;
$$;

create or replace function comp.life_event_report(p_tenant uuid, p_kind text, p_event_date date, p_note text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  c_max_days_back constant int := 60;
  v_emp uuid := hr.my_employee_id(p_tenant);
  v_id uuid;
begin
  if v_emp is null then raise exception 'You need an employee record in this company' using errcode = '42501'; end if;
  if p_kind is null or p_kind not in ('marriage', 'new_child', 'move', 'divorce', 'death', 'other') then
    raise exception 'Choose what happened';
  end if;
  if p_event_date is null then raise exception 'Choose the date it happened'; end if;
  if p_event_date > current_date + 30 then raise exception 'The date is too far ahead'; end if;
  if p_event_date < current_date - c_max_days_back then
    raise exception 'Life events must be reported within % days', c_max_days_back;
  end if;
  if exists (select 1 from comp.life_events where tenant_id = p_tenant and employee_id = v_emp and status = 'pending') then
    raise exception 'You already have a life event waiting for HR';
  end if;
  insert into comp.life_events (tenant_id, employee_id, kind, event_date, note, created_by)
    values (p_tenant, v_emp, p_kind, p_event_date, nullif(btrim(left(coalesce(p_note, ''), 500)), ''), auth.uid())
    returning id into v_id;
  return v_id;
end $$;

create or replace function comp.life_event_withdraw(p_tenant uuid, p_event uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update comp.life_events set status = 'withdrawn'
   where id = p_event and tenant_id = p_tenant and employee_id = hr.my_employee_id(p_tenant) and status = 'pending';
  if not found then raise exception 'That life event was not found or is no longer waiting'; end if;
end $$;

create or replace function comp.life_event_decide(p_tenant uuid, p_event uuid, p_approve boolean, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  c_window_days constant int := 30;
  le comp.life_events;
begin
  perform comp.require_hr(p_tenant);
  select * into le from comp.life_events where id = p_event and tenant_id = p_tenant for update;
  if not found then raise exception 'That life event was not found'; end if;
  if le.status <> 'pending' then raise exception 'That life event has already been decided'; end if;
  if (select e.user_id from hr.employees e where e.id = le.employee_id) = auth.uid() then
    raise exception 'You cannot approve your own life event' using errcode = '42501';
  end if;
  update comp.life_events set
    status = case when p_approve then 'approved' else 'rejected' end,
    change_until = case when p_approve then greatest(current_date, le.event_date) + c_window_days end,
    decided_by = auth.uid(), decided_at = now(),
    decision_note = nullif(btrim(left(coalesce(p_note, ''), 500)), '')
   where id = p_event;
end $$;

create or replace function comp.life_events_admin(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comp.require_hr(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', le.id, 'employee_id', le.employee_id, 'employee', hr.person_name(le.employee_id), 'kind', le.kind,
      'event_date', le.event_date, 'note', le.note, 'status', le.status, 'change_until', le.change_until,
      'decision_note', le.decision_note, 'created_at', le.created_at,
      'changes', (select count(*) from comp.enrollments en where en.life_event_id = le.id and en.status <> 'cancelled'))
      order by (le.status = 'pending') desc, le.created_at desc)
    from comp.life_events le where le.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function comp.my_life_events(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_emp uuid := hr.my_employee_id(p_tenant);
  le comp.life_events;
begin
  if v_emp is null then return jsonb_build_object('employee', false); end if;
  le := comp.life_event_open(p_tenant, v_emp);
  return jsonb_build_object('employee', true,
    'events', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'event_date', x.event_date,
        'note', x.note, 'status', x.status, 'change_until', x.change_until, 'decision_note', x.decision_note)
        order by x.created_at desc)
      from comp.life_events x where x.tenant_id = p_tenant and x.employee_id = v_emp), '[]'::jsonb),
    'open', case when le.id is null then null else jsonb_build_object('id', le.id, 'kind', le.kind, 'change_until', le.change_until) end,
    -- Plans I may change: the latest window of each active plan I qualify for.
    'plans', case when le.id is null then '[]'::jsonb else coalesce((select jsonb_agg(jsonb_build_object(
        'window_id', w.id, 'plan_id', b.id, 'plan', b.name, 'kind', b.kind, 'max_dependants', b.max_dependants,
        'current', (select en.tier from comp.enrollments en where en.employee_id = v_emp and en.plan_id = b.id
                     and en.status = 'approved' and (en.coverage_end is null or en.coverage_end >= current_date)
                     order by en.coverage_start desc limit 1),
        'pending', exists (select 1 from comp.enrollments en where en.employee_id = v_emp and en.plan_id = b.id
                     and en.life_event_id = le.id and en.status = 'pending'),
        'tiers', coalesce((select jsonb_agg(jsonb_build_object('tier', t.tier, 'employee_cost', t.employee_cost, 'employer_cost', t.employer_cost)
            order by array_position(array['employee','employee_spouse','employee_children','family'], t.tier))
          from comp.coverage_tiers t where t.plan_id = b.id), '[]'::jsonb))
        order by b.name)
      from comp.benefit_plans b
      join lateral (select w0.id from comp.enrollment_windows w0 where w0.plan_id = b.id and w0.tenant_id = p_tenant
                     order by w0.opens_on desc limit 1) w on true
      where b.tenant_id = p_tenant and b.is_active and comp.window_eligible(w.id, v_emp)), '[]'::jsonb) end);
end $$;

-- p_tier = 'none' ends cover for that plan (dropping it, e.g. after a divorce).
create or replace function comp.life_event_enrol(p_tenant uuid, p_plan uuid, p_tier text, p_dependants uuid[] default '{}'::uuid[])
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_emp uuid := hr.my_employee_id(p_tenant);
  le comp.life_events;
  b comp.benefit_plans;
  t comp.coverage_tiers;
  v_win uuid;
  v_n int := coalesce(cardinality(p_dependants), 0);
  v_start date;
  v_id uuid;
begin
  if v_emp is null then raise exception 'You need an employee record in this company' using errcode = '42501'; end if;
  le := comp.life_event_open(p_tenant, v_emp);
  if le.id is null then raise exception 'You have no open life event change window' using errcode = '42501'; end if;
  select * into b from comp.benefit_plans where id = p_plan and tenant_id = p_tenant and is_active;
  if not found then raise exception 'That plan was not found'; end if;
  select w.id into v_win from comp.enrollment_windows w where w.plan_id = b.id and w.tenant_id = p_tenant order by w.opens_on desc limit 1;
  if v_win is null or not comp.window_eligible(v_win, v_emp) then
    raise exception 'You are not eligible for this plan' using errcode = '42501';
  end if;
  v_start := greatest(le.event_date, current_date);
  -- window_id stays empty on life-event rows: the window is only used for the eligibility check above, and
  -- comp.enrollments allows one live row per window and person (enrollments_one_live_per_window).
  -- Cancel any earlier unapproved change for this plan under this event.
  update comp.enrollments set status = 'cancelled'
   where employee_id = v_emp and plan_id = b.id and life_event_id = le.id and status = 'pending';

  if p_tier = 'none' then
    if v_n > 0 then raise exception 'Dropping a plan does not take dependants'; end if;
    if not exists (select 1 from comp.enrollments where employee_id = v_emp and plan_id = b.id and status = 'approved'
                     and (coverage_end is null or coverage_end >= current_date)) then
      raise exception 'You are not on this plan';
    end if;
    -- A zero-cost pending row; on approval the trigger ends the current cover, then it closes itself.
    insert into comp.enrollments (tenant_id, employee_id, plan_id, window_id, status, coverage_start, coverage_end, cost_basis,
                                  employee_cost, employer_cost, tier, requested_by, life_event_id, note)
      values (p_tenant, v_emp, b.id, null, 'pending', v_start, v_start, 'fixed', 0, 0, null, auth.uid(), le.id, 'Drop plan after life event')
      returning id into v_id;
    return v_id;
  end if;

  select * into t from comp.coverage_tiers where plan_id = b.id and tier = p_tier;
  if not found then raise exception 'Choose a coverage level this plan offers'; end if;
  if p_tier = 'employee' and v_n > 0 then raise exception 'Employee-only cover does not include dependants'; end if;
  if p_tier <> 'employee' and v_n = 0 then raise exception 'Choose who is covered with you'; end if;
  if coalesce(nullif(b.max_dependants, 0), 20) < v_n then
    raise exception 'This plan covers at most % dependants', coalesce(nullif(b.max_dependants, 0), 20);
  end if;
  if v_n > 0 and (select count(*) from comp.dependants where id = any (p_dependants) and employee_id = v_emp) <> v_n then
    raise exception 'That dependant is not on your record';
  end if;
  insert into comp.enrollments (tenant_id, employee_id, plan_id, window_id, status, coverage_start, cost_basis,
                                employee_cost, employer_cost, tier, requested_by, life_event_id, note)
    values (p_tenant, v_emp, b.id, null, 'pending', v_start, 'fixed', t.employee_cost, t.employer_cost, p_tier, auth.uid(), le.id,
            'Change after life event')
    returning id into v_id;
  insert into comp.enrollment_dependants (tenant_id, enrollment_id, dependant_id)
    select p_tenant, v_id, d from unnest(p_dependants) d;
  return v_id;
end $$;

-- When a new enrolment is approved, end other approved cover for the same person and plan.
create or replace function comp.end_replaced_cover()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'approved' and old.status is distinct from 'approved' then
    update comp.enrollments set coverage_end = new.coverage_start - 1
     where employee_id = new.employee_id and plan_id = new.plan_id and id <> new.id and status = 'approved'
       and coverage_start <= new.coverage_start
       and (coverage_end is null or coverage_end >= new.coverage_start);
    -- A "drop plan" request: the new row only marks the end and covers nothing.
    if new.tier is null and new.life_event_id is not null then
      new.coverage_end := new.coverage_start - 1;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists enrollments_end_replaced on comp.enrollments;
create trigger enrollments_end_replaced before update of status on comp.enrollments
  for each row execute function comp.end_replaced_cover();

revoke all on function comp.life_event_open(uuid, uuid), comp.end_replaced_cover() from public, anon, authenticated;
revoke all on function comp.life_event_report(uuid, text, date, text), comp.life_event_withdraw(uuid, uuid),
  comp.life_event_decide(uuid, uuid, boolean, text), comp.life_events_admin(uuid), comp.my_life_events(uuid),
  comp.life_event_enrol(uuid, uuid, text, uuid[]) from public, anon;
grant execute on function comp.life_event_report(uuid, text, date, text), comp.life_event_withdraw(uuid, uuid),
  comp.life_event_decide(uuid, uuid, boolean, text), comp.life_events_admin(uuid), comp.my_life_events(uuid),
  comp.life_event_enrol(uuid, uuid, text, uuid[]) to authenticated;
