-- 6210 Customer Profitability After Service.
--
-- A customer can look fine on margin and still lose money once you count what it costs to look after them. Per customer,
-- over the last 12 months, from records already booked (no new inputs, no AI):
--   margin at list price   sales (before tax) + discounts given - cost of goods
--   cost to serve          discounts given, returns, support tickets, delivery, waiting for payment, written-off debt
--   profit after service   margin at list price - cost to serve
-- Reused (not copied):
--   intelligence.customer_profit_core (1108, the True Margin Map's customer numbers): sales, cost of goods, credit notes,
--       write-offs and the cost of waiting (cash tied up after the due date at a named yearly rate, default 12%)
--   analytics.cv_compute (5680 customer value): the customer's value tier, shown next to each loss-making customer
--   chat.tickets, commerce.shipments, commerce.orders, revenue.returns: read only, nothing new is stored about customers
-- Not the same as the shared overhead split in 1108: profit here does NOT carry a share of rent and payroll, only what the
-- customer themselves cause.
--
-- Rules (constants named here):
--   discounts given   invoice lines with a negative price whose wording says discount / rebate / promo / coupon, plus the discount on
--                     a shop order whose invoice has no such line and equals the order total (so the sale is already net of it).
--                     Sales are already net of a discount, so it is added back to the list-price margin and counted once as a cost.
--   returns           credit notes against their invoices, less the stock value put back on the shelf (revenue.returns, credited)
--   support tickets   tickets opened in the 12 months (not merged ones) x the company's named cost per ticket (default 5 in the base
--                     currency, changeable). A ticket belongs to a customer through its contact, otherwise an email that matches
--                     exactly one customer.
--   delivery          courier fees on shipments of shop orders that were invoiced, in the invoice's currency rate
--   waiting           1108's cost of waiting at the company's named yearly rate (default 12%)
--   written off       payments marked as write-offs against their invoices
--   loss-making       profit after service below zero; "hidden" when margin at list price minus returns and discounts alone
--                     was still positive (the service cost is what tipped them over)

create table if not exists analytics.serve_cost_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  cost_per_ticket numeric not null default 5 check (cost_per_ticket >= 0 and cost_per_ticket <= 10000),
  waiting_rate numeric not null default 12 check (waiting_rate >= 0 and waiting_rate <= 100),
  updated_at timestamptz not null default now()
);
alter table analytics.serve_cost_settings enable row level security;
revoke all on analytics.serve_cost_settings from public, anon, authenticated;

-- Internal: one row per customer with sales. No role check (callers are the screen function and the monthly job).
create or replace function intelligence.serve_cost_core(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_y0 date := p_today - 365;
  v_ticket numeric := 5;
  v_rate numeric := 12;
  v_custom boolean := false;
  v_profit jsonb;
  v_tiers jsonb := '{}'::jsonb;
  v_out jsonb;
begin
  select s.cost_per_ticket, s.waiting_rate, true into v_ticket, v_rate, v_custom
    from analytics.serve_cost_settings s where s.tenant_id = p_tenant;
  v_ticket := coalesce(v_ticket, 5); v_rate := coalesce(v_rate, 12); v_custom := coalesce(v_custom, false);

  v_profit := intelligence.customer_profit_core(p_tenant, v_rate, p_today);

  -- the 5680 tier per customer, when that build is installed
  if to_regprocedure('analytics.cv_compute(uuid,date)') is not null then
    begin
      execute 'select coalesce(jsonb_object_agg(customer_id::text, tier), ''{}''::jsonb) from analytics.cv_compute($1, $2)'
        into v_tiers using p_tenant, p_today;
    exception when others then v_tiers := '{}'::jsonb;
    end;
  end if;

  with inv as (
    select i.id, i.customer_id, coalesce(nullif(btrim(i.customer_name), ''), 'Unnamed customer') cname,
           i.amount, i.line_items,
           coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), coalesce(nullif(i.exchange_rate, 0), 1)) fx
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) > v_y0 and coalesce(i.invoice_date, i.created_at::date) <= p_today),
  -- names that point at exactly one customer id (profit rows only carry a name)
  nm as (select cname, (array_agg(distinct customer_id))[1] cid
           from inv where customer_id is not null group by cname having count(distinct customer_id) = 1),
  prof as (
    select x.customer, x.invoices, x.sales, x.cogs, x.credits, x.writeoffs, x.waiting, x.cost_known_pct, x.avg_days_late,
           count(*) over (partition by x.customer) same_name
      from jsonb_to_recordset(coalesce(v_profit->'customers', '[]'::jsonb))
           as x(customer text, invoices int, sales numeric, cogs numeric, credits numeric, writeoffs numeric, waiting numeric,
                cost_known_pct numeric, avg_days_late numeric)),
  pc as (
    select p.*, case when p.same_name = 1 then nm.cid end cid
      from prof p left join nm on nm.cname = p.customer),
  -- discounts on invoice lines
  dl as (
    select inv.id invoice_id, inv.customer_id,
           sum(-(coalesce((l->>'quantity')::numeric, 1) * (l->>'unit_price')::numeric) * inv.fx) v
      from inv cross join lateral jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end) l
     where inv.customer_id is not null and (l->>'unit_price') ~ '^-?[0-9.]+$' and (l->>'unit_price')::numeric < 0
       and coalesce(l->>'description', '') ~* '(discount|rebate|promo|coupon)'
     group by inv.id, inv.customer_id),
  -- shop order discounts whose invoice carries no discount line and equals the order total
  od as (
    select inv.customer_id, sum(o.discount * inv.fx) v
      from commerce.orders o join inv on inv.id = o.invoice_id
     where o.tenant_id = p_tenant and o.discount > 0 and o.cancelled_at is null and inv.customer_id is not null
       and abs(inv.amount - o.total) < 0.01 and not exists (select 1 from dl where dl.invoice_id = inv.id)
     group by inv.customer_id),
  disc as (
    select customer_id, sum(v) v from (select customer_id, v from dl union all select customer_id, v from od) u group by customer_id),
  dlv as (
    select inv.customer_id, sum(s.courier_fee * inv.fx) v, count(*) n
      from commerce.shipments s join commerce.orders o on o.id = s.order_id and o.tenant_id = p_tenant
      join inv on inv.id = o.invoice_id
     where s.tenant_id = p_tenant and s.courier_fee > 0 and inv.customer_id is not null
     group by inv.customer_id),
  rtn as (
    select r.customer_id, count(*) n, coalesce(sum(r.restock_value) filter (where r.status = 'credited' and r.credit_note_id is not null), 0) restock
      from revenue.returns r
     where r.tenant_id = p_tenant and r.status in ('received', 'credited') and r.requested_on > v_y0 and r.customer_id is not null
     group by r.customer_id),
  email_one as (
    select lower(btrim(c.email)) em, (array_agg(c.id))[1] cid
      from accounting.customers c where c.tenant_id = p_tenant and nullif(btrim(c.email), '') is not null
     group by lower(btrim(c.email)) having count(*) = 1),
  tk as (
    select coalesce(ct.customer_id, eo.cid) customer_id, count(*) n
      from chat.tickets t
      left join crm.contacts ct on ct.id = t.contact_id and ct.tenant_id = p_tenant
      left join email_one eo on eo.em = lower(btrim(t.customer_email))
     where t.tenant_id = p_tenant and t.merged_into is null and t.created_at::date > v_y0 and t.created_at::date <= p_today
       and coalesce(ct.customer_id, eo.cid) is not null
     group by coalesce(ct.customer_id, eo.cid)),
  calc as (
    select pc.customer, pc.cid, pc.invoices, pc.sales, pc.cogs, pc.cost_known_pct, pc.avg_days_late,
           round(coalesce(disc.v, 0), 2) discounts,
           round(greatest(pc.credits - least(coalesce(rtn.restock, 0), pc.credits), 0), 2) returns,
           coalesce(rtn.n, 0) returns_n,
           coalesce(tk.n, 0) tickets, round(coalesce(tk.n, 0) * v_ticket, 2) ticket_cost,
           round(coalesce(dlv.v, 0), 2) delivery, coalesce(dlv.n, 0) shipments,
           round(pc.waiting, 2) waiting, round(pc.writeoffs, 2) writeoffs
      from pc left join disc on disc.customer_id = pc.cid left join dlv on dlv.customer_id = pc.cid
      left join rtn on rtn.customer_id = pc.cid left join tk on tk.customer_id = pc.cid),
  fin as (
    select calc.*, round(sales + discounts - cogs, 2) list_margin,
           round(discounts + returns + ticket_cost + delivery + waiting + writeoffs, 2) serve_cost,
           round(sales + discounts - cogs - (discounts + returns + ticket_cost + delivery + waiting + writeoffs), 2) profit
      from calc)
  select jsonb_build_object(
    'customers', coalesce(jsonb_agg(jsonb_build_object(
        'id', cid, 'name', customer, 'invoices', invoices, 'sales', round(sales, 2), 'cogs', round(cogs, 2), 'list_margin', list_margin,
        'discounts', discounts, 'returns', returns, 'returns_count', returns_n, 'tickets', tickets, 'ticket_cost', ticket_cost,
        'delivery', delivery, 'shipments', shipments, 'waiting', waiting, 'avg_days_late', coalesce(avg_days_late, 0), 'writeoffs', writeoffs,
        'serve_cost', serve_cost, 'profit', profit,
        'margin_pct', round(profit / nullif(sales, 0) * 100, 1),
        'list_margin_pct', round(list_margin / nullif(sales + discounts, 0) * 100, 1),
        'serve_pct', round(serve_cost / nullif(sales + discounts, 0) * 100, 1),
        'cost_known_pct', cost_known_pct,
        'hidden', profit < 0 and (list_margin - discounts - returns) > 0,
        'tier', case when cid is null then null else v_tiers->>(cid::text) end) order by profit, sales desc), '[]'::jsonb),
    'totals', jsonb_build_object(
        'customers', count(*), 'sales', coalesce(round(sum(sales), 2), 0), 'list_margin', coalesce(round(sum(list_margin), 2), 0),
        'discounts', coalesce(sum(discounts), 0), 'returns', coalesce(sum(returns), 0), 'tickets', coalesce(sum(tickets), 0),
        'ticket_cost', coalesce(sum(ticket_cost), 0), 'delivery', coalesce(sum(delivery), 0), 'waiting', coalesce(sum(waiting), 0),
        'writeoffs', coalesce(sum(writeoffs), 0), 'serve_cost', coalesce(round(sum(serve_cost), 2), 0), 'profit', coalesce(round(sum(profit), 2), 0),
        'losing', count(*) filter (where profit < 0), 'losing_amount', coalesce(round(-sum(profit) filter (where profit < 0), 2), 0),
        'hidden', count(*) filter (where profit < 0 and (list_margin - discounts - returns) > 0),
        'cost_known_pct', (v_profit->'totals'->>'cost_known_pct')::numeric))
    into v_out from fin;

  return v_out || jsonb_build_object('base', v_profit->>'base', 'as_of', p_today,
    'settings', jsonb_build_object('cost_per_ticket', v_ticket, 'waiting_rate', v_rate, 'custom', v_custom));
end $$;

-- What the screen reads. Owners, admins and accountants only (same as the CEO view and the margin map).
create or replace function analytics.serve_cost(p_tenant uuid, p_limit int default 300)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 300), 1), 1000);
  v := intelligence.serve_cost_core(p_tenant, current_date);
  return jsonb_set(v, '{customers}', coalesce((select jsonb_agg(c order by ord) from (
           select c, ord from jsonb_array_elements(v->'customers') with ordinality t(c, ord) where ord <= p_limit) z), '[]'::jsonb));
end $$;

-- Owners and admins set the named cost of a ticket and the yearly rate charged for waiting.
create or replace function analytics.serve_cost_set(p_tenant uuid, p_cost_per_ticket numeric, p_waiting_rate numeric)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin') then
    raise exception 'Only the owner or an admin can change these costs' using errcode = '42501';
  end if;
  if p_cost_per_ticket is null or p_cost_per_ticket < 0 or p_cost_per_ticket > 10000 then
    raise exception 'The cost of a ticket must be between 0 and 10000';
  end if;
  if p_waiting_rate is null or p_waiting_rate < 0 or p_waiting_rate > 100 then
    raise exception 'The yearly rate for waiting must be between 0 and 100 percent';
  end if;
  insert into analytics.serve_cost_settings (tenant_id, cost_per_ticket, waiting_rate, updated_at)
  values (p_tenant, p_cost_per_ticket, p_waiting_rate, now())
  on conflict (tenant_id) do update set cost_per_ticket = excluded.cost_per_ticket, waiting_rate = excluded.waiting_rate, updated_at = now();
  return jsonb_build_object('cost_per_ticket', p_cost_per_ticket, 'waiting_rate', p_waiting_rate);
end $$;

-- Monthly (1st, 09:32 UTC): tells each owner once a month how many customers lose money after service and how many of those
-- looked profitable until service costs were counted. Returns how many warnings were written.
create or replace function analytics.serve_cost_tick()
returns int language plpgsql volatile security definer set search_path = '' as $$
declare t record; r jsonb; n int := 0; k int; failed int := 0; v_worst text;
begin
  for t in select distinct i.tenant_id from accounting.invoices i
            where i.status in ('sent', 'partial', 'paid') and i.amount > 0 and i.invoice_date > current_date - 365 loop
    begin
      r := intelligence.serve_cost_core(t.tenant_id, current_date);
      continue when coalesce((r->'totals'->>'losing')::int, 0) = 0;
      v_worst := r->'customers'->0->>'name';
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      select t.tenant_id, m.user_id,
             case when (r->'totals'->>'losing') = '1' then '1 customer loses money after service costs'
                  else (r->'totals'->>'losing') || ' customers lose money after service costs' end,
             left('Over the last 12 months, ' || case when (r->'totals'->>'losing') = '1' then '1 customer costs' else (r->'totals'->>'losing') || ' customers cost' end
                  || ' you more to look after than ' || case when (r->'totals'->>'losing') = '1' then 'it earns' else 'they earn' end
                  || ' (' || round((r->'totals'->>'losing_amount')::numeric) || ' lost in total, ' || coalesce(r->'totals'->>'hidden', '0')
                  || ' looked profitable until returns, tickets, delivery and late payment were counted). Biggest loss: '
                  || coalesce(v_worst, '-') || '.', 2000),
             '/dashboard/crm#serve-cost', 'servecost:' || to_char(current_date, 'YYYY-MM'), 'insights'
        from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
      on conflict do nothing;
      get diagnostics k = row_count;
      n := n + k;
    exception when others then
      failed := failed + 1;
      raise warning 'serve_cost_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'serve_cost_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function intelligence.serve_cost_core(uuid, date), analytics.serve_cost_tick() from public, anon, authenticated;
revoke all on function analytics.serve_cost(uuid, int), analytics.serve_cost_set(uuid, numeric, numeric) from public, anon;
grant execute on function analytics.serve_cost(uuid, int), analytics.serve_cost_set(uuid, numeric, numeric) to authenticated;

select cron.schedule('serve-cost-monthly', '32 9 1 * *', 'select analytics.serve_cost_tick()')
 where not exists (select 1 from cron.job where jobname = 'serve-cost-monthly');

notify pgrst, 'reload schema';
