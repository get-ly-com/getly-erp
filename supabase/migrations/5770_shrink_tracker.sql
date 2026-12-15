-- 5770 Waste and shrink tracker.
--
-- Stock leaves without a sale in four ways, and each already leaves a trace:
--   * a manual adjustment or a take-out from a lot (inventory.adjust_stock, inventory.consume_lot) - free-text reason, and
--     a 'stock_adjustment' ledger entry whose source is the stock movement
--   * a stock count that found less than the books (inventory.apply_count) - movements with count_id
--   * a transfer closed as lost in transit (inventory.transfer_close_short)
--   * a net-realisable-value write-down (inventory.nrv_writedowns), taken back by inventory.nrv_reversals
-- Nothing added them up by item, cause, place and month, or set them against sales. This does, from the movements and the
-- ledger; no new tables.
--
-- Cause: stock adjustments have no reason code, only free text, so the cause is inferred. Counts, transit losses and
-- write-downs are causes of their own. For a manual adjustment the reason text is matched in this order: expired (expiry,
-- out of date, spoilt), damaged, missing (stolen, lost), defective (faulty, quality, recall), own use (samples, staff,
-- gifts, promotions), correction (error, recount), waste (trimmings, scrap, discarded); an empty reason is 'no reason'.
-- Value is what the books took off stock at the time (movement cost), not today's cost. Stock found again in a count and
-- write-downs reversed are shown as 'recovered', beside the loss and never taken off it; an item is ranked by its loss less
-- what was found of it. Sales are the revenue accounts of the posted
-- ledger (closing entries left out). Supplier returns are not losses (the supplier credits them) and are left out; so are
-- sales, production, deliveries and jobs. Overlap: the leak detector (5332) shows count shortages per staff member over 7
-- to 365 days; this does not change it, and adds manual write-offs, transit and write-downs with a monthly trend. The
-- expiry keeper (5331) lists lots about to expire; this shows what expired stock has already cost and what sits expired.
-- Rules only, no AI. Owners, admins and accountants (analytics.ceo_role). Read only.

-- Cause from the kind of stock movement and its reason text
create or replace function analytics.sh_cause(p_kind text, p_reason text)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_kind in ('count', 'transit', 'writedown') then p_kind
    when nullif(btrim(coalesce(p_reason, '')), '') is null then 'no_reason'
    when p_reason ~* '(expir|out of date|past (its )?date|best.?before|use.?by|stale|rott|spoil|mou?ld|gone off|went off)' then 'expired'
    when p_reason ~* '(damag|broke|smash|crack|dent|leak|spill|dropped|crush|torn|burst|water)' then 'damaged'
    when p_reason ~* '(stol|theft|thief|missing|lost|disappear|shoplift|shrink)' then 'missing'
    when p_reason ~* '(defect|fault|reject|quality|recall|contaminat|not working|unsellable)' then 'defective'
    when p_reason ~* '(sample|gift|staff|own use|promo|tasting|demo|giveaway|donat|marketing)' then 'own_use'
    when p_reason ~* '(correct|error|mistake|wrong|recount|typo|duplicate|data entry)' then 'correction'
    when p_reason ~* '(waste|trim|scrap|discard|thrown|binned|overcook|burn)' then 'waste'
    else 'other' end
$$;

create or replace function analytics.sh_label(p_cause text)
returns text language sql immutable set search_path to '' as $$
  select case p_cause
    when 'expired' then 'Expired or spoilt'
    when 'damaged' then 'Damaged'
    when 'missing' then 'Stolen or lost'
    when 'defective' then 'Defective'
    when 'own_use' then 'Samples and own use'
    when 'correction' then 'Corrections'
    when 'waste' then 'Waste and scrap'
    when 'no_reason' then 'No reason given'
    when 'count' then 'Count differences'
    when 'transit' then 'Lost in transit'
    when 'writedown' then 'Written down in value'
    when 'found' then 'Found again in counts'
    when 'reversal' then 'Write-downs reversed'
    else 'Other' end
$$;

-- Every loss (positive) and recovery (negative) in a date range, one row per stock movement or write-down
create or replace function analytics.sh_rows(p_tenant uuid, p_from date, p_to date)
returns table (cause text, item_id uuid, item text, sku text, place text, d date, qty numeric, loss numeric)
language sql stable security definer set search_path to '' as $$
  select x.cause, i.id, i.name, i.sku, coalesce(l.name, 'No place'), x.d, x.qty, x.loss
  from (
    -- stock movements: manual adjustments and take-outs, count differences, transit losses
    select case when m.count_id is not null then (case when m.change < 0 then 'count' else 'found' end)
                when m.reason ~* '^Transfer .*: lost in transit' then 'transit'
                else analytics.sh_cause('manual', m.reason) end as cause,
           m.item_id, m.location_id, m.created_at::date as d,
           abs(m.change)::numeric as qty, -m.cost as loss
    from inventory.movements m
    where m.tenant_id = p_tenant and m.created_at::date between p_from and p_to
      and m.invoice_id is null and m.bill_id is null and m.transfer_id is null
      and m.cost <> 0
      and (
        (m.count_id is not null and (m.change < 0 or m.change > 0))
        or (m.count_id is null and m.change < 0 and m.cost < 0
            and coalesce(m.reason, '') not ilike 'Return to supplier%'
            and exists (select 1 from accounting.journal_entries e
                        where e.tenant_id = p_tenant and e.source_type = 'stock_adjustment' and e.source_id = m.id))
      )
    union all
    select 'writedown', w.item_id, null::uuid, w.review_date, w.quantity::numeric, w.amount
    from inventory.nrv_writedowns w
    where w.tenant_id = p_tenant and w.review_date between p_from and p_to
    union all
    select 'reversal', r.item_id, null::uuid, r.review_date, r.quantity::numeric, -r.amount
    from inventory.nrv_reversals r
    where r.tenant_id = p_tenant and r.review_date between p_from and p_to
  ) x
  join inventory.items i on i.id = x.item_id and i.tenant_id = p_tenant
  left join inventory.locations l on l.id = x.location_id and l.tenant_id = p_tenant
$$;

-- Sales by month (posted ledger, revenue accounts, closing entries left out)
create or replace function analytics.sh_sales(p_tenant uuid, p_from date, p_to date)
returns table (m date, sales numeric)
language sql stable security definer set search_path to '' as $$
  select date_trunc('month', e.entry_date)::date, coalesce(sum(jl.credit - jl.debit), 0)
  from accounting.journal_lines jl
  join accounting.journal_entries e on e.id = jl.entry_id
  join accounting.accounts a on a.id = jl.account_id
  where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and a.tenant_id = p_tenant
    and e.entry_date between p_from and p_to and e.source_type <> 'closing' and a.type = 'revenue'
  group by 1
$$;

-- The whole answer for one company. No role check: callers are shrink_tracker (checks) and the daily job.
create or replace function analytics.sh_build(p_tenant uuid, p_today date default current_date, p_months int default 6)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_months int := least(greatest(coalesce(p_months, 6), 6), 24);
  v_this date := date_trunc('month', p_today)::date;
  v_from date := (date_trunc('month', p_today) - make_interval(months => least(greatest(coalesce(p_months, 6), 6), 24) - 1))::date;
  v_monthly jsonb; v_causes jsonb; v_places jsonb; v_items jsonb; v_expired jsonb; v_cur text;
  v_loss numeric; v_found numeric; v_events int; v_sales numeric;
  v_rec_loss numeric; v_pri_loss numeric; v_rec_sales numeric; v_pri_sales numeric;
  v_rec_m numeric; v_pri_m numeric; v_dir text; v_top jsonb; v_cause jsonb; v_sentence text; v_trend text;
begin
  select coalesce(sum(loss) filter (where loss > 0), 0), coalesce(-sum(loss) filter (where loss < 0), 0),
         count(*) filter (where loss > 0)
    into v_loss, v_found, v_events from analytics.sh_rows(p_tenant, v_from, p_today);
  select coalesce(sum(sales), 0) into v_sales from analytics.sh_sales(p_tenant, v_from, p_today);

  select jsonb_agg(jsonb_build_object('month', g.m::date, 'loss', round(coalesce(r.loss, 0), 2), 'recovered', round(coalesce(r.rec, 0), 2),
           'net', round(coalesce(r.loss, 0) - coalesce(r.rec, 0), 2), 'events', coalesce(r.n, 0), 'sales', round(coalesce(s.sales, 0), 2),
           'pct_of_sales', case when coalesce(s.sales, 0) > 0 then round(100 * coalesce(r.loss, 0) / s.sales, 2) end)
         order by g.m)
    into v_monthly
    from generate_series(v_from, v_this, interval '1 month') g(m)
    left join (select date_trunc('month', d)::date m, sum(loss) filter (where loss > 0) loss, -sum(loss) filter (where loss < 0) rec,
                      count(*) filter (where loss > 0) n from analytics.sh_rows(p_tenant, v_from, p_today) group by 1) r on r.m = g.m::date
    left join analytics.sh_sales(p_tenant, v_from, p_today) s on s.m = g.m::date;

  select coalesce(jsonb_agg(jsonb_build_object('cause', c.cause, 'label', analytics.sh_label(c.cause), 'loss', round(c.loss, 2),
           'pct', case when v_loss > 0 then round(100 * c.loss / v_loss, 1) end, 'events', c.n) order by c.loss desc), '[]'::jsonb)
    into v_causes
    from (select cause, sum(loss) loss, count(*) n from analytics.sh_rows(p_tenant, v_from, p_today) where loss > 0 group by cause) c;

  select coalesce(jsonb_agg(jsonb_build_object('place', p.place, 'loss', round(p.net, 2), 'events', p.n) order by p.net desc), '[]'::jsonb)
    into v_places
    from (select place, sum(loss) net, count(*) filter (where loss > 0) n from analytics.sh_rows(p_tenant, v_from, p_today) group by place having sum(loss) > 0 order by sum(loss) desc limit 6) p;

  -- top 5 leak items: net loss per item, with the cause that cost the most
  select coalesce(jsonb_agg(jsonb_build_object('item_id', t.item_id, 'item', t.item, 'sku', t.sku, 'qty', t.qty, 'loss', round(t.net, 2),
           'pct_of_loss', case when v_loss > 0 then round(100 * t.net / v_loss, 1) end, 'events', t.n,
           'main_cause', t.cause, 'main_cause_label', analytics.sh_label(t.cause), 'last_on', t.last_on) order by t.net desc), '[]'::jsonb)
    into v_items
    from (select t0.*,
                 (select s2.cause from analytics.sh_rows(p_tenant, v_from, p_today) s2
                   where s2.item_id = t0.item_id and s2.loss > 0 group by s2.cause order by sum(s2.loss) desc, s2.cause limit 1) as cause
            from (select s.item_id, s.item, s.sku, sum(s.loss) net, sum(s.qty) filter (where s.loss > 0) qty,
                         count(*) filter (where s.loss > 0) n, max(s.d) filter (where s.loss > 0) last_on
                    from analytics.sh_rows(p_tenant, v_from, p_today) s
                   group by s.item_id, s.item, s.sku having sum(s.loss) > 0 order by sum(s.loss) desc, s.item_id limit 5) t0) t;

  -- expired stock still on the shelf: the next loss, if nothing is done
  select jsonb_build_object('lots', count(*), 'value', round(coalesce(sum(lt.quantity * i.avg_cost), 0), 2))
    into v_expired
    from inventory.lots lt join inventory.items i on i.id = lt.item_id and i.tenant_id = p_tenant
   where lt.tenant_id = p_tenant and lt.quantity > 0 and lt.expiry_date < p_today;

  -- trend: the last 3 months against the 3 before (shares of sales when both have sales, else values)
  select coalesce(sum((e->>'loss')::numeric) filter (where o > v_months - 3), 0), coalesce(sum((e->>'loss')::numeric) filter (where o <= v_months - 3 and o > v_months - 6), 0),
         coalesce(sum((e->>'sales')::numeric) filter (where o > v_months - 3), 0), coalesce(sum((e->>'sales')::numeric) filter (where o <= v_months - 3 and o > v_months - 6), 0)
    into v_rec_loss, v_pri_loss, v_rec_sales, v_pri_sales
    from jsonb_array_elements(v_monthly) with ordinality as t(e, o);
  if v_rec_sales > 0 and v_pri_sales > 0 then
    v_rec_m := v_rec_loss / v_rec_sales; v_pri_m := v_pri_loss / v_pri_sales;
  else
    v_rec_m := v_rec_loss; v_pri_m := v_pri_loss;
  end if;
  v_dir := case when v_rec_loss <= 0 and v_pri_loss <= 0 then 'none'
                when v_pri_m <= 0 then 'rising'
                when v_rec_m > v_pri_m * 1.2 then 'rising'
                when v_rec_m < v_pri_m * 0.8 then 'falling'
                else 'steady' end;
  v_trend := case v_dir
    when 'rising' then format('Losses are rising: %s in the last 3 months against %s in the 3 before.', to_char(v_rec_loss, 'FM999,999,999,990'), to_char(v_pri_loss, 'FM999,999,999,990'))
    when 'falling' then format('Losses are falling: %s in the last 3 months against %s in the 3 before.', to_char(v_rec_loss, 'FM999,999,999,990'), to_char(v_pri_loss, 'FM999,999,999,990'))
    when 'steady' then format('Losses are steady: %s in the last 3 months, %s in the 3 before.', to_char(v_rec_loss, 'FM999,999,999,990'), to_char(v_pri_loss, 'FM999,999,999,990'))
    else '' end;

  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_cause := v_causes->0;
  v_top := v_items->0;
  v_sentence := case when v_events = 0 then 'No stock losses are booked in this period.'
    else format('%s of stock was lost in %s months (%s%s of sales)%s.%s%s',
      to_char(v_loss, 'FM999,999,999,990'), v_months,
      case when v_sales > 0 then to_char(round(100 * v_loss / v_sales, 2), 'FM990.00') else 'n/a' end,
      case when v_sales > 0 then '%' else '' end,
      case when v_found > 0 then format(', and %s was found again in counts or written back', to_char(v_found, 'FM999,999,999,990')) else '' end,
      case when v_cause is not null then format(' Biggest cause: %s (%s%%).', lower(v_cause->>'label'), v_cause->>'pct') else '' end,
      case when v_top is not null then format(' Biggest item: %s.', v_top->>'item') else '' end) end
    || case when v_trend <> '' then ' ' || v_trend else '' end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'from', v_from, 'months', v_months,
    'total', jsonb_build_object('loss', round(v_loss, 2), 'recovered', round(v_found, 2), 'net', round(v_loss - v_found, 2), 'events', v_events,
      'sales', round(v_sales, 2), 'pct_of_sales', case when v_sales > 0 then round(100 * v_loss / v_sales, 2) end),
    'this_month', v_monthly->(jsonb_array_length(v_monthly) - 1), 'last_month', v_monthly->(jsonb_array_length(v_monthly) - 2),
    'monthly', v_monthly, 'trend', jsonb_build_object('direction', v_dir, 'recent', round(v_rec_loss, 2), 'before', round(v_pri_loss, 2), 'sentence', v_trend),
    'causes', v_causes, 'places', v_places, 'top_items', v_items, 'expired_on_hand', v_expired, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.shrink_tracker(p_tenant uuid, p_months int default 6)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.sh_build(p_tenant, current_date, p_months);
end $$;

-- Daily: once a month, tell the owners when last month's losses were heavy
-- (1% of sales or more, or at least 1.5 times the average of the 3 months before and 0.3% of sales).
create or replace function analytics.shrink_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; v_last jsonb; v_prev numeric; v_n int; n int := 0; v_key text;
begin
  -- v_key is the month being reported: the previous month
  v_key := to_char(date_trunc('month', current_date) - interval '1 month', 'YYYY-MM');
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from inventory.movements v where v.tenant_id = m2.tenant_id and v.created_at >= current_date - 70)
  loop
    begin
      g := analytics.sh_build(t.tenant_id, current_date, 6);
      v_n := jsonb_array_length(g->'monthly');
      v_last := g->'monthly'->(v_n - 2);
      select coalesce(avg((e->>'loss')::numeric), 0) into v_prev
        from jsonb_array_elements(g->'monthly') with ordinality as x(e, o) where o between v_n - 4 and v_n - 2;
      if (v_last->>'loss')::numeric > 0 and (
           coalesce((v_last->>'pct_of_sales')::numeric, 0) >= 1
           or (v_prev > 0 and (v_last->>'loss')::numeric >= 1.5 * v_prev and coalesce((v_last->>'pct_of_sales')::numeric, 0) >= 0.3)) then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               'Stock losses last month: ' || to_char((v_last->>'loss')::numeric, 'FM999,999,999,990'),
               g->>'sentence', '/dashboard/inventory#shrink', 'shrink:' || v_key, 'insights'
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

revoke all on function analytics.sh_cause(text, text), analytics.sh_label(text), analytics.sh_rows(uuid, date, date),
  analytics.sh_sales(uuid, date, date), analytics.sh_build(uuid, date, int), analytics.shrink_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.shrink_tracker(uuid, int) from public, anon;
grant execute on function analytics.shrink_tracker(uuid, int) to authenticated;

select cron.schedule('shrink-tracker-daily', '45 6 * * *', 'select analytics.shrink_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'shrink-tracker-daily');
