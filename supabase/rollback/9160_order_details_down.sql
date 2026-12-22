-- Undo 9160. Roll back 9162, 9161 and the screens first. Delivery addresses, terms, tags and custom fields on orders are lost.
-- Discounts stay in each line's net price and shipping fees stay as order lines, so order totals don't change.
create or replace function pg_temp.unpatch(p_fn regprocedure, p_find text, p_old text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times. Undo the later change first', p_fn, n; end if;
  execute replace(d, p_find, p_old);
end $$;
select pg_temp.unpatch('procure.portal_po(text)'::regprocedure,
  $b$'notes', po.notes, 'ship_to', po.ship_to, 'payment_terms', po.payment_terms, 'incoterm', concat_ws(' ', po.incoterm, po.incoterm_place), 'terms', po.terms,$b$, $a$'notes', po.notes,$a$);
delete from core.record_field_values where entity = 'purchase_order';
delete from core.record_fields where entity = 'purchase_order';
alter table core.record_fields drop constraint if exists record_fields_entity_check;
alter table core.record_fields add constraint record_fields_entity_check check (entity in ('customer', 'vendor', 'item', 'employee', 'location', 'receipt'));
select pg_temp.unpatch('core.record_field_save(uuid,jsonb)'::regprocedure, $a$, 'location', 'receipt', 'purchase_order')$a$, $b$, 'location', 'receipt')$b$);
drop function if exists accounting.save_purchase_order_full(uuid, uuid, uuid, date, date, text, numeric, jsonb, text, jsonb),
  accounting.po_price_lines(jsonb), accounting.order_form_options(uuid);
CREATE OR REPLACE FUNCTION accounting.document_purchase_order(p_tenant uuid, p_po uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE o accounting.purchase_orders; v jsonb; v_lines jsonb; v_sub numeric;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO o FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = p_tenant;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT jsonb_build_object('name', x.name, 'email', x.email, 'phone', x.phone, 'address', x.address, 'tax_number', x.tax_number)
    INTO v FROM accounting.vendors x WHERE x.id = o.vendor_id AND x.tenant_id = p_tenant;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'description', l->>'description',
      'quantity', coalesce(nullif(l->>'quantity', '')::numeric, 0),
      'unit_price', coalesce(nullif(l->>'unit_price', '')::numeric, 0),
      'amount', round(coalesce(nullif(l->>'quantity', '')::numeric, 0) * coalesce(nullif(l->>'unit_price', '')::numeric, 0), 2),
      'tax', (SELECT t.name FROM accounting.tax_rates t WHERE t.tenant_id = p_tenant
                AND t.id::text = nullif(l->>'tax_rate_id', ''))) ORDER BY n), '[]'::jsonb),
    coalesce(sum(round(coalesce(nullif(l->>'quantity', '')::numeric, 0) * coalesce(nullif(l->>'unit_price', '')::numeric, 0), 2)), 0)
  INTO v_lines, v_sub
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(o.line_items) = 'array' THEN o.line_items ELSE '[]'::jsonb END) WITH ORDINALITY AS e(l, n);

  RETURN jsonb_build_object(
    'id', o.id, 'number', o.po_number, 'status', o.status, 'order_date', o.order_date, 'expected_date', o.expected_date,
    'currency', o.currency, 'notes', o.notes, 'total', o.amount,
    'subtotal', CASE WHEN jsonb_array_length(v_lines) > 0 THEN v_sub ELSE o.amount END,
    'tax', CASE WHEN jsonb_array_length(v_lines) > 0 THEN greatest(round(o.amount - v_sub, 2), 0) ELSE 0 END,
    'approved', o.status IN ('approved', 'billed'),
    'approved_at', CASE WHEN o.status IN ('approved', 'billed') THEN o.decided_at END,
    'supplier_promised_date', o.supplier_promised_date,
    'vendor', coalesce(v, '{}'::jsonb), 'lines', v_lines);
END $function$
;
alter table accounting.purchase_orders drop column if exists ship_to, drop column if exists payment_terms, drop column if exists incoterm,
  drop column if exists incoterm_place, drop column if exists terms, drop column if exists tags;
