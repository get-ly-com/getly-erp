-- 5430 Cash weather: the next 13 weeks of cash as weather, the first day cash runs short,
-- and three moves, each run through the forecast to show what it really changes.
-- Rules only. Reads accounting.cash_forecast_13w_detail (1646), which stays unchanged.
--
--   storm  = the week's lowest point is below zero
--   rain   = below the company's minimum cash (Finance settings)
--   cloud  = above the line, but with less than one average week of spending as a cushion
--   sun    = everything else
--
-- Moves (each simulated on the daily cash path, never guessed):
--   collect  overdue invoices that the forecast expects after today are collected today
--   on_time  customers who usually pay late pay on the due date for invoices not yet due
--   delay    bills not yet due that fall before the lowest day are paid on the day cash is back above
--            the line (only offered when it comes back inside the 13 weeks)

-- Lowest point and first day under the line for a list of {on, amount} moves from an opening balance.
create or replace function analytics.cash_weather_path(p_open numeric, p_items jsonb, p_line numeric)
returns jsonb language sql immutable set search_path to '' as $$
  with d as (
    select (x->>'on')::date on_date, sum((x->>'amount')::numeric) net
      from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) x group by 1),
  b as (select on_date, p_open + sum(net) over (order by on_date) bal from d)
  select jsonb_build_object(
    'low', round(least(p_open, coalesce((select min(bal) from b), p_open)), 2),
    'low_on', case when coalesce((select min(bal) from b), p_open) >= p_open then null
                   else (select on_date from b order by bal, on_date limit 1) end,
    'recover_on', (select min(b2.on_date) from b b2
                    where b2.on_date > (select on_date from b order by bal, on_date limit 1) and b2.bal >= p_line
                      and coalesce((select min(bal) from b), p_open) < p_line),
    'first_short', case when p_open < p_line then null else (select min(on_date) from b where bal < p_line) end,
    'short_now', p_open < p_line)
$$;

create or replace function analytics.cash_weather(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  fc jsonb; cur text; v_open numeric; v_min numeric; v_line numeric; v_spend numeric;
  v_items jsonb; base jsonb; v_low_on date; v_back date; v_weeks jsonb; v_moves jsonb := '[]'::jsonb;
  m_items jsonb; m_amt numeric; m_n int; sim jsonb; all_items jsonb; all_sim jsonb;
begin
  if analytics.ceo_role(p_tenant) is null then
    raise exception 'Only the owner, an admin or the accountant can see cash weather' using errcode = '42501';
  end if;

  fc := accounting.cash_forecast_13w_detail(p_tenant);
  cur := fc->>'currency';
  v_open := (fc->>'opening_cash')::numeric;
  v_min := greatest(coalesce((fc->>'min_cash')::numeric, 0), 0);
  v_line := v_min;
  v_items := coalesce(fc->'items', '[]'::jsonb);
  select coalesce(-sum((x->>'amount')::numeric) / 13, 0) into v_spend
    from jsonb_array_elements(v_items) x where (x->>'amount')::numeric < 0;

  base := analytics.cash_weather_path(v_open, v_items, v_line);
  v_low_on := (base->>'low_on')::date;
  v_back := (base->>'recover_on')::date;

  select jsonb_agg(w || jsonb_build_object('weather',
           case when (w->>'low')::numeric < 0 then 'storm'
                when v_min > 0 and (w->>'low')::numeric < v_min then 'rain'
                when (w->>'low')::numeric < v_line + v_spend then 'cloud'
                else 'sun' end) order by (w->>'week')::int)
    into v_weeks
    from jsonb_array_elements(coalesce(fc->'weeks', '[]'::jsonb)) w;

  -- 1. collect overdue invoices today
  select coalesce(jsonb_agg(case when i.id is not null and i.due_date < current_date and (x->>'on')::date > current_date
                                 then x || jsonb_build_object('on', current_date) else x end), '[]'::jsonb),
         coalesce(sum((x->>'amount')::numeric) filter (where i.id is not null and i.due_date < current_date and (x->>'on')::date > current_date), 0),
         count(*) filter (where i.id is not null and i.due_date < current_date and (x->>'on')::date > current_date)
    into m_items, m_amt, m_n
    from jsonb_array_elements(v_items) x
    left join accounting.invoices i on x->>'kind' = 'invoice' and i.tenant_id = p_tenant and i.id::text = x->>'ref';
  if m_n > 0 then
    sim := analytics.cash_weather_path(v_open, m_items, v_line);
    v_moves := v_moves || jsonb_build_object('kind', 'collect', 'count', m_n, 'amount', round(m_amt, 2), 'result', sim,
      'title', 'Collect ' || m_n || case when m_n = 1 then ' overdue invoice' else ' overdue invoices' end || ' now',
      'detail', 'The forecast expects ' || to_char(m_amt, 'FM999G999G990D00') || ' ' || cur
        || ' of overdue money to arrive later, going by how late these customers usually pay. Chasing it today brings it forward.',
      'link', '/dashboard/accounting/invoices');
  end if;

  -- 2. late payers pay on the due date
  select coalesce(jsonb_agg(case when i.id is not null and i.due_date >= current_date and (x->>'on')::date > i.due_date
                                 then x || jsonb_build_object('on', i.due_date) else x end), '[]'::jsonb),
         coalesce(sum((x->>'amount')::numeric) filter (where i.id is not null and i.due_date >= current_date and (x->>'on')::date > i.due_date), 0),
         count(*) filter (where i.id is not null and i.due_date >= current_date and (x->>'on')::date > i.due_date)
    into m_items, m_amt, m_n
    from jsonb_array_elements(v_items) x
    left join accounting.invoices i on x->>'kind' = 'invoice' and i.tenant_id = p_tenant and i.id::text = x->>'ref';
  if m_n > 0 then
    sim := analytics.cash_weather_path(v_open, m_items, v_line);
    v_moves := v_moves || jsonb_build_object('kind', 'on_time', 'count', m_n, 'amount', round(m_amt, 2), 'result', sim,
      'title', 'Get ' || m_n || case when m_n = 1 then ' invoice' else ' invoices' end || ' paid on the due date',
      'detail', 'These customers usually pay late, so the forecast pushes ' || to_char(m_amt, 'FM999G999G990D00') || ' ' || cur
        || ' past the due date. A reminder before the due date, or a small early-payment discount, brings it back.',
      'link', '/dashboard/accounting/invoices');
  end if;

  -- 3. bills not yet due that fall before the lowest day are paid on the day cash is back above the line
  if v_low_on is not null and v_back is not null and v_low_on > current_date then
    select coalesce(jsonb_agg(case when x->>'kind' = 'bill' and (x->>'on')::date > current_date and (x->>'on')::date <= v_low_on
                                   then x || jsonb_build_object('on', v_back) else x end), '[]'::jsonb),
           coalesce(-sum((x->>'amount')::numeric) filter (where x->>'kind' = 'bill' and (x->>'on')::date > current_date and (x->>'on')::date <= v_low_on), 0),
           count(*) filter (where x->>'kind' = 'bill' and (x->>'on')::date > current_date and (x->>'on')::date <= v_low_on)
      into m_items, m_amt, m_n
      from jsonb_array_elements(v_items) x;
    if m_n > 0 then
      sim := analytics.cash_weather_path(v_open, m_items, v_line);
      v_moves := v_moves || jsonb_build_object('kind', 'delay', 'count', m_n, 'amount', round(m_amt, 2), 'result', sim,
        'title', 'Pay ' || m_n || case when m_n = 1 then ' bill' else ' bills' end || ' on ' || to_char(v_back, 'FMDD Mon') || ' instead',
        'detail', to_char(m_amt, 'FM999G999G990D00') || ' ' || cur || ' of bills fall due before your lowest day, '
          || to_char(v_low_on, 'FMDD Mon') || '. Cash is back above the line on ' || to_char(v_back, 'FMDD Mon')
          || ', so agree that date with these suppliers now.',
        'link', '/dashboard/accounting/bills');
    end if;
  end if;

  -- best first: highest new low point
  select coalesce(jsonb_agg(m || jsonb_build_object('gain', round((m->'result'->>'low')::numeric - (base->>'low')::numeric, 2))
                            order by (m->'result'->>'low')::numeric desc), '[]'::jsonb)
    into v_moves from jsonb_array_elements(v_moves) m
   where (m->'result'->>'low')::numeric > (base->>'low')::numeric;

  -- all three together
  if jsonb_array_length(v_moves) > 1 then
    select jsonb_agg(case
             when x->>'kind' = 'invoice' and i.id is not null and i.due_date < current_date and (x->>'on')::date > current_date
               then x || jsonb_build_object('on', current_date)
             when x->>'kind' = 'invoice' and i.id is not null and i.due_date >= current_date and (x->>'on')::date > i.due_date
               then x || jsonb_build_object('on', i.due_date)
             when x->>'kind' = 'bill' and v_back is not null and v_low_on > current_date
                  and (x->>'on')::date > current_date and (x->>'on')::date <= v_low_on
               then x || jsonb_build_object('on', v_back)
             else x end)
      into all_items
      from jsonb_array_elements(v_items) x
      left join accounting.invoices i on x->>'kind' = 'invoice' and i.tenant_id = p_tenant and i.id::text = x->>'ref';
    all_sim := analytics.cash_weather_path(v_open, all_items, v_line);
  end if;

  return jsonb_build_object(
    'currency', cur, 'start', fc->>'start', 'end', fc->>'end',
    'opening_cash', round(v_open, 2), 'min_cash', round(v_min, 2), 'line', round(v_line, 2),
    'week_spend', round(v_spend, 2), 'base', base, 'weeks', coalesce(v_weeks, '[]'::jsonb),
    'moves', v_moves, 'all_moves', all_sim,
    'gap', round(greatest(v_line - (base->>'low')::numeric, 0), 2),
    'all_gap', case when all_sim is null then null else round(greatest(v_line - (all_sim->>'low')::numeric, 0), 2) end,
    'notes', coalesce(fc->'notes', '[]'::jsonb));
end $$;

revoke all on function analytics.cash_weather_path(numeric, jsonb, numeric) from public, anon;
revoke all on function analytics.cash_weather(uuid) from public, anon;
grant execute on function analytics.cash_weather(uuid) to authenticated;
