-- 8171 Spend analysis and buying analytics.
--
-- Where the money goes, read from bills (accounting.bills, base currency, not void or draft) over a chosen window
-- (3 to 24 months) against the same length of time before it:
--   * by supplier, by spending category (the expense account on each bill line), by month;
--   * tail spend: the many small suppliers that together make up the last 20% of spend;
--   * buying health: share of spend that went through a purchase order, share covered by a purchase contract (8170),
--     average days from purchase order to decision, share of spend with the single biggest supplier.
-- Each finding comes with a plain "Why?" line. Rules only, no AI, read only. Access: procure.require_read.

-- Bill lines spread over the bill's base amount, one row per line. No role check: the caller checks.
create or replace function procure.sa8171_lines(p_tenant uuid, p_from date, p_to date)
returns table (bill_id uuid, bill_date date, vendor_id uuid, po_id uuid, account_id uuid, amount numeric)
language sql stable security definer set search_path to '' as $$
  with b as (
    select b.id, b.bill_date, b.vendor_id, b.po_id, b.amount, coalesce(b.base_amount, b.amount) base,
           case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end li
      from accounting.bills b
     where b.tenant_id = p_tenant and b.bill_date between p_from and p_to
       and coalesce(b.status, '') not in ('void', 'cancelled', 'draft') and b.amount > 0
  ), l as (
    select b.*, x,
           case when coalesce(x->>'account_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                then (x->>'account_id')::uuid end acc,
           greatest(coalesce(case when coalesce(x->>'amount', '') ~ '^-?[0-9]+(\.[0-9]+)?$' then (x->>'amount')::numeric end, 0), 0) amt
      from b cross join lateral jsonb_array_elements(b.li) x
  ), tot as (select id, sum(amt) s from l group by id)
  -- lines that add up: share the base amount by line; bills without usable lines count as one uncategorised line
  select l.id, l.bill_date, l.vendor_id, l.po_id, l.acc, l.base * l.amt / t.s
    from l join tot t on t.id = l.id where t.s > 0
  union all
  select b.id, b.bill_date, b.vendor_id, b.po_id, null, b.base
    from b where not exists (select 1 from l join tot t on t.id = l.id where l.id = b.id and t.s > 0)
$$;

create or replace function procure.spend_analysis(p_tenant uuid, p_months int default 12)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_months int := least(greatest(coalesce(p_months, 12), 3), 24);
  v_to date := current_date;
  v_from date := (current_date - make_interval(months => v_months))::date + 1;
  v_pfrom date := (current_date - make_interval(months => 2 * v_months))::date + 1;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_total numeric; v_prev numeric; v_on_po numeric; v_on_contract numeric; v_cycle numeric;
  v_sup jsonb; v_cat jsonb; v_month jsonb; v_tail jsonb; v_find jsonb := '[]'::jsonb;
  v_top record; v_tail_n int; v_tail_amt numeric; v_sup_n int;
begin
  perform procure.require_read(p_tenant);


  select coalesce(sum(amount), 0), coalesce(sum(amount) filter (where po_id is not null), 0) into v_total, v_on_po from procure.sa8171_lines(p_tenant, v_from, v_to);
  select coalesce(sum(amount), 0) into v_prev from procure.sa8171_lines(p_tenant, v_pfrom, v_from - 1);
  select coalesce(sum(c.amount), 0) into v_on_contract from procure.sa8171_lines(p_tenant, v_from, v_to) c
   where exists (select 1 from procure.purchase_contracts k where k.tenant_id = p_tenant and k.vendor_id = c.vendor_id
                  and c.bill_date between k.start_date and k.end_date);
  select round(avg(extract(epoch from (p.decided_at - p.created_at)) / 86400)::numeric, 1) into v_cycle
    from accounting.purchase_orders p
   where p.tenant_id = p_tenant and p.decided_at is not null and p.created_at >= v_from;

  -- by supplier, with change against the period before
  with cur as (select vendor_id, sum(amount) amt, count(distinct bill_id) bills from procure.sa8171_lines(p_tenant, v_from, v_to) group by 1),
       prv as (select vendor_id, sum(amount) amt from procure.sa8171_lines(p_tenant, v_pfrom, v_from - 1) group by 1)
  select coalesce(jsonb_agg(jsonb_build_object('vendor_id', c.vendor_id, 'name', v.name, 'amount', round(c.amt, 2),
           'bills', c.bills, 'share', case when v_total > 0 then round(100 * c.amt / v_total, 1) end,
           'previous', round(coalesce(p.amt, 0), 2),
           'change_pct', case when p.amt > 0 then round(100 * (c.amt - p.amt) / p.amt, 1) end)
           order by c.amt desc), '[]'::jsonb), count(*)
    into v_sup, v_sup_n
    from cur c join accounting.vendors v on v.id = c.vendor_id left join prv p on p.vendor_id = c.vendor_id;

  -- by category (expense account)
  select coalesce(jsonb_agg(jsonb_build_object('account_id', x.account_id, 'name', x.name, 'amount', round(x.amt, 2),
           'share', case when v_total > 0 then round(100 * x.amt / v_total, 1) end, 'suppliers', x.sups) order by x.amt desc), '[]'::jsonb)
    into v_cat
    from (select c.account_id, coalesce(a.name, 'Not categorised') name, sum(c.amount) amt, count(distinct c.vendor_id) sups
            from procure.sa8171_lines(p_tenant, v_from, v_to) c left join accounting.accounts a on a.id = c.account_id and a.tenant_id = p_tenant
           group by 1, 2) x;

  -- by month
  select coalesce(jsonb_agg(jsonb_build_object('month', m.mon, 'amount', round(coalesce(s.amt, 0), 2)) order by m.mon), '[]'::jsonb)
    into v_month
    from generate_series(date_trunc('month', v_from), date_trunc('month', v_to), interval '1 month') m(mon)
    left join (select date_trunc('month', bill_date) mon, sum(amount) amt from procure.sa8171_lines(p_tenant, v_from, v_to) group by 1) s on s.mon = m.mon;

  -- tail: suppliers below the 80% line of cumulative spend
  with r as (select vendor_id, sum(amount) amt from procure.sa8171_lines(p_tenant, v_from, v_to) group by 1),
       c as (select vendor_id, amt, sum(amt) over (order by amt desc, vendor_id) - amt cum_before from r)
  select count(*), coalesce(sum(amt), 0) into v_tail_n, v_tail_amt from c where v_total > 0 and cum_before >= 0.8 * v_total;
  v_tail := jsonb_build_object('suppliers', v_tail_n, 'amount', round(v_tail_amt, 2), 'of_suppliers', v_sup_n);

  -- findings with reasons
  if v_total > 0 and v_prev > 0 and abs(v_total - v_prev) / v_prev >= 0.15 then
    v_find := v_find || jsonb_build_object('tone', case when v_total > v_prev then 'warn' else 'good' end,
      'title', format('Spending %s %s%%', case when v_total > v_prev then 'is up' else 'is down' end, round(100 * abs(v_total - v_prev) / v_prev)),
      'why', format('%s %s in the last %s months against %s %s in the %s months before.', v_cur, to_char(v_total, 'FM999,999,999,990'),
                    v_months, v_cur, to_char(v_prev, 'FM999,999,999,990'), v_months));
  end if;
  select e into v_top from jsonb_array_elements(v_sup) e limit 1;
  if found and (v_top.e->>'share')::numeric >= 40 then
    v_find := v_find || jsonb_build_object('tone', 'warn', 'title', format('%s%% of spend goes to one supplier', v_top.e->>'share'),
      'why', format('%s takes %s%% of all billed spend. If they let you down there is no second source; get a backup quote.', v_top.e->>'name', v_top.e->>'share'));
  end if;
  if v_total > 0 and v_on_po / v_total < 0.6 then
    v_find := v_find || jsonb_build_object('tone', 'warn', 'title', format('Only %s%% of spend went through a purchase order', round(100 * v_on_po / v_total)),
      'why', 'Bills without a purchase order were never approved before the money was committed. Raise orders first for regular buying.');
  end if;
  if v_tail_n >= 5 then
    v_find := v_find || jsonb_build_object('tone', 'info', 'title', format('%s small suppliers make up the last 20%% of spend', v_tail_n),
      'why', format('Together %s %s. Moving some of this to your main suppliers can win better prices and cut paperwork.', v_cur, to_char(v_tail_amt, 'FM999,999,999,990')));
  end if;
  for v_top in select e from jsonb_array_elements(v_sup) e
                where (e->>'change_pct')::numeric >= 50 and (e->>'amount')::numeric >= 0.05 * greatest(v_total, 1) limit 3 loop
    v_find := v_find || jsonb_build_object('tone', 'warn', 'title', format('Spend with %s up %s%%', v_top.e->>'name', v_top.e->>'change_pct'),
      'why', format('%s %s now against %s %s in the period before. Check whether prices rose or you are buying more.',
                    v_cur, to_char((v_top.e->>'amount')::numeric, 'FM999,999,999,990'), v_cur, to_char((v_top.e->>'previous')::numeric, 'FM999,999,999,990')));
  end loop;

  return jsonb_build_object(
    'currency', v_cur, 'months', v_months, 'from', v_from, 'to', v_to,
    'total', round(v_total, 2), 'previous', round(v_prev, 2),
    'change_pct', case when v_prev > 0 then round(100 * (v_total - v_prev) / v_prev, 1) end,
    'on_po_pct', case when v_total > 0 then round(100 * v_on_po / v_total, 1) end,
    'on_contract_pct', case when v_total > 0 then round(100 * v_on_contract / v_total, 1) end,
    'po_decision_days', v_cycle,
    'suppliers', v_sup, 'categories', v_cat, 'by_month', v_month, 'tail', v_tail, 'findings', v_find);
end $$;

revoke all on function procure.sa8171_lines(uuid, date, date) from public, anon, authenticated;
revoke all on function procure.spend_analysis(uuid, int) from public, anon;
grant execute on function procure.spend_analysis(uuid, int) to authenticated;
