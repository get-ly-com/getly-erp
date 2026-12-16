-- 8310 Time insights: time analytics, billable time tips, time rules (compliance) and timesheet auto-fill suggestions.
--
-- Built on the existing project timesheet (projects.time_entries, written by projects.log_time). Nothing here changes how
-- time is logged, submitted, approved or invoiced.
--   Analytics      hours by person, project and weekday for a date range, billable share and billable value
--                  (hours x the rate on each entry).
--   Billable tips  rule-based checks that money is being left on the table: billable time with no rate, approved
--                  billable time not yet invoiced after 14 days, non-billable time on time-and-materials projects,
--                  draft time nobody has submitted. Each tip says why it was raised.
--   Time rules     one set of rules per company (max hours a day, max hours a week, minimum hours a week, note required,
--                  weekend work allowed, submit within N days). Breaches are listed with the rule they break.
--   Auto-fill      suggestions for the signed-in person's week: work they logged on the same weekday in at least 3 of
--                  the last 4 weeks (average hours), and tasks assigned to them that they finished on a day with no time
--                  logged for that project (1 hour, to be adjusted). Each suggestion has a Why. Nothing is saved until
--                  the person picks suggestions and presses Add; they are added as drafts through projects.log_time.
-- Rules only, no AI. Managers (owner, admin, manager) see everyone; other members see only their own time.
-- Undo: supabase/rollback/8310_time_insights_down.sql

create table if not exists projects.time_rules (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  max_day_hours numeric(5,2) not null default 12 check (max_day_hours > 0 and max_day_hours <= 24),
  max_week_hours numeric(6,2) not null default 48 check (max_week_hours > 0 and max_week_hours <= 168),
  min_week_hours numeric(6,2) not null default 0 check (min_week_hours >= 0 and min_week_hours <= 168),
  note_required boolean not null default false,
  weekend_allowed boolean not null default true,
  submit_within_days int not null default 7 check (submit_within_days between 1 and 60),
  updated_at timestamptz not null default now(),
  updated_by uuid
);

alter table projects.time_rules enable row level security;
drop policy if exists time_rules_read on projects.time_rules;
create policy time_rules_read on projects.time_rules for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = time_rules.tenant_id and m.user_id = auth.uid()));
revoke all on projects.time_rules from public, anon;
grant select on projects.time_rules to authenticated;

-- Member check; returns true when the caller is a manager. Raises when not a member.
create or replace function projects.ti8310_access(p_tenant uuid)
returns boolean language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid();
  if not found then raise exception 'You are not a member of this company' using errcode = '42501'; end if;
  return v_role in ('owner', 'admin', 'manager');
end $$;

-- The company's rules, or the defaults when none are saved.
create or replace function projects.ti8310_rules_of(p_tenant uuid)
returns projects.time_rules language sql stable security definer set search_path to '' as $$
  select coalesce(
    (select r from projects.time_rules r where r.tenant_id = p_tenant),
    row(p_tenant, 12, 48, 0, false, true, 7, now(), null)::projects.time_rules)
$$;

-- Analytics, billable tips and rule breaches for a date range.
create or replace function projects.ti8310_insights(p_tenant uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_mgr boolean := projects.ti8310_access(p_tenant);
  v_me uuid := auth.uid();
  r projects.time_rules := projects.ti8310_rules_of(p_tenant);
  v_out jsonb;
begin
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid date range'; end if;
  if p_to - p_from > 366 then raise exception 'Choose a range of a year or less'; end if;

  with e as materialized (
    select t.id, t.user_id, t.project_id, t.entry_date, t.hours, coalesce(t.billable, false) billable,
           coalesce(t.rate, 0) rate, t.status, t.note, t.invoice_id, t.created_at, t.submitted_at
      from projects.time_entries t
     where t.tenant_id = p_tenant and t.entry_date between p_from and p_to
       and (v_mgr or t.user_id = v_me)
  ), people as (
    select e.user_id, u.email, sum(e.hours) hours, sum(e.hours) filter (where e.billable) bill_hours,
           sum(e.hours * e.rate) filter (where e.billable) value
      from e left join auth.users u on u.id = e.user_id group by e.user_id, u.email
  ), projs as (
    select e.project_id, p.number, p.name, p.billing_type, sum(e.hours) hours,
           sum(e.hours) filter (where e.billable) bill_hours, sum(e.hours * e.rate) filter (where e.billable) value
      from e left join projects.projects p on p.id = e.project_id
     group by e.project_id, p.number, p.name, p.billing_type
  ), days as (
    select e.user_id, e.entry_date d, sum(e.hours) hours from e group by e.user_id, e.entry_date
  ), weeks as (
    select e.user_id, date_trunc('week', e.entry_date)::date wk, sum(e.hours) hours from e group by 1, 2
  ), tips as (
    select 'no_rate' kind, count(*)::int n, sum(e.hours) hours,
           'Billable time with no rate is worth nothing on an invoice. Set a rate on the person or project.' why
      from e where e.billable and e.rate = 0 having count(*) > 0
    union all
    select 'unbilled', count(*)::int, sum(e.hours),
           'Approved billable time older than 14 days that is not on an invoice yet. Bill it from the project page.'
      from e left join projects.projects p on p.id = e.project_id
     where e.billable and e.status = 'approved' and e.invoice_id is null and e.entry_date < current_date - 14
       and p.billing_type = 'time_materials' having count(*) > 0
    union all
    select 'non_billable_tm', count(*)::int, sum(e.hours),
           'Time on a time-and-materials project marked not billable. Check whether the customer should pay for it.'
      from e join projects.projects p on p.id = e.project_id
     where not e.billable and p.billing_type = 'time_materials' having count(*) > 0
    union all
    select 'draft_late', count(*)::int, sum(e.hours),
           'Draft time older than ' || r.submit_within_days || ' days. It cannot be approved or billed until it is submitted.'
      from e where e.status = 'draft' and e.entry_date < current_date - r.submit_within_days having count(*) > 0
  ), breaches as (
    select 'day_over' rule, d.user_id, d.d on_date, d.hours,
           'Logged ' || d.hours || ' h in one day; the limit is ' || r.max_day_hours || ' h.' why
      from days d where d.hours > r.max_day_hours
    union all
    select 'week_over', w.user_id, w.wk, w.hours,
           'Logged ' || w.hours || ' h in the week; the limit is ' || r.max_week_hours || ' h.'
      from weeks w where w.hours > r.max_week_hours
    union all
    select 'week_under', w.user_id, w.wk, w.hours,
           'Logged only ' || w.hours || ' h in a finished week; the minimum is ' || r.min_week_hours || ' h.'
      from weeks w where r.min_week_hours > 0 and w.wk + 7 <= current_date and w.hours < r.min_week_hours
    union all
    select 'no_note', e.user_id, e.entry_date, e.hours, 'Entry has no note, and your rules say every entry needs one.'
      from e where r.note_required and nullif(btrim(coalesce(e.note, '')), '') is null
    union all
    select 'weekend', e.user_id, e.entry_date, e.hours, 'Time logged on a weekend, and your rules do not allow weekend work.'
      from e where not r.weekend_allowed and extract(isodow from e.entry_date) in (6, 7)
    union all
    select 'late_submit', e.user_id, e.entry_date, e.hours,
           'Still a draft more than ' || r.submit_within_days || ' days after the day it was worked.'
      from e where e.status = 'draft' and e.entry_date < current_date - r.submit_within_days
  )
  select jsonb_build_object(
    'is_manager', v_mgr, 'from', p_from, 'to', p_to, 'base', accounting.base_currency(p_tenant),
    'rules', to_jsonb(r) - 'tenant_id' - 'updated_by',
    'totals', (select jsonb_build_object('hours', coalesce(sum(hours), 0),
        'billable_hours', coalesce(sum(hours) filter (where billable), 0),
        'value', coalesce(sum(hours * rate) filter (where billable), 0),
        'entries', count(*), 'people', count(distinct user_id)) from e),
    'people', coalesce((select jsonb_agg(jsonb_build_object('user_id', user_id, 'email', email, 'hours', hours,
        'billable_hours', coalesce(bill_hours, 0), 'value', coalesce(value, 0)) order by hours desc) from people), '[]'::jsonb),
    'projects', coalesce((select jsonb_agg(jsonb_build_object('id', project_id,
        'name', coalesce(number || ' ', '') || coalesce(name, 'No project'), 'billing_type', billing_type, 'hours', hours,
        'billable_hours', coalesce(bill_hours, 0), 'value', coalesce(value, 0)) order by hours desc) from projs), '[]'::jsonb),
    'weekdays', coalesce((select jsonb_agg(jsonb_build_object('day', dow, 'hours', h) order by dow)
        from (select extract(isodow from entry_date)::int dow, sum(hours) h from e group by 1) x), '[]'::jsonb),
    'tips', coalesce((select jsonb_agg(jsonb_build_object('kind', kind, 'entries', n, 'hours', hours, 'why', why)) from tips), '[]'::jsonb),
    'breaches', coalesce((select jsonb_agg(jsonb_build_object('rule', b.rule, 'user_id', b.user_id, 'email', u.email,
        'on', b.on_date, 'hours', b.hours, 'why', b.why) order by b.on_date desc)
        from (select * from breaches order by on_date desc limit 300) b left join auth.users u on u.id = b.user_id), '[]'::jsonb)
  ) into v_out;
  return v_out;
end $$;

-- Save the company's rules. Managers only.
create or replace function projects.ti8310_save_rules(p_tenant uuid, p_rules jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  if not projects.ti8310_access(p_tenant) then
    raise exception 'Only an owner, admin or manager can change time rules' using errcode = '42501';
  end if;
  insert into projects.time_rules as t (tenant_id, max_day_hours, max_week_hours, min_week_hours, note_required,
                                        weekend_allowed, submit_within_days, updated_at, updated_by)
  values (p_tenant,
          coalesce((p_rules->>'max_day_hours')::numeric, 12), coalesce((p_rules->>'max_week_hours')::numeric, 48),
          coalesce((p_rules->>'min_week_hours')::numeric, 0), coalesce((p_rules->>'note_required')::boolean, false),
          coalesce((p_rules->>'weekend_allowed')::boolean, true), coalesce((p_rules->>'submit_within_days')::int, 7),
          now(), auth.uid())
  on conflict (tenant_id) do update set max_day_hours = excluded.max_day_hours, max_week_hours = excluded.max_week_hours,
    min_week_hours = excluded.min_week_hours, note_required = excluded.note_required,
    weekend_allowed = excluded.weekend_allowed, submit_within_days = excluded.submit_within_days,
    updated_at = now(), updated_by = auth.uid();
  return jsonb_build_object('saved', true);
end $$;

-- Suggestions for the caller's week (p_week is any day in the week; Monday to Friday are filled).
create or replace function projects.ti8310_suggest(p_tenant uuid, p_week date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_me uuid := auth.uid(); v_mon date; v_out jsonb;
begin
  perform projects.ti8310_access(p_tenant);
  v_mon := date_trunc('week', coalesce(p_week, current_date))::date;
  with days as (
    select (v_mon + i)::date d from generate_series(0, 4) i
  ), mine as (
    select t.project_id, t.task_id, t.entry_date, t.hours from projects.time_entries t
     where t.tenant_id = p_tenant and t.user_id = v_me and t.entry_date between v_mon - 28 and v_mon + 6
  ), pattern as (
    select d.d, m.project_id, m.task_id, round(avg(m.hours) * 4) / 4 hours, count(distinct m.entry_date)::int weeks
      from days d join mine m on m.entry_date in (d.d - 7, d.d - 14, d.d - 21, d.d - 28)
     group by d.d, m.project_id, m.task_id having count(distinct m.entry_date) >= 3
  ), finished as (
    select k.done_at::date d, k.project_id, k.id task_id, k.title from projects.tasks k
     where k.tenant_id = p_tenant and v_me = any(k.assignees) and k.project_id is not null
       and k.done_at::date between v_mon and v_mon + 4
  ), s as (
    select p.d, p.project_id, p.task_id, p.hours,
           'You logged this on ' || to_char(p.d, 'FMDay') || ' in ' || p.weeks || ' of the last 4 weeks (average ' || p.hours || ' h).' why,
           'pattern' source
      from pattern p
    union all
    select f.d, f.project_id, f.task_id, 1,
           'You finished the task "' || left(coalesce(f.title, 'Task'), 80) || '" that day and logged no time on its project.', 'task'
      from finished f where not exists (select 1 from pattern p where p.d = f.d and p.project_id = f.project_id)
  )
  select jsonb_build_object('week', v_mon, 'suggestions', coalesce(jsonb_agg(jsonb_build_object(
      'entry_date', s.d, 'project_id', s.project_id, 'task_id', s.task_id,
      'project', coalesce(pr.number || ' ', '') || coalesce(pr.name, 'Project'), 'task', tk.title,
      'hours', s.hours, 'why', s.why, 'source', s.source) order by s.d, pr.name), '[]'::jsonb))
    into v_out
    from s
    join projects.projects pr on pr.id = s.project_id and pr.tenant_id = p_tenant
    left join projects.tasks tk on tk.id = s.task_id
   where s.d <= current_date
     and not exists (select 1 from mine m where m.entry_date = s.d and m.project_id = s.project_id);
  return v_out;
end $$;

-- Add picked suggestions as draft time, through the normal logging function (same checks and rates).
create or replace function projects.ti8310_fill(p_tenant uuid, p_items jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare it jsonb; n int := 0;
begin
  perform projects.ti8310_access(p_tenant);
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Pick some suggestions first'; end if;
  if jsonb_array_length(p_items) > 50 then raise exception 'Add at most 50 at a time'; end if;
  for it in select * from jsonb_array_elements(p_items) loop
    if coalesce((it->>'hours')::numeric, 0) <= 0 or (it->>'hours')::numeric > 24 then raise exception 'Hours must be between 0 and 24'; end if;
    perform projects.log_time(p_tenant => p_tenant, p_id => null::uuid, p_data => jsonb_build_object(
      'project_id', it->>'project_id', 'task_id', nullif(it->>'task_id', ''), 'user_id', auth.uid(),
      'entry_date', it->>'entry_date', 'hours', (it->>'hours')::numeric,
      'note', coalesce(nullif(btrim(it->>'note'), ''), 'Added from suggestions')));
    n := n + 1;
  end loop;
  return jsonb_build_object('added', n);
end $$;

revoke all on function projects.ti8310_access(uuid), projects.ti8310_rules_of(uuid) from public, anon, authenticated;
revoke all on function projects.ti8310_insights(uuid, date, date), projects.ti8310_save_rules(uuid, jsonb),
  projects.ti8310_suggest(uuid, date), projects.ti8310_fill(uuid, jsonb) from public, anon;
grant execute on function projects.ti8310_insights(uuid, date, date), projects.ti8310_save_rules(uuid, jsonb),
  projects.ti8310_suggest(uuid, date), projects.ti8310_fill(uuid, jsonb) to authenticated;
