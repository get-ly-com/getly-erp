-- 6200 Dead Stock Clearance.
--
-- Items you hold but have not sold for 180 days or more, with the cash they tie up and what to do about each one:
--   markdown   a clear-out price that still covers cost. The floor is named: the price book floor (revenue.price_book_entries,
--              default book) or cost plus 10%, whichever is higher. Same floor rule as the markdown agent (planning.slow_stock,
--              197) so the two never disagree. The cut grows with idle time: 20% from 180 days, 30% from 270, 40% from 365.
--   return     send it back, only where this supplier has accepted a return before (a shipped supplier return with a credit,
--              last 2 years) and the bill it came on is still open with units left to return (inventory.bill_returnable,
--              the same list inventory.create_supplier_return uses). Nothing is promised: the supplier decides.
--   bundle     sell it with a best seller from the same category (top units out in the last 90 days) at the best seller's
--              price plus the dead item at its floor price, so the bundle always covers the cost of both.
-- What counts as a sale: stock that left on an invoice, or left for any reason other than a transfer, a stock count, a
-- supplier return, a write-off or an adjustment (inventory.ds_is_use). An item that arrived (bought or made) in the last 90
-- days is given time and is not listed. Cash is units on hand times average cost (inventory.items.avg_cost).
-- Overlap, reused and left alone: planning.slow_stock (markdown agent, 197: stock over 180 days of cover) and
-- inventory.stock_aging (age buckets and the dead/slow tags on the Aging page). This one is about items that do not sell at all
-- and adds the return and bundle routes. Expiry keeper (5331) already lists lots that expire: stock expiring in 30 days is
-- flagged here so it is cleared first, not listed twice. Stock balancer (5920) moves stock between places; an item with
-- stock in two places is shown once, in total. Rules only, no AI, no new tables. Read only.

create or replace function inventory.ds_cfg()
returns jsonb language sql immutable set search_path to '' as $$
  select jsonb_build_object('idle_days', 180, 'grace_days', 90, 'cut_180', 20, 'cut_270', 30, 'cut_365', 40,
                            'buffer_pct', 10, 'partner_days', 90, 'return_years', 2, 'min_tell_value', 100, 'max_items', 100)
$$;

-- Did this stock movement serve a customer or a job (rather than a write-off, an adjustment or a stock transfer)?
create or replace function inventory.ds_is_use(p_reason text, p_invoice uuid)
returns boolean language sql immutable set search_path to '' as $$
  select p_invoice is not null
      or (nullif(btrim(coalesce(p_reason, '')), '') is not null
          and p_reason !~* '(adjust|write.?off|write.?down|damag|expir|\mlost\M|stol|theft|waste|scrap|spoil|correct|recount|error|mistake|sample|gift|return to supplier|in transit|opening)')
$$;

-- One jsonb per dead item (all of them, biggest cash first). No role check: callers are dead_stock (checks) and the weekly job.
create or replace function inventory.ds_items(p_tenant uuid)
returns setof jsonb language sql stable security definer set search_path to '' as $$
  with c as (select inventory.ds_cfg() j),
  usage as (
    select m.item_id,
           max(m.created_at) filter (where m.change < 0 and m.transfer_id is null and m.count_id is null and m.bill_id is null
                                       and inventory.ds_is_use(m.reason, m.invoice_id)) last_sale,
           -sum(m.change) filter (where m.change < 0 and m.transfer_id is null and m.count_id is null and m.bill_id is null
                                    and inventory.ds_is_use(m.reason, m.invoice_id)
                                    and m.created_at >= now() - make_interval(days => (select (j->>'partner_days')::int from c))) units_90,
           max(m.created_at) filter (where m.change > 0 and m.transfer_id is null and m.count_id is null) last_in
      from inventory.movements m
     where m.tenant_id = p_tenant
     group by m.item_id),
  base as (
    select i.id, i.sku, i.name, i.unit, i.quantity, i.avg_cost, i.price, i.category_id,
           u.last_sale, coalesce(u.last_in, i.created_at) last_in,
           (current_date - coalesce(u.last_sale, i.created_at)::date) idle_days,
           (select max(e.floor_price) from revenue.price_book_entries e join revenue.price_books b on b.id = e.price_book_id
             where e.item_id = i.id and b.tenant_id = p_tenant and b.is_active and b.is_default
               and b.currency = accounting.base_currency(p_tenant)) pb_floor
      from inventory.items i left join usage u on u.item_id = i.id, c
     where i.tenant_id = p_tenant and i.quantity > 0 and i.avg_cost > 0
       and current_date - coalesce(u.last_sale, i.created_at)::date >= (c.j->>'idle_days')::int
       and current_date - coalesce(u.last_in, i.created_at)::date >= (c.j->>'grace_days')::int),
  m as (
    select b.*, b.quantity * b.avg_cost tied_up,
           case when b.idle_days >= 365 then (c.j->>'cut_365')::int when b.idle_days >= 270 then (c.j->>'cut_270')::int else (c.j->>'cut_180')::int end cut_pct,
           ceil(b.avg_cost * (1 + (c.j->>'buffer_pct')::numeric / 100) * 4) / 4 cost_floor
      from base b, c),
  p as (
    select m.*, greatest(m.cost_floor, coalesce(m.pb_floor, 0)) floor_price,
           case when coalesce(m.pb_floor, 0) > m.cost_floor then 'price book floor' else 'cost plus ' || (select j->>'buffer_pct' from c) || '%' end floor_label
      from m),
  q as (
    select p.*, case when p.price > 0 then greatest(floor(p.price * (100 - p.cut_pct)) / 100.0, p.floor_price) end np from p),
  ret as (
    select distinct on (r.item_id) r.item_id, r.bill_id, r.bill_number, r.vendor_id, r.vendor, r.billed - r.returned remaining, r.unit_cost
      from inventory.bill_returnable(p_tenant) r
     where r.item_id in (select id from base) and r.billed - r.returned >= 1
       and exists (select 1 from inventory.supplier_returns sr, c
                    where sr.tenant_id = p_tenant and sr.vendor_id = r.vendor_id and sr.status = 'shipped' and coalesce(sr.credit_amount, 0) > 0
                      and sr.created_at >= now() - make_interval(years => (c.j->>'return_years')::int))
     order by r.item_id, r.billed - r.returned desc, r.bill_number),
  md as (
    select (x->>'item_id')::uuid item_id, max(ap.executed_at)::date on_date
      from planning.agent_proposals ap cross join lateral jsonb_array_elements(ap.items) x
     where ap.tenant_id = p_tenant and ap.agent = 'markdown' and ap.status = 'done' and ap.executed_at >= now() - interval '60 days'
       and not (x->>'key' = any (coalesce(ap.skipped, '{}')))
     group by 1),
  lt as (
    select l.item_id, sum(l.quantity)::int qty from inventory.lots l
     where l.tenant_id = p_tenant and l.quantity > 0 and l.expiry_date <= current_date + 30 group by 1)
  select jsonb_build_object(
    'item_id', q.id, 'sku', q.sku, 'name', q.name, 'unit', q.unit, 'quantity', q.quantity,
    'avg_cost', round(q.avg_cost, 4), 'price', q.price, 'tied_up', round(q.tied_up, 2),
    'last_sale', q.last_sale::date, 'idle_days', q.idle_days, 'never_sold', q.last_sale is null,
    'expiring_qty', coalesce(lt.qty, 0), 'marked_down_on', md.on_date,
    'markdown', case when q.np is not null and q.np < q.price then jsonb_build_object(
        'cut_pct', round((1 - q.np / q.price) * 100)::int, 'new_price', round(q.np, 2), 'floor_price', round(q.floor_price, 2),
        'floor_label', q.floor_label, 'freed', round(q.quantity * q.np, 2), 'margin', round(q.quantity * (q.np - q.avg_cost), 2)) end,
    'at_floor', q.np is not null and q.np >= q.price,
    'no_price', q.price is null or q.price <= 0,
    'return', case when ret.item_id is not null then jsonb_build_object(
        'bill_id', ret.bill_id, 'bill_number', ret.bill_number, 'vendor', ret.vendor,
        'quantity', least(q.quantity, floor(ret.remaining))::int, 'credit', round(least(q.quantity, floor(ret.remaining)) * ret.unit_cost, 2)) end,
    'bundle', pt.j) ord
    from q
    left join ret on ret.item_id = q.id
    left join md on md.item_id = q.id
    left join lt on lt.item_id = q.id
    left join lateral (
      select jsonb_build_object('item_id', s.id, 'sku', s.sku, 'name', s.name, 'price', s.price, 'units_90', u.units_90,
               'bundle_price', round(s.price + coalesce(q.floor_price, q.avg_cost), 2),
               'bundle_cost', round(s.avg_cost + q.avg_cost, 2)) j
        from inventory.items s join usage u on u.item_id = s.id
       where s.tenant_id = p_tenant and q.category_id is not null and s.category_id = q.category_id and s.id <> q.id
         and s.quantity > 0 and s.price > s.avg_cost and u.units_90 > 0
         and not exists (select 1 from base bb where bb.id = s.id)
       order by u.units_90 desc, s.name limit 1) pt on true
   order by q.tied_up desc, q.name
$$;

-- The whole answer for one company. No role check: callers are dead_stock (checks) and the weekly job.
create or replace function inventory.ds_build(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_all jsonb; v_cfg jsonb := inventory.ds_cfg(); v_n int; v_tied numeric; v_free numeric; v_ret numeric; v_cur text;
begin
  select coalesce(jsonb_agg(x), '[]') into v_all from inventory.ds_items(p_tenant) x;
  v_n := jsonb_array_length(v_all);
  select coalesce(sum((x->>'tied_up')::numeric), 0),
         coalesce(sum((x->'markdown'->>'freed')::numeric), 0),
         coalesce(sum((x->'return'->>'credit')::numeric), 0)
    into v_tied, v_free, v_ret from jsonb_array_elements(v_all) x;
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  return jsonb_build_object(
    'currency', v_cur, 'count', v_n, 'tied_up', round(v_tied, 2), 'markdown_freed', round(v_free, 2), 'return_credit', round(v_ret, 2),
    'markdown_count', (select count(*) from jsonb_array_elements(v_all) x where x->'markdown' is not null),
    'return_count', (select count(*) from jsonb_array_elements(v_all) x where x->'return' is not null),
    'bundle_count', (select count(*) from jsonb_array_elements(v_all) x where x->'bundle' is not null),
    'items', (select coalesce(jsonb_agg(x), '[]') from (select x from jsonb_array_elements(v_all) x limit (v_cfg->>'max_items')::int) t),
    'sentence', case when v_n = 0 then 'Nothing you hold has gone unsold for ' || (v_cfg->>'idle_days') || ' days.'
      else format('%s item%s ha%s not sold in %s days and tie%s up %s at cost.', v_n, case when v_n = 1 then '' else 's' end,
        case when v_n = 1 then 's' else 've' end, v_cfg->>'idle_days', case when v_n = 1 then 's' else '' end,
        to_char(v_tied, 'FM999,999,999,990')) end,
    'config', v_cfg);
end $$;

-- What the card calls
create or replace function inventory.dead_stock(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return inventory.ds_build(p_tenant);
end $$;

-- Weekly tell for owners and admins (one per company per week) when the cash tied up is worth acting on
create or replace function inventory.dead_stock_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW'); v_min numeric := (inventory.ds_cfg()->>'min_tell_value')::numeric;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role in ('owner', 'admin')
       and exists (select 1 from inventory.items i where i.tenant_id = m.tenant_id and i.quantity > 0 and i.avg_cost > 0)
  loop
    begin
      g := inventory.ds_build(t.tenant_id);
      if (g->>'tied_up')::numeric >= v_min then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Cash stuck in stock nobody buys', g->>'sentence' ||
               case when (g->>'markdown_freed')::numeric > 0 then format(' Clearing it at the suggested prices would bring in about %s.', to_char((g->>'markdown_freed')::numeric, 'FM999,999,999,990')) else '' end,
               '/dashboard/inventory#dead-stock', 'dead-stock:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function inventory.ds_cfg(), inventory.ds_is_use(text, uuid), inventory.ds_items(uuid), inventory.ds_build(uuid),
  inventory.dead_stock_notify_all() from public, anon, authenticated;
revoke all on function inventory.dead_stock(uuid) from public, anon;
grant execute on function inventory.dead_stock(uuid) to authenticated;

select cron.schedule('dead-stock-weekly', '30 9 * * 1', 'select inventory.dead_stock_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'dead-stock-weekly');
