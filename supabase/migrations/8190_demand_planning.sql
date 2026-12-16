-- 8190 Demand planning: statistical forecasts, best-method pick, bias, sensing, scenarios and S&OP review.
--
-- The existing forecast (069, procure.item_plan) uses a three-month moving average, or a seasonal index with two full
-- years. This adds a "forecast lab" next to it. Nothing in 069 is changed.
--
--   demand          units sold per month: sent invoices and imported past sales (procure.monthly_demand, 069) plus
--                   register (POS) sales from commerce.order_lines (quantity less returned), which 069 left out.
--   methods         run on the last 24 full months, each one-step-ahead so every month is predicted from earlier ones only:
--                     last month          the month before, repeated
--                     moving average      mean of the three months before
--                     smoothing           simple exponential smoothing, alpha 0.3
--                     trend               Holt linear trend, alpha 0.4, beta 0.2
--                     seasonal trend      Holt-Winters additive, 12-month season, alpha 0.3, beta 0.1, gamma 0.2
--                                         (only with 24 months that have sales somewhere in the first 12)
--   best method     lowest mean absolute error over the last 6 months it predicted. Ties go to the simpler method.
--   bias            over those 6 months: sum(forecast - actual) / sum(actual). Above +15% = forecasting too high,
--                   below -15% = too low. Tracking signal = sum of errors / mean absolute error; beyond +/-4 is flagged.
--                   Saved forecasts (procure.df_snapshots, made with "Save next month's forecast") are compared with
--                   what really sold once the month is over, so bias is also measured on real, not replayed, forecasts.
--   sensing         this month so far (invoices + register) against the best forecast for the month, pro rata by day,
--                   and the last 14 days' daily rate against the 56 days before. A gap beyond the alert % (default 30)
--                   raises an alert, with the reason in words.
--   scenarios       a named % change (all items, or one item) over the next 1-12 months, applied to the best forecast.
--   S&OP review     one record per month: demand, supply and finance notes, decisions, then agreed by an owner/admin.
--
-- Rules only, no AI, no external calls. Undo: supabase/rollback/8190_demand_planning_down.sql

create table if not exists procure.df_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  alert_pct int not null default 30 check (alert_pct between 5 and 200),
  bias_pct int not null default 15 check (bias_pct between 5 and 100),
  updated_at timestamptz not null default now()
);

create table if not exists procure.df_snapshots (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  item_id uuid not null references inventory.items(id) on delete cascade,
  month date not null,
  method text not null,
  quantity numeric(14,2) not null check (quantity >= 0),
  saved_by uuid references auth.users(id) on delete set null,
  saved_at timestamptz not null default now(),
  primary key (tenant_id, item_id, month)
);

create table if not exists procure.df_scenarios (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 120),
  item_id uuid references inventory.items(id) on delete cascade,
  change_pct numeric(6,2) not null check (change_pct between -100 and 500),
  months int not null default 3 check (months between 1 and 12),
  note text check (note is null or length(note) <= 2000),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists df_scenarios_tenant on procure.df_scenarios (tenant_id, created_at desc);

create table if not exists procure.df_sop_reviews (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  month date not null,
  demand_note text check (demand_note is null or length(demand_note) <= 4000),
  supply_note text check (supply_note is null or length(supply_note) <= 4000),
  finance_note text check (finance_note is null or length(finance_note) <= 4000),
  decisions text check (decisions is null or length(decisions) <= 4000),
  plan_units numeric(14,2),
  plan_value numeric(14,2),
  status text not null default 'draft' check (status in ('draft', 'agreed')),
  agreed_by uuid references auth.users(id) on delete set null,
  agreed_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  unique (tenant_id, month)
);

do $$
declare t text;
begin
  foreach t in array array['df_settings', 'df_snapshots', 'df_scenarios', 'df_sop_reviews'] loop
    execute format('alter table procure.%I enable row level security', t);
    execute format('drop policy if exists tenant_rows on procure.%I', t);
    execute format('create policy tenant_rows on procure.%I for select to authenticated
      using (tenant_id in (select tenant_id from public.tenant_members where user_id = (select auth.uid())))', t);
    execute format('revoke all on procure.%I from anon, public', t);
    execute format('grant select on procure.%I to authenticated', t);
  end loop;
end $$;

-- Who may change plans: any member. Who may agree an S&OP review: owner or admin.
create or replace function procure.df_require_member(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text := procure.my_role(p_tenant);
begin
  if r is null then raise exception 'Not found'; end if;
  return r;
end $$;

-- Units per month for one item: invoices + imported history (069) + register sales.
create or replace function procure.df_demand(p_tenant uuid, p_item uuid, p_from date, p_to date)
returns numeric[] language sql stable security definer set search_path to '' as $$
  with pos as (
    select date_trunc('month', o.created_at)::date m, sum(l.quantity - l.returned) q
      from commerce.order_lines l join commerce.orders o on o.id = l.order_id
     where l.tenant_id = p_tenant and o.tenant_id = p_tenant and l.item_id = p_item and o.status <> 'cancelled'
       and o.created_at >= p_from and o.created_at < (p_to + interval '1 month')
     group by 1)
  select coalesce(array_agg(d.quantity + coalesce(pos.q, 0) order by d.month), '{}')
    from procure.monthly_demand(p_tenant, p_item, p_from, p_to) d left join pos on pos.m = d.month
$$;

-- One method over a series. Returns n + h values: slot t (1..n) is the prediction for month t made from months
-- before it (null when there is not enough history yet), slots n+1..n+h are the forecast.
create or replace function procure.df_run(y numeric[], p_method text, h int)
returns numeric[] language plpgsql immutable set search_path to '' as $$
declare
  n int := coalesce(array_length(y, 1), 0);
  p numeric[] := array_fill(null::numeric, array[n + h]);
  l numeric; b numeric; prev_l numeric; s numeric[]; i int; k int;
begin
  if n = 0 then return p; end if;
  if p_method = 'naive' then
    for i in 2..n loop p[i] := y[i - 1]; end loop;
    for k in 1..h loop p[n + k] := y[n]; end loop;
  elsif p_method = 'moving_avg' then
    for i in 4..n loop p[i] := (y[i - 1] + y[i - 2] + y[i - 3]) / 3; end loop;
    for k in 1..h loop p[n + k] := (y[n] + y[greatest(n - 1, 1)] + y[greatest(n - 2, 1)]) / 3; end loop;
  elsif p_method = 'smoothing' then
    l := y[1];
    for i in 2..n loop p[i] := l; l := 0.3 * y[i] + 0.7 * l; end loop;
    for k in 1..h loop p[n + k] := l; end loop;
  elsif p_method = 'trend' then
    if n < 3 then return p; end if;
    l := y[2]; b := y[2] - y[1];
    for i in 3..n loop
      p[i] := greatest(l + b, 0);
      prev_l := l;
      l := 0.4 * y[i] + 0.6 * (l + b);
      b := 0.2 * (l - prev_l) + 0.8 * b;
    end loop;
    for k in 1..h loop p[n + k] := greatest(l + k * b, 0); end loop;
  elsif p_method = 'seasonal' then
    if n < 24 then return p; end if;
    select avg(v) into l from unnest(y[1:12]) v;
    b := ((select avg(v) from unnest(y[13:24]) v) - l) / 12;
    s := array_fill(0::numeric, array[n + h]);
    for i in 1..12 loop s[i] := y[i] - l; end loop;
    for i in 13..n loop
      p[i] := greatest(l + b + s[i - 12], 0);
      prev_l := l;
      l := 0.3 * (y[i] - s[i - 12]) + 0.7 * (l + b);
      b := 0.1 * (l - prev_l) + 0.9 * b;
      s[i] := 0.2 * (y[i] - l) + 0.8 * s[i - 12];
    end loop;
    for k in 1..h loop p[n + k] := greatest(l + k * b + s[n - 12 + ((k - 1) % 12) + 1], 0); end loop;
  end if;
  return p;
end $$;

-- Every method for one item, scored on the last 6 months, plus the best one, its bias and its forecast.
create or replace function procure.df_item(p_tenant uuid, p_item uuid, p_bias_pct int default 15)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  last_full date := (date_trunc('month', current_date) - interval '1 month')::date;
  first_m date := (date_trunc('month', current_date) - interval '24 months')::date;
  y numeric[] := procure.df_demand(p_tenant, p_item, first_m, last_full);
  n int := coalesce(array_length(y, 1), 0);
  methods text[] := array['naive', 'moving_avg', 'smoothing', 'trend', 'seasonal'];
  m text; p numeric[]; i int; err numeric; abs_sum numeric; cnt int; sum_err numeric; sum_act numeric;
  res jsonb := '[]'; best text; best_mae numeric; best_p numeric[]; best_err numeric; best_act numeric; best_cnt int;
  sold int;
begin
  select count(*) filter (where v > 0) into sold from unnest(y) v;
  foreach m in array methods loop
    p := procure.df_run(y, m, 6);
    abs_sum := 0; cnt := 0; sum_err := 0; sum_act := 0;
    for i in greatest(n - 5, 1)..n loop
      if p[i] is not null then
        err := p[i] - y[i]; abs_sum := abs_sum + abs(err); sum_err := sum_err + err; sum_act := sum_act + y[i]; cnt := cnt + 1;
      end if;
    end loop;
    if cnt < 3 then continue; end if;
    res := res || jsonb_build_object('method', m, 'mae', round(abs_sum / cnt, 2), 'checked_months', cnt,
      'next', to_jsonb(array(select round(v, 1) from unnest(p[n + 1:n + 6]) v)));
    if best is null or abs_sum / cnt < best_mae then
      best := m; best_mae := abs_sum / cnt; best_p := p; best_err := sum_err; best_act := sum_act; best_cnt := cnt;
    end if;
  end loop;
  return jsonb_build_object(
    'history', to_jsonb(y), 'months_with_sales', sold, 'first_month', first_m, 'methods', res,
    'best', best, 'best_mae', round(best_mae, 2),
    'forecast', case when best is null then '[]'::jsonb else to_jsonb(array(select round(v, 1) from unnest(best_p[n + 1:n + 6]) v)) end,
    'fitted', case when best is null then '[]'::jsonb else to_jsonb(best_p[1:n]) end,
    'bias_pct', case when best_act > 0 then round(100 * best_err / best_act, 1) end,
    'tracking_signal', case when best_mae > 0 then round(best_err / best_mae, 2) end,
    'bias', case when best is null or best_act = 0 then 'unknown'
                 when 100 * best_err / best_act > p_bias_pct or best_err / nullif(best_mae, 0) > 4 then 'high'
                 when 100 * best_err / best_act < -p_bias_pct or best_err / nullif(best_mae, 0) < -4 then 'low'
                 else 'ok' end,
    'why', case when best is null then 'Fewer than four months of sales, so no method could be checked.'
                else format('Each method predicted the last %s months from the months before them. "%s" was off by %s units a month on average, the smallest miss.',
                            best_cnt, best, round(best_mae, 1)) end);
end $$;

-- Units sold for an item between two days: invoices + register.
create or replace function procure.df_units(p_tenant uuid, p_item uuid, p_from date, p_to date)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce((select sum((l->>'quantity')::numeric) from accounting.invoices i, jsonb_array_elements(i.line_items) l
            where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and l->>'item_id' = p_item::text
              and i.invoice_date >= p_from and i.invoice_date <= p_to), 0)
       + coalesce((select sum(l.quantity - l.returned) from commerce.order_lines l join commerce.orders o on o.id = l.order_id
            where l.tenant_id = p_tenant and o.tenant_id = p_tenant and l.item_id = p_item and o.status <> 'cancelled'
              and o.created_at::date >= p_from and o.created_at::date <= p_to), 0)
$$;

-- The whole lab: every item, its best method, bias, sensing alert, saved-forecast accuracy, scenarios.
create or replace function procure.df_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  cfg procure.df_settings;
  month_start date := date_trunc('month', current_date)::date;
  days_in int := extract(day from (date_trunc('month', current_date) + interval '1 month - 1 day'))::int;
  day_no int := extract(day from current_date)::int;
  items jsonb := '[]'; it record; f jsonb; mtd numeric; expect numeric; r14 numeric; r56 numeric; alert text; gap numeric;
begin
  perform procure.require_read(p_tenant);
  select * into cfg from procure.df_settings where tenant_id = p_tenant;
  if cfg.tenant_id is null then cfg := row(p_tenant, 30, 15, now())::procure.df_settings; end if;
  for it in select i.id, i.name, i.sku, coalesce(i.price, 0) price from inventory.items i where i.tenant_id = p_tenant order by i.name limit 500 loop
    f := procure.df_item(p_tenant, it.id, cfg.bias_pct);
    mtd := procure.df_units(p_tenant, it.id, month_start, current_date);
    expect := coalesce((f->'forecast'->>0)::numeric, 0) * day_no / days_in;
    r14 := procure.df_units(p_tenant, it.id, current_date - 13, current_date) / 14;
    r56 := procure.df_units(p_tenant, it.id, current_date - 69, current_date - 14) / 56;
    alert := null;
    if expect >= 3 and abs(mtd - expect) * 100 / expect > cfg.alert_pct then
      gap := round((mtd - expect) * 100 / expect);
      alert := format('%s so far this month against about %s expected by today (%s%s%%).', round(mtd), round(expect), case when gap > 0 then '+' else '' end, gap);
    elsif r56 * 14 >= 3 and abs(r14 - r56) * 100 / r56 > cfg.alert_pct then
      gap := round((r14 - r56) * 100 / r56);
      alert := format('Selling %s a day over the last 14 days against %s a day in the 8 weeks before (%s%s%%).',
                      round(r14, 1), round(r56, 1), case when gap > 0 then '+' else '' end, gap);
    end if;
    items := items || jsonb_build_array((f - 'fitted') || jsonb_build_object('item_id', it.id, 'name', it.name, 'sku', it.sku, 'price', it.price,
      'month_to_date', mtd, 'expected_to_date', round(expect, 1), 'alert', alert,
      'direction', case when alert is null then null when mtd > expect or r14 > r56 then 'up' else 'down' end));
  end loop;
  return jsonb_build_object(
    'settings', jsonb_build_object('alert_pct', cfg.alert_pct, 'bias_pct', cfg.bias_pct),
    'months', to_jsonb(array(select (month_start + make_interval(months => g))::date from generate_series(0, 5) g)),
    'items', items,
    'saved', coalesce((
      select jsonb_agg(jsonb_build_object('item_id', s.item_id, 'name', i.name, 'month', s.month, 'method', s.method,
               'forecast', s.quantity, 'actual', a.q,
               'error_pct', case when a.q > 0 then round(100 * (s.quantity - a.q) / a.q, 1) end) order by s.month desc, i.name)
        from procure.df_snapshots s join inventory.items i on i.id = s.item_id
        cross join lateral (select procure.df_units(p_tenant, s.item_id, s.month, (s.month + interval '1 month - 1 day')::date) q) a
       where s.tenant_id = p_tenant and s.month < month_start and s.month >= month_start - interval '12 months'), '[]'),
    'scenarios', coalesce((
      select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'item_id', c.item_id, 'item_name', i.name,
               'change_pct', c.change_pct, 'months', c.months, 'note', c.note, 'created_at', c.created_at) order by c.created_at desc)
        from procure.df_scenarios c left join inventory.items i on i.id = c.item_id where c.tenant_id = p_tenant), '[]'));
end $$;

create or replace function procure.df_save_settings(p_tenant uuid, p_alert_pct int, p_bias_pct int)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  if procure.df_require_member(p_tenant) not in ('owner', 'admin') then raise exception 'Only an owner or admin can change alert levels'; end if;
  if p_alert_pct not between 5 and 200 or p_bias_pct not between 5 and 100 then raise exception 'Alert %% must be 5-200 and bias %% 5-100'; end if;
  insert into procure.df_settings (tenant_id, alert_pct, bias_pct) values (p_tenant, p_alert_pct, p_bias_pct)
  on conflict (tenant_id) do update set alert_pct = excluded.alert_pct, bias_pct = excluded.bias_pct, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

-- Freeze next month's best forecast for every item, so it can be checked against real sales later.
create or replace function procure.df_save_snapshot(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare it record; f jsonb; saved int := 0; nxt date := date_trunc('month', current_date + interval '1 month')::date;
begin
  perform procure.df_require_member(p_tenant);
  for it in select i.id from inventory.items i where i.tenant_id = p_tenant limit 500 loop
    f := procure.df_item(p_tenant, it.id);
    if f->>'best' is null then continue; end if;
    -- forecast[0] is the current month, forecast[1] is next month
    insert into procure.df_snapshots (tenant_id, item_id, month, method, quantity, saved_by)
    values (p_tenant, it.id, nxt, f->>'best', greatest(coalesce((f->'forecast'->>1)::numeric, 0), 0), auth.uid())
    on conflict (tenant_id, item_id, month) do update set method = excluded.method, quantity = excluded.quantity,
      saved_by = excluded.saved_by, saved_at = now();
    saved := saved + 1;
  end loop;
  return jsonb_build_object('saved', saved, 'month', nxt);
end $$;

create or replace function procure.df_save_scenario(p_tenant uuid, p_name text, p_item uuid, p_change_pct numeric, p_months int, p_note text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform procure.df_require_member(p_tenant);
  if p_item is not null and not exists (select 1 from inventory.items where id = p_item and tenant_id = p_tenant) then
    raise exception 'Item not found';
  end if;
  if (select count(*) from procure.df_scenarios where tenant_id = p_tenant) >= 100 then raise exception 'Delete an old scenario first (100 max)'; end if;
  insert into procure.df_scenarios (tenant_id, name, item_id, change_pct, months, note, created_by)
  values (p_tenant, btrim(p_name), p_item, p_change_pct, coalesce(p_months, 3), nullif(btrim(coalesce(p_note, '')), ''), auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id);
end $$;

create or replace function procure.df_delete_scenario(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  perform procure.df_require_member(p_tenant);
  delete from procure.df_scenarios where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Scenario not found'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- S&OP: the plan for a month (units and value from the best forecast), stock on hand, and the saved review.
create or replace function procure.df_sop(p_tenant uuid, p_month date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  m date := date_trunc('month', coalesce(p_month, current_date + interval '1 month'))::date;
  k int := ((extract(year from m) - extract(year from current_date)) * 12 + extract(month from m) - extract(month from current_date))::int;
  lines jsonb := '[]'; it record; f jsonb; q numeric; units numeric := 0; val numeric := 0;
begin
  perform procure.require_read(p_tenant);
  if k < 0 or k > 5 then raise exception 'Pick this month or one of the next five'; end if;
  for it in select i.id, i.name, i.sku, coalesce(i.price, 0) price, coalesce(i.quantity, 0) on_hand
              from inventory.items i where i.tenant_id = p_tenant order by i.name limit 500 loop
    f := procure.df_item(p_tenant, it.id);
    q := coalesce((f->'forecast'->>k)::numeric, 0);
    if q <= 0 and it.on_hand <= 0 then continue; end if;
    units := units + q; val := val + q * it.price;
    lines := lines || jsonb_build_object('item_id', it.id, 'name', it.name, 'sku', it.sku, 'demand', q,
      'value', round(q * it.price, 2), 'on_hand', it.on_hand, 'short', greatest(q - it.on_hand, 0), 'method', f->>'best');
  end loop;
  return jsonb_build_object('month', m, 'plan_units', round(units, 1), 'plan_value', round(val, 2), 'lines', lines,
    'review', (select to_jsonb(r) - 'tenant_id' from procure.df_sop_reviews r where r.tenant_id = p_tenant and r.month = m),
    'past', coalesce((select jsonb_agg(jsonb_build_object('month', r.month, 'status', r.status, 'plan_units', r.plan_units,
               'plan_value', r.plan_value, 'agreed_at', r.agreed_at, 'decisions', r.decisions) order by r.month desc)
        from procure.df_sop_reviews r where r.tenant_id = p_tenant and r.month <> m), '[]'));
end $$;

create or replace function procure.df_save_sop(p_tenant uuid, p_month date, p_demand text, p_supply text, p_finance text, p_decisions text, p_agree boolean default false)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r text := procure.df_require_member(p_tenant); m date := date_trunc('month', p_month)::date; plan jsonb;
begin
  if p_agree and r not in ('owner', 'admin') then raise exception 'Only an owner or admin can agree the plan'; end if;
  if exists (select 1 from procure.df_sop_reviews where tenant_id = p_tenant and month = m and status = 'agreed') then
    raise exception 'This month''s plan is already agreed';
  end if;
  plan := procure.df_sop(p_tenant, m);
  insert into procure.df_sop_reviews (tenant_id, month, demand_note, supply_note, finance_note, decisions, plan_units, plan_value,
                                      status, agreed_by, agreed_at, created_by)
  values (p_tenant, m, nullif(btrim(p_demand), ''), nullif(btrim(p_supply), ''), nullif(btrim(p_finance), ''), nullif(btrim(p_decisions), ''),
          (plan->>'plan_units')::numeric, (plan->>'plan_value')::numeric,
          case when p_agree then 'agreed' else 'draft' end, case when p_agree then auth.uid() end, case when p_agree then now() end, auth.uid())
  on conflict (tenant_id, month) do update set demand_note = excluded.demand_note, supply_note = excluded.supply_note,
    finance_note = excluded.finance_note, decisions = excluded.decisions, plan_units = excluded.plan_units, plan_value = excluded.plan_value,
    status = excluded.status, agreed_by = excluded.agreed_by, agreed_at = excluded.agreed_at, updated_at = now();
  return jsonb_build_object('ok', true, 'status', case when p_agree then 'agreed' else 'draft' end);
end $$;

-- Access: only the screen functions are callable, by signed-in users; helpers stay private.
do $$
declare f record;
  api text[] := array['df_overview', 'df_save_settings', 'df_save_snapshot', 'df_save_scenario', 'df_delete_scenario', 'df_sop', 'df_save_sop'];
begin
  for f in select p.oid::regprocedure sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'procure' and p.proname like 'df\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname = any(api) then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;

notify pgrst, 'reload schema';
