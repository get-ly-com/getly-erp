-- 7230 Item Data Gaps.
--
-- Active stock items that are missing the basics: cost, barcode, tax code, unit or category. A missing cost makes margins and
-- stock value wrong, a missing tax code makes shop invoices wrong, a missing barcode slows the till and counts.
--
-- Reused, not rebuilt:
--   analytics.data_quality (932/1653) already checks items for a missing name or SKU, a duplicate SKU or barcode, a deleted
--   supplier or category, and "not updated in 12 months". This build does not repeat those; the card links to it.
--   The tax code comes from commerce.products.tax_rate_id / no_tax (the only per-item tax link) and accounting.tax_rates.
--   Extra barcodes come from inventory.item_barcodes and extra units from inventory.item_units.
--
-- Rules (no AI). An item is active when it has stock, moved in the last 365 days, or was created in the last 90 days.
--   cost      avg_cost is 0 or less
--   barcode   no barcode on the item and none in item_barcodes, only when the company uses barcodes on at least one item
--   tax       the company has an active tax rate and the item is in the shop (commerce.products) with no tax rate and not
--             marked no-tax, or its tax rate is deleted or inactive
--   unit      unit is blank, or still the default 'units' while other items use real units and the item has no item_units
--   category  no category, only when the company has categories
-- Lookalikes that do not fire: companies that never use barcodes or categories, items not in the shop, items with
-- an extra barcode or unit row, items with no stock and no movement for a year.
-- Report only: it never changes an item. Owners, admins and accountants, or anyone the inventory gate allows.

create or replace function inventory.ig7230_scan(p_tenant uuid)
returns table (item_id uuid, sku text, name text, quantity numeric, stock_value numeric, gaps text[])
language sql stable security definer set search_path to '' as $$
  with uses as (
    select
      exists (select 1 from inventory.items x where x.tenant_id = p_tenant and coalesce(trim(x.barcode), '') <> '')
        or exists (select 1 from inventory.item_barcodes b where b.tenant_id = p_tenant) as barcodes,
      exists (select 1 from inventory.categories c where c.tenant_id = p_tenant) as categories,
      exists (select 1 from accounting.tax_rates r where r.tenant_id = p_tenant and coalesce(r.is_active, true)) as taxes,
      exists (select 1 from inventory.items x where x.tenant_id = p_tenant and coalesce(trim(x.unit), '') not in ('', 'units')) as units
  ), active as (
    select it.* from inventory.items it
     where it.tenant_id = p_tenant
       and (coalesce(it.quantity, 0) > 0
            or it.created_at > now() - interval '90 days'
            or exists (select 1 from inventory.movements m where m.tenant_id = p_tenant and m.item_id = it.id
                         and m.created_at > now() - interval '365 days'))
  ), g as (
    select a.id, a.sku, a.name, a.quantity, a.stock_value,
      array_remove(array[
        case when coalesce(a.avg_cost, 0) <= 0 then 'cost' end,
        case when u.barcodes and coalesce(trim(a.barcode), '') = ''
              and not exists (select 1 from inventory.item_barcodes b where b.tenant_id = p_tenant and b.item_id = a.id) then 'barcode' end,
        case when u.taxes and exists (
               select 1 from commerce.products p where p.tenant_id = p_tenant and p.item_id = a.id and not coalesce(p.no_tax, false)
                  and (p.tax_rate_id is null
                       or not exists (select 1 from accounting.tax_rates r where r.id = p.tax_rate_id and r.tenant_id = p_tenant
                                        and coalesce(r.is_active, true)))) then 'tax' end,
        case when coalesce(trim(a.unit), '') = ''
              or (u.units and trim(a.unit) = 'units'
                  and not exists (select 1 from inventory.item_units iu where iu.tenant_id = p_tenant and iu.item_id = a.id)) then 'unit' end,
        case when u.categories and a.category_id is null then 'category' end
      ], null) gaps
    from active a cross join uses u
  )
  select g.id, g.sku, g.name, g.quantity::numeric, coalesce(g.stock_value, 0), g.gaps from g where cardinality(g.gaps) > 0
$$;

-- The whole answer for one company. No role check: callers are ig7230_item_gaps (checks) and the daily job.
create or replace function inventory.ig7230_build(p_tenant uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  with s as (select * from inventory.ig7230_scan(p_tenant)),
  act as (
    select count(*) n from inventory.items it
     where it.tenant_id = p_tenant
       and (coalesce(it.quantity, 0) > 0 or it.created_at > now() - interval '90 days'
            or exists (select 1 from inventory.movements m where m.tenant_id = p_tenant and m.item_id = it.id
                         and m.created_at > now() - interval '365 days'))
  )
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'active_items', (select n from act),
    'items_with_gaps', (select count(*) from s),
    'by_gap', jsonb_build_object(
      'cost', (select count(*) from s where 'cost' = any(s.gaps)),
      'barcode', (select count(*) from s where 'barcode' = any(s.gaps)),
      'tax', (select count(*) from s where 'tax' = any(s.gaps)),
      'unit', (select count(*) from s where 'unit' = any(s.gaps)),
      'category', (select count(*) from s where 'category' = any(s.gaps))),
    'stock_value_affected', (select round(coalesce(sum(s.stock_value), 0), 2) from s),
    'items', coalesce((select jsonb_agg(jsonb_build_object('item_id', t.item_id, 'sku', t.sku, 'name', t.name,
                         'quantity', t.quantity, 'stock_value', round(t.stock_value, 2), 'gaps', to_jsonb(t.gaps))
                         order by cardinality(t.gaps) desc, t.stock_value desc, t.name)
                       from (select * from s order by cardinality(s.gaps) desc, s.stock_value desc, s.name limit 50) t), '[]'::jsonb))
$$;

-- What the card calls
create or replace function inventory.ig7230_item_gaps(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if (select auth.uid()) is null or r is null
     or not (r in ('owner', 'admin', 'accountant') or access.gate(p_tenant, 'inventory.view') = 'allow') then
    raise exception 'Only owners, admins, accountants and stock managers can see item data gaps' using errcode = '42501';
  end if;
  return inventory.ig7230_build(p_tenant);
end $$;

-- Daily: tell the owners once a week when active items are missing cost or tax (the gaps that make numbers wrong).
create or replace function inventory.ig7230_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW'); v_cost int; v_tax int; v_all int;
begin
  for t in
    select distinct it.tenant_id from inventory.items it
     where exists (select 1 from public.tenant_members o where o.tenant_id = it.tenant_id and o.role = 'owner')
  loop
    begin
      g := inventory.ig7230_build(t.tenant_id);
      v_cost := (g->'by_gap'->>'cost')::int; v_tax := (g->'by_gap'->>'tax')::int; v_all := (g->>'items_with_gaps')::int;
      if v_cost + v_tax > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('%s active item%s missing key data', v_all, case when v_all = 1 then '' else 's' end),
               format('%s without a cost, %s without a tax code. Margins, stock value and shop invoices are wrong until they are filled in.', v_cost, v_tax),
               '/dashboard/inventory#item-gaps', 'itemgaps:' || v_key, 'insights'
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

revoke all on function inventory.ig7230_scan(uuid), inventory.ig7230_build(uuid), inventory.ig7230_notify_all()
  from public, anon, authenticated;
revoke all on function inventory.ig7230_item_gaps(uuid) from public, anon;
grant execute on function inventory.ig7230_item_gaps(uuid) to authenticated;

select cron.schedule('item-gaps-daily', '39 14 * * *', 'select inventory.ig7230_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'item-gaps-daily');
