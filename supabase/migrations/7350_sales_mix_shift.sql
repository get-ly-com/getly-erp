-- 7350 Sales Mix Shift.
--
-- Is the business selling more of its low-margin items and less of its high-margin ones (or the other way round), and
-- what does that shift do to the blended gross margin? Margin Map (5342) shows profit per branch and per customer, and
-- the Seasonality Index (6750) shows category sales by month; neither says whether the mix of items sold is drifting.
--
--   Sales     invoice line items with an item_id on invoices that are sent, partly paid or paid, quantity x unit price
--             (before tax) x the invoice exchange rate: the same reading as the Seasonality Index (6750).
--   Cost      the item's average cost, else its last purchase price (procure._purchase_prices, 5330): the same rule as
--             the 60-Second Quote margins (5352). Today's cost is used for both periods, so a price change on its own
--             shows up as a rate effect, not a mix effect. Lines whose item has no cost are left out and reported as
--             "not costed".
--   Periods   the last 90 days against the 90 days before them.
--   Bands     each item's margin over both periods together: high = 5+ points above the company's blended margin,
--             low = 5+ points below, otherwise middle.
--   Effect    blended margin now - before = mix effect + rate effect, where
--               mix  = sum over items of (share now - share before) x margin before (new items use their margin now)
--               rate = sum over items of share now x (margin now - margin before)
--             Mix effect in money = mix points x costed sales now.
--   Flag      both periods have 5+ costed items and costed sales, and the mix effect is 1 point or more either way.
-- Rules only, no AI. Read only: no new tables, never changes items, customers or invoices.
-- Owners, admins and accountants (analytics.ceo_role).

-- One row per item per period (now / before), base currency
create or replace function analytics.smx7350_lines(p_tenant uuid, p_today date default current_date)
returns table (item_id uuid, item_name text, period text, qty numeric, sales numeric, unit_cost numeric)
language sql stable security definer set search_path to '' as $$
  with l as (
    select it.id, it.name, nullif(it.avg_cost, 0) avg_cost,
           case when i.invoice_date > p_today - 90 then 'now' else 'before' end per,
           q.qty, round(q.qty * q.price * coalesce(nullif(i.exchange_rate, 0), 1), 2) amt
      from accounting.invoices i
      cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
      cross join lateral (select case when (x->>'quantity') ~ '^-?[0-9]+(\.[0-9]+)?$' then (x->>'quantity')::numeric else 0 end qty,
                                 case when (x->>'unit_price') ~ '^-?[0-9]+(\.[0-9]+)?$' then (x->>'unit_price')::numeric else 0 end price) q
      join inventory.items it on it.tenant_id = p_tenant and (x->>'item_id') ~ '^[0-9a-fA-F-]{36}$' and it.id = (x->>'item_id')::uuid
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and i.invoice_date > p_today - 180 and i.invoice_date <= p_today
  ), lp as (
    select distinct on (pp.item_id) pp.item_id, pp.unit_price
      from procure._purchase_prices(p_tenant) pp
     where pp.item_id in (select id from l where avg_cost is null)
     order by pp.item_id, pp.bought_on desc
  )
  select l.id, l.name, l.per, sum(l.qty), sum(l.amt), max(coalesce(l.avg_cost, lp.unit_price))
    from l left join lp on lp.item_id = l.id
   group by l.id, l.name, l.per
$$;

-- The whole answer for one company. No role check: callers are smx7350_sales_mix (checks) and the daily job.
create or replace function analytics.smx7350_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_rows jsonb; v_t record; v_bands jsonb; v_movers jsonb; v_status text; v_sentence text;
begin
  select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) into v_rows from analytics.smx7350_lines(p_tenant, p_today) x;

  drop table if exists pg_temp.smx7350_i;
  create temp table smx7350_i (item_id uuid, name text, s_now numeric, s_bef numeric, c_now numeric, c_bef numeric,
    m_now numeric, m_bef numeric, sh_now numeric, sh_bef numeric, m_all numeric, band text) on commit drop;

  insert into pg_temp.smx7350_i (item_id, name, s_now, s_bef, c_now, c_bef)
  select r.item_id, max(r.item_name),
         coalesce(sum(r.sales) filter (where r.period = 'now'), 0), coalesce(sum(r.sales) filter (where r.period = 'before'), 0),
         coalesce(sum(r.qty * r.unit_cost) filter (where r.period = 'now'), 0), coalesce(sum(r.qty * r.unit_cost) filter (where r.period = 'before'), 0)
    from jsonb_to_recordset(v_rows) as r(item_id uuid, item_name text, period text, qty numeric, sales numeric, unit_cost numeric)
   where r.unit_cost is not null
   group by r.item_id;
  delete from pg_temp.smx7350_i where s_now <= 0 and s_bef <= 0;

  select coalesce(sum(s_now) filter (where s_now > 0), 0) sn, coalesce(sum(s_bef) filter (where s_bef > 0), 0) sb,
         coalesce(sum(c_now) filter (where s_now > 0), 0) cn, coalesce(sum(c_bef) filter (where s_bef > 0), 0) cb,
         count(*) filter (where s_now > 0) n_now, count(*) filter (where s_bef > 0) n_bef
    into v_t from pg_temp.smx7350_i;

  update pg_temp.smx7350_i set
    m_now = case when s_now > 0 then (s_now - c_now) / s_now end,
    m_bef = case when s_bef > 0 then (s_bef - c_bef) / s_bef end,
    sh_now = case when s_now > 0 and v_t.sn > 0 then s_now / v_t.sn else 0 end,
    sh_bef = case when s_bef > 0 and v_t.sb > 0 then s_bef / v_t.sb else 0 end,
    m_all = case when greatest(s_now, 0) + greatest(s_bef, 0) > 0 then
      (greatest(s_now, 0) + greatest(s_bef, 0) - case when s_now > 0 then c_now else 0 end - case when s_bef > 0 then c_bef else 0 end)
      / (greatest(s_now, 0) + greatest(s_bef, 0)) end;

  -- blended margin over both periods sets the band lines
  update pg_temp.smx7350_i set band = case
    when m_all >= ((v_t.sn + v_t.sb - v_t.cn - v_t.cb) / nullif(v_t.sn + v_t.sb, 0)) + 0.05 then 'high'
    when m_all <= ((v_t.sn + v_t.sb - v_t.cn - v_t.cb) / nullif(v_t.sn + v_t.sb, 0)) - 0.05 then 'low'
    else 'middle' end;

  declare
    v_mnow numeric := case when v_t.sn > 0 then (v_t.sn - v_t.cn) / v_t.sn end;
    v_mbef numeric := case when v_t.sb > 0 then (v_t.sb - v_t.cb) / v_t.sb end;
    v_mix numeric; v_rate numeric; v_uncosted numeric; v_total numeric;
  begin
    select sum((sh_now - sh_bef) * coalesce(m_bef, m_now, 0)),
           sum(sh_now * coalesce(m_now - m_bef, 0))
      into v_mix, v_rate from pg_temp.smx7350_i;

    select coalesce(sum(r.sales) filter (where r.unit_cost is null), 0), coalesce(sum(r.sales), 0) into v_uncosted, v_total
      from jsonb_to_recordset(v_rows) as r(period text, sales numeric, unit_cost numeric) where r.period = 'now';

    select coalesce(jsonb_agg(jsonb_build_object('band', b.band,
             'share_before', round(100 * coalesce(sum_b, 0), 1), 'share_now', round(100 * coalesce(sum_n, 0), 1),
             'margin_pct', round(100 * b.m, 1), 'items', b.n) order by array_position(array['high', 'middle', 'low'], b.band)), '[]'::jsonb)
      into v_bands
      from (select band, sum(sh_bef) sum_b, sum(sh_now) sum_n,
                   (sum(greatest(s_now, 0) + greatest(s_bef, 0)) - sum(case when s_now > 0 then c_now else 0 end + case when s_bef > 0 then c_bef else 0 end))
                     / nullif(sum(greatest(s_now, 0) + greatest(s_bef, 0)), 0) m,
                   count(*) n
              from pg_temp.smx7350_i group by band) b;

    select coalesce(jsonb_agg(jsonb_build_object('item', name, 'band', band,
             'share_before', round(100 * sh_bef, 1), 'share_now', round(100 * sh_now, 1),
             'margin_pct', round(100 * m_all, 1),
             'sales_before', round(greatest(s_bef, 0), 2), 'sales_now', round(greatest(s_now, 0), 2),
             'effect_pts', round(100 * (sh_now - sh_bef) * coalesce(m_bef, m_now, 0), 2)) order by abs(sh_now - sh_bef) desc), '[]'::jsonb)
      into v_movers
      from (select * from pg_temp.smx7350_i where abs(sh_now - sh_bef) >= 0.005 order by abs(sh_now - sh_bef) desc limit 8) mv;

    v_status := case
      when v_t.n_now < 5 or v_t.n_bef < 5 or v_t.sn <= 0 or v_t.sb <= 0 then 'not_enough'
      when v_mix <= -0.01 then 'worse'
      when v_mix >= 0.01 then 'better'
      else 'steady' end;

    v_sentence := case v_status
      when 'not_enough' then 'Not enough costed sales yet: both of the last two 90-day periods need sales of at least 5 items that have a cost.'
      when 'steady' then format('Your sales mix is steady: the shift between items moved the margin by %s points (blended margin %s%% now, %s%% before).',
        to_char(round(100 * v_mix, 1), 'FM990.0'), round(100 * v_mnow, 1), round(100 * v_mbef, 1))
      else format('Selling %s low-margin and %s high-margin items %s the blended margin by %s points (about %s %s over the last 90 days). Margin is %s%% now, %s%% before.',
        case when v_status = 'worse' then 'more' else 'fewer' end,
        case when v_status = 'worse' then 'fewer' else 'more' end,
        case when v_status = 'worse' then 'cut' else 'raised' end,
        to_char(abs(round(100 * v_mix, 1)), 'FM990.0'),
        to_char(abs(round(v_mix * v_t.sn)), 'FM999,999,999,990'), v_cur,
        round(100 * v_mnow, 1), round(100 * v_mbef, 1)) end;

    return jsonb_build_object(
      'currency', v_cur, 'today', p_today, 'status', v_status,
      'now_from', p_today - 89, 'before_from', p_today - 179, 'before_to', p_today - 90,
      'sales_now', round(v_t.sn, 2), 'sales_before', round(v_t.sb, 2),
      'margin_now_pct', round(100 * v_mnow, 1), 'margin_before_pct', round(100 * v_mbef, 1),
      'mix_effect_pts', round(100 * coalesce(v_mix, 0), 2), 'rate_effect_pts', round(100 * coalesce(v_rate, 0), 2),
      'mix_effect_money', round(coalesce(v_mix, 0) * v_t.sn, 2),
      'items_now', v_t.n_now, 'items_before', v_t.n_bef,
      'not_costed_pct', case when v_total > 0 then round(100 * v_uncosted / v_total, 1) end,
      'bands', v_bands, 'movers', v_movers, 'sentence', v_sentence);
  end;
end $$;

-- What the card calls
create or replace function analytics.smx7350_sales_mix(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.smx7350_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month when the mix is costing margin.
create or replace function analytics.smx7350_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.invoices i where i.tenant_id = m.tenant_id and i.invoice_date >= current_date - 90)
  loop
    begin
      g := analytics.smx7350_build(t.tenant_id, current_date);
      if g->>'status' = 'worse' then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Your sales mix is shifting to low-margin items', g->>'sentence',
               '/dashboard/analytics/margin-map#sales-mix', 'smx7350:worse:' || v_key, 'insights'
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

revoke all on function analytics.smx7350_lines(uuid, date), analytics.smx7350_build(uuid, date),
  analytics.smx7350_notify_all() from public, anon, authenticated;
revoke all on function analytics.smx7350_sales_mix(uuid) from public, anon;
grant execute on function analytics.smx7350_sales_mix(uuid) to authenticated;

select cron.schedule('sales-mix-shift-daily', '15 15 * * *', 'select analytics.smx7350_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'sales-mix-shift-daily');
