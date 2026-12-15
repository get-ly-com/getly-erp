-- 7210 Below-Cost Sales.
--
-- Invoice lines sold for less than the item cost, by user, item and customer, over the last 90 days, and the money lost.
--
-- Reused, not duplicated:
--   * The sale lines and the cost come from intelligence.pl_lines, the same reader behind Pricing leakage (1110,
--     analytics.pricing_leakage). That page already shows one 12-month total and the 10 biggest below-cost lines; this adds
--     WHO sold them (user), the split by item and customer, a 90-day window and a weekly alert. Same price basis: unit price
--     converted to the company currency, cost = inventory.items.avg_cost.
--   * When an item has no average cost, the last purchase price is used, exactly as Quote margin (5352) does it
--     (procure._purchase_prices). Lines with neither are counted as "not checked".
--   * Price Override Watch (6760) compares the price charged with the price LIST; this compares it with COST. A line can be in
--     both: one is a pricing choice, this one is a loss. The "who" comes from the audit log the same way as 6760: invoices have
--     no creator column, so the user who first saved the invoice (accounting.audit_log, action insert) is used, else "Not recorded".
-- Rules, no AI: a line is below cost when sold more than 1% under cost (1% is rounding). Lost = (cost - price) x quantity.
-- Zero-price lines are left out (free samples and bundle parts). A line 25%+ under cost is flagged as deep.
-- Owners, admins and accountants (analytics.ceo_role). Read only: no new tables, no record is changed.
-- Daily job (14:33) tells owners once a week when there were below-cost lines in the last 7 days.
-- Undo: supabase/rollback/7210_below_cost_sales_down.sql

-- Every invoice line with a stock item in the date range, with its cost (below cost or not, so rates can be worked out)
create or replace function analytics.bc7210_lines(p_tenant uuid, p_from date, p_to date)
returns table (inv uuid, ref text, d date, customer_id uuid, customer text, usr uuid, item_id uuid, item text,
               qty numeric, sold numeric, cost numeric, cost_basis text)
language sql stable security definer set search_path to '' as $$
  with lp as (
    select distinct on (pp.item_id) pp.item_id, pp.unit_price
      from procure._purchase_prices(p_tenant) pp
     order by pp.item_id, pp.bought_on desc nulls last)
  select l.inv, l.invoice_number, coalesce(i.invoice_date, i.created_at::date), i.customer_id, l.customer, au.user_id,
         l.item_id, l.item, l.qty, l.unit, coalesce(l.cost, lp.unit_price),
         case when l.cost is not null then 'Average cost' when lp.unit_price is not null then 'Last purchase price' end
    from intelligence.pl_lines(p_tenant, p_from - 1) l
    join accounting.invoices i on i.id = l.inv and i.tenant_id = p_tenant
    left join lp on lp.item_id = l.item_id
    left join lateral (select a.user_id from accounting.audit_log a
                        where a.tenant_id = p_tenant and a.table_name = 'invoices' and a.action = 'insert'
                          and a.row_id = i.id::text and a.user_id is not null order by a.created_at limit 1) au on true
   where l.item_id is not null and l.qty > 0 and l.unit > 0
     and coalesce(i.invoice_date, i.created_at::date) <= p_to
$$;

-- The whole answer for one company. No role check: callers are below_cost_sales (checks) and the daily job.
create or replace function analytics.bc7210_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  c_tol constant numeric := 0.01;     -- under 1% below cost is rounding
  c_deep constant numeric := 0.25;    -- 25%+ under cost is a deep loss
  v_from date := p_today - 90;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_all int; v_below int; v_lost numeric; v_unchecked int; v_recent int; v_deep int; v_sales numeric;
  v_users jsonb; v_items jsonb; v_custs jsonb; v_lines jsonb; v_sentence text;
begin
  create temp table if not exists _bc7210_ln (inv uuid, ref text, d date, customer_id uuid, customer text, usr uuid, item_id uuid,
    item text, qty numeric, sold numeric, cost numeric, cost_basis text, below boolean, lost numeric, gap numeric) on commit drop;
  truncate _bc7210_ln;
  insert into _bc7210_ln
    select l.*, l.cost is not null and l.sold < l.cost * (1 - c_tol),
           case when l.cost is not null and l.sold < l.cost * (1 - c_tol) then (l.cost - l.sold) * l.qty else 0 end,
           case when l.cost > 0 then (l.cost - l.sold) / l.cost end
      from analytics.bc7210_lines(p_tenant, v_from, p_today) l;

  select count(*) filter (where cost is not null), count(*) filter (where below), coalesce(sum(lost), 0),
         count(*) filter (where cost is null), count(*) filter (where below and d > p_today - 7),
         count(*) filter (where below and gap >= c_deep), coalesce(sum(sold * qty) filter (where below), 0)
    into v_all, v_below, v_lost, v_unchecked, v_recent, v_deep, v_sales from _bc7210_ln;

  select coalesce(jsonb_agg(j order by (j->>'lost')::numeric desc), '[]'::jsonb) into v_users
    from (select jsonb_build_object('user_id', u.usr,
            'name', case when u.usr is null then 'Not recorded' else coalesce(nullif(btrim(au.raw_user_meta_data->>'full_name'), ''), au.email, 'Unknown') end,
            'lines', u.lines, 'below', u.below, 'below_pct', round(100.0 * u.below / u.lines, 1), 'lost', round(u.lost, 2)) j
            from (select usr, count(*) filter (where cost is not null)::int lines, count(*) filter (where below)::int below,
                         sum(lost) lost from _bc7210_ln group by usr) u
            left join auth.users au on au.id = u.usr
           where u.below > 0 order by u.lost desc limit 20) t;

  select coalesce(jsonb_agg(j order by (j->>'lost')::numeric desc), '[]'::jsonb) into v_items
    from (select jsonb_build_object('item_id', x.item_id, 'name', x.name, 'lines', x.lines, 'lost', round(x.lost, 2),
                   'cost', round(x.cost, 2), 'cost_basis', x.basis, 'avg_sold', round(x.avg_sold, 2)) j
            from (select item_id, max(item) name, count(*)::int lines, sum(lost) lost, max(cost) cost, max(cost_basis) basis,
                         sum(sold * qty) / nullif(sum(qty), 0) avg_sold
                    from _bc7210_ln where below group by item_id order by sum(lost) desc limit 15) x) t;

  select coalesce(jsonb_agg(j order by (j->>'lost')::numeric desc), '[]'::jsonb) into v_custs
    from (select jsonb_build_object('customer_id', c.customer_id, 'name', c.customer, 'lines', c.lines, 'lost', round(c.lost, 2)) j
            from (select max(customer_id::text)::uuid customer_id, customer, count(*)::int lines, sum(lost) lost
                    from _bc7210_ln where below group by customer order by sum(lost) desc limit 15) c) t;

  select coalesce(jsonb_agg(j order by (j->>'lost')::numeric desc), '[]'::jsonb) into v_lines
    from (select jsonb_build_object('ref', l.ref, 'date', l.d, 'customer', l.customer, 'item', l.item, 'qty', l.qty,
            'user', case when l.usr is null then 'Not recorded' else coalesce(nullif(btrim(au.raw_user_meta_data->>'full_name'), ''), au.email, 'Unknown') end,
            'cost', round(l.cost, 2), 'cost_basis', l.cost_basis, 'sold_at', round(l.sold, 2),
            'under_pct', round(100 * l.gap, 1), 'lost', round(l.lost, 2), 'deep', l.gap >= c_deep) j
            from _bc7210_ln l left join auth.users au on au.id = l.usr
           where l.below order by l.lost desc limit 15) t;

  v_sentence := case
    when v_all = 0 then 'No invoice lines with a known cost in the last 90 days.'
    when v_below = 0 then format('All %s invoice lines with a known cost in the last 90 days were sold above cost.', v_all)
    else format('%s of %s invoice lines (%s%%) in the last 90 days were sold below cost, losing %s %s.%s',
           v_below, v_all, round(100.0 * v_below / v_all)::text, v_cur, to_char(v_lost, 'FM999,999,999,990'),
           case when v_deep > 0 then format(' %s %s 25%% or more under cost.', v_deep, case when v_deep = 1 then 'was' else 'were' end) else '' end) end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'from', v_from, 'days', 90,
    'lines_checked', v_all, 'lines_below', v_below, 'below_pct', case when v_all > 0 then round(100.0 * v_below / v_all, 1) end,
    'lost', round(v_lost, 2), 'sales_below', round(v_sales, 2), 'deep', v_deep, 'last_7_days', v_recent, 'not_checked', v_unchecked,
    'by_user', v_users, 'by_item', v_items, 'by_customer', v_custs, 'biggest', v_lines, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.below_cost_sales(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.bc7210_build(p_tenant, current_date);
end $$;

-- Daily: tell owners once a week while there were below-cost lines in the last 7 days
create or replace function analytics.bc7210_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.invoices i where i.tenant_id = m.tenant_id and i.created_at >= current_date - 8)
  loop
    begin
      g := analytics.bc7210_build(t.tenant_id, current_date);
      if (g->>'last_7_days')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Sales below cost this week', g->>'sentence',
               '/dashboard/analytics/pricing#below-cost', 'bc7210:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.bc7210_lines(uuid, date, date), analytics.bc7210_build(uuid, date), analytics.bc7210_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.below_cost_sales(uuid) from public, anon;
grant execute on function analytics.below_cost_sales(uuid) to authenticated;

select cron.schedule('bc7210-below-cost-sales-daily', '33 14 * * *', 'select analytics.bc7210_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'bc7210-below-cost-sales-daily');
