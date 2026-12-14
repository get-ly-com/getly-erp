-- 6070 Bundle Finder.
--
-- Which products are bought together, and is there a kit worth making? From the last 365 days of invoice lines and Shop
-- (online and register) order lines, one basket = one document (an invoice, or a shop order). From the baskets it works out,
-- for every pair of stock items that share baskets:
--   together     baskets that contain both
--   support      together / all baskets                      (how common the pair is)
--   confidence   together / baskets with one item           (how often the other follows), both directions
--   lift         support / (support of A x support of B)    (above 1 = they go together more than chance)
-- A pair is only suggested when it clears every named minimum below (all are in analytics.bf_compute, and returned to the
-- screen under "rules" so the owner can see them):
--   at least 30 baskets in the window, the pair in at least 5 baskets, support at least 1%, lift at least 1.5,
--   and confidence at least 20% in one direction.
-- For each suggested pair: the average selling price and the stock cost (inventory.items.avg_cost) of each item, the
-- combined margin at list price and at a suggested kit price (5% off), and the current attach rate of the second item:
-- of the baskets that have the main item (the one in more baskets), the share that also have the second, over the last 90
-- days against the rest of the year. Rules only, no AI. Read only: no new tables.
--
-- Reused, not duplicated:
--   commerce.shop_recommend (1550) shows shoppers "often bought together" on the storefront from raw counts. This is the
--     owner-side view: it measures how strong each pair is, what it earns, and whether it is worth a kit. The storefront
--     feature is left as it is.
--   commerce.bundles / commerce.bundle_components (Shop > Bundles kits) are what a suggestion becomes. Items that are kits
--     are left out of the baskets, and pairs that already sit together in a kit are skipped and counted.
--   analytics.cv_compute / customer_value_map (5680) suggests a next product for each CUSTOMER from customers in the same
--     tier. This works on baskets, not customers, and does not touch it.
--   commerce.variant_parent logic (variants count as their product), commerce.sf_uuid, accounting.base_currency.
--
-- Baskets: invoices that are sent, part paid or paid, except those a shop order already points at (the order is the basket,
-- so a register sale that raised an invoice is counted once); shop orders that are not cancelled or refunded. Only lines that
-- name a stock item count (a free-text line has no cost to work with). Returned units come off. A document with more than 40
-- different items is counted as a basket but not mined for pairs (it would only add noise). Shop orders in a currency other
-- than the base currency count for the pair but not for the price: the price is the average base-currency price, falling back
-- to the item's list price. Owners, admins and accountants only (analytics.ceo_role), like the CEO view.

-- Safe number from json text
create or replace function analytics.bf_num(p_value text)
returns numeric language sql immutable set search_path to '' as $$
  select case when btrim(coalesce(p_value, '')) ~ '^-?[0-9]{1,12}(\.[0-9]{1,8})?$' then btrim(p_value)::numeric end
$$;

-- One row per document and stock item (variants rolled into their product): units and sales in the base currency
create or replace function analytics.bf_baskets(p_tenant uuid, p_from date, p_to date)
returns table (doc text, d date, item uuid, qty numeric, sales numeric)
language sql stable security definer set search_path to '' as $$
  with cur as (select accounting.base_currency(p_tenant) c),
  raw as (
    select 'inv:' || i.id::text as doc, coalesce(i.invoice_date, i.created_at::date) as d, commerce.sf_uuid(l->>'item_id') as item,
           analytics.bf_num(l->>'quantity') as q,
           analytics.bf_num(l->>'quantity') * analytics.bf_num(l->>'unit_price')
             * coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), nullif(i.exchange_rate, 0), 1) as s
      from accounting.invoices i
      cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) l
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) between p_from and p_to
       and jsonb_typeof(l) = 'object'
       and not exists (select 1 from commerce.orders o where o.tenant_id = p_tenant and o.invoice_id = i.id)
    union all
    select 'ord:' || o.id::text, o.created_at::date, l.item_id,
           (l.quantity - l.returned)::numeric,
           case when o.currency = (select c from cur) and l.quantity > 0 then l.net * (l.quantity - l.returned) / l.quantity end
      from commerce.orders o
      join commerce.order_lines l on l.order_id = o.id and l.tenant_id = p_tenant
     where o.tenant_id = p_tenant and o.status not in ('cancelled', 'refunded')
       and o.created_at::date between p_from and p_to and l.item_id is not null
  ),
  rolled as (
    select r.doc, r.d, coalesce(v.product_item_id, r.item) as item, r.q, r.s
      from raw r
      left join commerce.product_variants v on v.tenant_id = p_tenant and v.item_id = r.item
     where r.item is not null and r.q > 0
  )
  select ro.doc, min(ro.d), ro.item, sum(ro.q), sum(ro.s)
    from rolled ro
    join inventory.items it on it.id = ro.item and it.tenant_id = p_tenant
   where not exists (select 1 from commerce.bundles b where b.tenant_id = p_tenant and b.item_id = ro.item)
   group by ro.doc, ro.item
$$;

-- The whole answer for one company. No role check: callers are bundle_finder (checks) and the weekly job.
create or replace function analytics.bf_compute(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_window constant int := 365;          -- days of baskets looked at
  c_recent constant int := 90;           -- "current" attach rate looks at this many days
  c_min_baskets constant int := 30;      -- fewer baskets than this and the numbers mean nothing
  c_min_together constant int := 5;      -- a pair must share at least this many baskets
  c_min_support constant numeric := 0.01;
  c_min_conf constant numeric := 0.20;
  c_min_lift constant numeric := 1.5;
  c_discount constant numeric := 5;      -- suggested kit price is this many percent under the two items bought separately
  c_min_anchor constant int := 10;       -- baskets needed before an attach rate is shown
  c_max_items constant int := 40;        -- bigger baskets are counted but not mined for pairs
  c_limit constant int := 20;
  v_from date := p_today - c_window;
  v_recent date := p_today - c_recent;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_total int; v_inv int; v_ord int; v_big int; v_pairs int; v_kitted int;
  v_list jsonb;
  v_status text;
begin
  with bk as materialized (select * from analytics.bf_baskets(p_tenant, v_from, p_today)),
    big as (select doc from bk group by doc having count(*) > c_max_items),
    tot as (select count(distinct doc)::int n, (count(distinct doc) filter (where doc like 'inv:%'))::int inv,
                   (count(distinct doc) filter (where doc like 'ord:%'))::int ord from bk),
    ib as (
      select item, count(*) n, count(*) filter (where d > v_recent) n90,
             sum(sales) / nullif(sum(qty) filter (where sales is not null), 0) avg_price
        from bk group by item),
    pr as (
      select a.item ia, b.item ib, count(*)::int together, (count(*) filter (where a.d > v_recent))::int t90
        from bk a join bk b on b.doc = a.doc and b.item > a.item
       where a.doc not in (select doc from big)
       group by a.item, b.item
      having count(*) >= c_min_together),
    scored as (
      select pr.*, x.n na, y.n nb, x.n90 na90, y.n90 nb90,
             pr.together::numeric / greatest((select n from tot), 1) support,
             pr.together::numeric / x.n conf_ab, pr.together::numeric / y.n conf_ba,
             pr.together::numeric * (select n from tot) / (x.n::numeric * y.n) lift
        from pr join ib x on x.item = pr.ia join ib y on y.item = pr.ib),
    passing as (
      select * from scored
       where support >= c_min_support and lift >= c_min_lift and greatest(conf_ab, conf_ba) >= c_min_conf),
    kitted as (
      select p.*, exists (
               select 1 from commerce.bundle_components k1
                 join commerce.bundle_components k2 on k2.bundle_item_id = k1.bundle_item_id and k2.tenant_id = p_tenant
                where k1.tenant_id = p_tenant
                  and coalesce((select v.product_item_id from commerce.product_variants v where v.tenant_id = p_tenant and v.item_id = k1.item_id), k1.item_id) = p.ia
                  and coalesce((select v.product_item_id from commerce.product_variants v where v.tenant_id = p_tenant and v.item_id = k2.item_id), k2.item_id) = p.ib) is_kit
        from passing p),
    open_ as (select * from kitted where not is_kit),
    priced as (
      select o.*, case when o.na >= o.nb then o.ia else o.ib end main_id, case when o.na >= o.nb then o.ib else o.ia end second_id,
             case when o.na >= o.nb then o.na else o.nb end n_main, case when o.na >= o.nb then o.na90 else o.nb90 end n_main90,
             ia_.name name_a, ib_.name name_b,
             coalesce(round(xa.avg_price, 2), ia_.price) price_a, coalesce(round(xb.avg_price, 2), ib_.price) price_b,
             coalesce(nullif(ia_.avg_cost, 0), (select avg(vi.avg_cost) from commerce.product_variants v join inventory.items vi on vi.id = v.item_id
                                                  where v.tenant_id = p_tenant and v.product_item_id = o.ia and vi.avg_cost > 0)) cost_a,
             coalesce(nullif(ib_.avg_cost, 0), (select avg(vi.avg_cost) from commerce.product_variants v join inventory.items vi on vi.id = v.item_id
                                                  where v.tenant_id = p_tenant and v.product_item_id = o.ib and vi.avg_cost > 0)) cost_b
        from open_ o
        join inventory.items ia_ on ia_.id = o.ia and ia_.tenant_id = p_tenant
        join inventory.items ib_ on ib_.id = o.ib and ib_.tenant_id = p_tenant
        join ib xa on xa.item = o.ia join ib xb on xb.item = o.ib),
    calc as (
      select p.*,
             p.price_a + p.price_b list_price,
             case when p.cost_a is not null and p.cost_b is not null then round(p.cost_a + p.cost_b, 2) end cost_both
        from priced p where p.price_a > 0 and p.price_b > 0),
    shaped as (
      select calc.*, round(list_price * (1 - c_discount / 100), 2) kit_price,
             case when cost_both is not null then round(list_price - cost_both, 2) end margin_list,
             case when cost_both is not null then round(round(list_price * (1 - c_discount / 100), 2) - cost_both, 2) end margin_kit,
             case when cost_both is not null then round(together * (list_price - cost_both), 2) end pair_margin_window
        from calc),
    ranked as (
      select s.*, row_number() over (order by s.pair_margin_window desc nulls last, s.lift desc, s.together desc, s.ia, s.ib) rk from shaped s)
    select coalesce((select jsonb_agg(jsonb_build_object(
             'a_id', r.ia, 'a_name', r.name_a, 'b_id', r.ib, 'b_name', r.name_b,
             'main_id', r.main_id, 'second_id', r.second_id,
             'together', r.together, 'baskets_a', r.na, 'baskets_b', r.nb,
             'support_pct', round(r.support * 100, 2), 'confidence_a_to_b_pct', round(r.conf_ab * 100, 1),
             'confidence_b_to_a_pct', round(r.conf_ba * 100, 1), 'lift', round(r.lift, 2),
             'price_a', r.price_a, 'price_b', r.price_b, 'cost_a', round(r.cost_a, 2), 'cost_b', round(r.cost_b, 2),
             'cost_known', r.cost_both is not null,
             'list_price', round(r.list_price, 2), 'kit_price', r.kit_price, 'kit_discount_pct', c_discount,
             'margin_list', r.margin_list, 'margin_list_pct', round(100 * r.margin_list / nullif(r.list_price, 0), 1),
             'margin_kit', r.margin_kit, 'margin_kit_pct', round(100 * r.margin_kit / nullif(r.kit_price, 0), 1),
             'pair_margin_window', r.pair_margin_window,
             'attach_rate_pct', round(100 * r.together::numeric / r.n_main, 1),
             'attach_rate_recent_pct', case when r.n_main90 >= c_min_anchor then round(100 * r.t90::numeric / r.n_main90, 1) end,
             'attach_rate_before_pct', case when r.n_main - r.n_main90 >= c_min_anchor
                                            then round(100 * (r.together - r.t90)::numeric / (r.n_main - r.n_main90), 1) end,
             'main_baskets_recent', r.n_main90, 'together_recent', r.t90) order by r.rk)
             from ranked r where r.rk <= c_limit), '[]'::jsonb),
           (select count(*) from scored)::int,
           (select count(*) from kitted where is_kit)::int,
           (select n from tot), (select inv from tot), (select ord from tot), (select count(*) from big)::int
      into v_list, v_pairs, v_kitted, v_total, v_inv, v_ord, v_big;

  if v_total < c_min_baskets then
    v_list := '[]'::jsonb; v_pairs := 0; v_kitted := 0; v_status := 'too_few_baskets';
  else
    v_status := case when jsonb_array_length(v_list) > 0 then 'ok' else 'none_found' end;
  end if;

  return jsonb_build_object(
    'currency', v_cur, 'as_of', p_today, 'status', v_status,
    'baskets', v_total, 'invoice_baskets', v_inv, 'shop_baskets', v_ord, 'big_baskets_skipped', v_big,
    'pairs_with_enough_baskets', coalesce(v_pairs, 0), 'already_kits_skipped', coalesce(v_kitted, 0),
    'rules', jsonb_build_object('window_days', c_window, 'recent_days', c_recent, 'min_baskets', c_min_baskets,
        'min_together', c_min_together, 'min_support_pct', c_min_support * 100, 'min_confidence_pct', c_min_conf * 100,
        'min_lift', c_min_lift, 'kit_discount_pct', c_discount, 'min_main_baskets_for_rate', c_min_anchor,
        'max_items_per_basket', c_max_items),
    'bundles', v_list);
end $$;

-- What the card calls
create or replace function analytics.bundle_finder(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.bf_compute(p_tenant, current_date);
end $$;

-- Weekly: for each company with sales, tell the owners about the best pair they have not been told about yet (one a week at most).
create or replace function analytics.bf_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; b jsonb; n int := 0; k int; failed int := 0;
begin
  for t in
    select tid from (
      select o.tenant_id tid from commerce.orders o where o.created_at > now() - interval '365 days'
      union
      select i.tenant_id from accounting.invoices i where i.invoice_date >= current_date - 365 and i.status in ('sent', 'partial', 'paid')) z
  loop
    begin
      g := analytics.bf_compute(t.tid, current_date);
      if g->>'status' <> 'ok' then continue; end if;
      for b in select x from jsonb_array_elements(g->'bundles') x loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tid, m.user_id,
               left('Kit idea: ' || (b->>'a_name') || ' and ' || (b->>'b_name'), 200),
               left((b->>'a_name') || ' and ' || (b->>'b_name') || ' were bought together in ' || (b->>'together')
                 || ' sales (' || (b->>'lift') || ' times more often than chance). '
                 || case when (b->>'cost_known')::boolean
                         then 'A kit at ' || (b->>'kit_price') || ' ' || (g->>'currency') || ' would still keep ' || (b->>'margin_kit') || '. '
                         else '' end
                 || 'Make it a kit in Shop > Bundles.', 2000),
               '/dashboard/shop#bundle-finder', 'bundles:' || (b->>'a_id') || ':' || (b->>'b_id'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tid and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        if k > 0 then n := n + k; exit; end if;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'bf_notify_all: company % skipped: %', t.tid, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'bf_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.bf_num(text), analytics.bf_baskets(uuid, date, date), analytics.bf_compute(uuid, date),
  analytics.bf_notify_all() from public, anon, authenticated;
revoke all on function analytics.bundle_finder(uuid) from public, anon;
grant execute on function analytics.bundle_finder(uuid) to authenticated;

select cron.schedule('bundle-finder-weekly', '44 8 * * 1', 'select analytics.bf_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'bundle-finder-weekly');
