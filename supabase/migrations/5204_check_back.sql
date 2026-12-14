-- 5204: Check back. Saved what-if scenarios (1631) and applied price changes (5203) were forgotten once made.
-- "We're doing this" freezes what the simulator expected, month by month, next to what it expected with no
-- change. Each closed month is then marked against the books: did the decision do what it was meant to?
-- Price changes logged by analytics.price_apply are checked too (sales before against after).
-- Across all checked months the company gets a track record: how far its forecasts usually miss.
-- Rules only, no AI. Additive: one table, new functions. Undo: supabase/rollback/5204_check_back_down.sql

create table if not exists planning.commitments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  scenario_id uuid references planning.sim_scenarios(id) on delete set null,
  name text not null,
  levers jsonb not null,
  months int not null,
  base_months int not null,
  start_month date not null,
  -- one row per month: month, revenue, costs, profit, cash and the same with no change (base_*)
  predicted jsonb not null,
  note text,
  committed_by uuid,
  committed_at timestamptz not null default now()
);
create index if not exists commitments_tenant_idx on planning.commitments (tenant_id, committed_at desc);
create unique index if not exists commitments_scenario_once on planning.commitments (scenario_id) where scenario_id is not null;
alter table planning.commitments enable row level security;
revoke all on planning.commitments from public, anon, authenticated;

-- "We're doing this" on a saved scenario: freeze its prediction from today's books.
create or replace function planning.sim_commit(p_tenant uuid, p_scenario uuid, p_note text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare s record; b jsonb; lv jsonb; v_exp jsonb; v_none jsonb; rows jsonb; v_id uuid;
begin
  perform analytics.ceo_role(p_tenant);
  if coalesce(access.base_role(p_tenant, (select auth.uid())), '') not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can commit to a scenario' using errcode = '42501';
  end if;
  select * into s from planning.sim_scenarios where id = p_scenario and tenant_id = p_tenant;
  if not found then raise exception 'Scenario not found' using errcode = 'P0002'; end if;
  if exists (select 1 from planning.commitments where scenario_id = p_scenario) then
    raise exception 'You are already checking back on %', s.name using errcode = '23505';
  end if;
  if (select count(*) from planning.commitments where tenant_id = p_tenant) >= 20 then
    raise exception 'You can check back on up to 20 decisions; stop one first' using errcode = '22023';
  end if;
  b := planning.sim_baseline(p_tenant, s.base_months);
  if (b->>'months_with_data')::int = 0 then
    raise exception 'There are no sales or costs in your books yet, so there is nothing to compare against later' using errcode = '22023';
  end if;
  lv := planning.sim_levers(b, s.levers, s.months);
  v_exp := planning.sim_core(b, lv, s.months, 1);
  v_none := planning.sim_core(b, planning.sim_levers(b, jsonb_build_object('include_hr_payroll', lv->'include_hr_payroll'), s.months), s.months, 1);
  select jsonb_agg(jsonb_build_object('month', e->'month', 'revenue', e->'revenue', 'costs', e->'costs', 'profit', e->'profit', 'cash', e->'cash',
           'base_revenue', n->'revenue', 'base_costs', n->'costs', 'base_profit', n->'profit', 'base_cash', n->'cash') order by i)
    into rows
    from jsonb_array_elements(v_exp) with ordinality e1(e, i) join jsonb_array_elements(v_none) with ordinality n1(n, i) using (i);
  insert into planning.commitments (tenant_id, scenario_id, name, levers, months, base_months, start_month, predicted, note, committed_by)
  values (p_tenant, s.id, s.name, s.levers, s.months, s.base_months, (b->>'start_month')::date, rows,
          left(nullif(btrim(coalesce(p_note, '')), ''), 300), (select auth.uid()))
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'first_check', ((b->>'start_month')::date + interval '1 month')::date);
end;
$$;

create or replace function planning.sim_uncommit(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare n int;
begin
  perform analytics.ceo_role(p_tenant);
  if coalesce(access.base_role(p_tenant, (select auth.uid())), '') not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can stop checking back' using errcode = '42501';
  end if;
  delete from planning.commitments where id = p_id and tenant_id = p_tenant;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Not found' using errcode = 'P0002'; end if;
  return jsonb_build_object('deleted', true);
end;
$$;

-- Share of the expected change that really happened: (actual - no change) / (expected - no change).
-- null when the scenario expected next to no change (under 1% of the no-change amount).
create or replace function planning.cb_pace(p_act numeric, p_exp numeric, p_base numeric)
returns numeric language sql immutable set search_path to '' as $$
  select case when abs(p_exp - p_base) >= greatest(abs(p_base) * 0.01, 1) then round((p_act - p_base) / (p_exp - p_base) * 100) end;
$$;

-- One decision against the books: the closed months so far.
create or replace function planning.cb_one(p_tenant uuid, c planning.commitments, p_cur text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  last_closed date := (date_trunc('month', current_date) - interval '1 month')::date;
  n int; e_rev numeric; b_rev numeric; a_rev numeric; e_pro numeric; b_pro numeric; a_pro numeric;
  last_m date; e_cash numeric; b_cash numeric; a_cash numeric; months jsonb; p_rev numeric; p_pro numeric; say text; short numeric; ratio numeric;
begin
  with p as (
    select (x->>'month')::date m, (x->>'revenue')::numeric rev, (x->>'profit')::numeric pro, (x->>'cash')::numeric cash,
           (x->>'base_revenue')::numeric brev, (x->>'base_profit')::numeric bpro, (x->>'base_cash')::numeric bcash
      from jsonb_array_elements(c.predicted) x),
  a as (select s.month m, sum(s.revenue) rev, sum(s.revenue - s.costs) pro from planning.monthly_series(p_tenant) s group by s.month),
  j as (select p.*, coalesce(a.rev, 0) arev, coalesce(a.pro, 0) apro from p left join a on a.m = p.m where p.m <= last_closed)
  select count(*), sum(rev), sum(brev), sum(arev), sum(pro), sum(bpro), sum(apro), max(m),
         coalesce(jsonb_agg(jsonb_build_object('month', m, 'expected_sales', rev, 'no_change_sales', brev, 'actual_sales', round(arev, 2),
           'expected_profit', pro, 'no_change_profit', bpro, 'actual_profit', round(apro, 2)) order by m), '[]'::jsonb)
    into n, e_rev, b_rev, a_rev, e_pro, b_pro, a_pro, last_m, months
    from j;

  if n = 0 then
    return jsonb_build_object('id', c.id, 'name', c.name, 'scenario_id', c.scenario_id, 'committed_at', c.committed_at, 'note', c.note,
      'months', c.months, 'checked_months', 0, 'first_check', (c.start_month + interval '1 month')::date, 'status', 'waiting',
      'say', format('First check after %s closes.', to_char(c.start_month, 'FMMonth YYYY')));
  end if;

  select (x->>'cash')::numeric, (x->>'base_cash')::numeric into e_cash, b_cash from jsonb_array_elements(c.predicted) x where (x->>'month')::date = last_m;
  select coalesce(sum(accounting.account_balance_at(p_tenant, ac.code, (last_m + interval '1 month' - interval '1 day')::date)), 0) into a_cash
    from accounting.accounts ac where ac.tenant_id = p_tenant and ac.is_cash;

  p_rev := planning.cb_pace(a_rev, e_rev, b_rev);
  p_pro := planning.cb_pace(a_pro, e_pro, b_pro);
  -- Verdict on profit, direction aware: how far short of the expected profit, against the size of the planned change
  short := e_pro - a_pro;
  ratio := short / greatest(abs(e_pro - b_pro), 1);
  say := concat_ws(' ',
    format('After %s month(s): sales %s against %s expected (%s with no change)%s.', n,
      planning.sim_fmt(a_rev, p_cur), planning.sim_fmt(e_rev, p_cur), planning.sim_fmt(b_rev, p_cur),
      case when p_rev between 0 and 300 then format(', so %s%% of the expected change happened', p_rev)
           when p_rev < 0 then ', so sales moved the other way from what was expected'
           when p_rev > 300 then ', well past the expected change' end),
    format('Profit %s against %s expected.', planning.sim_fmt(a_pro, p_cur), planning.sim_fmt(e_pro, p_cur)),
    format('Cash at the end of %s: %s against %s expected.', to_char(last_m, 'FMMonth'), planning.sim_fmt(a_cash, p_cur), planning.sim_fmt(e_cash, p_cur)),
    case when short < 0 and e_pro < b_pro and a_pro > e_pro + abs(e_pro - b_pro) * 0.5
         then 'Profit is well above plan while the plan expected it to dip: check the planned changes (such as hiring) actually happened.' end);

  return jsonb_build_object('id', c.id, 'name', c.name, 'scenario_id', c.scenario_id, 'committed_at', c.committed_at, 'note', c.note,
    'months', c.months, 'checked_months', n, 'status', case when n >= c.months then 'done' else 'tracking' end,
    'expected_sales', e_rev, 'no_change_sales', b_rev, 'actual_sales', round(a_rev, 2), 'sales_pace_pct', p_rev,
    'expected_profit', e_pro, 'no_change_profit', b_pro, 'actual_profit', round(a_pro, 2), 'profit_pace_pct', p_pro,
    'expected_cash', e_cash, 'no_change_cash', b_cash, 'actual_cash', round(a_cash, 2),
    -- ahead: at or above plan. A gap under 2% of expected profit is too small to tell from normal ups and downs.
    'verdict', case when short <= 0 then 'ahead' when ratio <= 0.25 then 'on_track'
                    when short <= abs(e_pro) * 0.02 then 'too_small_to_tell'
                    when ratio <= 0.75 then 'behind' else 'off_track' end,
    'by_month', months, 'say', say);
end;
$$;

-- Applied price changes (5203 log): how much of the item you sold, and for how much, before against after.
create or replace function planning.cb_prices(p_tenant uuid, p_cur text)
returns jsonb language sql stable security definer set search_path to '' as $$
  with ch as (
    select pc.id, pc.item_id, pc.old_price, pc.new_price, pc.changed_at::date d,
           least(current_date - pc.changed_at::date, 90) after_days
      from analytics.price_changes pc
     where pc.tenant_id = p_tenant and pc.changed_at <= now() - interval '30 days' and pc.changed_at >= now() - interval '365 days'
       and pc.old_price > 0
     order by pc.changed_at desc limit 50),
  l as (select * from analytics.price_lines(p_tenant)),
  x as (
    select ch.*, i.name,
           coalesce(sum(l.qty) filter (where l.day >= ch.d - ch.after_days and l.day < ch.d), 0) * 30.0 / ch.after_days q0,
           coalesce(sum(l.qty) filter (where l.day >= ch.d and l.day < ch.d + ch.after_days), 0) * 30.0 / ch.after_days q1,
           coalesce(sum(l.qty * l.unit) filter (where l.day >= ch.d - ch.after_days and l.day < ch.d), 0) * 30.0 / ch.after_days s0,
           coalesce(sum(l.qty * l.unit) filter (where l.day >= ch.d and l.day < ch.d + ch.after_days), 0) * 30.0 / ch.after_days s1
      from ch left join inventory.items i on i.id = ch.item_id and i.tenant_id = p_tenant
      left join l on l.item_id = ch.item_id
     group by ch.id, ch.item_id, ch.old_price, ch.new_price, ch.d, ch.after_days, i.name)
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', x.id, 'item', coalesce(x.name, 'Removed item'), 'changed_on', x.d, 'old_price', x.old_price, 'new_price', x.new_price,
      'days_compared', x.after_days, 'qty_month_before', round(x.q0, 1), 'qty_month_after', round(x.q1, 1),
      'sales_month_before', round(x.s0, 2), 'sales_month_after', round(x.s1, 2),
      -- what the old pace of sales would bring at the new price
      'expected_sales_month', round(x.q0 * x.new_price, 2),
      'say', case when x.q0 = 0 then format('%s to %s on %s. Nothing was sold in the %s days before, so there is nothing to compare.',
                     analytics.price_fmt(x.old_price, p_cur), analytics.price_fmt(x.new_price, p_cur), to_char(x.d, 'FMDD Mon'), x.after_days)
                  else format('%s to %s on %s. You sell %s a month (was %s), for %s a month (was %s; at the old pace the new price would bring %s).',
                     analytics.price_fmt(x.old_price, p_cur), analytics.price_fmt(x.new_price, p_cur), to_char(x.d, 'FMDD Mon'),
                     round(x.q1, 1), round(x.q0, 1), analytics.price_fmt(x.s1, p_cur), analytics.price_fmt(x.s0, p_cur),
                     analytics.price_fmt(x.q0 * x.new_price, p_cur)) end)
      order by x.d desc), '[]'::jsonb)
    from x;
$$;

-- Everything to check back on, plus the track record.
create or replace function planning.check_back(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  items jsonb := '[]'::jsonb; c planning.commitments; one jsonb; misses numeric[] := '{}'; miss numeric; prices jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  for c in select * from planning.commitments where tenant_id = p_tenant order by committed_at desc limit 20 loop
    one := planning.cb_one(p_tenant, c, cur);
    items := items || jsonb_build_array(one);
    select misses || coalesce(array_agg(abs((m->>'actual_sales')::numeric - (m->>'expected_sales')::numeric) / (m->>'expected_sales')::numeric), '{}')
      into misses from jsonb_array_elements(coalesce(one->'by_month', '[]'::jsonb)) m where (m->>'expected_sales')::numeric > 0;
  end loop;
  if cardinality(misses) >= 3 then
    select round((percentile_cont(0.5) within group (order by v))::numeric * 100) into miss from unnest(misses) v;
  end if;
  prices := planning.cb_prices(p_tenant, cur);
  return jsonb_build_object(
    'currency', cur, 'items', items, 'prices', prices,
    'record', jsonb_build_object('checked_months', cardinality(misses), 'typical_sales_miss_pct', miss,
      'say', case when miss is null then 'A track record appears once 3 months of decisions have been checked.'
                  else format('Across %s checked month(s), your forecasts usually missed monthly sales by about %s%%. Read new forecasts with that range in mind.', cardinality(misses), miss) end),
    'assumptions', jsonb_build_array(
      'Expected figures are frozen on the day you commit; they are not recalculated later.',
      'Actual sales and costs come from the same monthly figures the simulator starts from. Only closed months are checked.',
      'Cash is the balance of your bank and cash accounts at the end of the last checked month.',
      'Other things change at the same time, so a gap is a reason to look, not proof the decision failed.',
      'Price changes compare the same number of days before and after the change (up to 90), once 30 days have passed.'));
end;
$$;

revoke all on function planning.cb_pace(numeric, numeric, numeric) from public, anon, authenticated;
revoke all on function planning.cb_one(uuid, planning.commitments, text) from public, anon, authenticated;
revoke all on function planning.cb_prices(uuid, text) from public, anon, authenticated;
revoke all on function planning.sim_commit(uuid, uuid, text) from public, anon;
revoke all on function planning.sim_uncommit(uuid, uuid) from public, anon;
revoke all on function planning.check_back(uuid) from public, anon;
grant execute on function planning.sim_commit(uuid, uuid, text) to authenticated;
grant execute on function planning.sim_uncommit(uuid, uuid) to authenticated;
grant execute on function planning.check_back(uuid) to authenticated;

notify pgrst, 'reload schema';
