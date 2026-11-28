-- 1663: four Brain people agents that prepare HR work for a manager to approve.
--
--   leave_decide      pending leave requests. A request with enough balance left (same check as hr.decide_leave)
--                     and no team clash is proposed for approval. A team clash means people in the same department
--                     already on approved leave on any of the same days, at or above a quarter of the department
--                     (at least one person). Requests with a clash or not enough balance are listed with
--                     "needs a person's judgement" and are never approved by the agent. Approving calls
--                     hr.decide_leave(approved) for the clean ones only, re-checked at that moment. The approver can
--                     never approve their own leave through the agent (owners included).
--   holiday_import    public holidays for the next 12 months from the company's home country pack
--                     (core.tenant_countries is_home, accounting.country_packs status verified only) that are not in
--                     the company calendar. Approving calls hr.import_holidays.
--   onboarding_tasks  people starting in the next 14 days or who started in the last 7, with no onboarding steps.
--                     Steps come from the company's onboarding checklist (hr.checklist_templates, kind onboarding;
--                     the standard New starter list when the company has none), due dates relative to the start
--                     date, plus right-to-work checks when the home country pack lists them (it says so when not).
--                     Approving calls hr.add_task per step; people who have steps by then are skipped.
--   cert_expiry       certificates (learning.certificates), staff documents such as passports, visas, work permits
--                     and licences (hr.staff_documents) and licences (hr.sg_licences) of current staff that expired in
--                     the last 90 days or expire within 60 days, unless a newer one of the same kind is on file.
--                     Approving adds a renewal to-do for the employee's manager (the approver when the manager has
--                     no sign-in), once: an open to-do with the same subject is not added again.
--
-- Rules only, no AI. No pay or salary figures are read or shown. Each agent is a row in planning.agent_registry
-- (planning.run_agent calls planning.scan_<key>); planning.decide_agent (1655) calls planning.approve_<key> after it
-- has marked the proposal approved. Approve functions refuse proposals that are not in that state, so they cannot
-- be used to skip decide_agent. Sensitivity normal (a manager approves).
-- Additive only. Undo: supabase/rollback/1663_people_agents_down.sql

-- shared: load a proposal for an approve_ function; only after decide_agent marked it approved
create or replace function planning.people_proposal(p_tenant uuid, p_proposal uuid, p_agent text)
returns planning.agent_proposals
language plpgsql
stable
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  perform accounting.require_manager(p_tenant);
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status <> 'approved' then raise exception 'Approve this from the agent''s proposal first'; end if;
  return p;
end;
$function$;

revoke all on function planning.people_proposal(uuid, uuid, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- leave_decide
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.leave_candidates(p_tenant uuid)
returns jsonb
language plpgsql
set search_path to ''
as $function$
declare
  r record;
  v_balance_ok boolean; v_balance_msg text;
  v_dept_size int; v_off int; v_limit int; v_names text;
  v_reasons text[];
  v_items jsonb := '[]'::jsonb;
begin
  for r in
    select q.id, q.employee_id, q.leave_type_id, q.start_date, q.end_date, q.half_day, q.days, q.created_at,
      btrim(e.first_name || ' ' || coalesce(e.last_name, '')) as person, e.department_id, e.user_id,
      d.name as department, t.name as leave_type
    from hr.leave_requests q
    join hr.employees e on e.id = q.employee_id and e.tenant_id = p_tenant
    left join hr.departments d on d.id = e.department_id
    left join hr.leave_types t on t.id = q.leave_type_id
    where q.tenant_id = p_tenant and q.status = 'pending'
    order by q.start_date, q.created_at
  loop
    v_reasons := '{}';

    -- balance: the same check hr.decide_leave runs on approval
    v_balance_ok := true; v_balance_msg := null;
    begin
      perform hr.check_allowance_on(p_tenant, r.employee_id, r.leave_type_id, hr.leave_year_of(p_tenant, r.start_date), r.start_date);
    exception when others then
      v_balance_ok := false; v_balance_msg := SQLERRM;
    end;
    if not v_balance_ok then v_reasons := v_reasons || ('Not enough balance: ' || v_balance_msg); end if;

    -- team clash: same department, approved leave on any of the same days
    v_off := 0; v_limit := 0; v_dept_size := 0; v_names := null;
    if r.department_id is not null then
      select count(*) into v_dept_size from hr.employees e
       where e.tenant_id = p_tenant and e.department_id = r.department_id
         and (e.end_date is null or e.end_date >= r.start_date) and (e.start_date is null or e.start_date <= r.end_date);
      v_limit := greatest(1, ceil(v_dept_size * 0.25)::int);
      select count(distinct o.employee_id), string_agg(distinct btrim(oe.first_name || ' ' || coalesce(oe.last_name, '')), ', ')
        into v_off, v_names
        from hr.leave_requests o join hr.employees oe on oe.id = o.employee_id
       where o.tenant_id = p_tenant and o.status = 'approved' and o.employee_id <> r.employee_id
         and oe.department_id = r.department_id and o.start_date <= r.end_date and o.end_date >= r.start_date;
      if v_off >= v_limit then
        v_reasons := v_reasons || (coalesce(r.department, 'Department') || ': ' || v_off || ' of ' || v_dept_size
          || ' already off on some of these days (' || v_names || ')');
      end if;
    end if;

    v_items := v_items || jsonb_build_object(
      'key', 'leave:' || r.id, 'request_id', r.id, 'employee_id', r.employee_id, 'person', r.person,
      'department', r.department, 'leave_type', r.leave_type, 'start_date', r.start_date, 'end_date', r.end_date,
      'days', r.days, 'half_day', r.half_day,
      'auto', cardinality(v_reasons) = 0,
      'title', case when cardinality(v_reasons) = 0 then 'Approve ' else 'Look at ' end || coalesce(r.leave_type, 'leave')
        || ' for ' || r.person || ', ' || to_char(r.start_date, 'FMDD Mon')
        || case when r.end_date <> r.start_date then ' to ' || to_char(r.end_date, 'FMDD Mon') else '' end,
      'why', case when cardinality(v_reasons) = 0
        then 'Enough balance left and no team clash' || coalesce(' in ' || r.department, '')
        else 'Needs a person''s judgement. ' || array_to_string(v_reasons, '. ') end,
      'warning', case when cardinality(v_reasons) > 0 then 'Needs a person''s judgement: the agent will not approve this one' end,
      'link', '/dashboard/hr/leave');
  end loop;
  return v_items;
end;
$function$;

revoke all on function planning.leave_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_leave_decide(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
set search_path to ''
as $function$
declare
  n int; c int;
begin
  items := planning.leave_candidates(p_tenant);
  n := jsonb_array_length(items);
  select count(*) into c from jsonb_array_elements(items) x where (x->>'auto')::boolean;
  total := 0;
  title := case when n = 0 then 'No leave requests waiting'
                when c = n then n || ' leave request' || case when n = 1 then '' else 's' end || ' ready to approve'
                else c || ' of ' || n || ' leave requests ready to approve' end;
  summary := 'Pending leave requests. Ready means enough balance is left and fewer than a quarter of the department '
    || '(at least one person) is already on approved leave on the same days. Approving approves only the ready ones, '
    || 're-checked at that moment; the rest need a person''s judgement and stay pending. Nobody can approve their own leave here.';
  return next;
end;
$function$;

revoke all on function planning.scan_leave_decide(uuid) from public, anon, authenticated;

create or replace function planning.approve_leave_decide(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.people_proposal(p_tenant, p_proposal, 'leave_decide');
  v_now jsonb := planning.leave_candidates(p_tenant);
  it jsonb; cur jsonb;
  v_user uuid;
  v_done jsonb := '[]'::jsonb; v_left jsonb := '[]'::jsonb; v_refused jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    if not coalesce((it->>'auto')::boolean, false) then
      v_left := v_left || jsonb_build_object('person', it->>'person', 'reason', 'needs a person''s judgement');
      continue;
    end if;
    select e.user_id into v_user from hr.leave_requests q join hr.employees e on e.id = q.employee_id
     where q.id = (it->>'request_id')::uuid and q.tenant_id = p_tenant;
    if v_user = auth.uid() then
      v_refused := v_refused || jsonb_build_object('person', it->>'person', 'reason', 'this is your own leave; someone else needs to approve it');
      continue;
    end if;
    select x into cur from jsonb_array_elements(v_now) x where x->>'key' = it->>'key';
    if cur is null then
      v_left := v_left || jsonb_build_object('person', it->>'person', 'reason', 'no longer pending');
    elsif not (cur->>'auto')::boolean then
      v_left := v_left || jsonb_build_object('person', it->>'person', 'reason', 'changed since: ' || (cur->>'why'));
    else
      perform hr.decide_leave(p_tenant, (it->>'request_id')::uuid, 'approved', 'Approved from the leave agent');
      v_done := v_done || jsonb_build_object('request_id', it->>'request_id', 'person', it->>'person',
        'start_date', it->>'start_date', 'end_date', it->>'end_date');
    end if;
  end loop;

  return jsonb_build_object('ok', true, 'agent', 'leave_decide', 'approved', v_done, 'left_for_a_person', v_left,
    'refused', v_refused,
    'status', case when jsonb_array_length(v_done) = 0 and jsonb_array_length(v_refused) > 0 then 'failed' end,
    'message', jsonb_array_length(v_done) || ' leave request' || case when jsonb_array_length(v_done) = 1 then '' else 's' end
      || ' approved'
      || case when jsonb_array_length(v_left) > 0 then '; ' || jsonb_array_length(v_left) || ' left for a person to decide' else '' end
      || case when jsonb_array_length(v_refused) > 0 then '; ' || jsonb_array_length(v_refused) || ' refused because it is your own leave' else '' end
      || '.');
end;
$function$;

revoke all on function planning.approve_leave_decide(uuid, uuid) from public, anon;
grant execute on function planning.approve_leave_decide(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- holiday_import
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.holiday_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with home as (
    select tc.country from core.tenant_countries tc where tc.tenant_id = p_tenant and tc.is_home limit 1
  ), pk as (
    select cp.country, cp.status, cp.pack from accounting.country_packs cp join home h on h.country = cp.country
  ), days as (
    select distinct on ((d->>'date')::date) (d->>'date')::date as day, left(btrim(d->>'name'), 100) as name
    from pk, jsonb_array_elements(case when pk.status = 'verified' and jsonb_typeof(pk.pack->'holidays') = 'array'
                                       then pk.pack->'holidays' else '[]'::jsonb end) d
    where coalesce(d->>'date', '') ~ '^\d{4}-\d{2}-\d{2}$' and length(btrim(coalesce(d->>'name', ''))) > 0
      and (d->>'date')::date between current_date and (current_date + interval '12 months')::date
    order by (d->>'date')::date
  )
  select jsonb_build_object(
    'country', (select country from home),
    'pack_status', (select status from pk),
    'items', coalesce((select jsonb_agg(jsonb_build_object('key', 'holiday:' || days.day, 'date', days.day, 'name', days.name,
        'title', days.name || ', ' || to_char(days.day, 'FMDD Mon YYYY'),
        'why', 'Public holiday in the ' || (select country from home) || ' country pack, not in your calendar',
        'link', '/dashboard/hr/leave') order by days.day)
      from days where not exists (select 1 from hr.holidays h where h.tenant_id = p_tenant and h.holiday_date = days.day)), '[]'::jsonb));
$function$;

revoke all on function planning.holiday_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_holiday_import(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c jsonb := planning.holiday_candidates(p_tenant);
  n int;
begin
  items := c->'items'; n := jsonb_array_length(items); total := 0;
  title := case when c->>'country' is null then 'No home country set'
                when coalesce(c->>'pack_status', '') <> 'verified' then 'Home country pack is not verified yet'
                when n = 0 then 'Holiday calendar is up to date'
                when n = 1 then '1 public holiday to add'
                else n || ' public holidays to add' end;
  summary := case when c->>'country' is null then 'Set the company''s home country (install its country pack) so public holidays can be checked.'
                  when coalesce(c->>'pack_status', '') <> 'verified' then 'The ' || (c->>'country') || ' country pack is ' || coalesce(c->>'pack_status', 'missing')
                    || ', so its holidays are not suggested. Add holidays by hand in the leave settings.'
                  else 'Public holidays in the next 12 months from the verified ' || (c->>'country') || ' country pack that are not in your company calendar. '
                    || 'Approving adds them; dates already in the calendar are left as they are.' end;
  return next;
end;
$function$;

revoke all on function planning.scan_holiday_import(uuid) from public, anon, authenticated;

create or replace function planning.approve_holiday_import(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.people_proposal(p_tenant, p_proposal, 'holiday_import');
  v_days jsonb; v_chunk jsonb; r json;
  v_added int := 0; i int := 0; n int;
begin
  select coalesce(jsonb_agg(jsonb_build_object('date', x->>'date', 'name', x->>'name')), '[]'::jsonb) into v_days
    from jsonb_array_elements(planning.holiday_candidates(p_tenant)->'items') x
   where (x->>'key') in (select y->>'key' from jsonb_array_elements(p.items) y)
     and not ((x->>'key') = any (coalesce(p.skipped, '{}')));
  n := jsonb_array_length(v_days);
  while i < n loop
    select jsonb_agg(e) into v_chunk from (select e from jsonb_array_elements(v_days) with ordinality t(e, o) where o > i and o <= i + 60) s;
    r := hr.import_holidays(p_tenant, v_chunk);
    v_added := v_added + coalesce((r->>'added')::int, 0);
    i := i + 60;
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'holiday_import', 'added', v_added, 'holidays', v_days,
    'message', v_added || ' public holiday' || case when v_added = 1 then '' else 's' end || ' added to the company calendar.');
end;
$function$;

revoke all on function planning.approve_holiday_import(uuid, uuid) from public, anon;
grant execute on function planning.approve_holiday_import(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- onboarding_tasks
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.onboarding_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_tpl jsonb; v_tpl_name text; v_source text;
  v_country text; v_rtw jsonb; v_rtw_note text;
  e record;
  v_steps jsonb;
  v_items jsonb := '[]'::jsonb;
begin
  select t.items, t.name into v_tpl, v_tpl_name from hr.checklist_templates t
   where t.tenant_id = p_tenant and t.kind = 'onboarding' and jsonb_typeof(t.items) = 'array' and jsonb_array_length(t.items) > 0
   order by t.created_at limit 1;
  if v_tpl is null then
    v_source := 'standard New starter list (no onboarding checklist saved for the company)';
    v_tpl := '[{"who":"hr","days":-14,"title":"Send the contract to sign"},
               {"who":"manager","days":-7,"title":"Order a laptop and anything else they need"},
               {"who":"hr","days":-2,"title":"Set up their email and sign-in, and link it to their employee record"},
               {"who":"manager","days":0,"title":"Welcome them and introduce the team"},
               {"who":"employee","days":0,"title":"Send bank details for payroll"},
               {"who":"employee","days":1,"title":"Set a kiosk PIN for clocking in"},
               {"who":"employee","days":5,"title":"Read the staff handbook"},
               {"who":"manager","days":30,"title":"First-month check-in"}]'::jsonb;
  else
    v_source := 'company onboarding checklist "' || v_tpl_name || '"';
  end if;

  -- right-to-work documents from the verified home country pack, when the pack lists any
  select tc.country into v_country from core.tenant_countries tc where tc.tenant_id = p_tenant and tc.is_home limit 1;
  select coalesce(case when jsonb_typeof(cp.pack->'right_to_work') = 'array' then cp.pack->'right_to_work' end,
                  case when jsonb_typeof(cp.pack->'payroll'->'right_to_work') = 'array' then cp.pack->'payroll'->'right_to_work' end)
    into v_rtw from accounting.country_packs cp where cp.country = v_country and cp.status = 'verified';
  v_rtw_note := case when v_country is null then 'No home country set, so no right-to-work checks were added'
                     when not exists (select 1 from accounting.country_packs cp where cp.country = v_country and cp.status = 'verified')
                       then 'The ' || v_country || ' country pack is not verified, so no right-to-work checks were added'
                     when v_rtw is null or jsonb_array_length(v_rtw) = 0 then 'The ' || v_country || ' country pack lists no right-to-work documents, so none were added' end;

  for e in
    select x.id, btrim(x.first_name || ' ' || coalesce(x.last_name, '')) as person, x.start_date, x.job_title
    from hr.employees x
    where x.tenant_id = p_tenant and x.start_date between current_date - 7 and current_date + 14
      and (x.end_date is null or x.end_date >= current_date)
      and not exists (select 1 from hr.employee_tasks t where t.employee_id = x.id and t.kind = 'onboarding')
    order by x.start_date
  loop
    select coalesce(jsonb_agg(jsonb_build_object('title', left(btrim(s->>'title'), 200),
        'who', case when s->>'who' in ('hr', 'manager', 'employee') then s->>'who' else 'hr' end,
        'due', greatest(e.start_date + coalesce((s->>'days')::int, 0), current_date))
        order by coalesce((s->>'days')::int, 0)), '[]'::jsonb)
      into v_steps from jsonb_array_elements(v_tpl) s where length(btrim(coalesce(s->>'title', ''))) > 0;
    if v_rtw is not null and jsonb_array_length(v_rtw) > 0 then
      select v_steps || coalesce(jsonb_agg(jsonb_build_object(
          'title', left('Check right to work: ' || coalesce(r->>'name', r->>'document', r #>> '{}'), 200),
          'who', 'hr', 'due', greatest(e.start_date - 1, current_date))), '[]'::jsonb)
        into v_steps from jsonb_array_elements(v_rtw) r;
    end if;
    v_items := v_items || jsonb_build_object('key', 'onboard:' || e.id, 'employee_id', e.id, 'person', e.person,
      'job_title', e.job_title, 'start_date', e.start_date, 'steps', v_steps, 'count', jsonb_array_length(v_steps),
      'source', v_source, 'note', v_rtw_note,
      'title', 'Onboarding steps for ' || e.person,
      'why', case when e.start_date >= current_date then 'Starts ' else 'Started ' end || to_char(e.start_date, 'FMDD Mon')
        || ' with no onboarding steps. ' || jsonb_array_length(v_steps) || ' steps from the ' || v_source || '.'
        || coalesce(' ' || v_rtw_note || '.', ''),
      'link', '/saas/hr/employee/' || e.id);
  end loop;
  return v_items;
end;
$function$;

revoke all on function planning.onboarding_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_onboarding_tasks(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  n int;
begin
  items := planning.onboarding_candidates(p_tenant); n := jsonb_array_length(items); total := 0;
  title := case when n = 0 then 'Every new starter has onboarding steps'
                when n = 1 then 'Onboarding steps for 1 new starter'
                else 'Onboarding steps for ' || n || ' new starters' end;
  summary := 'People starting in the next 14 days or who started in the last 7 days, with no onboarding steps yet. '
    || 'Steps come from your onboarding checklist, with due dates set from the start date. Approving adds the steps '
    || 'to each person''s record; anyone who has steps by then is skipped.';
  return next;
end;
$function$;

revoke all on function planning.scan_onboarding_tasks(uuid) from public, anon, authenticated;

create or replace function planning.approve_onboarding_tasks(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.people_proposal(p_tenant, p_proposal, 'onboarding_tasks');
  it jsonb; s jsonb;
  n int; v_total int := 0;
  v_done jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    if exists (select 1 from hr.employee_tasks t where t.tenant_id = p_tenant and t.employee_id = (it->>'employee_id')::uuid
                 and t.kind = 'onboarding') then
      v_skipped := v_skipped || jsonb_build_object('person', it->>'person', 'reason', 'already has onboarding steps');
      continue;
    end if;
    n := 0;
    for s in select y from jsonb_array_elements(it->'steps') y loop
      perform hr.add_task(p_tenant, (it->>'employee_id')::uuid, 'onboarding', s->>'title', (s->>'due')::date, s->>'who');
      n := n + 1;
    end loop;
    v_total := v_total + n;
    v_done := v_done || jsonb_build_object('employee_id', it->>'employee_id', 'person', it->>'person', 'steps', n);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'onboarding_tasks', 'people', v_done, 'skipped', v_skipped, 'steps', v_total,
    'message', v_total || ' onboarding step' || case when v_total = 1 then '' else 's' end || ' added for '
      || jsonb_array_length(v_done) || ' ' || case when jsonb_array_length(v_done) = 1 then 'person' else 'people' end
      || case when jsonb_array_length(v_skipped) > 0 then '; ' || jsonb_array_length(v_skipped) || ' already had steps' else '' end || '.');
end;
$function$;

revoke all on function planning.approve_onboarding_tasks(uuid, uuid) from public, anon;
grant execute on function planning.approve_onboarding_tasks(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- cert_expiry
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.cert_expiry_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with staff as (
    select e.id, btrim(e.first_name || ' ' || coalesce(e.last_name, '')) as person, e.manager_id
    from hr.employees e where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)
  ), docs as (
    select 'cert' as src, c.id, c.employee_id, coalesce(co.title, 'Certificate') as what, c.expires_on
    from learning.certificates c left join learning.courses co on co.id = c.course_id
    where c.tenant_id = p_tenant and c.expires_on is not null
      and not exists (select 1 from learning.certificates n where n.tenant_id = p_tenant and n.employee_id = c.employee_id
                        and n.course_id is not distinct from c.course_id and n.id <> c.id
                        and coalesce(n.expires_on, 'infinity'::date) > c.expires_on)
    union all
    select 'doc', d.id, d.employee_id,
      coalesce(nullif(btrim(d.title), ''), initcap(replace(d.doc_type, '_', ' '))), d.expires_on
    from hr.staff_documents d
    where d.tenant_id = p_tenant and d.expires_on is not null and d.status <> 'rejected'
      and not exists (select 1 from hr.staff_documents n where n.tenant_id = p_tenant and n.employee_id = d.employee_id
                        and n.doc_type = d.doc_type and n.id <> d.id and n.status <> 'rejected'
                        and coalesce(n.expires_on, 'infinity'::date) > d.expires_on)
    union all
    select 'licence', l.id, l.employee_id, coalesce(nullif(btrim(l.name), ''), initcap(replace(l.kind, '_', ' '))), l.expires_on
    from hr.sg_licences l
    where l.tenant_id = p_tenant and l.expires_on is not null
      and not exists (select 1 from hr.sg_licences n where n.tenant_id = p_tenant and n.employee_id = l.employee_id
                        and n.kind = l.kind and n.id <> l.id and coalesce(n.expires_on, 'infinity'::date) > l.expires_on)
  ), due as (
    select d.*, s.person, s.manager_id,
      m.user_id as manager_user, btrim(m.first_name || ' ' || coalesce(m.last_name, '')) as manager,
      left('Renew ' || d.what || ' for ' || s.person || ' (' || case when d.expires_on < current_date then 'expired ' else 'expires ' end
        || to_char(d.expires_on, 'FMDD Mon YYYY') || ')', 200) as subject
    from docs d join staff s on s.id = d.employee_id
    left join hr.employees m on m.id = s.manager_id and m.tenant_id = p_tenant
    where d.expires_on between current_date - 90 and current_date + 60
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'cert:' || due.src || ':' || due.id || ':' || due.expires_on, 'source', due.src, 'record_id', due.id,
      'employee_id', due.employee_id, 'person', due.person, 'what', due.what, 'expires_on', due.expires_on,
      'band', case when due.expires_on < current_date then 'expired' when due.expires_on <= current_date + 30 then 'within 30 days' else 'within 60 days' end,
      'manager', due.manager,
      'manager_user', case when exists (select 1 from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = due.manager_user)
                           then due.manager_user end,
      'task', due.subject, 'title', due.subject,
      'why', case when due.expires_on < current_date then 'Expired ' || (current_date - due.expires_on) || ' days ago'
                  else 'Expires in ' || (due.expires_on - current_date) || ' days' end
        || '. Renewal to-do for ' || coalesce(due.manager, 'the approver (no manager set)') || '.',
      'link', case due.src when 'cert' then '/dashboard/learning' else '/saas/hr/employee/' || due.employee_id end)
      order by due.expires_on), '[]'::jsonb)
  from due
  where not exists (select 1 from crm.activities a where a.tenant_id = p_tenant and a.kind = 'task'
                      and a.done_at is null and a.subject = due.subject);
$function$;

revoke all on function planning.cert_expiry_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_cert_expiry(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  n int;
begin
  items := planning.cert_expiry_candidates(p_tenant); n := jsonb_array_length(items); total := 0;
  title := case when n = 0 then 'No certificates or documents expiring soon'
                when n = 1 then '1 certificate or document to renew'
                else n || ' certificates and documents to renew' end;
  summary := 'Certificates, staff documents (passports, visas, work permits, licences) and licences of current staff that '
    || 'expired in the last 90 days or expire within 60 days, where no newer one is on file. Approving adds a renewal '
    || 'to-do for each person''s manager (you, when the manager has no sign-in).';
  return next;
end;
$function$;

revoke all on function planning.scan_cert_expiry(uuid) from public, anon, authenticated;

create or replace function planning.approve_cert_expiry(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.people_proposal(p_tenant, p_proposal, 'cert_expiry');
  it jsonb;
  v_owner uuid;
  v_made jsonb := '[]'::jsonb; v_open int := 0;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    if exists (select 1 from crm.activities a where a.tenant_id = p_tenant and a.kind = 'task' and a.done_at is null
                 and a.subject = it->>'task') then
      v_open := v_open + 1; continue;
    end if;
    v_owner := coalesce(case when exists (select 1 from public.tenant_members tm where tm.tenant_id = p_tenant
                                            and tm.user_id = nullif(it->>'manager_user', '')::uuid)
                             then nullif(it->>'manager_user', '')::uuid end, auth.uid());
    insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
    values (p_tenant, 'task', it->>'task',
      coalesce(it->>'why', '') || chr(10) || 'Open: ' || coalesce(it->>'link', '/dashboard/hr') || chr(10) || 'From the cert_expiry agent.',
      least(greatest((it->>'expires_on')::date - 14, current_date), current_date + 30), v_owner, auth.uid());
    v_made := v_made || jsonb_build_object('person', it->>'person', 'what', it->>'what', 'owner', v_owner);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'cert_expiry', 'tasks', jsonb_array_length(v_made), 'already_open', v_open,
    'made', v_made,
    'message', jsonb_array_length(v_made) || ' renewal to-do' || case when jsonb_array_length(v_made) = 1 then '' else 's' end || ' added'
      || case when v_open > 0 then '; ' || v_open || ' already open' else '' end || '.');
end;
$function$;

revoke all on function planning.approve_cert_expiry(uuid, uuid) from public, anon;
grant execute on function planning.approve_cert_expiry(uuid, uuid) to authenticated;

insert into planning.agent_registry (key, module, name) values
  ('leave_decide', 'HR', 'Leave approvals'),
  ('holiday_import', 'HR', 'Public holidays'),
  ('onboarding_tasks', 'HR', 'Onboarding steps'),
  ('cert_expiry', 'HR', 'Certificate and document renewals')
on conflict do nothing;

notify pgrst, 'reload schema';
