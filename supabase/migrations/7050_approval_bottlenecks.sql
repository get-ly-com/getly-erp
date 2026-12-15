-- 7050 Approval bottlenecks: what is waiting for a yes, who has it, and what it holds up.
--
-- Two cards already look at approvals, and this one does not repeat them:
--   6290 Approval lag (build/approval-lag)  how long purchase orders, bills, expense claims, leave, generic approval
--                                          steps and engine exceptions took to decide, by approver (history of waits)
--   6720 Expense claim delay               expense claims waiting for approval or repayment
-- This card is about requests that are still open today, and the work or money each one is holding up. It reads the
-- approval queues that neither of those cards reads, with the same "waiting too long" limits the 4905 human-queue scans
-- already use (planning.scan_timesheet_approve / scan_project_paperwork / scan_purchase_request / scan_contract_tasks):
--   Order exception    core_automation.exception_queue (approval engine 4600/4610), status pending / in_review / escalated,
--                      more than 1 day. Holds up: the commerce order (number, customer, total). Approver = assigned_to.
--   Timesheet          projects.time_entries status 'submitted', last changed more than 1 day ago, per person and project.
--                      Holds up: billing and pay for those hours (billable hours x rate). Approver = project manager.
--   Purchase request   procure.requests status 'pending', submitted more than 1 day ago. Holds up: the purchase
--                      (total, needed-by date). Approver = not assigned in the data (owner or admin decides).
--   Contract approval  revenue.contract_approvals status 'pending', more than 1 day, only the approver whose turn it is.
--                      Holds up: signing the contract (contract value). Approver = approver_id.
--   Change order       projects.change_orders status 'submitted', more than 2 days. Holds up: the change order work
--                      (amount, schedule days). Approver = project manager.
-- An item is "late" past its limit and "very late" past three times its limit. Each source is read only when its table
-- exists, so a company without the approval engine still gets the rest. Rules only, no AI. Read only: no new tables.
-- Owners, admins and accountants (analytics.ceo_role), like the other CEO view cards.

-- Who a user is: their employee name, else their sign-in name, else their email
create or replace function analytics.aw7050_name(p_tenant uuid, p_user uuid)
returns text language sql stable security definer set search_path to '' as $$
  select case when p_user is null then null else coalesce(
    (select nullif(btrim(e.first_name || ' ' || coalesce(e.last_name, '')), '') from hr.employees e
      where e.tenant_id = p_tenant and e.user_id = p_user limit 1),
    (select coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), u.email::text) from auth.users u where u.id = p_user),
    'Unknown user') end
$$;

-- Every approval request still open past its limit
create or replace function analytics.aw7050_waiting(p_tenant uuid, p_now timestamptz default now())
returns table (kind text, ref text, label text, approver_id uuid, since timestamptz, waiting_days int, limit_days int,
               holds text, amount numeric, link text)
language plpgsql stable security definer set search_path to '' as $$
begin
  if to_regclass('core_automation.exception_queue') is not null then
    return query
    select 'Order exception'::text, 'exc:' || q.id,
           initcap(replace(q.exception_type, '_', ' ')) || coalesce(' · order #' || o.number, ''),
           q.assigned_to, q.created_at, (p_now::date - q.created_at::date), 1,
           case when o.id is null then 'An order waiting for a decision'
                else 'Order #' || o.number || coalesce(' for ' || nullif(btrim(o.customer_name), ''), '') || ' is on hold' end,
           coalesce(o.total, 0), '/dashboard/shop/order-checks'::text
      from core_automation.exception_queue q
      left join commerce.orders o on o.id = q.order_id and o.tenant_id = p_tenant
     where q.tenant_id = p_tenant and q.status in ('pending', 'in_review', 'escalated')
       and q.created_at < p_now - interval '1 day';
  end if;

  if to_regclass('projects.time_entries') is not null then
    return query
    select 'Timesheet'::text, 'ts:' || t.project_id || ':' || t.user_id,
           coalesce(analytics.aw7050_name(p_tenant, t.user_id), 'Someone') || ' · ' || max(pr.name),
           max(pr.manager_id::text)::uuid, min(t.updated_at)::timestamptz, (p_now::date - min(t.updated_at)::date), 1,
           rtrim(rtrim(round(sum(t.hours), 2)::text, '0'), '.') || ' h that can''t be billed or paid yet',
           coalesce(sum(case when t.billable then t.hours * coalesce(t.rate, pr.hourly_rate, 0) else 0 end), 0),
           '/dashboard/projects/timesheet'::text
      from projects.time_entries t
      join projects.projects pr on pr.id = t.project_id and pr.tenant_id = p_tenant
     where t.tenant_id = p_tenant and t.status = 'submitted' and t.updated_at < p_now - interval '1 day'
     group by t.project_id, t.user_id;
  end if;

  if to_regclass('procure.requests') is not null then
    return query
    select 'Purchase request'::text, 'pr:' || r.id, 'PR-' || r.number || ' · ' || r.title,
           null::uuid, coalesce(r.submitted_at, r.updated_at), (p_now::date - coalesce(r.submitted_at, r.updated_at)::date), 1,
           'Purchase not ordered' || case when r.needed_by is null then ''
             when r.needed_by < p_now::date then ', was needed by ' || to_char(r.needed_by, 'FMDD Mon')
             else ', needed by ' || to_char(r.needed_by, 'FMDD Mon') end,
           coalesce(r.total, 0), '/dashboard/inventory/requests'::text
      from procure.requests r
     where r.tenant_id = p_tenant and r.status = 'pending'
       and coalesce(r.submitted_at, r.updated_at) < p_now - interval '1 day';
  end if;

  if to_regclass('revenue.contract_approvals') is not null then
    return query
    select 'Contract approval'::text, 'cap:' || a.id, 'Contract ' || c.number || ' · ' || c.title,
           a.approver_id, a.created_at, (p_now::date - a.created_at::date), 1,
           'Contract can''t be signed' || coalesce(' (' || nullif(btrim(c.counterparty), '') || ')', ''),
           coalesce(c.value, 0), ('/dashboard/docs/contracts/' || c.id)::text
      from revenue.contract_approvals a
      join revenue.contracts c on c.id = a.contract_id and c.tenant_id = p_tenant
     where a.tenant_id = p_tenant and a.status = 'pending' and a.created_at < p_now - interval '1 day'
       and not exists (select 1 from revenue.contract_approvals e where e.contract_id = a.contract_id
                         and e.round = a.round and e.position < a.position and e.status = 'pending');
  end if;

  if to_regclass('projects.change_orders') is not null then
    return query
    select 'Change order'::text, 'co:' || c.id, 'CO ' || c.number || ' · ' || c.title,
           pr.manager_id, c.updated_at::timestamptz, (p_now::date - c.updated_at::date), 2,
           'Change order work on ' || pr.name || ' can''t start'
             || coalesce(', ' || nullif(c.days, 0) || ' schedule day' || case when c.days = 1 then '' else 's' end, ''),
           coalesce(c.amount, 0), '/dashboard/projects/change-orders'::text
      from projects.change_orders c
      join projects.projects pr on pr.id = c.project_id and pr.tenant_id = p_tenant
     where c.tenant_id = p_tenant and c.status = 'submitted' and c.updated_at < p_now - interval '2 days';
  end if;
end $$;

-- The whole answer for one company. No role check: callers are aw7050_approval_wait (checks) and the daily job.
create or replace function analytics.aw7050_build(p_tenant uuid, p_now timestamptz default now())
returns jsonb language sql stable security definer set search_path to '' as $$
  with w as (
    select w.*, analytics.aw7050_name(p_tenant, w.approver_id) as approver,
           case when w.waiting_days >= 3 * w.limit_days then 'very_late' else 'late' end as level
      from analytics.aw7050_waiting(p_tenant, p_now) w
  ), ap as (
    select jsonb_build_object('approver', coalesce(approver, 'Owner or admin'), 'assigned', approver_id is not null,
             'count', count(*), 'very_late', count(*) filter (where level = 'very_late'),
             'oldest_days', max(waiting_days), 'avg_days', round(avg(waiting_days), 1),
             'held', round(sum(amount), 2), 'kinds', jsonb_agg(distinct kind)) x,
           count(*) c, max(waiting_days) o
      from w group by approver_id, approver
  ), k as (
    select jsonb_build_object('kind', kind, 'count', count(*), 'very_late', count(*) filter (where level = 'very_late'),
             'oldest_days', max(waiting_days), 'held', round(sum(amount), 2), 'limit_days', max(limit_days)) x, count(*) c
      from w group by kind
  ), s as (
    select count(*)::int n, (count(*) filter (where level = 'very_late'))::int very,
           coalesce(sum(amount), 0) held, coalesce(max(waiting_days), 0)::int oldest from w
  ), top as (select x->>'approver' who, c from ap order by c desc, o desc limit 1)
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'count', s.n, 'very_late', s.very, 'held', round(s.held, 2), 'oldest_days', s.oldest,
    'by_approver', coalesce((select jsonb_agg(x order by c desc, o desc) from ap), '[]'::jsonb),
    'by_kind', coalesce((select jsonb_agg(x order by c desc) from k), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object('kind', kind, 'label', label, 'approver', coalesce(approver, 'Owner or admin'),
                'waiting_days', waiting_days, 'limit_days', limit_days, 'level', level, 'holds', holds,
                'amount', round(amount, 2), 'link', link) order by waiting_days desc, amount desc)
               from (select * from w order by waiting_days desc, amount desc limit 25) t), '[]'::jsonb),
    'sentence', case when s.n = 0 then 'No approval request is waiting past its limit.'
      else format('%s approval request%s waiting too long%s, the oldest %s day%s. %s has the most (%s).',
             s.n, case when s.n = 1 then ' is' else 's are' end,
             case when s.very > 0 then format(' (%s very late)', s.very) else '' end,
             s.oldest, case when s.oldest = 1 then '' else 's' end, top.who, top.c) end)
  from s left join top on true
$$;

-- What the card calls
create or replace function analytics.aw7050_approval_wait(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.aw7050_build(p_tenant, now());
end $$;

-- Daily: each approver who is a member gets one note a week about the requests they hold; owners get one note a week
-- when anything is very late.
create or replace function analytics.aw7050_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
-- returns the number of notes actually written (0 on a re-run the same week)
declare t record; r record; n int := 0; k int; v_week text := to_char(current_date, 'IYYY-IW');
begin
  for t in select distinct m.tenant_id from public.tenant_members m where m.role = 'owner' loop
    begin
      for r in
        select w.approver_id, count(*) c, max(w.waiting_days) oldest, string_agg(distinct w.kind, ', ') kinds
          from analytics.aw7050_waiting(t.tenant_id, now()) w
         where w.approver_id is not null
           and exists (select 1 from public.tenant_members x where x.tenant_id = t.tenant_id and x.user_id = w.approver_id)
         group by w.approver_id
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        values (t.tenant_id, r.approver_id,
                r.c || ' approval' || case when r.c = 1 then '' else 's' end || ' waiting for you',
                'Waiting on you: ' || r.kinds || '. The oldest has waited ' || r.oldest || ' day' || case when r.oldest = 1 then '' else 's' end
                  || ', and the work behind it is on hold.',
                '/dashboard/today', 'aw7050:approver:' || v_week, 'tasks')
        on conflict do nothing;
        get diagnostics k = row_count; n := n + k;
      end loop;

      for r in
        select count(*) filter (where w.waiting_days >= 3 * w.limit_days) very, count(*) c
          from analytics.aw7050_waiting(t.tenant_id, now()) w
      loop
        if r.very > 0 then
          insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
          select t.tenant_id, o.user_id, r.very || ' approval' || case when r.very = 1 then ' is' else 's are' end || ' very late',
                 r.c || ' approval request' || case when r.c = 1 then ' is' else 's are' end
                   || ' waiting past the limit. See who has them and what they hold up.',
                 '/dashboard/analytics/ceo#approval-wait', 'aw7050:owner:' || v_week, 'insights'
            from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
          on conflict do nothing;
          get diagnostics k = row_count; n := n + k;
        end if;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.aw7050_name(uuid, uuid), analytics.aw7050_waiting(uuid, timestamptz),
  analytics.aw7050_build(uuid, timestamptz), analytics.aw7050_notify_all() from public, anon, authenticated;
revoke all on function analytics.aw7050_approval_wait(uuid) from public, anon;
grant execute on function analytics.aw7050_approval_wait(uuid) to authenticated;

select cron.schedule('approval-bottlenecks-daily', '45 13 * * *', 'select analytics.aw7050_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'approval-bottlenecks-daily');
