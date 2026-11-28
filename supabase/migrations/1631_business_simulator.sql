-- 1631: Business simulator ("what happens if...").
-- The owner combines several changes into one scenario (hire people, change marketing spend, change prices,
-- add a fixed monthly cost, grow sales, make a one-off investment) and sees 6 to 24 months of sales, costs,
-- profit, cash and headcount, with a low / expected / high range and which change moves the result most.
-- Starts from the company's own books (recent months), HR pay, cash accounts and the minimum cash set in
-- Treasury. Plain arithmetic, no AI. It is an estimate from the assumptions listed, not a forecast guarantee.
-- Lives next to the existing planning schema (versions, drivers, forecast inputs); the CEO view's role check
-- (analytics.ceo_role: owner, admin, accountant) guards every function.
-- Additive only: one new table and new functions. Undo: supabase/rollback/1631_business_simulator_down.sql

create table if not exists planning.sim_scenarios (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  levers jsonb not null default '{}'::jsonb,
  months integer not null default 12 check (months between 6 and 24),
  base_months integer not null default 3 check (base_months in (3, 6, 12)),
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists sim_scenarios_name_idx on planning.sim_scenarios (tenant_id, lower(btrim(name)));

-- Read and written only through the functions below.
alter table planning.sim_scenarios enable row level security;
revoke all on planning.sim_scenarios from public, anon, authenticated;

-- Money as text for the assumptions list, e.g. "12,500 USD".
create or replace function planning.sim_fmt(p_value numeric, p_currency text)
returns text language sql immutable set search_path to '' as $$
  select case when p_value < 0 then '-' else '' end || to_char(abs(round(coalesce(p_value, 0))), 'FM999,999,999,999,990') || ' ' || coalesce(p_currency, '');
$$;

-- The starting point: monthly averages over the last 3, 6 or 12 closed months (months with any figures only),
-- expense accounts sorted into groups by name, HR pay, cash today and the minimum cash.
create or replace function planning.sim_baseline(p_tenant uuid, p_base_months integer)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_to date := (date_trunc('month', current_date) - interval '1 day')::date;
  v_from date := (date_trunc('month', current_date) - make_interval(months => p_base_months))::date;
  n int; div numeric; rev numeric; cost numeric;
  v_cos numeric; pay numeric; mkt numeric; prem numeric; nonc numeric; classified numeric; accts jsonb;
  heads int; hr_monthly numeric; hr_costed int; v_cash numeric; v_min numeric; vol numeric; vol_n int;
begin
  select count(*) filter (where s.revenue <> 0 or s.costs <> 0), coalesce(sum(s.revenue), 0), coalesce(sum(s.costs), 0)
    into n, rev, cost
    from planning.monthly_series(p_tenant) s where s.month between v_from and v_to;
  div := greatest(n, 1);

  with x as (
    select a.code, a.name, sum(ac.amount) amt,
      case when a.name ~* '\m(depreciation|amorti[sz]|impairment)' then 'non_cash'
           when a.name ~* '(\mcost of (goods|sales|revenue)|\mcogs\M|\mpurchases|\mmaterials|\mdirect cost|\msubcontract)' then 'cost_of_sales'
           when a.name ~* '\m(salar|wage|payroll|staff cost|employee|pension|social security|bonus|commission)' then 'payroll'
           when a.name ~* '\m(marketing|advertis|promotion|campaign|sponsor)' then 'marketing'
           when a.name ~* '\m(rent|lease|premises|utilit|occupancy)' then 'premises'
           else 'other' end grp
    from planning.actuals(p_tenant, v_from, v_to) ac
    join accounting.accounts a on a.id = ac.account_id
    where a.type = 'expense'
    group by a.code, a.name)
  select coalesce(sum(amt) filter (where grp = 'cost_of_sales'), 0), coalesce(sum(amt) filter (where grp = 'payroll'), 0),
         coalesce(sum(amt) filter (where grp = 'marketing'), 0), coalesce(sum(amt) filter (where grp = 'premises'), 0),
         coalesce(sum(amt) filter (where grp = 'non_cash'), 0), coalesce(sum(amt), 0),
         coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'group', grp, 'monthly', round(amt / div, 2)) order by grp, amt desc), '[]'::jsonb)
    into v_cos, pay, mkt, prem, nonc, classified, accts
    from x;

  select count(*), coalesce(sum(monthly), 0), count(monthly) into heads, hr_monthly, hr_costed
    from intelligence.staff_people(p_tenant, current_date);

  select coalesce(sum(accounting.account_balance_at(p_tenant, a.code, current_date)), 0) into v_cash
    from accounting.accounts a where a.tenant_id = p_tenant and a.is_cash;
  select coalesce((select s.min_cash from treasury.settings s where s.tenant_id = p_tenant), 0) into v_min;

  -- How much monthly sales swing around their average (last 12 closed months), for the low / high range
  select count(*), stddev_pop(s.revenue) / nullif(avg(s.revenue), 0) into vol_n, vol
    from planning.monthly_series(p_tenant) s
   where s.month >= (date_trunc('month', current_date) - interval '12 months')::date and s.month <= v_to;

  return jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'from', v_from, 'to', v_to, 'base_months', p_base_months, 'months_with_data', n,
    'start_month', (date_trunc('month', current_date) + interval '1 month')::date,
    'revenue', round(rev / div, 2), 'costs', round(cost / div, 2),
    'cost_of_sales', round(v_cos / div, 2), 'payroll_books', round(pay / div, 2), 'marketing', round(mkt / div, 2),
    'premises', round(prem / div, 2), 'non_cash', round(nonc / div, 2),
    'other', round((cost - v_cos - pay - mkt - prem - nonc) / div, 2),
    'accounts', accts,
    'heads', heads, 'hr_monthly', round(hr_monthly, 2),
    'per_head', case when hr_costed > 0 then round(hr_monthly / hr_costed, 2)
                     when heads > 0 and pay > 0 then round(pay / div / heads, 2) end,
    'per_head_source', case when hr_costed > 0 then 'hr' when heads > 0 and pay > 0 then 'books' end,
    'cash', round(v_cash, 2), 'min_cash', round(v_min, 2),
    'spread', case when vol_n >= 3 and vol is not null then round(least(0.5, greatest(0.05, vol)), 3) else 0.2 end,
    'spread_months', vol_n);
end;
$$;

-- Checks the levers and fills in defaults. Everything the scenario uses is in the returned object.
create or replace function planning.sim_levers(p_base jsonb, p_levers jsonb, p_months integer)
returns jsonb language plpgsql stable set search_path to '' as $$
declare
  l jsonb := coalesce(p_levers, '{}'::jsonb);
  r jsonb := '{}'::jsonb;
  k text; v numeric; lo numeric; hi numeric; def numeric;
  spec jsonb := jsonb_build_object(
    -- key: [min, max, default, label]
    'hires',              jsonb_build_array(0, 1000, 0, 'People to hire'),
    'hire_start',         jsonb_build_array(1, p_months, 1, 'Month hiring starts'),
    'hire_over',          jsonb_build_array(1, 24, 6, 'Months to hire them over'),
    'marketing_pct',      jsonb_build_array(-100, 1000, 0, 'Marketing spend change'),
    'marketing_lift_pct', jsonb_build_array(-100, 500, 0, 'Extra sales from marketing'),
    'price_pct',          jsonb_build_array(-90, 500, 0, 'Price change'),
    'price_start',        jsonb_build_array(1, p_months, 1, 'Month prices change'),
    'price_loss_pct',     jsonb_build_array(0, 100, 0, 'Sales lost from the price change'),
    'growth_pct',         jsonb_build_array(-100, 1000, 0, 'Sales growth a year'),
    'new_fixed',          jsonb_build_array(0, 1e12, 0, 'New fixed cost a month'),
    'fixed_start',        jsonb_build_array(1, p_months, 1, 'Month the new cost starts'),
    'investment',         jsonb_build_array(0, 1e12, 0, 'One-off investment'),
    'invest_month',       jsonb_build_array(1, p_months, 1, 'Month of the investment'));
begin
  if jsonb_typeof(l) <> 'object' then raise exception 'The scenario needs to be a set of named changes' using errcode = '22023'; end if;
  for k in select jsonb_object_keys(spec) loop
    lo := (spec->k->>0)::numeric; hi := (spec->k->>1)::numeric; def := (spec->k->>2)::numeric;
    begin
      v := coalesce(nullif(btrim(coalesce(l->>k, '')), '')::numeric, def);
    exception when invalid_text_representation then
      raise exception '% needs to be a number', spec->k->>3 using errcode = '22023';
    end;
    if v < lo or v > hi then
      raise exception '% needs to be between % and %', spec->k->>3, lo, hi using errcode = '22023';
    end if;
    if k in ('hires', 'hire_start', 'hire_over', 'price_start', 'fixed_start', 'invest_month') then v := round(v); end if;
    r := r || jsonb_build_object(k, v);
  end loop;

  -- Cost of one new person: typed, or the average monthly pay in HR
  begin
    v := nullif(btrim(coalesce(l->>'hire_cost', '')), '')::numeric;
  exception when invalid_text_representation then
    raise exception 'Monthly cost per new person needs to be a number' using errcode = '22023';
  end;
  if v is not null and (v < 0 or v > 1e9) then raise exception 'Monthly cost per new person needs to be between 0 and 1000000000' using errcode = '22023'; end if;
  r := r || jsonb_build_object('hire_cost_typed', v is not null);
  v := coalesce(v, (p_base->>'per_head')::numeric);
  if (r->>'hires')::numeric > 0 and v is null then
    raise exception 'Type the monthly cost of one new person; there is no pay in HR to use' using errcode = '22023';
  end if;
  r := r || jsonb_build_object('hire_cost', coalesce(v, 0));

  -- When the books hold no salary costs but HR has pay, count HR pay as payroll (can be switched off)
  r := r || jsonb_build_object('include_hr_payroll', coalesce((l->>'include_hr_payroll')::boolean, true));
  return r;
end;
$$;

-- The arithmetic, month by month. p_volume scales the starting sales volume (1 = as is) for the range and
-- the sensitivity check. Cost of sales follows volume, not price. Non-cash costs lower profit, not cash.
create or replace function planning.sim_core(p_base jsonb, p_levers jsonb, p_months integer, p_volume numeric)
returns jsonb language plpgsql immutable set search_path to '' as $$
declare
  r0 numeric := (p_base->>'revenue')::numeric;
  cos0 numeric := (p_base->>'cost_of_sales')::numeric;
  mkt0 numeric := (p_base->>'marketing')::numeric;
  nonc0 numeric := (p_base->>'non_cash')::numeric;
  fixed0 numeric := (p_base->>'premises')::numeric + (p_base->>'other')::numeric + (p_base->>'non_cash')::numeric;
  pay0 numeric := case when (p_base->>'payroll_books')::numeric = 0 and (p_levers->>'include_hr_payroll')::boolean
                       then (p_base->>'hr_monthly')::numeric else (p_base->>'payroll_books')::numeric end;
  heads int := (p_base->>'heads')::int;
  v_start date := (p_base->>'start_month')::date;
  hires numeric := (p_levers->>'hires')::numeric;
  hs int := (p_levers->>'hire_start')::int;
  hover int := (p_levers->>'hire_over')::int;
  hcost numeric := (p_levers->>'hire_cost')::numeric;
  mkt_pct numeric := (p_levers->>'marketing_pct')::numeric;
  lift numeric := (p_levers->>'marketing_lift_pct')::numeric;
  price_pct numeric := (p_levers->>'price_pct')::numeric;
  ps int := (p_levers->>'price_start')::int;
  loss numeric := (p_levers->>'price_loss_pct')::numeric;
  g numeric := (p_levers->>'growth_pct')::numeric;
  nf numeric := (p_levers->>'new_fixed')::numeric;
  fs int := (p_levers->>'fixed_start')::int;
  inv numeric := (p_levers->>'investment')::numeric;
  im int := (p_levers->>'invest_month')::int;
  cash numeric := (p_base->>'cash')::numeric;
  v_out jsonb := '[]'::jsonb;
  m int; hired numeric; vol numeric; price numeric; rev numeric; v_cos numeric; pay numeric; mkt numeric; fixed numeric;
  costs numeric; profit numeric; spend numeric;
begin
  for m in 1..p_months loop
    hired := case when hires = 0 or m < hs then 0 else least(hires, floor(hires * (m - hs + 1) / hover)) end;
    vol := p_volume * power(1 + g / 100, m / 12.0) * (1 + lift / 100) * case when m >= ps then 1 - loss / 100 else 1 end;
    price := case when m >= ps then 1 + price_pct / 100 else 1 end;
    rev := r0 * vol * price;
    v_cos := cos0 * vol;
    pay := pay0 + hired * hcost;
    mkt := mkt0 * (1 + mkt_pct / 100);
    fixed := fixed0 + case when m >= fs then nf else 0 end;
    costs := v_cos + pay + mkt + fixed;
    profit := rev - costs;
    spend := case when m = im then inv else 0 end;
    cash := cash + profit + nonc0 - spend;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'm', m, 'month', (v_start + make_interval(months => m - 1))::date,
      'revenue', round(rev, 2), 'cost_of_sales', round(v_cos, 2), 'payroll', round(pay, 2), 'marketing', round(mkt, 2),
      'fixed', round(fixed, 2), 'costs', round(costs, 2), 'profit', round(profit, 2), 'investment', round(spend, 2),
      'cash', round(cash, 2), 'headcount', heads + hired, 'new_people', hired));
  end loop;
  return v_out;
end;
$$;

create or replace function planning.sim_totals(p_rows jsonb, p_min numeric)
returns jsonb language sql immutable set search_path to '' as $$
  with r as (select (e->>'m')::int m, (e->>'month')::date mon, (e->>'revenue')::numeric rev, (e->>'costs')::numeric costs,
                    (e->>'profit')::numeric profit, (e->>'cash')::numeric cash, (e->>'headcount')::numeric heads
               from jsonb_array_elements(p_rows) e)
  select jsonb_build_object(
    'revenue', round(sum(rev), 2), 'costs', round(sum(costs), 2), 'profit', round(sum(profit), 2),
    'end_cash', (select cash from r order by m desc limit 1),
    'end_headcount', (select heads from r order by m desc limit 1),
    'lowest_cash', min(cash),
    'lowest_month', (select mon from r order by cash, m limit 1),
    'below_min_month', (select mon from r where cash < p_min order by m limit 1),
    'below_zero_month', (select mon from r where cash < 0 order by m limit 1))
  from r;
$$;

-- Run a scenario: expected, low and high, no-change comparison, the ±20% check and the assumptions.
create or replace function planning.sim_run(p_tenant uuid, p_levers jsonb default '{}'::jsonb, p_months integer default 12, p_base_months integer default 3)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  b jsonb; lv jsonb; cur text; spread numeric; v_min numeric;
  v_exp jsonb; low jsonb; high jsonb; v_none jsonb; v_rows jsonb;
  sens jsonb := '[]'::jsonb; k text; val numeric; lo jsonb; hi jsonb;
  labels jsonb := jsonb_build_object('hires', 'People hired', 'hire_cost', 'Cost per new person', 'marketing_pct', 'Marketing spend change',
    'marketing_lift_pct', 'Extra sales from marketing', 'price_pct', 'Price change', 'price_loss_pct', 'Sales lost from the price change',
    'growth_pct', 'Sales growth', 'new_fixed', 'New fixed cost', 'investment', 'One-off investment');
  pay0 numeric; pay_src text; a text[] := '{}'; w text[] := '{}';
begin
  perform analytics.ceo_role(p_tenant);
  if p_months is null or p_months < 6 or p_months > 24 then raise exception 'Choose between 6 and 24 months' using errcode = '22023'; end if;
  if p_base_months is null or p_base_months not in (3, 6, 12) then raise exception 'Start from the last 3, 6 or 12 months' using errcode = '22023'; end if;

  b := planning.sim_baseline(p_tenant, p_base_months);
  cur := b->>'currency';
  if (b->>'months_with_data')::int = 0 then
    return jsonb_build_object('enough_data', false, 'currency', cur, 'baseline', b);
  end if;
  lv := planning.sim_levers(b, p_levers, p_months);
  spread := (b->>'spread')::numeric;
  v_min := (b->>'min_cash')::numeric;

  v_exp := planning.sim_core(b, lv, p_months, 1);
  low := planning.sim_core(b, lv, p_months, 1 - spread);
  high := planning.sim_core(b, lv, p_months, 1 + spread);
  v_none := planning.sim_core(b, planning.sim_levers(b, jsonb_build_object('include_hr_payroll', lv->'include_hr_payroll'), p_months), p_months, 1);

  select jsonb_agg(e.v || jsonb_build_object('low_cash', l.v->'cash', 'high_cash', h.v->'cash', 'low_profit', l.v->'profit',
           'high_profit', h.v->'profit', 'no_change_cash', n.v->'cash', 'no_change_profit', n.v->'profit') order by e.i)
    into v_rows
    from jsonb_array_elements(v_exp) with ordinality e(v, i)
    join jsonb_array_elements(low) with ordinality l(v, i) on l.i = e.i
    join jsonb_array_elements(high) with ordinality h(v, i) on h.i = e.i
    join jsonb_array_elements(v_none) with ordinality n(v, i) on n.i = e.i;

  -- Each change made 20% smaller and 20% bigger, one at a time; biggest swing in end cash first
  foreach k in array array['hires', 'hire_cost', 'marketing_pct', 'marketing_lift_pct', 'price_pct', 'price_loss_pct', 'growth_pct', 'new_fixed', 'investment'] loop
    val := (lv->>k)::numeric;
    continue when val = 0 or (k = 'hire_cost' and (lv->>'hires')::numeric = 0) or (k = 'marketing_pct' and (b->>'marketing')::numeric = 0);
    lo := planning.sim_totals(planning.sim_core(b, lv || jsonb_build_object(k, case when k = 'hires' then round(val * 0.8) else val * 0.8 end), p_months, 1), v_min);
    hi := planning.sim_totals(planning.sim_core(b, lv || jsonb_build_object(k, case when k = 'hires' then round(val * 1.2) else val * 1.2 end), p_months, 1), v_min);
    sens := sens || jsonb_build_array(jsonb_build_object('key', k, 'label', labels->>k, 'value', val,
      'low_end_cash', lo->'end_cash', 'high_end_cash', hi->'end_cash', 'low_profit', lo->'profit', 'high_profit', hi->'profit',
      'swing', abs((hi->>'end_cash')::numeric - (lo->>'end_cash')::numeric)));
  end loop;
  lo := planning.sim_totals(planning.sim_core(b, lv, p_months, 0.8), v_min);
  hi := planning.sim_totals(planning.sim_core(b, lv, p_months, 1.2), v_min);
  sens := sens || jsonb_build_array(jsonb_build_object('key', 'base_sales', 'label', 'Sales you make today', 'value', b->'revenue',
    'low_end_cash', lo->'end_cash', 'high_end_cash', hi->'end_cash', 'low_profit', lo->'profit', 'high_profit', hi->'profit',
    'swing', abs((hi->>'end_cash')::numeric - (lo->>'end_cash')::numeric)));
  select coalesce(jsonb_agg(x order by (x->>'swing')::numeric desc), '[]'::jsonb) into sens from jsonb_array_elements(sens) x;

  -- Assumptions, in plain words
  if (b->>'payroll_books')::numeric = 0 and (lv->>'include_hr_payroll')::boolean and (b->>'hr_monthly')::numeric > 0 then
    pay0 := (b->>'hr_monthly')::numeric; pay_src := 'from HR pay, because no salary costs were found in your books';
  else
    pay0 := (b->>'payroll_books')::numeric; pay_src := 'from your books';
  end if;
  a := a || format('Starting point: the average of %s month(s) with figures between %s and %s. Sales %s a month, costs in the books %s a month.',
    b->>'months_with_data', to_char((b->>'from')::date, 'Mon YYYY'), to_char((b->>'to')::date, 'Mon YYYY'),
    planning.sim_fmt((b->>'revenue')::numeric, cur), planning.sim_fmt((b->>'costs')::numeric, cur));
  a := a || format('The months shown start %s. The rest of this month is assumed to leave cash where it is today.', to_char((b->>'start_month')::date, 'Mon YYYY'));
  a := a || format('Cost of sales (%s a month) goes up and down with how much you sell, not with price.', planning.sim_fmt((b->>'cost_of_sales')::numeric, cur));
  a := a || format('Payroll %s a month, %s.', planning.sim_fmt(pay0, cur), pay_src);
  a := a || format('Rent and premises %s, other costs %s and depreciation %s a month stay the same.',
    planning.sim_fmt((b->>'premises')::numeric, cur), planning.sim_fmt((b->>'other')::numeric, cur), planning.sim_fmt((b->>'non_cash')::numeric, cur));
  a := a || 'Costs are grouped by account name (cost of sales, payroll, marketing, rent and premises, depreciation, other); check the groups under "Where the starting numbers come from".'::text;
  if (lv->>'hires')::numeric > 0 then
    a := a || format('Hiring %s people evenly over %s month(s) from month %s, each costing %s a month (%s). %s people on staff today.',
      lv->>'hires', lv->>'hire_over', lv->>'hire_start', planning.sim_fmt((lv->>'hire_cost')::numeric, cur),
      case when (lv->>'hire_cost_typed')::boolean then 'typed in' when b->>'per_head_source' = 'hr' then 'average pay in HR' else 'average payroll per person in your books' end,
      b->>'heads');
    a := a || 'New people are assumed to bring no extra sales unless you add sales growth.'::text;
  end if;
  if (lv->>'marketing_pct')::numeric <> 0 then
    a := a || format('Marketing (%s a month in your books) changes by %s%%.', planning.sim_fmt((b->>'marketing')::numeric, cur), lv->>'marketing_pct');
  end if;
  a := a || case when (lv->>'marketing_lift_pct')::numeric <> 0
    then format('The marketing change brings %s%% more sales; this is your estimate.', lv->>'marketing_lift_pct')
    else 'More marketing is assumed to bring no extra sales unless you say how much.' end;
  if (lv->>'price_pct')::numeric <> 0 then
    a := a || format('Prices change by %s%% from month %s, and %s%% of sales volume is lost because of it.', lv->>'price_pct', lv->>'price_start', lv->>'price_loss_pct');
  end if;
  if (lv->>'growth_pct')::numeric <> 0 then
    a := a || format('Sales volume grows smoothly by %s%% a year.', lv->>'growth_pct');
  end if;
  if (lv->>'new_fixed')::numeric > 0 then
    a := a || format('A new fixed cost of %s a month starts in month %s.', planning.sim_fmt((lv->>'new_fixed')::numeric, cur), lv->>'fixed_start');
  end if;
  if (lv->>'investment')::numeric > 0 then
    a := a || format('A one-off investment of %s is paid in cash in month %s. It lowers cash, not profit (no depreciation is added for it).',
      planning.sim_fmt((lv->>'investment')::numeric, cur), lv->>'invest_month');
  end if;
  a := a || format('Cash today %s, from your bank and cash accounts. Depreciation lowers profit but not cash.', planning.sim_fmt((b->>'cash')::numeric, cur));
  a := a || case when v_min > 0 then format('Minimum cash %s, from Treasury settings.', planning.sim_fmt(v_min, cur))
    else 'No minimum cash is set in Treasury, so the warning line is zero.' end;
  a := a || format('Low and high: sales volume %s%% lower or higher, which is how much your monthly sales have moved around their average over the last %s month(s) (kept between 5%% and 50%%%s).',
    round(spread * 100), b->>'spread_months', case when (b->>'spread_months')::int < 3 then '; 20% is used because there are fewer than 3 months' else '' end);
  a := a || 'Not included: tax payments, VAT, customers paying late or suppliers being paid later, loan repayments and interest, price inflation, seasonality.'::text;

  if (b->>'months_with_data')::int < p_base_months then
    w := w || format('Only %s of the last %s months have figures, so the starting point rests on less history.', b->>'months_with_data', p_base_months);
  end if;
  if (lv->>'marketing_pct')::numeric <> 0 and (b->>'marketing')::numeric = 0 then
    w := w || 'No marketing costs were found in your books, so the marketing change does nothing. Add the spend as a new fixed cost instead.'::text;
  end if;
  if pay_src <> 'from your books' then
    w := w || 'Payroll comes from HR because your books have no salary costs. If salaries are booked under another account name, switch this off to avoid counting them twice.'::text;
  end if;
  if (b->>'revenue')::numeric <= 0 then
    w := w || 'No sales in the starting months, so price, growth and marketing changes have no effect.'::text;
  end if;

  return jsonb_build_object(
    'enough_data', true, 'currency', cur, 'months', p_months, 'baseline', b, 'levers', lv,
    'rows', v_rows, 'totals', planning.sim_totals(v_exp, v_min),
    'low', planning.sim_totals(low, v_min), 'high', planning.sim_totals(high, v_min), 'no_change', planning.sim_totals(v_none, v_min),
    'sensitivity', sens, 'assumptions', to_jsonb(a), 'warnings', to_jsonb(w),
    'note', 'This is an estimate worked out from the assumptions listed, not a forecast or a guarantee.');
end;
$$;

-- Saved scenarios with their headline numbers on today's starting point, for side-by-side comparison.
create or replace function planning.sim_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  s record; b jsonb; bases jsonb := '{}'::jsonb; lv jsonb; t jsonb; items jsonb := '[]'::jsonb; err text;
begin
  perform analytics.ceo_role(p_tenant);
  for s in select * from planning.sim_scenarios where tenant_id = p_tenant order by updated_at desc limit 50 loop
    if not bases ? s.base_months::text then
      bases := bases || jsonb_build_object(s.base_months::text, planning.sim_baseline(p_tenant, s.base_months));
    end if;
    b := bases->(s.base_months::text);
    t := null; err := null;
    begin
      if (b->>'months_with_data')::int > 0 then
        lv := planning.sim_levers(b, s.levers, s.months);
        t := planning.sim_totals(planning.sim_core(b, lv, s.months, 1), (b->>'min_cash')::numeric);
      end if;
    exception when others then err := sqlerrm;
    end;
    items := items || jsonb_build_array(jsonb_build_object('id', s.id, 'name', s.name, 'months', s.months, 'base_months', s.base_months,
      'levers', s.levers, 'updated_at', s.updated_at, 'totals', t, 'error', err));
  end loop;
  return jsonb_build_object('items', items);
end;
$$;

create or replace function planning.sim_save(p_tenant uuid, p_id uuid, p_name text, p_levers jsonb, p_months integer, p_base_months integer)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_name text := btrim(coalesce(p_name, ''));
  b jsonb; v_id uuid; clean jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  if length(v_name) < 1 or length(v_name) > 80 then raise exception 'Give the scenario a name of up to 80 characters' using errcode = '22023'; end if;
  if p_months is null or p_months < 6 or p_months > 24 then raise exception 'Choose between 6 and 24 months' using errcode = '22023'; end if;
  if p_base_months is null or p_base_months not in (3, 6, 12) then raise exception 'Start from the last 3, 6 or 12 months' using errcode = '22023'; end if;
  b := planning.sim_baseline(p_tenant, p_base_months);
  perform planning.sim_levers(b, p_levers, p_months); -- same checks as a run
  -- Keep only the known lever keys as sent (defaults stay live, e.g. HR pay per person)
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) into clean from jsonb_each(coalesce(p_levers, '{}'::jsonb))
   where key in ('hires', 'hire_start', 'hire_over', 'hire_cost', 'marketing_pct', 'marketing_lift_pct', 'price_pct', 'price_start',
                 'price_loss_pct', 'growth_pct', 'new_fixed', 'fixed_start', 'investment', 'invest_month', 'include_hr_payroll');
  if exists (select 1 from planning.sim_scenarios where tenant_id = p_tenant and lower(btrim(name)) = lower(v_name) and id is distinct from p_id) then
    raise exception 'There is already a scenario called %', v_name using errcode = '23505';
  end if;
  if p_id is null then
    if (select count(*) from planning.sim_scenarios where tenant_id = p_tenant) >= 50 then
      raise exception 'You can keep up to 50 scenarios; delete one first' using errcode = '22023';
    end if;
    insert into planning.sim_scenarios (tenant_id, name, levers, months, base_months, created_by)
    values (p_tenant, v_name, clean, p_months, p_base_months, (select auth.uid())) returning id into v_id;
  else
    update planning.sim_scenarios set name = v_name, levers = clean, months = p_months, base_months = p_base_months, updated_at = now()
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Scenario not found' using errcode = 'P0002'; end if;
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;

create or replace function planning.sim_delete(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare n int;
begin
  perform analytics.ceo_role(p_tenant);
  delete from planning.sim_scenarios where id = p_id and tenant_id = p_tenant;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Scenario not found' using errcode = 'P0002'; end if;
  return jsonb_build_object('deleted', true);
end;
$$;

-- Helpers are internal; only the four entry points can be called, by signed-in users who pass the role check.
revoke all on function planning.sim_fmt(numeric, text) from public, anon, authenticated;
revoke all on function planning.sim_baseline(uuid, integer) from public, anon, authenticated;
revoke all on function planning.sim_levers(jsonb, jsonb, integer) from public, anon, authenticated;
revoke all on function planning.sim_core(jsonb, jsonb, integer, numeric) from public, anon, authenticated;
revoke all on function planning.sim_totals(jsonb, numeric) from public, anon, authenticated;
revoke all on function planning.sim_run(uuid, jsonb, integer, integer) from public, anon;
revoke all on function planning.sim_list(uuid) from public, anon;
revoke all on function planning.sim_save(uuid, uuid, text, jsonb, integer, integer) from public, anon;
revoke all on function planning.sim_delete(uuid, uuid) from public, anon;
grant execute on function planning.sim_run(uuid, jsonb, integer, integer) to authenticated;
grant execute on function planning.sim_list(uuid) to authenticated;
grant execute on function planning.sim_save(uuid, uuid, text, jsonb, integer, integer) to authenticated;
grant execute on function planning.sim_delete(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
