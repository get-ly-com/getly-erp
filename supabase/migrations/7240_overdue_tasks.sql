-- 7240 Overdue Tasks by Owner.
--
-- "My work" (4907) shows each person their own open to-dos. This is the manager's view of the same thing across the
-- company: every task and follow-up past its due date, grouped by the person it belongs to and by module, so an owner can
-- see who is behind and where.
--
-- Sources (existing tables only, no new columns, no new tables):
--   crm.activities          open (done_at is null) tasks, calls, meetings and emails with a due_on (notes are not to-dos).
--                           Module = the agent's module when an AI staff agent wrote it ("From the <key> agent." in the
--                           body, same parse and planning.agent_registry lookup as planning.my_work), otherwise CRM.
--   projects.tasks          open tasks with a due_date in projects that are planned, active or on hold (or no project).
--                           One row per assignee; a task with no assignee shows as "No owner".
--   hr.employee_tasks       open onboarding/offboarding steps with a due_date, owner = owner_id.
--   accounting.close_tasks  month-end close tasks still 'open'. Due date = last day of the period month + due_day, the same
--                           rule accounting.close_overview uses.
-- Project milestones and customer due dates are not repeated here: Promise Keeper (5420) already covers promises made to
-- customers. Deals with no next step are covered by Pipeline Hygiene (6110).
-- Days late = today - due date. 1-6 days late is "late", 7-29 "very late", 30+ "stuck".
-- Report only: nothing is changed. Owners, admins and accountants (analytics.ceo_role), like the CEO view. Rules, no AI.

-- Every overdue item for one company. No role check: callers are ot7240_overdue_tasks (checks) and the daily job.
create or replace function analytics.ot7240_items(p_tenant uuid, p_today date)
returns table (source text, module text, item_id uuid, title text, owner_id uuid, due_on date, days_late int, link text)
language sql stable security definer set search_path to '' as $$
  select 'crm', coalesce(r.module, 'CRM'), a.id,
         coalesce(nullif(btrim(a.subject), ''), initcap(a.kind)), a.owner_id, a.due_on, (p_today - a.due_on)::int,
         coalesce(substring(coalesce(a.body, '') from 'Open: (/[^[:space:]]+)'),
                  case when a.deal_id is not null then '/dashboard/crm/deal/' || a.deal_id else '/dashboard/crm' end)
    from crm.activities a
    left join planning.agent_registry r on r.key = substring(coalesce(a.body, '') from 'From the ([a-z_]+) agent\.$')
   where a.tenant_id = p_tenant and a.done_at is null and a.kind <> 'note'
     and a.due_on is not null and a.due_on < p_today
  union all
  select 'project', 'Projects', t.id, coalesce(nullif(btrim(t.title), ''), 'Task'), u.uid, t.due_date,
         (p_today - t.due_date)::int,
         case when t.project_id is not null then '/dashboard/projects/' || t.project_id else '/dashboard/projects' end
    from projects.tasks t
    left join projects.projects p on p.id = t.project_id and p.tenant_id = t.tenant_id
    left join lateral unnest(case when cardinality(t.assignees) > 0 then t.assignees else array[null::uuid] end) u(uid) on true
   where t.tenant_id = p_tenant and t.done_at is null and t.due_date is not null and t.due_date < p_today
     and (t.project_id is null or p.status in ('planned', 'active', 'on_hold'))
  union all
  select 'hr', 'HR', h.id,
         coalesce(nullif(btrim(h.title), ''), 'Task') || coalesce(' (' || nullif(btrim(concat_ws(' ', e.first_name, e.last_name)), '') || ')', ''),
         h.owner_id, h.due_date, (p_today - h.due_date)::int, '/dashboard/hr/employee/' || h.employee_id
    from hr.employee_tasks h
    left join hr.employees e on e.id = h.employee_id and e.tenant_id = h.tenant_id
   where h.tenant_id = p_tenant and h.done_at is null and h.due_date is not null and h.due_date < p_today
  union all
  select 'close', 'Accounting', c.id, coalesce(nullif(btrim(c.title), ''), 'Close task') || ' (' || to_char(cp.period_month, 'Mon YYYY') || ' close)',
         c.owner_id, x.due, (p_today - x.due)::int, '/dashboard/accounting/close'
    from accounting.close_tasks c
    join accounting.close_periods cp on cp.id = c.period_id and cp.tenant_id = c.tenant_id,
    lateral (select ((date_trunc('month', cp.period_month) + interval '1 month' - interval '1 day')::date + c.due_day) due) x
   where c.tenant_id = p_tenant and c.status = 'open' and x.due < p_today
$$;

-- What the card calls.
create or replace function analytics.ot7240_overdue_tasks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  with i as (
    select i.*, case when i.days_late >= 30 then 'stuck' when i.days_late >= 7 then 'very_late' else 'late' end band
      from analytics.ot7240_items(p_tenant, current_date) i),
  o as (
    select i.owner_id, u.email, m.role member_role, count(*)::int overdue,
           count(*) filter (where band = 'late')::int late, count(*) filter (where band = 'very_late')::int very_late,
           count(*) filter (where band = 'stuck')::int stuck, max(days_late) oldest_days,
           round(avg(days_late), 1) avg_days,
           (select jsonb_object_agg(mm.module, mm.n) from (select i2.module, count(*) n from i i2
               where i2.owner_id is not distinct from i.owner_id group by i2.module) mm) modules
      from i
      left join auth.users u on u.id = i.owner_id
      left join public.tenant_members m on m.tenant_id = p_tenant and m.user_id = i.owner_id
     group by i.owner_id, u.email, m.role),
  md as (
    select module, count(*)::int overdue, count(distinct owner_id)::int owners, max(days_late) oldest_days
      from i group by module),
  top as (
    select i.*, u.email from i left join auth.users u on u.id = i.owner_id
     order by i.days_late desc, i.title, i.item_id limit 40)
  select jsonb_build_object(
    'today', current_date,
    'totals', jsonb_build_object(
      'overdue', (select count(*) from i), 'late', (select count(*) from i where band = 'late'),
      'very_late', (select count(*) from i where band = 'very_late'), 'stuck', (select count(*) from i where band = 'stuck'),
      'owners', (select count(*) from o where owner_id is not null),
      'no_owner', (select count(*) from i where owner_id is null),
      'left_company', (select count(*) from o where owner_id is not null and member_role is null)),
    'owners', coalesce((select jsonb_agg(jsonb_build_object(
        'user_id', owner_id, 'email', email, 'member', member_role is not null or owner_id is null,
        'overdue', overdue, 'late', late, 'very_late', very_late, 'stuck', stuck,
        'oldest_days', oldest_days, 'avg_days', avg_days, 'modules', modules)
        order by stuck desc, overdue desc, oldest_days desc, email nulls last) from o), '[]'::jsonb),
    'modules', coalesce((select jsonb_agg(jsonb_build_object('module', module, 'overdue', overdue, 'owners', owners,
        'oldest_days', oldest_days) order by overdue desc, module) from md), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'source', source, 'module', module, 'id', item_id, 'title', title, 'owner_id', owner_id, 'owner_email', email,
        'due_on', due_on, 'days_late', days_late, 'band', case when days_late >= 30 then 'stuck' when days_late >= 7 then 'very_late' else 'late' end,
        'link', link) order by days_late desc, title, item_id) from top), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- Daily (14:42 UTC). Once per ISO week: each person with an item 7+ days late gets one note about their own list;
-- company owners get one summary when 5 or more items are 7+ days late or any item has no owner.
-- p_only limits the run to one company (used for testing); the job passes nothing.
create or replace function analytics.ot7240_notify_all(p_only uuid default null)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; p record; n int := 0; k int; failed int := 0;
  v_total int; v_old int; v_none int; v_people int;
  v_week text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select a.tenant_id from crm.activities a where a.done_at is null and a.kind <> 'note' and a.due_on < current_date - 6
    union select x.tenant_id from projects.tasks x where x.done_at is null and x.due_date < current_date - 6
    union select h.tenant_id from hr.employee_tasks h where h.done_at is null and h.due_date < current_date - 6
    union select c.tenant_id from accounting.close_tasks c where c.status = 'open'
  loop
    continue when p_only is not null and t.tenant_id <> p_only;
    begin
      create temp table if not exists ot7240_tmp (owner_id uuid, module text, days_late int) on commit drop;
      truncate ot7240_tmp;
      insert into ot7240_tmp select i.owner_id, i.module, i.days_late from analytics.ot7240_items(t.tenant_id, current_date) i;

      for p in
        select x.owner_id, count(*)::int total, count(*) filter (where x.days_late >= 7)::int old, max(x.days_late) oldest
          from ot7240_tmp x
          join public.tenant_members m on m.tenant_id = t.tenant_id and m.user_id = x.owner_id
         group by x.owner_id having count(*) filter (where x.days_late >= 7) > 0
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        values (t.tenant_id, p.owner_id,
                p.total || ' of your tasks ' || case when p.total = 1 then 'is' else 'are' end || ' past due',
                left(p.old || ' more than a week late, the oldest by ' || p.oldest || ' days. Open each one to finish or re-date it.', 2000),
                '/dashboard/today', 'ot7240:mine:' || v_week, 'insights')
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;

      select count(*)::int, count(*) filter (where days_late >= 7)::int, count(*) filter (where owner_id is null)::int,
             count(distinct owner_id) filter (where days_late >= 7)::int
        into v_total, v_old, v_none, v_people from ot7240_tmp;
      if v_old >= 5 or v_none > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, v_total || ' tasks are past due across the company',
               left(v_old || ' more than a week late across ' || v_people || ' people'
                    || case when v_none > 0 then ', ' || v_none || ' with no owner' else '' end
                    || '. Open Overdue tasks by owner on Today to see who is behind.', 2000),
               '/dashboard/today#overdue-tasks', 'ot7240:company:' || v_week, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'ot7240_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'ot7240_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.ot7240_items(uuid, date), analytics.ot7240_notify_all(uuid) from public, anon, authenticated;
revoke all on function analytics.ot7240_overdue_tasks(uuid) from public, anon;
grant execute on function analytics.ot7240_overdue_tasks(uuid) to authenticated;

select cron.schedule('overdue-tasks-daily', '42 14 * * *', 'select analytics.ot7240_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'overdue-tasks-daily');
