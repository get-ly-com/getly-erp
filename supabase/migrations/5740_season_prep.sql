-- 5740 Season prep planner.
--
-- Smart Reorder (5341 / planning.seasonal_buys) works item by item and by month. This looks at the whole business by week:
-- which weeks sold far more than usual a year ago, and what has to be ready six weeks before the same weeks come round again.
--
--   Peak week   a week of last year (the 52 weeks ending last Sunday, each moved forward 364 days so weekdays line up) whose
--               sales were at least 1.5 times the company's usual week (median of weeks that had sales) and that had at
--               least 3 sales invoices. Neighbouring peak weeks make one window. Needs 30 selling weeks and a year of history.
--   Prep        opens 6 weeks before the window starts this year.
--   Stock       the 15 best sellers of last year's window (invoice lines with an item). Quantity = last year's quantity x the
--               growth of the last 12 weeks against the same 12 weeks a year ago (kept between 0.5 and 2) + safety stock,
--               minus what is left of today's stock and open orders after normal sales until the window starts. Stock position,
--               lead time, supplier, unit cost, pack size and minimum order come from procure.item_plan, the same plan Smart
--               Reorder uses. Orders are drafted from /dashboard/inventory/smart-reorder (unchanged).
--   Staff       hours on the rota (hr.rota_shifts) per week in last year's window, grown the same way. With no rota last year,
--               the usual weekly hours (last 8 weeks) times the sales lift of the window (kept at 3 times at most). Extra hours
--               are priced from the last 3 approved pay runs (weekly payroll cost / usual weekly hours), when both exist.
--   Cash        extra cash = stock cost + extra staff cost. Compared with the lowest cash in the next 13 weeks above the
--               minimum cash, from accounting.cash_forecast_13w_detail (1646), the forecast Cash weather (5430) is built on.
-- Rules only, no AI. Read only: no new tables. Owners, admins and accountants (analytics.ceo_role).

-- Windows of peak weeks (this year's dates). No rows when there is not enough history or no clear peak.
create or replace function analytics.sp_windows(p_tenant uuid, p_today date default current_date)
returns table (start_last date, end_last date, start_this date, end_this date, weeks int, avg_rev numeric, baseline numeric)
language sql stable security definer set search_path to '' as $$
  with m as (select date_trunc('week', p_today)::date mon),
  wk as (
    select g.w, (m.mon - 364 + 7 * g.w) ws,
           coalesce(sum(coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate)), 0) rev, count(i.id)::int n
      from m cross join generate_series(0, 51) g(w)
      left join accounting.invoices i
        on i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and i.invoice_date >= m.mon - 364 + 7 * g.w and i.invoice_date < m.mon - 364 + 7 * g.w + 7
     group by g.w, m.mon
  ),
  b as (select (percentile_cont(0.5) within group (order by rev))::numeric base, count(*) active from wk where rev > 0),
  ok as (
    select b.base, b.active from b
     where b.active >= 30 and b.base > 0
       and exists (select 1 from accounting.invoices i where i.tenant_id = p_tenant and i.invoice_date <= (select mon from m) - 364 + 6)
  ),
  pk as (
    select wk.w, wk.ws, wk.rev, ok.base,
           wk.w - row_number() over (order by wk.w) grp
      from wk, ok where wk.rev >= 1.5 * ok.base and wk.n >= 3
  )
  select min(ws), max(ws) + 6, min(ws) + 364, max(ws) + 6 + 364, count(*)::int, round(avg(rev), 2), round(max(base), 2)
    from pk group by grp order by min(ws)
$$;

-- The whole answer for one company. No role check: callers are season_prep (checks) and the daily job.
create or replace function analytics.sp_build(p_tenant uuid, p_today date default current_date, p_with_cash boolean default true)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  w record; v_cur text; v_mon date := date_trunc('week', p_today)::date;
  v_prep date; v_status text; v_days_prep int; v_days_start int;
  v_rev_now numeric; v_rev_then numeric; v_g numeric;
  s record; j jsonb; v_pos numeric; v_pre numeric; v_need numeric; v_gap int; v_pack int; v_min int; v_qty int; v_cost numeric;
  v_items jsonb := '[]'::jsonb; v_covered int := 0; v_stock numeric := 0; v_first date; v_ob date;
  v_base_h numeric; v_last_h numeric; v_peak_h numeric; v_lift numeric; v_src text; v_extra_w numeric; v_extra_h numeric;
  v_week_cost numeric; v_rate numeric; v_staff_cost numeric; v_staff jsonb;
  v_extra numeric; v_fc jsonb; v_min_cash numeric; v_low numeric; v_cash jsonb := null; v_sentence text; v_list jsonb := '[]'::jsonb;
  v_more jsonb;
begin
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  select * into w from analytics.sp_windows(p_tenant, p_today) where end_this >= p_today order by start_this limit 1;
  if not found then
    return jsonb_build_object('status', 'none', 'currency', v_cur, 'today', p_today,
      'sentence', 'No clear busy season found in last year''s sales yet.');
  end if;

  v_prep := w.start_this - 42;
  v_days_prep := v_prep - p_today;
  v_days_start := w.start_this - p_today;
  v_status := case when p_today >= w.start_this then 'in_season' when p_today >= v_prep then 'prep_open' else 'later' end;

  select coalesce(jsonb_agg(jsonb_build_object('start', x.start_this, 'end', x.end_this, 'weeks', x.weeks,
           'lift', round(x.avg_rev / x.baseline, 1)) order by x.start_this), '[]'::jsonb) into v_more
    from analytics.sp_windows(p_tenant, p_today) x where x.start_this > w.start_this;

  if v_status = 'later' and v_days_prep > 14 then
    return jsonb_build_object('status', 'later', 'currency', v_cur, 'today', p_today, 'prep_start', v_prep, 'days_to_prep', v_days_prep,
      'window', jsonb_build_object('start', w.start_this, 'end', w.end_this, 'weeks', w.weeks, 'last_start', w.start_last, 'last_end', w.end_last,
                                   'lift', round(w.avg_rev / w.baseline, 1)),
      'more_windows', v_more,
      'sentence', format('Your next busy stretch starts about %s (%s week%s, %sx a normal week last year). Prep opens on %s.',
        to_char(w.start_this, 'FMDD Mon'), w.weeks, case when w.weeks = 1 then '' else 's' end, round(w.avg_rev / w.baseline, 1), to_char(v_prep, 'FMDD Mon')));
  end if;

  -- growth: last 12 complete weeks against the same 12 weeks a year before
  select coalesce(sum(coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate)) filter (where i.invoice_date >= v_mon - 84 and i.invoice_date < v_mon), 0),
         coalesce(sum(coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate)) filter (where i.invoice_date >= v_mon - 364 - 84 and i.invoice_date < v_mon - 364), 0)
    into v_rev_now, v_rev_then
    from accounting.invoices i
   where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.invoice_date >= v_mon - 364 - 84 and i.invoice_date < v_mon;
  v_g := case when v_rev_then > 0 then least(2, greatest(0.5, v_rev_now / v_rev_then)) else 1 end;

  -- stock: best sellers of last year's window against what is left of today's stock
  for s in
    select (l->>'item_id')::uuid item_id, sum((l->>'quantity')::numeric) q,
           coalesce(sum((l->>'quantity')::numeric) filter (where i.invoice_date >= p_today - 56 and i.invoice_date < p_today), 0) recent
      from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) l
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and i.invoice_date between w.start_last and w.end_last
       and l->>'item_id' ~ '^[0-9a-fA-F-]{36}$' and (l->>'quantity') ~ '^-?[0-9.]+$'
     group by 1 having sum((l->>'quantity')::numeric) > 0
     order by 2 desc limit 15
  loop
    j := procure.item_plan(p_tenant, s.item_id);
    continue when j is null;
    v_pos := coalesce((j->>'position')::numeric, 0);
    v_pre := s.recent / 56 * greatest(v_days_start, 0);
    v_need := s.q * v_g + coalesce((j->>'safety_stock')::numeric, 0);
    v_gap := ceil(v_need - greatest(v_pos - v_pre, 0))::int;
    if v_gap <= 0 then v_covered := v_covered + 1; continue; end if;
    v_pack := greatest(coalesce((j->>'pack_size')::int, 1), 1);
    v_min := coalesce((j->>'min_order_qty')::int, 0);
    v_qty := (ceil(greatest(v_gap, v_min)::numeric / v_pack) * v_pack)::int;
    v_cost := round(v_qty * coalesce((j->>'unit_cost')::numeric, 0), 2);
    v_ob := greatest(p_today, w.start_this - coalesce((j->>'lead_days')::int, 14));
    v_stock := v_stock + v_cost;
    v_first := least(coalesce(v_first, v_ob), v_ob);
    v_items := v_items || jsonb_build_object('item_id', s.item_id, 'sku', j->>'sku', 'name', j->>'name',
      'last_peak_qty', round(s.q, 1), 'expected_qty', round(s.q * v_g, 1), 'stock_position', round(v_pos, 1),
      'sold_before', round(v_pre, 1), 'safety', coalesce((j->>'safety_stock')::numeric, 0), 'order_qty', v_qty,
      'unit_cost', coalesce((j->>'unit_cost')::numeric, 0), 'cost', v_cost, 'vendor', j->>'vendor',
      'lead_days', coalesce((j->>'lead_days')::int, 14), 'order_by', v_ob);
  end loop;
  select coalesce(jsonb_agg(x order by (x->>'order_by'), (x->>'cost')::numeric desc), '[]'::jsonb) into v_items
    from jsonb_array_elements(v_items) x;

  -- staff: rota hours
  select coalesce(sum(r.hours) filter (where r.shift_date >= p_today - 56 and r.shift_date < p_today), 0) / 8,
         coalesce(sum(r.hours) filter (where r.shift_date between w.start_last and w.end_last), 0) / w.weeks
    into v_base_h, v_last_h
    from hr.rota_shifts r where r.tenant_id = p_tenant and r.shift_date >= least(p_today - 56, w.start_last) and r.shift_date <= greatest(p_today, w.end_last);
  v_lift := w.avg_rev / w.baseline;
  if v_last_h > 0 then v_peak_h := v_last_h * v_g; v_src := 'rota';
  elsif v_base_h > 0 then v_peak_h := v_base_h * least(v_lift, 3) * v_g; v_src := 'sales_lift';
  end if;
  if v_peak_h is not null then
    v_extra_w := greatest(round(v_peak_h - v_base_h, 1), 0);
    v_extra_h := round(v_extra_w * w.weeks, 1);
    select avg((coalesce(r.gross, 0) + coalesce(r.employer_costs, 0)) / greatest(r.period_end - r.period_start + 1, 1) * 7) into v_week_cost
      from (select * from hr.pay_runs where tenant_id = p_tenant and status in ('approved', 'paid') and period_start is not null and period_end is not null
             order by coalesce(paid_on, pay_date, period_end) desc limit 3) r;
    v_rate := case when v_week_cost > 0 and v_base_h > 0 then round(v_week_cost / v_base_h, 2) end;
    v_staff_cost := case when v_rate is not null then round(v_extra_h * v_rate, 2) end;
    v_staff := jsonb_build_object('source', v_src, 'usual_hours_week', round(v_base_h, 1), 'peak_hours_week', round(v_peak_h, 1),
      'extra_hours_week', v_extra_w, 'extra_hours', v_extra_h, 'hourly_cost', v_rate, 'extra_cost', v_staff_cost);
  end if;

  -- cash
  v_extra := v_stock + coalesce(v_staff_cost, 0);
  if p_with_cash then
    begin
      v_fc := accounting.cash_forecast_13w_detail(p_tenant);
      v_min_cash := greatest(coalesce((v_fc->>'min_cash')::numeric, 0), 0);
      select min((x->>'low')::numeric) into v_low from jsonb_array_elements(coalesce(v_fc->'weeks', '[]'::jsonb)) x;
      if v_low is not null then
        v_cash := jsonb_build_object('lowest_cash', round(v_low, 2), 'minimum_cash', v_min_cash,
          'headroom', round(v_low - v_min_cash, 2), 'covered', (v_low - v_min_cash) >= v_extra,
          'short_by', round(greatest(v_extra - (v_low - v_min_cash), 0), 2));
      end if;
    exception when others then v_cash := null; -- no access or no forecast: the card then simply leaves the line out
    end;
  end if;

  -- checklist
  if jsonb_array_length(v_items) > 0 then
    v_list := v_list || jsonb_build_object('kind', 'stock', 'due', v_first,
      'title', format('Order %s item%s for %s', jsonb_array_length(v_items), case when jsonb_array_length(v_items) = 1 then '' else 's' end, to_char(v_stock, 'FM999,999,999,990') || ' ' || v_cur),
      'detail', format('First order by %s. Based on what sold in the same weeks last year, grown by %s%%.', to_char(v_first, 'FMDD Mon'), round((v_g - 1) * 100)),
      'link', '/dashboard/inventory/smart-reorder');
  end if;
  if v_staff is not null and v_extra_h > 0 then
    v_list := v_list || jsonb_build_object('kind', 'staff', 'due', w.start_this - 14,
      'title', format('Plan about %s extra staff hours', to_char(v_extra_h, 'FM999,999,990')),
      'detail', format('About %s more hours a week for %s week%s. Publish the rota by %s.', v_extra_w, w.weeks, case when w.weeks = 1 then '' else 's' end, to_char(w.start_this - 14, 'FMDD Mon')),
      'link', '/dashboard/hr/rota');
  end if;
  if v_extra > 0 then
    v_list := v_list || jsonb_build_object('kind', 'cash', 'due', coalesce(v_first, v_prep),
      'title', format('Set aside %s extra cash', to_char(v_extra, 'FM999,999,999,990') || ' ' || v_cur),
      'detail', case when v_cash is null then 'Stock plus extra staff cost.'
                     when (v_cash->>'covered')::boolean then 'Your forecast keeps cash above your minimum even after this.'
                     else format('Your forecast is short by %s once this is spent. Plan financing or move payments.', to_char((v_cash->>'short_by')::numeric, 'FM999,999,999,990') || ' ' || v_cur) end,
      'link', '/dashboard/analytics/forecast');
  end if;

  v_sentence := case v_status
    when 'in_season' then format('Your busy stretch is on (%s to %s).', to_char(w.start_this, 'FMDD Mon'), to_char(w.end_this, 'FMDD Mon'))
    else format('Your busy stretch starts %s (%s week%s, %sx a normal week last year).', to_char(w.start_this, 'FMDD Mon'), w.weeks,
                case when w.weeks = 1 then '' else 's' end, round(v_lift, 1)) end
    || case when v_extra > 0 then format(' To be ready: %s extra cash, %s item%s to order%s.',
         to_char(v_extra, 'FM999,999,999,990') || ' ' || v_cur, jsonb_array_length(v_items), case when jsonb_array_length(v_items) = 1 then '' else 's' end,
         case when v_extra_h > 0 then ', about ' || to_char(v_extra_h, 'FM999,999,990') || ' extra staff hours' else '' end)
        else ' Nothing extra is needed: stock and staffing already cover it.' end;

  return jsonb_build_object('status', v_status, 'currency', v_cur, 'today', p_today, 'prep_start', v_prep, 'days_to_prep', v_days_prep,
    'window', jsonb_build_object('start', w.start_this, 'end', w.end_this, 'weeks', w.weeks, 'last_start', w.start_last, 'last_end', w.end_last,
                                 'lift', round(v_lift, 1)),
    'growth_pct', round((v_g - 1) * 100), 'more_windows', v_more,
    'items', v_items, 'items_covered', v_covered, 'stock_cost', round(v_stock, 2),
    'staff', v_staff, 'extra_cash', round(v_extra, 2), 'cash', v_cash, 'checklist', v_list, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.season_prep(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.sp_build(p_tenant, current_date, true);
end $$;

-- Daily: tell the owners once per season when the six-week prep window opens.
create or replace function analytics.season_prep_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0;
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from accounting.invoices i where i.tenant_id = m2.tenant_id and i.invoice_date >= current_date - 30)
       and exists (select 1 from accounting.invoices i where i.tenant_id = m2.tenant_id and i.invoice_date <= current_date - 300)
  loop
    begin
      g := analytics.sp_build(t.tenant_id, current_date, false);
      if g->>'status' = 'prep_open' then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Get ready for your busy season on ' || to_char((g#>>'{window,start}')::date, 'FMDD Mon'), g->>'sentence',
               '/dashboard/today#season-prep', 'seasonprep:' || (g#>>'{window,start}'), 'insights'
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

revoke all on function analytics.sp_windows(uuid, date), analytics.sp_build(uuid, date, boolean),
  analytics.season_prep_notify_all() from public, anon, authenticated;
revoke all on function analytics.season_prep(uuid) from public, anon;
grant execute on function analytics.season_prep(uuid) to authenticated;

select cron.schedule('season-prep-daily', '40 6 * * *', 'select analytics.season_prep_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'season-prep-daily');
