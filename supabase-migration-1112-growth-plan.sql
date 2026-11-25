-- 1112: Growth plan. Where sales growth is coming from and where to put effort next, by fixed rules on the company's own
-- invoices and the market facts the owner typed (migration 950). No AI, no outside data.
--   trend    net sales by month for 12 months; last 6 months against the 6 before
--   bridge   how sales moved: + new customers, + / - existing customers buying more or less, - customers who stopped
--   lost     customers who bought in the earlier 6 months and not since, biggest first (with last invoice date)
--   lines    product lines (intelligence.fw_lines, 977b) placed in Grow / Keep / Fix / Review / New:
--              one_off  the catch-all of one-off sales (never a line to grow or cut)
--              grow   up 10%+ ; keep  within +/-10% ; fix  down 10%+ and 10%+ of sales ; review  down 10%+ and small ; new  no earlier sales
--   market   your 12-month sales against the market size you entered, and your growth against the market's
--   horizons H1 defend (biggest lines), H2 grow (growing lines), H3 build (new lines), for the Three horizons board
--
-- API: analytics.growth_plan(p_tenant) -> jsonb (owner, admin, accountant; CEO view gate)

create or replace function intelligence.growth_sales(p_tenant uuid, p_from date, p_to date)
returns table(ckey text, customer text, d date, net numeric)
language sql stable security definer set search_path = '' as $$
  select coalesce(i.customer_id::text, lower(btrim(coalesce(i.customer_name, '')))), coalesce(nullif(btrim(i.customer_name), ''), 'Unnamed customer'),
         coalesce(i.invoice_date, i.created_at::date),
         coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1)) * coalesce(nullif(i.subtotal, 0), i.amount) / i.amount
  from accounting.invoices i
  where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
    and coalesce(i.invoice_date, i.created_at::date) > p_from and coalesce(i.invoice_date, i.created_at::date) <= p_to $$;
revoke all on function intelligence.growth_sales(uuid, date, date) from public, anon, authenticated;

create or replace function intelligence.growth_plan_core(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  mid date := p_today - 182; y0 date := p_today - 365;
  recent numeric; prior numeric; sales12 numeric;
  b_new numeric; b_up numeric; b_down numeric; b_lost numeric; n_new int; n_lost int; n_prior int; n_kept int;
  months jsonb; lost jsonb; lines jsonb; mkt numeric; mkt_growth numeric; mkt_customers numeric; n_customers int;
  actions jsonb := '[]'::jsonb; total_lines numeric;
begin
  select coalesce(sum(net) filter (where d > mid), 0), coalesce(sum(net) filter (where d <= mid), 0), coalesce(sum(net), 0)
    into recent, prior, sales12 from intelligence.growth_sales(p_tenant, y0, p_today);

  select coalesce(jsonb_agg(jsonb_build_object('month', to_char(m, 'YYYY-MM'), 'sales', round(coalesce(s, 0), 2)) order by m), '[]'::jsonb) into months
  from (select gs::date m from generate_series(date_trunc('month', p_today - 334), date_trunc('month', p_today), interval '1 month') gs) mm
  left join lateral (select sum(net) s from intelligence.growth_sales(p_tenant, y0, p_today) x where date_trunc('month', x.d) = mm.m) z on true;

  -- Bridge from the earlier 6 months to the last 6
  with c as (select ckey, min(customer) customer, coalesce(sum(net) filter (where d > mid), 0) r, coalesce(sum(net) filter (where d <= mid), 0) p, max(d) last_d
             from intelligence.growth_sales(p_tenant, y0, p_today) group by ckey)
  select coalesce(sum(r) filter (where p = 0 and r > 0), 0), coalesce(sum(r - p) filter (where p > 0 and r > p), 0),
         coalesce(sum(r - p) filter (where p > 0 and r > 0 and r < p), 0), coalesce(-sum(p) filter (where p > 0 and r = 0), 0),
         count(*) filter (where p = 0 and r > 0), count(*) filter (where p > 0 and r = 0), count(*) filter (where p > 0), count(*) filter (where p > 0 and r > 0),
         count(*) filter (where r > 0),
         coalesce((select jsonb_agg(jsonb_build_object('customer', customer, 'earlier', round(p, 2), 'last_invoice', last_d) order by p desc)
                   from (select * from c where p > 0 and r = 0 order by p desc limit 10) z), '[]'::jsonb)
    into b_new, b_up, b_down, b_lost, n_new, n_lost, n_prior, n_kept, n_customers, lost from c;

  -- Product lines
  select coalesce(sum(coalesce(l.recent, 0)), 0) into total_lines from intelligence.fw_lines(p_tenant) l;
  select coalesce(jsonb_agg(jsonb_build_object('line', line, 'recent', round(coalesce(rr, 0), 2), 'earlier', round(coalesce(pp, 0), 2),
           'growth', case when coalesce(pp, 0) > 0 then round((coalesce(rr, 0) / pp - 1) * 100, 1) end, 'customers', customers,
           'share', round(coalesce(rr, 0) / nullif(total_lines, 0) * 100, 1),
           'move', case when line = 'One-off sales' then 'one_off' when coalesce(pp, 0) = 0 then 'new'
                        when coalesce(rr, 0) >= pp * 1.10 then 'grow'
                        when coalesce(rr, 0) > pp * 0.90 then 'keep'
                        when coalesce(rr, 0) >= total_lines * 0.10 then 'fix'
                        else 'review' end) order by coalesce(rr, 0) desc), '[]'::jsonb)
    into lines from (select l.line, l.recent rr, l.prior pp, l.customers from intelligence.fw_lines(p_tenant) l) z;

  -- Market facts the owner entered
  select value into mkt from intelligence.market_facts where tenant_id = p_tenant and kind = 'market_size' and value > 0 order by as_of desc nulls last limit 1;
  select value into mkt_growth from intelligence.market_facts where tenant_id = p_tenant and kind = 'market_growth_pct' order by as_of desc nulls last limit 1;
  select value into mkt_customers from intelligence.market_facts where tenant_id = p_tenant and kind = 'customers_in_market' and value > 0 order by as_of desc nulls last limit 1;

  -- Actions, biggest money first
  if b_lost < 0 then actions := actions || jsonb_build_object('money', -b_lost, 'step', format('Win back the %s customers who stopped buying: call the biggest five this week and ask why.', n_lost)); end if;
  if b_down < 0 then actions := actions || jsonb_build_object('money', -b_down, 'step', 'Visit the customers buying less than before; offer the lines they used to buy.'); end if;
  if exists (select 1 from jsonb_array_elements(lines) l where l->>'move' = 'grow') then
    actions := actions || jsonb_build_object('money', (select sum((l->>'recent')::numeric) from jsonb_array_elements(lines) l where l->>'move' = 'grow'),
      'step', 'Put more selling time and stock behind the growing lines: ' || (select string_agg(l->>'line', ', ') from (select l from jsonb_array_elements(lines) l where l->>'move' = 'grow' limit 4) z) || '.');
  end if;
  if exists (select 1 from jsonb_array_elements(lines) l where l->>'move' = 'fix') then
    actions := actions || jsonb_build_object('money', (select sum((l->>'earlier')::numeric - (l->>'recent')::numeric) from jsonb_array_elements(lines) l where l->>'move' = 'fix'),
      'step', 'Find out why these big lines are falling (price, stock, a lost customer, a competitor): ' || (select string_agg(l->>'line', ', ') from jsonb_array_elements(lines) l where l->>'move' = 'fix') || '.');
  end if;
  if n_new > 0 then actions := actions || jsonb_build_object('money', b_new, 'step', format('Repeat what brought in %s new customers in the last 6 months, and ask each one for a referral.', n_new)); end if;
  if mkt is not null and sales12 > 0 and sales12 / mkt < 0.05 then
    actions := actions || jsonb_build_object('money', null, 'step', format('You have about %s%% of the market you entered; there is room to grow before price wars matter.', round(sales12 / mkt * 100, 1)));
  end if;
  select coalesce(jsonb_agg(a order by (a->>'money')::numeric desc nulls last), '[]'::jsonb) into actions from jsonb_array_elements(actions) a;

  return jsonb_build_object('base', base, 'as_of', p_today, 'enough_data', sales12 > 0,
    'totals', jsonb_build_object('recent', round(recent, 2), 'earlier', round(prior, 2), 'sales_12m', round(sales12, 2),
      'growth_pct', case when prior > 0 then round((recent / prior - 1) * 100, 1) end, 'customers', n_customers,
      'retention_pct', case when n_prior > 0 then round(n_kept::numeric / n_prior * 100, 1) end, 'new_customers', n_new, 'lost_customers', n_lost),
    'months', months,
    'bridge', jsonb_build_object('earlier', round(prior, 2), 'new', round(b_new, 2), 'up', round(b_up, 2), 'down', round(b_down, 2), 'lost', round(b_lost, 2), 'recent', round(recent, 2)),
    'lost', lost, 'lines', lines,
    'market', jsonb_build_object('size', mkt, 'growth_pct', mkt_growth, 'customers', mkt_customers,
      'share_pct', case when mkt > 0 then round(sales12 / mkt * 100, 2) end,
      'customer_reach_pct', case when mkt_customers > 0 then round(n_customers / mkt_customers * 100, 2) end),
    'horizons', jsonb_build_object(
      'h1', (select coalesce(jsonb_agg(l->>'line'), '[]'::jsonb) from (select l from jsonb_array_elements(lines) l where l->>'move' in ('keep', 'fix') order by (l->>'recent')::numeric desc limit 4) z),
      'h2', (select coalesce(jsonb_agg(l->>'line'), '[]'::jsonb) from (select l from jsonb_array_elements(lines) l where l->>'move' = 'grow' limit 4) z),
      'h3', (select coalesce(jsonb_agg(l->>'line'), '[]'::jsonb) from (select l from jsonb_array_elements(lines) l where l->>'move' = 'new' limit 4) z)),
    'actions', actions);
end $$;
revoke all on function intelligence.growth_plan_core(uuid, date) from public, anon, authenticated;

create or replace function analytics.growth_plan(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return intelligence.growth_plan_core(p_tenant, current_date);
end $$;
revoke all on function analytics.growth_plan(uuid) from public, anon;
grant execute on function analytics.growth_plan(uuid) to authenticated;

notify pgrst, 'reload schema';
