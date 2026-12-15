-- 7120 Supplier reject rate.
--
-- Goods rejected or damaged on receipt, by supplier and item. Receiving already records this: every goods receipt line
-- (procure.receipt_lines) has the quantity delivered, the quantity rejected at goods-in and a free-text reject reason.
-- The Supplier Performance screen (procure.supplier_scorecard, 1633) folds those rejects, together with shipped supplier
-- returns, into one quality score per supplier, and the Supplier scorecard (5610) ranks backups from that score. Neither
-- says WHICH items are rejected, WHY, WHAT it costs, or whether it is getting worse. This adds that, and nothing else:
--   * window: the last 90 days of receipts, against the 90 days before (trend);
--   * value: rejected quantity x the purchase order line price x the order's exchange rate (base currency), the same
--     price rule as Open PO ageing (6770);
--   * reasons: the reject reason sorted by words into damaged, expired or short-dated, wrong item, quality, other;
--   * normal: the company's own reject rate over the window. A supplier or item is flagged when its rate is at least 5%
--     and at least twice the rate of all other suppliers (or other items), with 2+ deliveries (one bad delivery is not a pattern), or when a supplier's
--     rate rose 5+ points against the 90 days before.
-- Supplier returns after goods-in are left to the scorecard (1633) and the credit chaser (6570); not counted twice here.
-- Rules only, no AI. Read only: no new tables, no record is changed. Same access as Receiving (procure.require_read).
-- Function prefix sr7120_ is unique to this block.

-- Reason words to a group
create or replace function analytics.sr7120_reason(p_reason text)
returns text language sql immutable set search_path to '' as $$
  select case
    when coalesce(btrim(p_reason), '') = '' then 'no_reason'
    when p_reason ~* '(damag|broken|break|crack|dent|leak|crush|torn|tear|smash|spill|wet\M|water damage|scratch)' then 'damaged'
    when p_reason ~* '(expir|short.?dated|best before|use by|out of date|shelf life)' then 'expired'
    when p_reason ~* '(wrong|incorrect|not ordered|mismatch|substitut|different (item|product|size|colou?r)|mislabel)' then 'wrong_item'
    when p_reason ~* '(quality|defect|faulty|fault\M|spec|contamin|mou?ld|rotten|spoil|stale|temperature|warm|thaw|counterfeit|fake)' then 'quality'
    else 'other' end
$$;

-- One row per goods receipt line in a date range, with supplier, item and base-currency price
create or replace function analytics.sr7120_lines(p_tenant uuid, p_from date, p_to date)
returns table (receipt_id uuid, received_on date, vendor_id uuid, item_key text, item_id uuid, item_name text,
               qty numeric, rejected numeric, reason text, reason_group text, price numeric)
language sql stable security definer set search_path to '' as $$
  select rc.id, rc.received_on, p.vendor_id,
         coalesce(rl.item_id::text, lower(regexp_replace(btrim(coalesce(rl.description, x.l->>'description', '')), '\s+', ' ', 'g'))),
         rl.item_id,
         coalesce(i.name, nullif(btrim(rl.description), ''), nullif(btrim(x.l->>'description'), ''), 'Item'),
         rl.quantity, rl.rejected, nullif(btrim(rl.reject_reason), ''),
         case when rl.rejected > 0 then analytics.sr7120_reason(rl.reject_reason) end,
         coalesce(procure.safe_qty(x.l->>'unit_price'), 0) * coalesce(nullif(p.exchange_rate, 0), 1)
    from procure.receipt_lines rl
    join procure.receipts rc on rc.id = rl.receipt_id
    join accounting.purchase_orders p on p.id = rc.po_id
    left join inventory.items i on i.id = rl.item_id
    left join lateral (
      select y.l from jsonb_array_elements(case when jsonb_typeof(p.line_items) = 'array' then p.line_items else '[]'::jsonb end)
             with ordinality y(l, n) where y.n = rl.po_line) x on true
   where rl.tenant_id = p_tenant and rc.tenant_id = p_tenant and p.tenant_id = p_tenant
     and rc.received_on between p_from and p_to and p.vendor_id is not null and rl.quantity > 0
$$;

-- The whole answer for one company. No role check: callers are supplier_reject_rate (checks) and the daily job.
create or replace function analytics.sr7120_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := p_today - 89;
  v_prev_from date := p_today - 179;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_got numeric; v_rej numeric; v_val numeric; v_rate numeric; v_bar numeric; v_deliv int;
  v_sup jsonb; v_items jsonb; v_reasons jsonb;
begin
  select coalesce(sum(qty), 0), coalesce(sum(rejected), 0), coalesce(sum(rejected * price), 0), count(distinct receipt_id)
    into v_got, v_rej, v_val, v_deliv from analytics.sr7120_lines(p_tenant, v_from, p_today);
  v_rate := case when v_got > 0 then 100 * v_rej / v_got end;
  -- flag bar shown on the card: 5% or twice the company's own rate, whichever is higher. Each supplier and item is
  -- measured against everyone else (its own rejects left out), so one very bad supplier cannot raise its own bar.
  v_bar := greatest(5, 2 * coalesce(v_rate, 0));

  with prev as (
    select l.vendor_id, sum(l.qty) got, sum(l.rejected) rej
      from analytics.sr7120_lines(p_tenant, v_prev_from, v_from - 1) l group by 1
  ), s as (
    select c.vendor_id, count(distinct c.receipt_id) deliveries, count(distinct c.receipt_id) filter (where c.rejected > 0) bad_deliveries,
           sum(c.qty) got, sum(c.rejected) rej, sum(c.rejected * c.price) val,
           (array_agg(c.reason_group order by c.rejected desc) filter (where c.rejected > 0))[1] top_reason,
           (array_agg(c.reason order by c.rejected desc) filter (where c.rejected > 0 and c.reason is not null))[1] last_words,
           max(c.received_on) filter (where c.rejected > 0) last_reject
      from analytics.sr7120_lines(p_tenant, v_from, p_today) c group by 1
  ), s2 as (
    select s.*, round(100 * s.rej / nullif(s.got, 0), 1) rate,
           case when pv.got > 0 then round(100 * pv.rej / pv.got, 1) end prev_rate, coalesce(pv.got, 0) prev_got,
           greatest(5, 2 * coalesce(100 * (v_rej - s.rej) / nullif(v_got - s.got, 0), 0)) bar
      from s left join prev pv using (vendor_id)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'vendor_id', s2.vendor_id, 'name', coalesce(v.name, 'Supplier'),
           'deliveries', s2.deliveries, 'bad_deliveries', s2.bad_deliveries,
           'received', s2.got, 'rejected', s2.rej, 'rate', s2.rate, 'value', round(s2.val, 2),
           'prev_rate', s2.prev_rate, 'change', case when s2.prev_rate is not null then round(s2.rate - s2.prev_rate, 1) end,
           'top_reason', s2.top_reason, 'example_reason', s2.last_words, 'last_reject', s2.last_reject,
           'flag', case
             when s2.rej > 0 and s2.deliveries >= 2 and s2.rate >= s2.bar then 'high'
             when s2.rej > 0 and s2.prev_rate is not null and s2.prev_got > 0 and s2.rate - s2.prev_rate >= 5 then 'rising'
             end)
         order by (s2.rej > 0 and s2.deliveries >= 2 and s2.rate >= s2.bar) desc, s2.val desc, s2.rate desc), '[]'::jsonb)
    into v_sup
    from s2 left join accounting.vendors v on v.id = s2.vendor_id and v.tenant_id = p_tenant
   where s2.rej > 0;

  with it as (
    select c.vendor_id, c.item_key, max(c.item_name) item_name, max(c.item_id::text) item_id,
           count(distinct c.receipt_id) deliveries, sum(c.qty) got, sum(c.rejected) rej, sum(c.rejected * c.price) val,
           (array_agg(c.reason_group order by c.rejected desc) filter (where c.rejected > 0))[1] top_reason
      from analytics.sr7120_lines(p_tenant, v_from, p_today) c group by 1, 2
  )
  select coalesce(jsonb_agg(x.j order by x.val desc, x.rate desc), '[]'::jsonb) into v_items
    from (select it.val, round(100 * it.rej / nullif(it.got, 0), 1) rate,
                 jsonb_build_object('vendor_id', it.vendor_id, 'supplier', coalesce(v.name, 'Supplier'), 'item_id', it.item_id,
                   'item', it.item_name, 'deliveries', it.deliveries, 'received', it.got, 'rejected', it.rej,
                   'rate', round(100 * it.rej / nullif(it.got, 0), 1), 'value', round(it.val, 2), 'top_reason', it.top_reason,
                   'flag', it.deliveries >= 2 and 100 * it.rej / nullif(it.got, 0) >= greatest(5, 2 * coalesce(100 * (v_rej - it.rej) / nullif(v_got - it.got, 0), 0))) j
            from it left join accounting.vendors v on v.id = it.vendor_id and v.tenant_id = p_tenant
           where it.rej > 0
           order by it.val desc, it.rej desc limit 50) x;

  select coalesce(jsonb_agg(jsonb_build_object('reason', r.g, 'rejected', r.q, 'value', round(r.v, 2), 'lines', r.n) order by r.v desc, r.q desc), '[]'::jsonb)
    into v_reasons
    from (select c.reason_group g, sum(c.rejected) q, sum(c.rejected * c.price) v, count(*) n
            from analytics.sr7120_lines(p_tenant, v_from, p_today) c where c.rejected > 0 group by 1) r;

  return jsonb_build_object(
    'currency', v_cur, 'from', v_from, 'to', p_today, 'days', 90,
    'summary', jsonb_build_object(
      'deliveries', v_deliv, 'received', v_got, 'rejected', v_rej, 'value', round(v_val, 2),
      'rate', round(v_rate, 1), 'flag_bar', round(v_bar, 1),
      'flagged_suppliers', (select count(*) from jsonb_array_elements(v_sup) e where e->>'flag' = 'high'),
      'rising_suppliers', (select count(*) from jsonb_array_elements(v_sup) e where e->>'flag' = 'rising')),
    'suppliers', v_sup, 'items', v_items, 'reasons', v_reasons);
end $$;

-- What the card calls
create or replace function analytics.supplier_reject_rate(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return analytics.sr7120_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a week per flagged supplier
create or replace function analytics.sr7120_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; s jsonb; n int := 0; k int; v_key text := to_char(current_date, 'IYYY-IW'); v_cur text;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from procure.receipt_lines rl join procure.receipts rc on rc.id = rl.receipt_id
                    where rl.tenant_id = m.tenant_id and rl.rejected > 0 and rc.received_on >= current_date - 89)
  loop
    begin
      g := analytics.sr7120_build(t.tenant_id, current_date);
      v_cur := g->>'currency';
      for s in select e from jsonb_array_elements(g->'suppliers') e where e->>'flag' in ('high', 'rising') limit 5 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('%s: %s%% of goods rejected on receipt', s->>'name', s->>'rate'),
               format('%s of %s units rejected in the last 90 days (%s %s)%s. Company normal: %s%%.',
                      trim_scale((s->>'rejected')::numeric), trim_scale((s->>'received')::numeric), v_cur, to_char((s->>'value')::numeric, 'FM999,999,999,990'),
                      case when s->>'flag' = 'rising' then format(', up from %s%% the 90 days before', s->>'prev_rate') else '' end,
                      coalesce(g->'summary'->>'rate', '0')),
               '/dashboard/inventory/supplier-performance#supplier-rejects',
               'sr7120:' || (s->>'vendor_id') || ':' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.sr7120_reason(text), analytics.sr7120_lines(uuid, date, date),
  analytics.sr7120_build(uuid, date), analytics.sr7120_notify_all() from public, anon, authenticated;
revoke all on function analytics.supplier_reject_rate(uuid) from public, anon;
grant execute on function analytics.supplier_reject_rate(uuid) to authenticated;

select cron.schedule('supplier-reject-rate-daily', '6 14 * * *', 'select analytics.sr7120_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'supplier-reject-rate-daily');
