-- 9160 Fuller purchase orders: discount per line, shipping fee, delivery address, payment terms, delivery terms (Incoterms),
-- terms and tags, plus custom fields on orders.
-- A discount is saved into the line's unit_price (the net price), next to list_price and discount_pct. A shipping fee is an
-- ordinary order line marked kind = 'shipping'. So budgets, receiving, matching and bills keep reading quantity x unit_price.

create or replace function pg_temp.patch(p_fn regprocedure, p_find text, p_new text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  if position(p_new in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times: %', p_fn, n, left(p_find, 80); end if;
  execute replace(d, p_find, p_new);
end $$;

alter table accounting.purchase_orders
  add column if not exists ship_to text check (length(ship_to) <= 500),
  add column if not exists payment_terms text check (length(payment_terms) <= 200),
  add column if not exists incoterm text check (incoterm in ('EXW', 'FCA', 'CPT', 'CIP', 'DAP', 'DPU', 'DDP', 'FAS', 'FOB', 'CFR', 'CIF')),
  add column if not exists incoterm_place text check (length(incoterm_place) <= 120),
  add column if not exists terms text check (length(terms) <= 4000),
  add column if not exists tags text[] not null default '{}' check (cardinality(tags) <= 10);

-- Works out each line's net price from its list price and discount. The browser's own sum is never trusted.
create or replace function accounting.po_price_lines(p_lines jsonb) returns jsonb
language plpgsql immutable set search_path to '' as $$
declare
  l jsonb; v_out jsonb := '[]'::jsonb; v_pct numeric;
  v_price constant text := '^\d{1,12}(\.\d{1,6})?$';
begin
  if jsonb_typeof(p_lines) is distinct from 'array' then raise exception 'Add at least one line'; end if;
  for l in select x from jsonb_array_elements(p_lines) with ordinality t(x, n) order by n loop
    if jsonb_typeof(l) <> 'object' then raise exception 'Add at least one line'; end if;
    if l->>'kind' = 'shipping' then
      v_out := v_out || jsonb_build_array((l - 'item_id' - 'uom' - 'discount_pct' - 'list_price') || '{"quantity": "1"}'::jsonb);
      continue;
    end if;
    l := l - 'kind';
    if coalesce(btrim(l->>'discount_pct'), '') = '' then
      v_out := v_out || jsonb_build_array(l - 'discount_pct' - 'list_price');
      continue;
    end if;
    if l->>'discount_pct' !~ '^\d{1,3}(\.\d{1,4})?$' or (l->>'discount_pct')::numeric > 100 then
      raise exception 'A discount must be between 0 and 100 percent';
    end if;
    if coalesce(l->>'list_price', '') !~ v_price then raise exception 'Enter the price before discount'; end if;
    v_pct := (l->>'discount_pct')::numeric;
    if v_pct = 0 then
      v_out := v_out || jsonb_build_array((l - 'discount_pct' - 'list_price') || jsonb_build_object('unit_price', l->>'list_price'));
    else
      v_out := v_out || jsonb_build_array(l || jsonb_build_object('unit_price', trim_scale(round((l->>'list_price')::numeric * (100 - v_pct) / 100, 6))::text));
    end if;
  end loop;
  if (select count(*) from jsonb_array_elements(v_out) x where x->>'kind' = 'shipping') > 1 then raise exception 'Add one shipping fee'; end if;
  return v_out;
end $$;

create or replace function accounting.save_purchase_order_full(p_tenant uuid, p_order uuid, p_vendor uuid, p_date date, p_expected date,
  p_currency text, p_rate numeric, p_lines jsonb, p_notes text, p_details jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare
  v_id uuid; d jsonb := coalesce(p_details, '{}'::jsonb); v_tags text[]; v_term text := nullif(upper(btrim(coalesce(p_details->>'incoterm', ''))), '');
begin
  perform accounting.require_member(p_tenant);
  if jsonb_typeof(d) <> 'object' then raise exception 'The order details can''t be read'; end if;
  if length(d->>'ship_to') > 500 then raise exception 'Keep the delivery address under 500 characters'; end if;
  if length(d->>'payment_terms') > 200 then raise exception 'Keep the payment terms under 200 characters'; end if;
  if length(d->>'incoterm_place') > 120 then raise exception 'Keep the place under 120 characters'; end if;
  if length(d->>'terms') > 4000 then raise exception 'Keep the terms under 4,000 characters'; end if;
  if v_term is not null and v_term not in ('EXW', 'FCA', 'CPT', 'CIP', 'DAP', 'DPU', 'DDP', 'FAS', 'FOB', 'CFR', 'CIF') then
    raise exception 'Choose delivery terms from the list';
  end if;
  if jsonb_typeof(coalesce(d->'tags', '[]'::jsonb)) <> 'array' then raise exception 'The tags can''t be read'; end if;
  select coalesce(array_agg(t order by t), '{}') into v_tags from (
    select distinct on (lower(btrim(x))) btrim(x) t from jsonb_array_elements_text(coalesce(d->'tags', '[]'::jsonb)) x where btrim(x) <> '') s;
  if cardinality(v_tags) > 10 then raise exception 'Use up to 10 tags'; end if;
  if exists (select 1 from unnest(v_tags) t where length(t) > 40) then raise exception 'Keep each tag under 40 characters'; end if;

  v_id := accounting.save_purchase_order(p_tenant, p_order, p_vendor, p_date, p_expected, p_currency, p_rate, accounting.po_price_lines(p_lines), p_notes);
  update accounting.purchase_orders set
      ship_to = nullif(btrim(d->>'ship_to'), ''), payment_terms = nullif(btrim(d->>'payment_terms'), ''), incoterm = v_term,
      incoterm_place = case when v_term is not null then nullif(btrim(d->>'incoterm_place'), '') end,
      terms = nullif(btrim(d->>'terms'), ''), tags = v_tags
    where id = v_id and tenant_id = p_tenant;
  return v_id;
end $$;

-- What the order form offers: places to deliver to, tags used before, and the usual terms
create or replace function accounting.order_form_options(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare b jsonb;
begin
  if not accounting.is_member_of(p_tenant) then raise exception 'Not found'; end if;
  b := accounting.document_branding_core(p_tenant);
  return jsonb_build_object(
    'addresses', case when nullif(btrim(coalesce(b->>'address', '')), '') is null then '[]'::jsonb
        else jsonb_build_array(jsonb_build_object('label', 'Company address', 'address', b->>'address')) end
      || coalesce((select jsonb_agg(jsonb_build_object('label', w.name, 'address', w.full_address) order by w.is_main desc, w.name)
        from (select l.name, l.is_main, concat_ws(', ', l.name, nullif(btrim(l.address), ''), nullif(btrim(l.city), ''), nullif(btrim(l.postcode), ''), nullif(btrim(l.country), '')) full_address
              from inventory.locations l where l.tenant_id = p_tenant and l.active and l.kind <> 'transit' and nullif(btrim(l.address), '') is not null) w), '[]'::jsonb),
    'tags', coalesce((select jsonb_agg(t order by t) from (select distinct t from accounting.purchase_orders o, unnest(o.tags) t where o.tenant_id = p_tenant limit 200) s), '[]'::jsonb),
    'payment_terms', b->>'payment_terms',
    'terms', (select o.terms from accounting.purchase_orders o where o.tenant_id = p_tenant and o.terms is not null order by o.created_at desc limit 1));
end $$;

-- The printed order: the same fields as before, plus list price, discount, shipping and terms
create or replace function accounting.document_purchase_order(p_tenant uuid, p_po uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare o accounting.purchase_orders; v jsonb; v_lines jsonb; v_sub numeric; v_ship numeric; v_off numeric;
begin
  if not accounting.is_member_of(p_tenant) then raise exception 'Not found'; end if;
  select * into o from accounting.purchase_orders where id = p_po and tenant_id = p_tenant;
  if o.id is null then raise exception 'Not found'; end if;
  select jsonb_build_object('name', x.name, 'email', x.email, 'phone', x.phone, 'address', x.address, 'tax_number', x.tax_number)
    into v from accounting.vendors x where x.id = o.vendor_id and x.tenant_id = p_tenant;

  with raw as (
    select n, l, l->>'kind' = 'shipping' as shipping,
      coalesce(nullif(l->>'quantity', '')::numeric, 0) as qty, coalesce(nullif(l->>'unit_price', '')::numeric, 0) as price,
      nullif(l->>'discount_pct', '')::numeric as pct,
      nullif(l->>'list_price', '')::numeric / coalesce(nullif(nullif(l->>'uom_factor', '')::numeric, 0), 1) as list
    from jsonb_array_elements(case when jsonb_typeof(o.line_items) = 'array' then o.line_items else '[]'::jsonb end) with ordinality as e(l, n)
  ), priced as (select *, round(qty * price, 2) as amount from raw)
  select coalesce(jsonb_agg(jsonb_build_object('description', l->>'description', 'quantity', qty, 'unit_price', price, 'amount', amount,
      'list_price', case when pct > 0 then round(list, 6) end, 'discount_pct', case when pct > 0 then pct end, 'shipping', coalesce(shipping, false),
      'tax', (select t.name from accounting.tax_rates t where t.tenant_id = p_tenant and t.id::text = nullif(l->>'tax_rate_id', ''))) order by n), '[]'::jsonb),
    coalesce(sum(amount), 0), coalesce(sum(amount) filter (where shipping), 0), coalesce(sum(round(qty * list, 2) - amount) filter (where pct > 0), 0)
  into v_lines, v_sub, v_ship, v_off from priced;

  return jsonb_build_object(
    'id', o.id, 'number', o.po_number, 'status', o.status, 'order_date', o.order_date, 'expected_date', o.expected_date,
    'currency', o.currency, 'notes', o.notes, 'total', o.amount,
    'subtotal', case when jsonb_array_length(v_lines) > 0 then v_sub else o.amount end,
    'tax', case when jsonb_array_length(v_lines) > 0 then greatest(round(o.amount - v_sub, 2), 0) else 0 end,
    'shipping', v_ship, 'discount', v_off,
    'ship_to', o.ship_to, 'payment_terms', o.payment_terms, 'incoterm', o.incoterm, 'incoterm_place', o.incoterm_place, 'terms', o.terms,
    'approved', o.status in ('approved', 'billed'),
    'approved_at', case when o.status in ('approved', 'billed') then o.decided_at end,
    'supplier_promised_date', o.supplier_promised_date,
    'vendor', coalesce(v, '{}'::jsonb), 'lines', v_lines);
end $$;

-- The supplier's private order page also shows where to deliver and on what terms
select pg_temp.patch('procure.portal_po(text)'::regprocedure, $a$'notes', po.notes,$a$,
  $b$'notes', po.notes, 'ship_to', po.ship_to, 'payment_terms', po.payment_terms, 'incoterm', concat_ws(' ', po.incoterm, po.incoterm_place), 'terms', po.terms,$b$);

-- Custom fields on orders
alter table core.record_fields drop constraint if exists record_fields_entity_check;
alter table core.record_fields add constraint record_fields_entity_check
  check (entity in ('customer', 'vendor', 'item', 'employee', 'location', 'receipt', 'purchase_order'));
select pg_temp.patch('core.record_field_save(uuid,jsonb)'::regprocedure, $a$, 'location', 'receipt')$a$, $b$, 'location', 'receipt', 'purchase_order')$b$);

revoke all on function accounting.po_price_lines(jsonb), accounting.save_purchase_order_full(uuid, uuid, uuid, date, date, text, numeric, jsonb, text, jsonb),
  accounting.order_form_options(uuid), accounting.document_purchase_order(uuid, uuid) from public, anon;
grant execute on function accounting.save_purchase_order_full(uuid, uuid, uuid, date, date, text, numeric, jsonb, text, jsonb),
  accounting.order_form_options(uuid), accounting.document_purchase_order(uuid, uuid) to authenticated;
revoke execute on function accounting.po_price_lines(jsonb) from authenticated;
