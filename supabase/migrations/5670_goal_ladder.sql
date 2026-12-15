-- 5670 Goal ladder.
--
-- /dashboard/analytics/goals (analytics.goals, set_goal, goal_progress) already holds one target per metric per MONTH.
-- What it can't do is start from the number the owner actually thinks in: "this year I want 1.2M in sales". The ladder
-- takes that yearly goal, splits it into monthly targets (following last year's shape when there is enough of it,
-- otherwise evenly), writes the months into analytics.goals so the existing Goals screen shows them, and adds the
-- weekly step plus a pace check: how much should be in by today, how much is, where the year ends up at this pace
-- and what each remaining week has to bring. Seven numbers: the six that analytics.goals knows plus profit (profit
-- lives in the ladder only; analytics.goals does not accept it). Owners and admins set goals; accountants can look
-- (same people as the CEO view). Daily at 06:30 UTC the person who set a goal is warned once a week while it is
-- behind pace. Rules only, no AI.

create table if not exists analytics.goal_ladder (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  metric text not null check (metric in ('revenue', 'cash_in', 'won_value', 'new_leads', 'bookings', 'chats', 'profit')),
  year int not null check (year between 2000 and 2100),
  yearly_target numeric(16,2) not null check (yearly_target > 0),
  shape text not null default 'auto' check (shape in ('auto', 'even')),
  shape_used text not null check (shape_used in ('last_year', 'even')),
  weights jsonb not null check (jsonb_typeof(weights) = 'array' and jsonb_array_length(weights) = 12),
  set_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, metric, year)
);
alter table analytics.goal_ladder enable row level security;
revoke all on analytics.goal_ladder from public, anon, authenticated;

create or replace function analytics.ladder_metrics()
returns jsonb language sql immutable set search_path to '' as $$
  select '[
    {"key":"revenue","label":"Invoiced (before tax)","money":true},
    {"key":"profit","label":"Profit","money":true},
    {"key":"cash_in","label":"Cash in","money":true},
    {"key":"won_value","label":"Deals won","money":true},
    {"key":"new_leads","label":"New leads","money":false},
    {"key":"bookings","label":"Bookings made","money":false},
    {"key":"chats","label":"Chats started","money":false}
  ]'::jsonb
$$;

-- One number per day for a stretch of days, counted the same way analytics.monthly_trend counts the month.
create or replace function analytics.ladder_daily(p_tenant uuid, p_metric text, p_from date, p_to date)
returns table (day date, val numeric) language plpgsql stable security definer set search_path to '' as $$
begin
  if p_metric = 'revenue' then
    return query select i.invoice_date, sum(round(coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) * i.exchange_rate, 2))
      from accounting.invoices i
      where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.invoice_date between p_from and p_to group by 1;
  elsif p_metric = 'cash_in' then
    return query select z.d, sum(z.c) filter (where z.c > 0) from (
      select e.entry_date d, sum(l.debit - l.credit) c
      from accounting.journal_lines l
      join accounting.journal_entries e on e.id = l.entry_id
      join accounting.accounts a on a.id = l.account_id
      where l.tenant_id = p_tenant and a.is_cash and e.entry_date between p_from and p_to
      group by coalesce(e.reversal_of, e.id), e.entry_date) z group by 1;
  elsif p_metric = 'profit' then
    return query select e.entry_date, sum(l.credit - l.debit)
      from accounting.journal_lines l
      join accounting.journal_entries e on e.id = l.entry_id
      join accounting.accounts a on a.id = l.account_id
      where l.tenant_id = p_tenant and e.source_type <> 'closing' and a.type in ('revenue', 'expense')
        and e.entry_date between p_from and p_to group by 1;
  elsif p_metric = 'new_leads' then
    return query select x.created_at::date, count(*)::numeric from crm.leads x
      where x.tenant_id = p_tenant and x.created_at >= p_from and x.created_at < p_to + 1 group by 1;
  elsif p_metric = 'won_value' then
    return query select d.closed_at::date, sum(d.value) from crm.deals d join crm.stages s on s.id = d.stage_id
      where d.tenant_id = p_tenant and s.kind = 'won' and d.closed_at >= p_from and d.closed_at < p_to + 1 group by 1;
  elsif p_metric = 'bookings' then
    return query select b.created_at::date, count(*)::numeric from scheduler.bookings b
      where b.tenant_id = p_tenant and b.status = 'booked' and b.created_at >= p_from and b.created_at < p_to + 1 group by 1;
  elsif p_metric = 'chats' then
    return query select c.created_at::date, count(*)::numeric from chat.conversations c
      where c.tenant_id = p_tenant and c.created_at >= p_from and c.created_at < p_to + 1 group by 1;
  end if;
end $$;

-- Twelve monthly actuals for a calendar year (the Goals screen's own numbers).
create or replace function analytics.ladder_months(p_tenant uuid, p_metric text, p_year int)
returns numeric[] language sql stable security definer set search_path to '' as $$
  select coalesce(array_agg(coalesce((t.value->>p_metric)::numeric, 0) order by m.n), array_fill(0::numeric, array[12]))
  from generate_series(1, 12) m(n)
  left join json_array_elements(analytics.monthly_trend(p_tenant, make_date(p_year, 12, 1), false)) t
    on (t.value->>'month')::date = make_date(p_year, m.n, 1)
$$;

-- Shape of the year: last year's share per month when last year has enough to go on, otherwise even.
create or replace function analytics.ladder_shape(p_tenant uuid, p_metric text, p_year int, p_shape text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare a numeric[]; tot numeric; nz int; w jsonb; used text := 'even';
begin
  if coalesce(p_shape, 'auto') = 'auto' then
    a := analytics.ladder_months(p_tenant, p_metric, p_year - 1);
    select sum(x), count(*) filter (where x <> 0), bool_and(x >= 0) into tot, nz from unnest(a) x;
    if tot > 0 and nz >= 6 and (select bool_and(x >= 0) from unnest(a) x) then
      used := 'last_year';
      select jsonb_agg(round(x / tot, 6) order by ord) into w from unnest(a) with ordinality u(x, ord);
    end if;
  end if;
  if used = 'even' then
    select jsonb_agg(round(1.0 / 12, 6)) into w from generate_series(1, 12);
  end if;
  return jsonb_build_object('used', used, 'weights', w);
end $$;

-- Monthly targets from a yearly one. The last month takes the rounding so the year adds up exactly.
create or replace function analytics.ladder_targets(p_yearly numeric, p_weights jsonb)
returns numeric[] language sql immutable set search_path to '' as $$
  with m as (select n, round(p_yearly * (p_weights->>(n - 1))::numeric, 2) t from generate_series(1, 11) n)
  select array_agg(t order by n) || (p_yearly - coalesce(sum(t), 0)) from m
$$;

-- Where the year stands today. Past year: final result. Future year: not started.
create or replace function analytics.ladder_pace(p_tenant uuid, p_metric text, p_year int, p_yearly numeric, p_weights jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare tg numeric[] := analytics.ladder_targets(p_yearly, p_weights); ac numeric[] := analytics.ladder_months(p_tenant, p_metric, p_year);
  cy int := extract(year from current_date)::int; v_exp numeric := 0; v_act numeric := 0; n int; dim int; weeks_left int;
  pct numeric; proj numeric; status text;
begin
  for n in 1..12 loop
    dim := (make_date(p_year, n, 1) + interval '1 month' - interval '1 day')::date - make_date(p_year, n, 1) + 1;
    if p_year < cy or (p_year = cy and n < extract(month from current_date)) then
      v_exp := v_exp + tg[n]; v_act := v_act + ac[n];
    elsif p_year = cy and n = extract(month from current_date) then
      v_exp := v_exp + tg[n] * extract(day from current_date) / dim; v_act := v_act + ac[n];
    end if;
  end loop;
  if p_year > cy then status := 'not_started';
  elsif p_year < cy then status := case when v_act >= p_yearly then 'done' else 'missed' end;
  elsif v_exp <= 0 then status := 'not_started';
  else
    pct := round(100 * v_act / v_exp, 1);
    status := case when pct >= 100 then 'ahead' when pct >= 90 then 'on_track' when pct >= 70 then 'behind' else 'far_behind' end;
    proj := round(v_act / v_exp * p_yearly, 2);
  end if;
  weeks_left := case when p_year = cy then ceil((make_date(p_year, 12, 31) - current_date) / 7.0)::int end;
  return jsonb_build_object('status', status, 'expected', round(v_exp, 2), 'actual', round(v_act, 2), 'pace_pct', pct,
    'projected', proj, 'left', greatest(0, round(p_yearly - v_act, 2)), 'weeks_left', weeks_left,
    'need_per_week', case when weeks_left > 0 then round(greatest(0, p_yearly - v_act) / weeks_left, 2) end,
    'months', (select jsonb_agg(jsonb_build_object('month', make_date(p_year, i, 1), 'target', tg[i], 'actual', ac[i])
                               order by i) from generate_series(1, 12) i));
end $$;

-- Weekly step (Monday to Sunday) for the weeks around today. A week that straddles two months takes each day's share.
create or replace function analytics.ladder_weeks(p_tenant uuid, p_metric text, p_year int, p_yearly numeric, p_weights jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare tg numeric[] := analytics.ladder_targets(p_yearly, p_weights); v_from date; v_to date; out jsonb;
begin
  v_from := greatest(make_date(p_year, 1, 1), date_trunc('week', current_date)::date - 35);
  v_to := least(make_date(p_year, 12, 31), date_trunc('week', current_date)::date + 20);
  if v_from > v_to then return '[]'::jsonb; end if;
  select coalesce(jsonb_agg(jsonb_build_object('start', w.ws, 'end', w.we, 'target', round(w.target, 2),
      'actual', case when w.ws <= current_date then round(coalesce(w.actual, 0), 2) end,
      'current', current_date between w.ws and w.we) order by w.ws), '[]'::jsonb) into out
  from (
    select s.ws, s.ws + 6 we,
      (select sum(tg[extract(month from days.d)::int] / extract(day from (date_trunc('month', days.d) + interval '1 month' - interval '1 day')))
         from (select x::date d from generate_series(greatest(s.ws, make_date(p_year, 1, 1)), least(s.ws + 6, make_date(p_year, 12, 31)), interval '1 day') x) days) target,
      (select sum(x.val) from analytics.ladder_daily(p_tenant, p_metric, greatest(s.ws, make_date(p_year, 1, 1)), least(s.ws + 6, make_date(p_year, 12, 31))) x) actual
    from (select x::date ws from generate_series(date_trunc('week', v_from)::date, v_to, interval '7 days') x) s
  ) w;
  return out;
end $$;

create or replace function analytics.ladder_view(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r text := analytics.ceo_role(p_tenant);
begin
  return jsonb_build_object(
    'base', accounting.base_currency(p_tenant),
    'can_edit', r in ('owner', 'admin'),
    'year', extract(year from current_date)::int,
    'metrics', analytics.ladder_metrics(),
    'goals', coalesce((select jsonb_agg(
        jsonb_build_object('id', g.id, 'metric', g.metric, 'year', g.year, 'yearly_target', g.yearly_target,
          'shape_used', g.shape_used, 'updated_at', g.updated_at)
        || analytics.ladder_pace(p_tenant, g.metric, g.year, g.yearly_target, g.weights)
        || jsonb_build_object('weeks', analytics.ladder_weeks(p_tenant, g.metric, g.year, g.yearly_target, g.weights))
        order by g.year, array_position(array['revenue','profit','cash_in','won_value','new_leads','bookings','chats'], g.metric))
      from analytics.goal_ladder g
      where g.tenant_id = p_tenant and g.year between extract(year from current_date)::int and extract(year from current_date)::int + 1), '[]'::jsonb));
end $$;

-- Set (or change) a yearly goal. Writes the monthly targets into analytics.goals too, so the Goals screen shows them.
create or replace function analytics.ladder_set(p_tenant uuid, p_metric text, p_year int, p_target numeric, p_shape text default 'auto')
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare r text := analytics.ceo_role(p_tenant); v_shape jsonb; tg numeric[]; n int; cy int := extract(year from current_date)::int;
begin
  if r not in ('owner', 'admin') then raise exception 'Only owners and admins can set goals' using errcode = '42501'; end if;
  if not exists (select 1 from jsonb_array_elements(analytics.ladder_metrics()) m where m->>'key' = p_metric) then
    raise exception 'Choose what the goal is for' using errcode = '22023';
  end if;
  if p_year is null or p_year not between cy and cy + 1 then raise exception 'Set a goal for this year or next year' using errcode = '22023'; end if;
  if p_target is null or p_target <= 0 or p_target >= 1000000000000 then raise exception 'Enter a yearly goal above 0' using errcode = '22023'; end if;
  if coalesce(p_shape, 'auto') not in ('auto', 'even') then raise exception 'Unknown shape' using errcode = '22023'; end if;
  v_shape := analytics.ladder_shape(p_tenant, p_metric, p_year, p_shape);
  insert into analytics.goal_ladder (tenant_id, metric, year, yearly_target, shape, shape_used, weights, set_by)
  values (p_tenant, p_metric, p_year, round(p_target, 2), coalesce(p_shape, 'auto'), v_shape->>'used', v_shape->'weights', (select auth.uid()))
  on conflict (tenant_id, metric, year) do update set yearly_target = excluded.yearly_target, shape = excluded.shape,
    shape_used = excluded.shape_used, weights = excluded.weights, set_by = excluded.set_by, updated_at = now();
  if p_metric <> 'profit' then
    tg := analytics.ladder_targets(round(p_target, 2), v_shape->'weights');
    for n in 1..12 loop
      if tg[n] > 0 then
        insert into analytics.goals (tenant_id, metric, month, target, set_by)
        values (p_tenant, p_metric, make_date(p_year, n, 1), tg[n], (select auth.uid()))
        on conflict (tenant_id, metric, month) do update set target = excluded.target, set_by = excluded.set_by, updated_at = now();
      else
        delete from analytics.goals where tenant_id = p_tenant and metric = p_metric and month = make_date(p_year, n, 1);
      end if;
    end loop;
  end if;
  return analytics.ladder_view(p_tenant);
end $$;

-- Take a yearly goal off the ladder. Monthly targets already written to the Goals screen stay there; remove them there.
create or replace function analytics.ladder_remove(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare r text := analytics.ceo_role(p_tenant);
begin
  if r not in ('owner', 'admin') then raise exception 'Only owners and admins can set goals' using errcode = '42501'; end if;
  delete from analytics.goal_ladder where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Not found' using errcode = 'P0002'; end if;
  return analytics.ladder_view(p_tenant);
end $$;

-- Daily: this year's goals that are behind pace warn the person who set them, at most once a week per goal.
create or replace function analytics.ladder_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare g analytics.goal_ladder; p jsonb; n int := 0; m jsonb; v_money boolean; v_cur text; fmt text;
begin
  for g in select * from analytics.goal_ladder where year = extract(year from current_date)::int and set_by is not null loop
    p := analytics.ladder_pace(g.tenant_id, g.metric, g.year, g.yearly_target, g.weights);
    continue when p->>'status' not in ('behind', 'far_behind');
    select x into m from jsonb_array_elements(analytics.ladder_metrics()) x where x->>'key' = g.metric;
    v_money := (m->>'money')::boolean;
    select coalesce(s.base_currency, 'USD') into v_cur from (select 1) d left join accounting.settings s on s.tenant_id = g.tenant_id;
    fmt := 'FM999,999,999,990';
    insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
    values (g.tenant_id, g.set_by,
      'Behind on your ' || g.year || ' goal: ' || lower(m->>'label'),
      left('You wanted ' || to_char(g.yearly_target, fmt) || case when v_money then ' ' || coalesce(v_cur, '') else '' end
        || ' this year. By today you should have ' || to_char((p->>'expected')::numeric, fmt)
        || ' and you have ' || to_char((p->>'actual')::numeric, fmt) || ' (' || (p->>'pace_pct') || '% of the pace).'
        || coalesce(E'\nAt this pace the year ends at ' || to_char((p->>'projected')::numeric, fmt) || '.', '')
        || coalesce(E'\nTo still get there: ' || to_char((p->>'need_per_week')::numeric, fmt) || ' a week for the rest of the year.', ''), 2000),
      '/dashboard/analytics/ceo#goal-ladder', 'ladder:' || g.id || ':' || to_char(current_date, 'IYYY-IW'), 'insights')
    on conflict do nothing;
    if found then n := n + 1; end if;
  end loop;
  return n;
end $$;

revoke all on function analytics.ladder_metrics(), analytics.ladder_daily(uuid, text, date, date), analytics.ladder_months(uuid, text, int),
  analytics.ladder_shape(uuid, text, int, text), analytics.ladder_targets(numeric, jsonb),
  analytics.ladder_pace(uuid, text, int, numeric, jsonb), analytics.ladder_weeks(uuid, text, int, numeric, jsonb),
  analytics.ladder_tick() from public, anon, authenticated;
revoke all on function analytics.ladder_view(uuid), analytics.ladder_set(uuid, text, int, numeric, text),
  analytics.ladder_remove(uuid, uuid) from public, anon;
grant execute on function analytics.ladder_view(uuid), analytics.ladder_set(uuid, text, int, numeric, text),
  analytics.ladder_remove(uuid, uuid) to authenticated;

select cron.schedule('goal-ladder-daily', '30 6 * * *', 'select analytics.ladder_tick()')
 where not exists (select 1 from cron.job where jobname = 'goal-ladder-daily');
