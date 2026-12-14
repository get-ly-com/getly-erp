-- 6290 Approval bottlenecks.
--
-- Where do approvals wait the longest, and who is holding them? Reads the approval states that already exist and adds no table:
--   Purchase order   accounting.purchase_orders   pending -> approved / rejected (requested_by, decided_by, decided_at)
--   Bill             accounting.ap_bill_approvals pending -> approved / rejected (decided_by, decided_at)      [AP bill approvals, 1640 / AP rules]
--   Expense claim    hr.expense_claims            submitted -> approved / rejected (decided_by, decided_at)
--   Leave request    hr.leave_requests            pending -> approved / rejected (decided_by, decided_at)
--   Approval step    public.approval_steps        the generic approval chains, for request types NOT already covered above
--   Order exception  core_automation.exception_queue  the approval engine (4600/4610); read only when that schema exists
-- Not covered: discounts. There is no discount approval state anywhere in the schema (commerce.discount_codes has no
-- status or approver), so there is nothing to measure. Draft purchase orders and draft bills are not waiting for anyone.
--
-- A wait runs from when the item was entered (created_at; for generic steps, when the step was assigned) to the decision. Items
-- that were never decided are "pending" and their age is counted to now. Rows whose decision is dated before they were entered
-- (bad imported data) are left out of the waits. Approvers are the people who actually decided; a pending item has an
-- approver only where the source assigns one (generic steps, engine exceptions), otherwise it is "not assigned".
-- Rules only, no AI. Owners and admins only. Read only: no new tables.

-- Who a user is: their employee name, else their sign-in email
create or replace function analytics.al_name(p_tenant uuid, p_user uuid)
returns text language sql stable security definer set search_path to '' as $$
  select case when p_user is null then null else coalesce(
    (select nullif(trim(e.first_name || ' ' || coalesce(e.last_name, '')), '') from hr.employees e
      where e.tenant_id = p_tenant and e.user_id = p_user limit 1),
    (select u.email::text from auth.users u where u.id = p_user),
    'Unknown user') end
$$;

-- The approval engine's exception queue, only when the engine is installed
create or replace function analytics.al_engine_events(p_tenant uuid, p_since timestamptz)
returns table (kind text, label text, ref text, who uuid, submitted_by uuid, submitted_at timestamptz,
               decided_at timestamptz, outcome text, amount numeric, currency text)
language plpgsql stable security definer set search_path to '' as $$
begin
  if to_regclass('core_automation.exception_queue') is null then return; end if;
  return query execute $q$
    select 'Order exception', initcap(replace(q.exception_type, '_', ' ')), q.id::text,
           coalesce(q.resolved_by, q.assigned_to), null::uuid, q.created_at,
           case when q.resolved_at is not null then q.resolved_at end,
           case when q.resolved_at is not null then q.resolution else 'pending' end, null::numeric, null::text
      from core_automation.exception_queue q
     where q.tenant_id = $1
       and ((q.resolved_at is null and q.status in ('pending', 'in_review', 'escalated'))
         or (q.resolved_at >= $2 and q.resolved_at >= q.created_at and q.resolution in ('approved', 'rejected')))
  $q$ using p_tenant, p_since;
end $$;

-- Every approval, pending or decided since p_since, in one shape
create or replace function analytics.al_events(p_tenant uuid, p_since timestamptz)
returns table (kind text, label text, ref text, who uuid, submitted_by uuid, submitted_at timestamptz,
               decided_at timestamptz, outcome text, amount numeric, currency text)
language sql stable security definer set search_path to '' as $$
  with base as (select accounting.base_currency(p_tenant) cur)
  -- purchase orders
  select 'Purchase order', coalesce(po.po_number, 'Purchase order'), po.id::text, po.decided_by, po.requested_by,
         po.created_at at time zone 'UTC', po.decided_at at time zone 'UTC',
         case when po.status = 'pending' then 'pending' when po.status = 'rejected' then 'rejected' else 'approved' end,
         po.amount, po.currency
    from accounting.purchase_orders po
   where po.tenant_id = p_tenant
     and ((po.status = 'pending' and po.decided_at is null)
       or (po.decided_by is not null and po.status not in ('draft', 'pending', 'cancelled')
           and po.decided_at at time zone 'UTC' >= p_since and po.decided_at >= po.created_at))
  union all
  -- bills through the AP approval flow
  select 'Bill', coalesce(b.bill_number, 'Bill'), a.bill_id::text, a.decided_by, a.created_by, a.created_at, a.decided_at,
         a.status, coalesce(a.amount, b.amount), coalesce(b.currency, (select cur from base))
    from accounting.ap_bill_approvals a
    left join accounting.bills b on b.id = a.bill_id and b.tenant_id = a.tenant_id
   where a.tenant_id = p_tenant
     and ((a.status = 'pending' and a.decided_at is null)
       or (a.status in ('approved', 'rejected') and a.decided_by is not null and a.decided_at >= p_since and a.decided_at >= a.created_at))
  union all
  -- expense claims
  select 'Expense claim', coalesce(c.claim_number::text, 'Claim') || coalesce(' - ' || nullif(left(c.description, 40), ''), ''), c.id::text,
         c.decided_by, c.created_by, c.created_at at time zone 'UTC', c.decided_at at time zone 'UTC',
         case when c.status = 'submitted' then 'pending' when c.status = 'rejected' then 'rejected' else 'approved' end,
         c.amount, (select cur from base)
    from hr.expense_claims c
   where c.tenant_id = p_tenant
     and ((c.status = 'submitted' and c.decided_at is null)
       or (c.decided_by is not null and c.status in ('approved', 'rejected', 'paid')
           and c.decided_at at time zone 'UTC' >= p_since and c.decided_at >= c.created_at))
  union all
  -- leave requests
  select 'Leave request',
         coalesce(nullif(trim(e.first_name || ' ' || coalesce(e.last_name, '')), ''), 'Employee') || ', '
           || to_char(l.start_date, 'FMDD Mon') || ' to ' || to_char(l.end_date, 'FMDD Mon'),
         l.id::text, l.decided_by, l.created_by, l.created_at at time zone 'UTC', l.decided_at at time zone 'UTC',
         case when l.status = 'pending' then 'pending' when l.status = 'rejected' then 'rejected' else 'approved' end,
         null::numeric, null::text
    from hr.leave_requests l
    left join hr.employees e on e.id = l.employee_id and e.tenant_id = l.tenant_id
   where l.tenant_id = p_tenant
     and ((l.status = 'pending' and l.decided_at is null)
       or (l.decided_by is not null and l.status in ('approved', 'rejected')
           and l.decided_at at time zone 'UTC' >= p_since and l.decided_at >= l.created_at))
  union all
  -- generic approval chains, for request types that are not one of the tables above
  select initcap(replace(r.request_type, '_', ' ')) || ' (' || coalesce(s.step_name, 'step ' || s.step_index) || ')',
         coalesce(r.reference_id, r.request_type), s.id::text,
         coalesce(s.approved_by, s.delegated_to, s.approver_user_id), r.submitted_by, s.assigned_at at time zone 'UTC',
         s.approved_at at time zone 'UTC',
         case when s.status = 'pending' then 'pending' when s.status = 'approved' then 'approved' else 'rejected' end,
         null::numeric, null::text
    from public.approval_steps s
    join public.approval_requests r on r.id = s.approval_request_id
   where r.tenant_id = p_tenant
     and coalesce(r.reference_table, '') not in ('purchase_orders', 'bills', 'expense_claims', 'leave_requests')
     and ((s.status = 'pending' and r.status = 'pending' and s.approved_at is null)
       or (s.status in ('approved', 'rejected') and s.approved_at is not null
           and s.approved_at at time zone 'UTC' >= p_since and s.approved_at >= s.assigned_at))
  union all
  select * from analytics.al_engine_events(p_tenant, p_since)
$$;

-- "3 days", "5 hours", "20 minutes"
create or replace function analytics.al_span(p_hours numeric)
returns text language sql immutable set search_path to '' as $$
  select case when p_hours is null then null
    when p_hours >= 48 then round(p_hours / 24)::text || ' days'
    when p_hours >= 24 then '1 day'
    when p_hours >= 1.5 then round(p_hours)::text || ' hours'
    when p_hours >= 1 then '1 hour'
    else greatest(round(p_hours * 60), 1)::text || ' minutes' end
$$;

-- The whole answer for one company. No role check: callers are approval_lag (checks) and the daily job.
create or replace function analytics.al_build(p_tenant uuid, p_days int default 7)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 7), 1), 365);
  v_now timestamptz := now();
  v_types jsonb; v_people jsonb; v_stuck jsonb; v_trend jsonb;
  v_pending int; v_stuck_n int; v_oldest numeric; v_oldest_label text;
  v_recent numeric; v_prior numeric; v_recent_n int; v_prior_n int; v_med90 numeric; v_dec90 int;
  v_dir text; v_sentence text;
begin
  with ev as materialized (
    select e.*, extract(epoch from (coalesce(e.decided_at, v_now) - e.submitted_at)) / 3600 as wait_h
      from analytics.al_events(p_tenant, v_now - interval '180 days') e
     where e.submitted_at is not null and e.submitted_at <= v_now),
  d90 as (select * from ev where outcome <> 'pending' and decided_at >= v_now - interval '90 days'),
  pend as (select * from ev where outcome = 'pending'),
  types as (
    select coalesce(jsonb_agg(jsonb_build_object('kind', k.kind, 'decided', k.decided, 'median_hours', k.med, 'worst_hours', k.worst,
             'pending', k.pending, 'stuck', k.stuck, 'oldest_pending_hours', k.oldest) order by k.pending desc, k.med desc nulls last), '[]'::jsonb) j
      from (select kinds.kind,
              (select count(*) from d90 where d90.kind = kinds.kind) decided,
              (select round((percentile_cont(0.5) within group (order by wait_h))::numeric, 1) from d90 where d90.kind = kinds.kind) med,
              (select round(max(wait_h)::numeric, 1) from d90 where d90.kind = kinds.kind) worst,
              (select count(*) from pend where pend.kind = kinds.kind) pending,
              (select count(*) from pend where pend.kind = kinds.kind and pend.wait_h >= v_days * 24) stuck,
              (select round(max(wait_h)::numeric, 1) from pend where pend.kind = kinds.kind) oldest
              from (select distinct kind from ev) kinds) k
     where k.decided > 0 or k.pending > 0),
  people as (
    select coalesce(jsonb_agg(jsonb_build_object('user_id', p.who, 'name', analytics.al_name(p_tenant, p.who), 'decided', p.decided,
             'median_hours', p.med, 'worst_hours', p.worst, 'pending', p.pending, 'stuck', p.stuck) order by p.med desc nulls last), '[]'::jsonb) j
      from (select who.who,
              (select count(*) from d90 where d90.who = who.who) decided,
              (select round((percentile_cont(0.5) within group (order by wait_h))::numeric, 1) from d90 where d90.who = who.who) med,
              (select round(max(wait_h)::numeric, 1) from d90 where d90.who = who.who) worst,
              (select count(*) from pend where pend.who = who.who) pending,
              (select count(*) from pend where pend.who = who.who and pend.wait_h >= v_days * 24) stuck
              from (select distinct who from ev where who is not null) who
             order by 2 desc limit 12) p),
  stuck as (
    select coalesce(jsonb_agg(jsonb_build_object('kind', s.kind, 'label', s.label, 'ref', s.ref, 'days_waiting', round((s.wait_h / 24)::numeric, 1),
             'since', s.submitted_at, 'amount', s.amount, 'currency', s.currency, 'approver', analytics.al_name(p_tenant, s.who),
             'submitted_by', analytics.al_name(p_tenant, s.submitted_by)) order by s.wait_h desc), '[]'::jsonb) j
      from (select * from pend where wait_h >= v_days * 24 order by wait_h desc limit 15) s),
  trend as (
    select coalesce(jsonb_agg(jsonb_build_object('month', m.mon, 'decided', m.n, 'median_hours', m.med) order by m.mon), '[]'::jsonb) j
      from (select date_trunc('month', decided_at)::date mon, count(*) n, round((percentile_cont(0.5) within group (order by wait_h))::numeric, 1) med
              from ev where outcome <> 'pending' and decided_at >= date_trunc('month', v_now) - interval '5 months' group by 1) m),
  pstat as (
    select count(*) n, count(*) filter (where wait_h >= v_days * 24) stuck_n, max(wait_h) oldest,
           (array_agg(label order by wait_h desc))[1] oldest_label from pend),
  dstat as (
    select percentile_cont(0.5) within group (order by wait_h) filter (where decided_at >= v_now - interval '30 days') recent,
           count(*) filter (where decided_at >= v_now - interval '30 days') recent_n,
           percentile_cont(0.5) within group (order by wait_h) filter (where decided_at < v_now - interval '30 days' and decided_at >= v_now - interval '60 days') prior,
           count(*) filter (where decided_at < v_now - interval '30 days' and decided_at >= v_now - interval '60 days') prior_n,
           percentile_cont(0.5) within group (order by wait_h) med90, count(*) n90
      from d90)
  select types.j, people.j, stuck.j, trend.j, pstat.n, pstat.stuck_n, pstat.oldest, pstat.oldest_label,
         dstat.recent, dstat.recent_n, dstat.prior, dstat.prior_n, dstat.med90, dstat.n90
    into v_types, v_people, v_stuck, v_trend, v_pending, v_stuck_n, v_oldest, v_oldest_label,
         v_recent, v_recent_n, v_prior, v_prior_n, v_med90, v_dec90
    from types, people, stuck, trend, pstat, dstat;

  -- Slower or faster only when there are at least 5 decisions in both periods and the change is over 20%
  v_dir := case when v_recent_n < 5 or v_prior_n < 5 or v_prior = 0 then 'unclear'
                when v_recent > v_prior * 1.2 then 'slower' when v_recent < v_prior * 0.8 then 'faster' else 'steady' end;

  v_sentence := case
    when v_pending = 0 and v_dec90 = 0 then 'No approvals in the last 90 days, so there are no waits to measure.'
    else (case when v_stuck_n > 0
          then format('%s approval%s waiting over %s day%s; the oldest is %s (%s).', v_stuck_n, case when v_stuck_n = 1 then ' is' else 's are' end,
                 v_days, case when v_days = 1 then '' else 's' end, v_oldest_label, analytics.al_span(v_oldest))
          else format('Nothing has waited over %s day%s (%s pending).', v_days, case when v_days = 1 then '' else 's' end, v_pending) end)
         || case when v_dec90 > 0 then format(' Over the last 90 days the typical wait was %s across %s decisions.', analytics.al_span(v_med90), v_dec90) else '' end
         || case v_dir when 'slower' then format(' Approvals are getting slower: %s in the last 30 days against %s before.', analytics.al_span(v_recent), analytics.al_span(v_prior))
                       when 'faster' then format(' Approvals are getting faster: %s in the last 30 days against %s before.', analytics.al_span(v_recent), analytics.al_span(v_prior))
                       else '' end
    end;

  return jsonb_build_object(
    'stuck_days', v_days, 'pending', v_pending, 'stuck_count', v_stuck_n, 'decided_90d', v_dec90,
    'median_hours_90d', round(v_med90::numeric, 1), 'median_hours_30d', round(v_recent::numeric, 1), 'median_hours_prior_30d', round(v_prior::numeric, 1),
    'direction', v_dir, 'by_type', v_types, 'by_approver', v_people, 'stuck', v_stuck, 'trend', v_trend, 'sentence', v_sentence);
end $$;

-- What the card calls. Owners and admins only.
create or replace function analytics.approval_lag(p_tenant uuid, p_days int default 7)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if coalesce(access.base_role(p_tenant, (select auth.uid())), '') not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can see approval delays' using errcode = '42501';
  end if;
  return analytics.al_build(p_tenant, p_days);
end $$;

-- Daily: once a week, tell owners and admins when approvals have been waiting over 7 days.
create or replace function analytics.approval_lag_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in select distinct m.tenant_id from public.tenant_members m where m.role = 'owner'
  loop
    begin
      g := analytics.al_build(t.tenant_id, 7);
      if (g->>'stuck_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               (g->>'stuck_count') || case when (g->>'stuck_count')::int = 1 then ' approval' else ' approvals' end || ' waiting over 7 days',
               g->>'sentence', '/dashboard/today#approval-lag', 'approval-lag:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.al_name(uuid, uuid), analytics.al_engine_events(uuid, timestamptz),
  analytics.al_events(uuid, timestamptz), analytics.al_span(numeric), analytics.al_build(uuid, int),
  analytics.approval_lag_notify_all() from public, anon, authenticated;
revoke all on function analytics.approval_lag(uuid, int) from public, anon;
grant execute on function analytics.approval_lag(uuid, int) to authenticated;

select cron.schedule('approval-lag-daily', '48 9 * * *', 'select analytics.approval_lag_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'approval-lag-daily');
