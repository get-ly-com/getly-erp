-- 1650: Process timing (business process intelligence), read-only.
-- For four processes the company already runs in Getly, works out from timestamps that are ALREADY on the
-- records how long each step takes, which cases are stuck now, how often work is sent back, which step holds
-- the most waiting time (the bottleneck), and whether the last p_days were faster or slower than the p_days
-- before. Recommendations are fixed rules tied to the numbers shown; no money-saving estimates, no AI.
-- No new tables and no event log: every step comes from existing columns.
--
-- Processes and the timestamps used:
--   purchase  (procure-to-pay)
--     1 Request waiting for approval   procure.requests.submitted_at -> decided_at
--     2 Approved request waiting for PO  requests.decided_at -> accounting.purchase_orders.created_at (requests.po_id)
--     3 PO waiting for approval        purchase_orders.created_at -> decided_at (drafts left out)
--     4 PO waiting for goods           purchase_orders.decided_at -> first procure.receipts.created_at
--     5 Goods waiting for the bill     first receipt -> first accounting.bills.created_at with that po_id
--     6 Bill waiting for approval      accounting.ap_bill_approvals.created_at -> decided_at
--     7 Bill waiting for payment       bills.approved_at (or created_at) -> last accounting.payments.created_at once paid
--   expense   1 Claim waiting for approval  hr.expense_claims.created_at -> decided_at
--             2 Approved claim waiting for payment  decided_at -> paid_on (a date, so same-day = 0)
--   support   1 Ticket waiting for first reply  chat.tickets.created_at -> first_responded_at
--             2 Replied, waiting to be solved  first_responded_at -> solved_at / closed_at
--   leave     1 Leave request waiting for a decision  hr.leave_requests.created_at -> decided_at
-- Stuck = open longer than 90% of finished cases at that step (and at least 24 hours), once 3+ have finished.
-- Not available: who an approval is waiting on (no approver is stored until it is decided), and how many
-- times a ticket was reopened (only "solved before but open again now" can be seen). Said on screen.
-- Quote-to-cash is not repeated here: migration 1630 (analytics.lead_to_cash, /dashboard/analytics/flow) covers it.
--
-- Access: owner, admin, accountant or manager of the company. Amounts only for those who pass
-- analytics.ceo_role (owner/admin/accountant with accounting access); others see counts and times only.
-- Additive only. Undo: supabase/rollback/1650_process_mining_down.sql

-- One row per case per step. Internal: only analytics.process_mining calls it.
create or replace function analytics.process_steps(p_tenant uuid, p_process text)
returns table (step int, step_name text, case_id uuid, label text, link text, entered timestamptz,
               left_at timestamptz, is_open boolean, holder uuid, amount numeric, rework boolean)
language sql
stable
set search_path to ''
as $$
  -- purchase 1
  select 1, 'Request waiting for approval', r.id, 'Request ' || r.number || coalesce(' - ' || nullif(r.title, ''), ''),
    '/dashboard/inventory/requests', r.submitted_at, r.decided_at, r.status = 'pending', null::uuid, r.total,
    r.status = 'rejected'
  from procure.requests r
  where p_process = 'purchase' and r.tenant_id = p_tenant and r.submitted_at is not null
  union all
  -- purchase 2
  select 2, 'Approved request waiting for a PO', r.id, 'Request ' || r.number || coalesce(' - ' || nullif(r.title, ''), ''),
    '/dashboard/inventory/requests', r.decided_at,
    case when po.id is not null then greatest(r.decided_at, po.created_at at time zone 'UTC') end,
    r.status = 'approved' and po.id is null, null::uuid, r.total, false
  from procure.requests r
  left join accounting.purchase_orders po on po.id = r.po_id and po.tenant_id = r.tenant_id
  where p_process = 'purchase' and r.tenant_id = p_tenant and r.status in ('approved', 'ordered') and r.decided_at is not null
  union all
  -- purchase 3
  select 3, 'PO waiting for approval', po.id, coalesce(po.po_number, 'PO'), '/dashboard/accounting/purchase-order/' || po.id,
    po.created_at at time zone 'UTC', po.decided_at at time zone 'UTC', po.status = 'pending', po.requested_by, po.amount,
    po.status = 'rejected'
  from accounting.purchase_orders po
  where p_process = 'purchase' and po.tenant_id = p_tenant and po.status <> 'draft'
    and (po.status = 'pending' or po.decided_at is not null)
  union all
  -- purchase 4
  select 4, 'PO waiting for goods', po.id, coalesce(po.po_number, 'PO'), '/dashboard/accounting/purchase-order/' || po.id,
    coalesce(po.decided_at, po.created_at) at time zone 'UTC', rc.first_at,
    po.status = 'approved' and rc.first_at is null, po.requested_by, po.amount, false
  from accounting.purchase_orders po
  left join lateral (select min(x.created_at) first_at from procure.receipts x where x.tenant_id = po.tenant_id and x.po_id = po.id) rc on true
  where p_process = 'purchase' and po.tenant_id = p_tenant and po.status in ('approved', 'billed')
    and (rc.first_at is not null or po.status = 'approved')
  union all
  -- purchase 5
  select 5, 'Goods received, waiting for the bill', po.id, coalesce(po.po_number, 'PO'), '/dashboard/accounting/purchase-order/' || po.id,
    rc.first_at, case when b.first_at is not null then greatest(rc.first_at, b.first_at) end,
    b.first_at is null, po.requested_by, po.amount, false
  from accounting.purchase_orders po
  join lateral (select min(x.created_at) first_at from procure.receipts x where x.tenant_id = po.tenant_id and x.po_id = po.id) rc on rc.first_at is not null
  left join lateral (select min(x.created_at at time zone 'UTC') first_at from accounting.bills x
                     where x.tenant_id = po.tenant_id and x.po_id = po.id and x.status not in ('draft', 'void')) b on true
  where p_process = 'purchase' and po.tenant_id = p_tenant
  union all
  -- purchase 6
  select 6, 'Bill waiting for approval', a.bill_id, coalesce(b.bill_number, 'Bill'), '/dashboard/accounting/bill-approvals',
    a.created_at, a.decided_at, a.status = 'pending', null::uuid, coalesce(a.amount, b.amount), a.status = 'rejected'
  from accounting.ap_bill_approvals a
  join accounting.bills b on b.id = a.bill_id and b.tenant_id = a.tenant_id
  where p_process = 'purchase' and a.tenant_id = p_tenant and (a.status = 'pending' or a.decided_at is not null)
  union all
  -- purchase 7
  select 7, 'Bill waiting for payment', b.id, coalesce(b.bill_number, 'Bill'), '/dashboard/accounting/bills?open=' || b.id,
    coalesce(b.approved_at, b.created_at) at time zone 'UTC',
    case when b.status = 'paid' then greatest(coalesce(b.approved_at, b.created_at) at time zone 'UTC', p.last_at) end,
    b.status in ('open', 'partial'), null::uuid, coalesce(b.base_amount, b.amount), false
  from accounting.bills b
  left join lateral (select max(x.created_at at time zone 'UTC') last_at from accounting.payments x
                     where x.tenant_id = b.tenant_id and x.bill_id = b.id and x.voided_at is null) p on true
  where p_process = 'purchase' and b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid')
    and (b.status <> 'paid' or p.last_at is not null)
  union all
  -- expense 1
  select 1, 'Claim waiting for approval', e.id, 'Claim ' || e.claim_number || coalesce(' - ' || nullif(e.description, ''), ''),
    '/dashboard/hr/expenses', e.created_at at time zone 'UTC', e.decided_at at time zone 'UTC', e.status = 'submitted',
    null::uuid, e.amount, e.status = 'rejected'
  from hr.expense_claims e
  where p_process = 'expense' and e.tenant_id = p_tenant and (e.status = 'submitted' or e.decided_at is not null)
  union all
  -- expense 2
  select 2, 'Approved claim waiting for payment', e.id, 'Claim ' || e.claim_number || coalesce(' - ' || nullif(e.description, ''), ''),
    '/dashboard/hr/expenses', e.decided_at at time zone 'UTC',
    case when e.paid_on is not null then greatest(e.decided_at at time zone 'UTC', e.paid_on::timestamp at time zone 'UTC') end,
    e.status = 'approved', null::uuid, e.amount, false
  from hr.expense_claims e
  where p_process = 'expense' and e.tenant_id = p_tenant and e.decided_at is not null
    and (e.status = 'approved' or (e.status = 'paid' and e.paid_on is not null))
  union all
  -- support 1
  select 1, 'Ticket waiting for first reply', t.id, '#' || t.number || ' ' || coalesce(t.subject, ''), '/dashboard/chat/tickets?t=' || t.id,
    t.created_at, t.first_responded_at,
    t.first_responded_at is null and t.status not in ('solved', 'closed'), t.assigned_to, null::numeric, false
  from chat.tickets t
  where p_process = 'support' and t.tenant_id = p_tenant and t.merged_into is null
    and (t.first_responded_at is not null or t.status not in ('solved', 'closed'))
  union all
  -- support 2
  select 2, 'Replied, waiting to be solved', t.id, '#' || t.number || ' ' || coalesce(t.subject, ''), '/dashboard/chat/tickets?t=' || t.id,
    t.first_responded_at,
    case when t.status in ('solved', 'closed') then greatest(t.first_responded_at, coalesce(t.solved_at, t.closed_at, t.status_changed_at, t.updated_at)) end,
    t.status not in ('solved', 'closed'), t.assigned_to, null::numeric,
    t.status not in ('solved', 'closed') and t.solved_at is not null
  from chat.tickets t
  where p_process = 'support' and t.tenant_id = p_tenant and t.merged_into is null and t.first_responded_at is not null
  union all
  -- leave 1
  select 1, 'Leave request waiting for a decision', l.id, 'Leave ' || l.start_date || ' to ' || l.end_date, '/dashboard/hr/leave',
    l.created_at at time zone 'UTC', l.decided_at at time zone 'UTC', l.status = 'pending', null::uuid, null::numeric,
    l.status = 'rejected'
  from hr.leave_requests l
  where p_process = 'leave' and l.tenant_id = p_tenant and (l.status = 'pending' or l.decided_at is not null)
$$;
revoke all on function analytics.process_steps(uuid, text) from public, anon, authenticated;

create or replace function analytics.process_mining(p_tenant uuid, p_process text default 'purchase', p_days int default 90)
returns jsonb
language plpgsql
volatile -- uses a temp table for the step rows; reads only
security definer
set search_path to ''
as $$
declare
  v_role text := access.base_role(p_tenant, (select auth.uid()));
  v_money boolean := false;
  v_days int := least(greatest(coalesce(p_days, 90), 7), 365);
  v_now timestamptz := now();
  v_cut timestamptz := now() - make_interval(days => least(greatest(coalesce(p_days, 90), 7), 365));
  v_prev timestamptz := now() - make_interval(days => 2 * least(greatest(coalesce(p_days, 90), 7), 365));
  v_steps jsonb; v_stuck jsonb; v_holders jsonb; v_bottle jsonb; v_recs jsonb := '[]'::jsonb;
  s record; v_total numeric;
  v_lim numeric; v_under int; v_n int; v_bad int;
begin
  if (select auth.uid()) is null or v_role is null or v_role not in ('owner', 'admin', 'accountant', 'manager') then
    raise exception 'Only the owner, admins, accountants and managers can see process timing' using errcode = '42501';
  end if;
  if p_process not in ('purchase', 'expense', 'support', 'leave') then
    raise exception 'Unknown process %', p_process using errcode = '22023';
  end if;
  begin
    perform analytics.ceo_role(p_tenant);
    v_money := true;
  exception when others then
    v_money := false;
  end;

  create temp table if not exists pm_rows (step int, step_name text, case_id uuid, label text, link text, entered timestamptz,
    left_at timestamptz, is_open boolean, holder uuid, amount numeric, rework boolean, hrs numeric) on commit drop;
  truncate pm_rows;
  insert into pm_rows
  select x.*, round((extract(epoch from (coalesce(x.left_at, v_now) - x.entered)) / 3600)::numeric, 1)
  from analytics.process_steps(p_tenant, p_process) x
  where x.entered is not null and (x.left_at is not null or x.is_open) and (x.left_at is null or x.left_at >= x.entered);
  -- records whose end is before their start (bad dates, e.g. back-dated imports) are left out and counted
  select count(*) into v_bad from analytics.process_steps(p_tenant, p_process) x where x.left_at < x.entered;

  -- per step: current period (finished in the last v_days), previous period, open now, stuck now
  with st as (
    select step, min(step_name) step_name,
      count(*) filter (where left_at >= v_cut) done_now,
      percentile_cont(0.5) within group (order by hrs) filter (where left_at >= v_cut) med_now,
      percentile_cont(0.9) within group (order by hrs) filter (where left_at >= v_cut) p90_now,
      count(*) filter (where left_at >= v_prev and left_at < v_cut) done_prev,
      percentile_cont(0.5) within group (order by hrs) filter (where left_at >= v_prev and left_at < v_cut) med_prev,
      count(*) filter (where left_at is not null) done_all,
      percentile_cont(0.9) within group (order by hrs) filter (where left_at is not null) p90_all,
      count(*) filter (where is_open) open_now,
      count(*) filter (where rework and entered >= v_cut) rework_now,
      count(*) filter (where entered >= v_cut) entered_now,
      coalesce(sum(hrs) filter (where left_at >= v_cut), 0) + coalesce(sum(hrs) filter (where is_open), 0) wait_hrs
    from pm_rows group by step
  )
  select jsonb_agg(jsonb_build_object(
      'step', step, 'name', step_name,
      'done', done_now, 'median_hours', round(med_now::numeric, 1), 'p90_hours', round(p90_now::numeric, 1),
      'prev_done', done_prev, 'prev_median_hours', round(med_prev::numeric, 1),
      'stuck_after_hours', case when done_all >= 3 then round(greatest(p90_all, 24)::numeric, 1) end,
      'open', open_now,
      'stuck', case when done_all >= 3 then (select count(*) from pm_rows r where r.step = st.step and r.is_open and r.hrs > greatest(st.p90_all, 24)) end,
      'rework', rework_now, 'entered', entered_now,
      'wait_hours', round(wait_hrs, 1)) order by step)
  into v_steps from st;
  v_steps := coalesce(v_steps, '[]'::jsonb);

  select sum((e->>'wait_hours')::numeric) into v_total from jsonb_array_elements(v_steps) e;
  if coalesce(v_total, 0) > 0 then
    select e || jsonb_build_object('share_pct', round(100 * (e->>'wait_hours')::numeric / v_total))
    into v_bottle from jsonb_array_elements(v_steps) e
    order by (e->>'wait_hours')::numeric desc, (e->>'step')::int limit 1;
  end if;

  -- stuck cases: open longer than 90% of finished cases at the same step (needs 3+ finished cases)
  select coalesce(jsonb_agg(jsonb_build_object('step', r.step, 'step_name', r.step_name, 'id', r.case_id, 'label', r.label,
      'link', r.link, 'waiting_hours', r.hrs, 'usual_hours', round(greatest(t.p90, 24)::numeric, 1),
      'amount', case when v_money then r.amount end,
      'holder', case when r.holder is not null then coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)) end)
      order by r.hrs desc), '[]'::jsonb)
  into v_stuck
  from pm_rows r
  join (select step, percentile_cont(0.9) within group (order by hrs) p90 from pm_rows where left_at is not null
        group by step having count(*) >= 3) t on t.step = r.step
  left join auth.users u on u.id = r.holder
  where r.is_open and r.hrs > greatest(t.p90, 24);
  v_stuck := (select coalesce(jsonb_agg(e), '[]'::jsonb) from (select e from jsonb_array_elements(v_stuck) e limit 50) z);

  -- who holds the waiting cases (only where the record stores a person: ticket assignee, PO requester)
  select coalesce(jsonb_agg(jsonb_build_object('holder', h.name, 'open', h.n, 'oldest_hours', h.oldest) order by h.n desc), '[]'::jsonb)
  into v_holders
  from (select coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1), 'Not assigned') name,
               count(*) n, max(r.hrs) oldest
        from pm_rows r left join auth.users u on u.id = r.holder
        where r.is_open and (r.holder is not null or p_process = 'support')
        group by 1 order by 2 desc limit 10) h;

  -- rules, each tied to a number shown on screen
  for s in select * from jsonb_to_recordset(v_steps) as x(step int, name text, done int, median_hours numeric, prev_median_hours numeric,
             prev_done int, stuck int, stuck_after_hours numeric, open int, rework int, entered int) loop
    if coalesce(s.stuck, 0) > 0 then
      v_recs := v_recs || jsonb_build_object('step', s.step, 'kind', 'stuck', 'text',
        format('%s %s at "%s" longer than 90%% of finished ones (over %s). Start with the oldest in the list below.',
          s.stuck, case when s.stuck = 1 then 'case is waiting' else 'cases are waiting' end, s.name,
          case when s.stuck_after_hours >= 48 then round(s.stuck_after_hours / 24, 1) || ' days' else s.stuck_after_hours || ' hours' end));
    end if;
    if coalesce(s.entered, 0) >= 5 and s.rework::numeric / s.entered >= 0.2 then
      v_recs := v_recs || jsonb_build_object('step', s.step, 'kind', 'rework', 'text',
        format('%s of %s at "%s" were rejected or sent back in this period. Check what the rejected ones had in common (missing details, wrong supplier, over budget) and add it to the form.',
          s.rework, s.entered, s.name));
    end if;
    if s.done >= 3 and s.prev_done >= 3 and s.prev_median_hours > 0 and s.median_hours is not null
       and abs(s.median_hours - s.prev_median_hours) / s.prev_median_hours >= 0.2 then
      v_recs := v_recs || jsonb_build_object('step', s.step, 'kind', case when s.median_hours < s.prev_median_hours then 'better' else 'worse' end, 'text',
        format('"%s" median went from %s to %s hours compared with the %s days before (%s vs %s finished).',
          s.name, s.prev_median_hours, s.median_hours, v_days, s.done, s.prev_done));
    end if;
    -- approval steps: would a limit help?
    if s.name ilike '%approval%' and s.done >= 5 and s.median_hours >= 24 then
      select v.lim, v.under, v.n into v_lim, v_under, v_n
      from (select l.lim, count(*) filter (where r.amount < l.lim) under, count(*) n
            from pm_rows r cross join (values (100), (250), (500), (1000), (2500), (5000)) l(lim)
            where r.step = s.step and r.left_at >= v_cut and r.amount is not null and not r.rework
            group by l.lim) v
      where v.under::numeric / nullif(v.n, 0) >= 0.6 order by v.lim limit 1;
      if v_lim is not null and v_money then
        v_recs := v_recs || jsonb_build_object('step', s.step, 'kind', 'limit', 'text',
          format('"%s" waits a median of %s days; %s of %s approved items were under %s. Consider an approval limit so items under %s skip this step.',
            s.name, round(s.median_hours / 24, 1), v_under, v_n, v_lim, v_lim));
      elsif v_lim is not null then
        v_recs := v_recs || jsonb_build_object('step', s.step, 'kind', 'limit', 'text',
          format('"%s" waits a median of %s days and most approved items are small. Ask your finance lead about an approval limit.',
            s.name, round(s.median_hours / 24, 1)));
      end if;
    end if;
    if p_process = 'support' and s.step = 1 and s.done >= 3 and s.median_hours >= 24 then
      v_recs := v_recs || jsonb_build_object('step', 1, 'kind', 'sla', 'text',
        format('Median first reply is %s hours. Set a first-reply target on the ticket SLA and an assignment rule so new tickets reach someone straight away.', s.median_hours));
    end if;
  end loop;
  if v_bottle is not null and (v_bottle->>'share_pct')::int >= 40 then
    v_recs := jsonb_build_array(jsonb_build_object('step', (v_bottle->>'step')::int, 'kind', 'bottleneck', 'text',
      format('"%s" holds %s%% of all waiting time in this process. Changes there move the whole process most.',
        v_bottle->>'name', v_bottle->>'share_pct'))) || v_recs;
  end if;

  return jsonb_build_object('process', p_process, 'days', v_days, 'show_money', v_money, 'as_of', v_now,
    'steps', v_steps, 'bad_dates', v_bad, 'bottleneck', v_bottle, 'stuck', v_stuck, 'holders', v_holders, 'recommendations', v_recs,
    'not_available', case p_process
      when 'purchase' then 'Who an approval is waiting on is not stored until it is decided.'
      when 'expense' then 'Who an approval is waiting on is not stored until it is decided. Payment day is a date, so same-day payments show as 0.'
      when 'support' then 'Reopen counts are not stored; "sent back" counts tickets solved before and open again now.'
      else 'Who a request is waiting on is not stored until it is decided.' end);
end $$;
revoke all on function analytics.process_mining(uuid, text, int) from public, anon;
grant execute on function analytics.process_mining(uuid, text, int) to authenticated;

notify pgrst, 'reload schema';
