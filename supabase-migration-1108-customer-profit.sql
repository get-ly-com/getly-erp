-- 1108: Profit by customer. For each customer over the last 12 months, by fixed rules on the company's own books:
--   sales before tax
--   - cost of goods: the real cost the stock ledger booked against their invoices (inventory.movements.invoice_id);
--     stock lines with no movement fall back to quantity x average cost; lines with no stock item have no known cost
--     and are counted in "cost known for x% of sales" so nobody mistakes a service line for 100% margin
--   - credit notes and write-offs against their invoices
--   - shared cost: sales with no stock cost carry a share of the year's other bills and payroll, by sales (an estimate, labelled)
--   - cost of waiting: the cash tied up while they paid (or still owe) after the due date, at a yearly rate (default 12%)
-- Each customer lands in one of four groups by size (the customers making up the first 80% of sales are "big") and
-- margin against the company's own average: Protect, Fix, Grow, Review.
--
-- API: analytics.customer_profit(p_tenant, p_rate default 12) -> jsonb (owner, admin, accountant; CEO view gate)

create or replace function intelligence.customer_profit_core(p_tenant uuid, p_rate numeric default 12, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  y0 date := p_today - 365;
  rate numeric := least(greatest(coalesce(p_rate, 12), 0), 100);
  rows jsonb; totals jsonb; avg_margin numeric;
begin
  with inv as (
    select i.id, coalesce(i.customer_id::text, lower(btrim(coalesce(i.customer_name, '')))) ckey, coalesce(nullif(btrim(i.customer_name), ''), 'Unnamed customer') cname,
           coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1)) b,
           i.amount, i.subtotal, i.amount_paid, i.amount_credited, i.status, i.due_date, i.paid_at, i.line_items,
           coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), coalesce(nullif(i.exchange_rate, 0), 1)) fx
    from accounting.invoices i
    where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) > y0 and i.amount > 0),
  net as (select inv.*, b * coalesce(nullif(subtotal, 0), amount) / amount sales_net from inv),
  moved as (select m.invoice_id, -sum(m.cost) cost from inventory.movements m join inv on inv.id = m.invoice_id
            where m.tenant_id = p_tenant group by m.invoice_id),
  lines as (
    select inv.id, (x->>'item_id') item_id,
           coalesce((x->>'quantity')::numeric, 1) qty, coalesce((x->>'quantity')::numeric, 1) * coalesce((x->>'unit_price')::numeric, 0) * inv.fx line_b
    from inv, jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end) x),
  linecost as (
    select l.id,
           sum(l.line_b) filter (where l.item_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') costed_sales,
           sum(l.qty * coalesce(it.avg_cost, 0)) filter (where it.id is not null) fallback_cost
    from lines l left join inventory.items it on it.tenant_id = p_tenant and l.item_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' and it.id = l.item_id::uuid
    group by l.id),
  cn as (select c.invoice_id, sum(coalesce(nullif(c.base_amount, 0), c.amount)) v from accounting.credit_notes c join inv on inv.id = c.invoice_id
         where c.tenant_id = p_tenant and c.voided_at is null group by c.invoice_id),
  wo as (select p.invoice_id, sum(coalesce(p.base_amount, p.amount)) v from accounting.payments p join inv on inv.id = p.invoice_id
         where p.tenant_id = p_tenant and p.voided_at is null and p.is_write_off group by p.invoice_id),
  per_inv as (
    select n.ckey, n.cname, n.sales_net,
           coalesce(m.cost, lc.fallback_cost, 0) cogs,
           least(coalesce(lc.costed_sales, 0), n.sales_net) costed,
           coalesce(cn.v, 0) credits, coalesce(wo.v, 0) writeoffs,
           -- days late: paid invoices from due date to payment; unpaid ones up to today
           case when n.due_date is null then 0
                when n.status = 'paid' and n.paid_at is not null then greatest(n.paid_at::date - n.due_date, 0)
                else greatest(p_today - n.due_date, 0) end days_late,
           n.b, n.due_date is not null and n.status <> 'paid' and n.due_date < p_today late_now
    from net n left join moved m on m.invoice_id = n.id left join linecost lc on lc.id = n.id
      left join cn on cn.invoice_id = n.id left join wo on wo.invoice_id = n.id),
  per_c as (
    select min(cname) cname, count(*) invoices, sum(sales_net) sales, sum(cogs) cogs, sum(costed) costed, sum(b) gross,
           sum(credits) credits, sum(writeoffs) writeoffs,
           sum(b * days_late * rate / 100 / 365) waiting,
           round(sum(b * days_late) / nullif(sum(b), 0)) avg_days_late,
           bool_or(late_now) late_now
    from per_inv group by ckey),
  spread as (
    -- Sales with no stock cost get a share of the year's other costs (bills and payroll, less the stock cost already counted), by sales
    select least(greatest(coalesce((select sum(coalesce(nullif(bl.base_amount, 0), bl.amount * coalesce(nullif(bl.exchange_rate, 0), 1)))
                                    from accounting.bills bl where bl.tenant_id = p_tenant and bl.status in ('open', 'partial', 'paid') and bl.bill_date > y0), 0)
                          + coalesce((select sum(pr.gross + coalesce(pr.employer_costs, 0)) from hr.pay_runs pr where pr.tenant_id = p_tenant and pr.status in ('approved', 'paid') and pr.period_end > y0), 0)
                          - coalesce((select sum(cogs) from per_c), 0), 0) / nullif((select sum(sales - costed) from per_c), 0), 0.95) ratio),
  calc as (
    select per_c.*, (sales - costed) * coalesce((select ratio from spread), 0) shared,
           sales - cogs - (sales - costed) * coalesce((select ratio from spread), 0) - credits - writeoffs - waiting profit,
           case when sales > 0 then least(costed / sales * 100, 100) else 0 end cost_known_pct
    from per_c where sales > 0),
  ranked as (
    select calc.*, sum(sales) over (order by sales desc rows unbounded preceding) - sales run_before, sum(sales) over () total_sales
    from calc)
  select jsonb_agg(jsonb_build_object(
           'customer', cname, 'invoices', invoices, 'sales', round(sales, 2), 'cogs', round(cogs, 2), 'shared', round(shared, 2), 'credits', round(credits, 2),
           'writeoffs', round(writeoffs, 2), 'waiting', round(waiting, 2), 'profit', round(profit, 2),
           'margin', round(profit / nullif(sales, 0) * 100, 1), 'avg_days_late', coalesce(avg_days_late, 0), 'late_now', late_now,
           'cost_known_pct', round(cost_known_pct), 'big', run_before < total_sales * 0.8,
           'share', round(sales / nullif(total_sales, 0) * 100, 1)) order by profit desc),
         jsonb_build_object('customers', count(*), 'sales', round(sum(sales), 2), 'cogs', round(sum(cogs), 2), 'shared', round(sum(shared), 2), 'credits', round(sum(credits), 2),
           'writeoffs', round(sum(writeoffs), 2), 'waiting', round(sum(waiting), 2), 'profit', round(sum(profit), 2),
           'margin', round(sum(profit) / nullif(sum(sales), 0) * 100, 1),
           'cost_known_pct', round(least(sum(costed) / nullif(sum(sales), 0) * 100, 100)),
           'losing', count(*) filter (where profit < 0), 'losing_amount', round(coalesce(-sum(profit) filter (where profit < 0), 0), 2))
    into rows, totals
  from ranked;

  avg_margin := coalesce((totals->>'margin')::numeric, 0);
  select jsonb_agg(r || jsonb_build_object('group',
           case when (r->>'big')::boolean and coalesce((r->>'margin')::numeric, 0) >= avg_margin then 'protect'
                when (r->>'big')::boolean then 'fix'
                when coalesce((r->>'margin')::numeric, 0) >= avg_margin then 'grow'
                else 'review' end) order by (r->>'profit')::numeric desc)
    into rows from jsonb_array_elements(coalesce(rows, '[]'::jsonb)) r;

  return jsonb_build_object('base', base, 'as_of', p_today, 'rate', rate, 'totals', coalesce(totals, '{}'::jsonb), 'customers', coalesce(rows, '[]'::jsonb),
    'groups', jsonb_build_object(
      'protect', 'Big and above your average margin: keep them happy, never discount by reflex.',
      'fix', 'Big but below your average margin: reprice, cut cost to serve, or tighten terms.',
      'grow', 'Small and above your average margin: win more of their business.',
      'review', 'Small and below your average margin: raise prices, change terms, or let them go.'));
end $$;
revoke all on function intelligence.customer_profit_core(uuid, numeric, date) from public, anon, authenticated;

create or replace function analytics.customer_profit(p_tenant uuid, p_rate numeric default 12)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return intelligence.customer_profit_core(p_tenant, p_rate, current_date);
end $$;
revoke all on function analytics.customer_profit(uuid, numeric) from public, anon;
grant execute on function analytics.customer_profit(uuid, numeric) to authenticated;

notify pgrst, 'reload schema';
