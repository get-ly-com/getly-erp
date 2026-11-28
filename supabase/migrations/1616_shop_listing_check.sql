-- 1616: Shop listing check.
-- One read-only list of the things a shopper would trip over in the online shop today: a product on sale for
-- nothing or below what it cost, a product that shows sold out, a pre-order whose ship date has passed, an
-- empty collection, no way to pay, bank transfer with no bank details. Each problem links to the page that
-- fixes it. Rules only, no AI, no scores. Reads the existing commerce tables; writes nothing.
-- Rebuilt from the Nov 26 "does our shop beat Shopify" question (that session built nothing).
-- Additive only: one new function. Undo: supabase/rollback/1616_shop_listing_check_down.sql

create or replace function commerce.listing_check(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  s commerce.settings;
  v_pay jsonb;
  v_online int;
  v_issues jsonb := '[]'::jsonb;
  v_items jsonb;
  v_products jsonb;
  v_units jsonb;
  v_count int;
begin
  perform commerce.require_reader(p_tenant);
  select * into s from commerce.settings where tenant_id = p_tenant;

  -- Products on sale online, not counting variant rows (a variant sells through its parent).
  select coalesce(jsonb_agg(jsonb_build_object('item_id', i.id, 'name', i.name, 'price', round(coalesce(i.price, 0), 2),
      'quantity', coalesce(i.quantity, 0), 'avg_cost', coalesce(i.avg_cost, 0),
      'photo', nullif(btrim(coalesce(p.photo_url, '')), ''), 'description', btrim(coalesce(p.description, '')),
      'preorder', coalesce(p.preorder, false), 'ships_on', p.preorder_ships_on,
      'is_bundle', exists (select 1 from commerce.bundles b where b.item_id = i.id and b.tenant_id = p_tenant),
      'has_variants', exists (select 1 from commerce.product_variants v where v.product_item_id = i.id and v.active and v.item_id is not null))), '[]'::jsonb)
    into v_products
  from commerce.products p
  join inventory.items i on i.id = p.item_id and i.tenant_id = p_tenant
  where p.tenant_id = p_tenant and p.online
    and not exists (select 1 from commerce.product_variants v where v.item_id = i.id and v.active);
  v_online := jsonb_array_length(v_products);

  -- What a shopper actually buys: the product itself, or each active variant of it. Bundles price and stock
  -- themselves from their parts, so they are left out of the price and stock checks.
  select coalesce(jsonb_agg(u), '[]'::jsonb) into v_units from (
    select lp.item_id, lp.name, lp.price, commerce.online_price(p_tenant, lp.item_id) as online_price, lp.quantity, lp.avg_cost, lp.preorder
    from jsonb_to_recordset(v_products) as lp(item_id uuid, name text, price numeric, quantity int, avg_cost numeric, preorder boolean, is_bundle boolean, has_variants boolean)
    where not lp.has_variants and not lp.is_bundle
    union all
    select vi.id,
      lp.name || coalesce(' – ' || coalesce(nullif(btrim(v.title), ''), nullif(concat_ws(' / ', nullif(v.option1, ''), nullif(v.option2, ''), nullif(v.option3, '')), '')), ''),
      round(coalesce(vi.price, 0), 2), commerce.online_price(p_tenant, vi.id), coalesce(vi.quantity, 0), coalesce(vi.avg_cost, 0), lp.preorder
    from jsonb_to_recordset(v_products) as lp(item_id uuid, name text, preorder boolean, is_bundle boolean, has_variants boolean)
    join commerce.product_variants v on v.product_item_id = lp.item_id and v.active and v.tenant_id = p_tenant
    join inventory.items vi on vi.id = v.item_id and vi.tenant_id = p_tenant
    where lp.has_variants and not lp.is_bundle) u;

  -- Shop-wide problems (only once the shop has an address)
  if s.tenant_id is not null then
    v_pay := commerce.pay_methods_for(p_tenant);
    if v_pay->'card' = 'null'::jsonb and not coalesce((v_pay->>'bank_transfer')::boolean, false)
       and not coalesce((v_pay->>'pay_on_delivery')::boolean, false) then
      v_issues := v_issues || jsonb_build_object('key', 'no_payment', 'severity', 'danger',
        'title', 'Shoppers have no way to pay',
        'line', coalesce(v_pay->>'card_off_reason', 'Card payments are off') || ' Bank transfer and pay on delivery are off too.',
        'href', '/dashboard/shop/payments', 'cta', 'Set up payments', 'count', 1, 'items', '[]'::jsonb);
    end if;
    if coalesce(s.bank_transfer, false) and btrim(coalesce(s.bank_details, '')) = '' then
      v_issues := v_issues || jsonb_build_object('key', 'bank_details', 'severity', 'danger',
        'title', 'Bank transfer is on but there are no bank details',
        'line', 'Shoppers who pick bank transfer are not told where to send the money.',
        'href', '/dashboard/shop/settings', 'cta', 'Add bank details', 'count', 1, 'items', '[]'::jsonb);
    end if;
    if not coalesce(s.delivery_enabled, true) and not coalesce(s.pickup_enabled, false) then
      v_issues := v_issues || jsonb_build_object('key', 'no_fulfilment', 'severity', 'danger',
        'title', 'Delivery and pickup are both off',
        'line', 'Shoppers cannot choose how to get their order.',
        'href', '/dashboard/shop/settings', 'cta', 'Turn one on', 'count', 1, 'items', '[]'::jsonb);
    end if;
    if nullif(btrim(coalesce(s.contact_email, '')), '') is null then
      v_issues := v_issues || jsonb_build_object('key', 'no_contact', 'severity', 'warn',
        'title', 'No contact email for shoppers',
        'line', 'Shoppers with a question about an order have nobody to write to.',
        'href', '/dashboard/shop/settings', 'cta', 'Add email', 'count', 1, 'items', '[]'::jsonb);
    end if;
  end if;

  -- Free by mistake: price is zero, so the product checks out for nothing.
  select count(*), coalesce(jsonb_agg(jsonb_build_object('id', item_id, 'name', name) order by name) filter (where rn <= 20), '[]'::jsonb)
    into v_count, v_items
  from (select u.*, row_number() over (order by u.name) rn from jsonb_to_recordset(v_units) as u(item_id uuid, name text, price numeric, online_price numeric, quantity int, avg_cost numeric, preorder boolean) where u.price <= 0) x;
  if v_count > 0 then
    v_issues := v_issues || jsonb_build_object('key', 'zero_price', 'severity', 'danger',
      'title', 'On sale online for nothing',
      'line', 'The price is zero, so shoppers can check out without paying for it.',
      'href', '/dashboard/shop/products', 'cta', 'Set prices', 'count', v_count, 'items', v_items);
  end if;

  -- Below cost: the price shoppers pay today (sale price included) is under the average cost.
  select count(*), coalesce(jsonb_agg(jsonb_build_object('id', item_id, 'name', name, 'price', online_price, 'cost', round(avg_cost, 2)) order by name) filter (where rn <= 20), '[]'::jsonb)
    into v_count, v_items
  from (select u.*, row_number() over (order by u.name) rn from jsonb_to_recordset(v_units) as u(item_id uuid, name text, price numeric, online_price numeric, quantity int, avg_cost numeric, preorder boolean)
        where u.price > 0 and u.avg_cost > 0 and coalesce(u.online_price, u.price) < round(u.avg_cost, 2)) x;
  if v_count > 0 then
    v_issues := v_issues || jsonb_build_object('key', 'below_cost', 'severity', 'danger',
      'title', 'Selling below what it cost you',
      'line', 'The price shoppers pay today, sale price included, is under the average cost in your stock.',
      'href', '/dashboard/shop/products', 'cta', 'Check prices', 'count', v_count, 'items', v_items);
  end if;

  -- Sold out: nothing on the shelf and not taking pre-orders, so shoppers can't add it to the cart.
  select count(*), coalesce(jsonb_agg(jsonb_build_object('id', item_id, 'name', name) order by name) filter (where rn <= 20), '[]'::jsonb)
    into v_count, v_items
  from (select u.*, row_number() over (order by u.name) rn from jsonb_to_recordset(v_units) as u(item_id uuid, name text, price numeric, online_price numeric, quantity int, avg_cost numeric, preorder boolean) where u.quantity <= 0 and not u.preorder) x;
  if v_count > 0 then
    v_issues := v_issues || jsonb_build_object('key', 'sold_out', 'severity', 'warn',
      'title', 'Shows as sold out',
      'line', 'No stock and not taking pre-orders, so shoppers can''t buy it. Restock it, allow pre-orders, or take it off the shop.',
      'href', '/dashboard/inventory/reorder', 'cta', 'Reorder', 'count', v_count, 'items', v_items);
  end if;

  -- Pre-order ship date already passed: shoppers are promised a date that is gone.
  select count(*), coalesce(jsonb_agg(jsonb_build_object('id', item_id, 'name', name, 'ships_on', ships_on) order by name) filter (where rn <= 20), '[]'::jsonb)
    into v_count, v_items
  from (select lp.*, row_number() over (order by lp.name) rn from jsonb_to_recordset(v_products) as lp(item_id uuid, name text, photo text, description text, preorder boolean, ships_on date)
        where lp.preorder and lp.ships_on is not null and lp.ships_on < current_date) x;
  if v_count > 0 then
    v_issues := v_issues || jsonb_build_object('key', 'preorder_late', 'severity', 'warn',
      'title', 'Pre-order ship date has passed',
      'line', 'The product page still promises a date that is already behind you.',
      'href', '/dashboard/shop/offers', 'cta', 'Update date', 'count', v_count, 'items', v_items);
  end if;

  -- Empty collection: shown in the shop, but nothing in it is on sale online.
  select count(*), coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name) order by name) filter (where rn <= 20), '[]'::jsonb)
    into v_count, v_items
  from (select c.id, c.name, row_number() over (order by c.name) rn from commerce.collections c
        where c.tenant_id = p_tenant and c.online
          and not exists (select 1 from commerce.collection_items ci join jsonb_to_recordset(v_products) as lp(item_id uuid) on lp.item_id = ci.item_id
                          where ci.collection_id = c.id and ci.tenant_id = p_tenant)) x;
  if v_count > 0 then
    v_issues := v_issues || jsonb_build_object('key', 'empty_collection', 'severity', 'warn',
      'title', 'Empty collection in the shop',
      'line', 'Shoppers who open it find nothing to buy.',
      'href', '/dashboard/shop/collections', 'cta', 'Add products', 'count', v_count, 'items', v_items);
  end if;

  -- No photo
  select count(*), coalesce(jsonb_agg(jsonb_build_object('id', item_id, 'name', name) order by name) filter (where rn <= 20), '[]'::jsonb)
    into v_count, v_items
  from (select lp.*, row_number() over (order by lp.name) rn from jsonb_to_recordset(v_products) as lp(item_id uuid, name text, photo text, description text, preorder boolean, ships_on date) where lp.photo is null) x;
  if v_count > 0 then
    v_issues := v_issues || jsonb_build_object('key', 'no_photo', 'severity', 'warn',
      'title', 'No photo',
      'line', 'Shoppers see a blank square instead of the product.',
      'href', '/dashboard/shop/products', 'cta', 'Add photos', 'count', v_count, 'items', v_items);
  end if;

  -- Thin description: none, or a few words.
  select count(*), coalesce(jsonb_agg(jsonb_build_object('id', item_id, 'name', name) order by name) filter (where rn <= 20), '[]'::jsonb)
    into v_count, v_items
  from (select lp.*, row_number() over (order by lp.name) rn from jsonb_to_recordset(v_products) as lp(item_id uuid, name text, photo text, description text, preorder boolean, ships_on date) where char_length(lp.description) < 30) x;
  if v_count > 0 then
    v_issues := v_issues || jsonb_build_object('key', 'thin_description', 'severity', 'info',
      'title', 'No real description',
      'line', 'Under 30 characters. A few lines on size, material or use answer the questions shoppers would ask.',
      'href', '/dashboard/shop/products', 'cta', 'Write one', 'count', v_count, 'items', v_items);
  end if;

  return jsonb_build_object(
    'shop_saved', s.tenant_id is not null,
    'shop_open', coalesce(s.enabled, false),
    'online_products', v_online,
    'issues', v_issues,
    'danger', (select count(*) from jsonb_array_elements(v_issues) e where e->>'severity' = 'danger'),
    'warn', (select count(*) from jsonb_array_elements(v_issues) e where e->>'severity' = 'warn'),
    'info', (select count(*) from jsonb_array_elements(v_issues) e where e->>'severity' = 'info'),
    'checked_at', now());
end;
$$;

revoke all on function commerce.listing_check(uuid) from public, anon;
grant execute on function commerce.listing_check(uuid) to authenticated;

notify pgrst, 'reload schema';
