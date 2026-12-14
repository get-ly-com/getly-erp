-- 5510 Promise graph: Promise Keeper (5420) lists what you promised customers. This adds the other two sides,
-- suppliers (open bills by due date) and staff (the next pay day), and links them through cash:
--   * every supplier and staff promise is checked against the 13-week cash path (accounting.cash_forecast_13w_detail);
--     if cash on that day is below zero it is "at risk".
--   * every customer promise that carries money (milestones, quotes) shows what else would break if that money
--     came 14 days late: the supplier and staff promises that would then fall below zero.
-- Rules only. A daily job warns owners once when a supplier or staff promise inside 7 days is at risk.

create or replace function analytics.pgraph_cash_on(p_open numeric, p_items jsonb, p_on date)
returns numeric language sql immutable set search_path to '' as $$
  select p_open + coalesce(sum((x->>'amount')::numeric) filter (where (x->>'on')::date <= p_on), 0)
  from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) x
$$;

-- Supplier and staff promises with the cash left on their day. Caller must already be allowed to see the forecast.
create or replace function analytics.pgraph_out(p_tenant uuid, p_days int)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare fc jsonb := accounting.cash_forecast_13w_detail(p_tenant); v_open numeric; v_items jsonb; v_out jsonb;
  v_pay numeric; v_last date; v_next date; v_run record;
begin
  v_open := coalesce((fc->>'opening_cash')::numeric, 0);
  v_items := coalesce(fc->'items', '[]'::jsonb);

  -- staff: the next approved, unpaid run; otherwise a month after the last one, at the average cost
  select r.id, r.run_number, r.pay_date, coalesce(r.net, r.gross, 0) + coalesce(r.employer_costs, 0) amt into v_run
    from hr.pay_runs r where r.tenant_id = p_tenant and r.status = 'approved' and r.paid_on is null and r.pay_date is not null
   order by r.pay_date limit 1;
  if v_run.id is null then
    select avg(t.c), max(t.d) into v_pay, v_last from (
      select coalesce(r.gross, 0) + coalesce(r.employer_costs, 0) c, coalesce(r.paid_on, r.pay_date, r.period_end) d
        from hr.pay_runs r where r.tenant_id = p_tenant and r.status in ('approved', 'paid')
       order by 2 desc limit 3) t;
    v_next := (v_last + interval '1 month')::date;
    while v_next is not null and v_next < current_date loop v_next := (v_next + interval '1 month')::date; end loop;
  end if;

  with o as (
    select 'supplier' side, 'bill' kind, b.id, coalesce(b.bill_number, b.vendor_ref, 'Bill') ref,
           'Pay ' || coalesce(v.name, 'supplier') what, v.name who, b.due_date due,
           round(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, b.amount_paid, 0), 2) amount,
           '/dashboard/accounting/bills' link, false estimate
      from accounting.bills b left join accounting.vendors v on v.id = b.vendor_id
     where b.tenant_id = p_tenant and b.status in ('open', 'partial') and b.due_date is not null
       and b.due_date <= current_date + p_days
       and coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, b.amount_paid, 0) > 0
    union all
    select 'staff', 'payroll', v_run.id, coalesce('Pay run ' || v_run.run_number::text, 'Pay run'), 'Pay day', 'Staff', v_run.pay_date,
           round(v_run.amt, 2), '/dashboard/hr/payroll', false
     where v_run.id is not null and v_run.pay_date <= current_date + p_days
    union all
    select 'staff', 'payroll', null, 'Next pay day', 'Pay day (estimated)', 'Staff', v_next, round(v_pay, 2),
           '/dashboard/hr/payroll', true
     where v_run.id is null and v_pay > 0 and v_next <= current_date + p_days
  )
  select coalesce(jsonb_agg(jsonb_build_object('side', side, 'kind', kind, 'id', id, 'ref', ref, 'what', what, 'who', who,
           'due', due, 'days_left', due - current_date, 'amount', amount, 'link', link, 'estimate', estimate,
           'state', case when due < current_date then 'late' when due = current_date then 'today' else 'soon' end,
           'cash_on_day', round(analytics.pgraph_cash_on(v_open, v_items, greatest(due, current_date)), 2),
           'at_risk', analytics.pgraph_cash_on(v_open, v_items, greatest(due, current_date)) < 0)
         order by due), '[]'::jsonb)
    into v_out from (select * from o order by due limit 300) z;

  return jsonb_build_object('open', v_open, 'items', v_items, 'out', v_out, 'currency', fc->>'currency');
end $$;

create or replace function analytics.promise_graph(p_tenant uuid, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_cust jsonb; g jsonb; v_out jsonb; v_customers jsonb;
begin
  -- analytics.promises checks the role (owner, admin, accountant) and the day range
  v_cust := analytics.promises(p_tenant, p_days);
  g := analytics.pgraph_out(p_tenant, p_days);
  v_out := g->'out';

  -- customer promises that carry money: what would go short if this money came 14 days late
  select coalesce(jsonb_agg(c || jsonb_build_object('breaks', coalesce((
             select jsonb_agg(jsonb_build_object('what', o->>'what', 'due', o->>'due', 'amount', o->'amount', 'side', o->>'side'))
               from jsonb_array_elements(v_out) o
              where (o->>'at_risk')::boolean is false
                and (o->>'due')::date >= greatest((c->>'due')::date, current_date)
                and (o->>'due')::date < greatest((c->>'due')::date, current_date) + 14
                and (o->>'cash_on_day')::numeric - (c->>'amount')::numeric < 0), '[]'::jsonb))
           order by c->>'due'), '[]'::jsonb)
    into v_customers
    from jsonb_array_elements(v_cust->'items') c;

  return jsonb_build_object(
    'days', p_days, 'today', current_date, 'currency', g->>'currency', 'opening_cash', g->'open',
    'customers', v_customers, 'record', v_cust->'record',
    'suppliers', (select coalesce(jsonb_agg(o), '[]'::jsonb) from jsonb_array_elements(v_out) o where o->>'side' = 'supplier'),
    'staff', (select coalesce(jsonb_agg(o), '[]'::jsonb) from jsonb_array_elements(v_out) o where o->>'side' = 'staff'),
    'summary', jsonb_build_object(
      'customer_late', (v_cust->>'late')::int,
      'supplier_late', (select count(*) from jsonb_array_elements(v_out) o where o->>'side' = 'supplier' and o->>'state' = 'late'),
      'at_risk', (select count(*) from jsonb_array_elements(v_out) o where (o->>'at_risk')::boolean),
      'chains', (select count(*) from jsonb_array_elements(v_customers) c where jsonb_array_length(c->'breaks') > 0)));
end $$;

-- Daily: for each company with an owner, warn once about supplier or staff promises inside 7 days that cash can't cover.
create or replace function analytics.promise_graph_warn_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; o jsonb; n int := 0; g jsonb;
begin
  for t in
    select distinct on (m.tenant_id) m.tenant_id, m.user_id
      from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id and b.status in ('open', 'partial'))
            or exists (select 1 from hr.pay_runs r where r.tenant_id = m.tenant_id))
     order by m.tenant_id, m.user_id
  loop
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', t.user_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
      perform set_config('request.jwt.claim.sub', t.user_id::text, true);
      g := analytics.pgraph_out(t.tenant_id, 7);
      for o in select x from jsonb_array_elements(g->'out') x where (x->>'at_risk')::boolean loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               'Promise at risk: ' || (o->>'what') || ' on ' || to_char((o->>'due')::date, 'FMDD Mon'),
               'Cash on that day is forecast at ' || (o->>'cash_on_day') || ' ' || coalesce(g->>'currency', '')
                 || ', not enough for ' || (o->>'amount') || '. Collect early, move the date, or talk to them now.',
               '/dashboard/crm/promises#graph',
               'pgraph:' || (o->>'kind') || ':' || coalesce(o->>'id', 'est') || ':' || (o->>'due'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  return n;
end $$;

revoke all on function analytics.pgraph_cash_on(numeric, jsonb, date), analytics.pgraph_out(uuid, int),
  analytics.promise_graph_warn_all() from public, anon, authenticated;
revoke all on function analytics.promise_graph(uuid, int) from public, anon;
grant execute on function analytics.promise_graph(uuid, int) to authenticated;

select cron.schedule('promise-graph-daily', '15 6 * * *', 'select analytics.promise_graph_warn_all()')
 where not exists (select 1 from cron.job where jobname = 'promise-graph-daily');
