-- 1660: procure.receive failed with 'Choose where the goods arrived' on a company's first receipt when it had no
-- inventory location yet. inventory.main_location() inserted the main warehouse inside the same SELECT that looked
-- it up, and that statement's snapshot could not see the new row. Resolve the location id first. No other change.

CREATE OR REPLACE FUNCTION procure.receive(p_tenant uuid, p_po uuid, p_data jsonb)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  po accounting.purchase_orders;
  place inventory.locations;
  v_place_id UUID;
  v_date DATE := coalesce(nullif(p_data->>'received_on', '')::date, current_date);
  v_lines JSONB := p_data->'lines';
  tol NUMERIC := (procure.cfg(p_tenant)).qty_tolerance_pct;
  next_number INT;
  saved UUID;
  over RECORD;
  it RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF po.status NOT IN ('approved', 'billed') THEN RAISE EXCEPTION 'Only approved orders can be received'; END IF;
  -- main_location() may insert the main warehouse; resolve it in its own statement so the lookup below sees the row.
  v_place_id := CASE WHEN procure.is_uuid(p_data->>'location_id') THEN (p_data->>'location_id')::uuid ELSE inventory.main_location(p_tenant) END;
  SELECT * INTO place FROM inventory.locations
    WHERE id = v_place_id
      AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose where the goods arrived'; END IF;
  IF NOT place.active THEN RAISE EXCEPTION '% is archived', place.name; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The receipt date can''t be in the future'; END IF;
  IF v_date < po.order_date THEN RAISE EXCEPTION 'Goods can''t arrive before the order date'; END IF;
  IF length(p_data->>'delivery_ref') > 60 THEN RAISE EXCEPTION 'Keep the delivery note number under 60 characters'; END IF;
  IF length(p_data->>'notes') > 500 THEN RAISE EXCEPTION 'Keep the notes under 500 characters'; END IF;
  IF jsonb_typeof(v_lines) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Enter what arrived'; END IF;
  v_lines := inventory.uom_receipt_lines(p_tenant, po, v_lines);
  v_lines := (SELECT coalesce(jsonb_agg(l), '[]'::jsonb) FROM jsonb_array_elements(v_lines) l
    WHERE coalesce(nullif(l->>'quantity', ''), '0') <> '0' OR coalesce(nullif(l->>'rejected', ''), '0') <> '0');
  IF jsonb_array_length(v_lines) = 0 THEN RAISE EXCEPTION 'Enter how many arrived on at least one line'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l
    WHERE coalesce(l->>'po_line', '') !~ '^\d{1,4}$' OR (l->>'po_line')::int NOT BETWEEN 1 AND jsonb_array_length(po.line_items)) THEN
    RAISE EXCEPTION 'That line isn''t on %', po.po_number;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l
    WHERE coalesce(nullif(l->>'quantity', ''), '0') !~ '^\d{1,9}(\.\d{1,2})?$' OR coalesce(nullif(l->>'rejected', ''), '0') !~ '^\d{1,9}(\.\d{1,2})?$'
      OR coalesce(nullif(l->>'rejected', ''), '0')::numeric > coalesce(nullif(l->>'quantity', ''), '0')::numeric) THEN
    RAISE EXCEPTION 'Quantities are zero or more, and you can''t reject more than arrived';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l
    WHERE procure.is_uuid(po.line_items->((l->>'po_line')::int - 1)->>'item_id')
      AND (coalesce(nullif(l->>'quantity', ''), '0')::numeric <> trunc(coalesce(nullif(l->>'quantity', ''), '0')::numeric)
        OR coalesce(nullif(l->>'rejected', ''), '0')::numeric <> trunc(coalesce(nullif(l->>'rejected', ''), '0')::numeric))) THEN
    RAISE EXCEPTION 'Stock items need whole quantities';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE coalesce(l->>'bin_id', '') <> ''
    AND (NOT procure.is_uuid(l->>'bin_id') OR NOT EXISTS (SELECT 1 FROM procure.bins b WHERE b.id = (l->>'bin_id')::uuid AND b.location_id = place.id))) THEN
    RAISE EXCEPTION 'That bin isn''t in %', place.name;
  END IF;

  SELECT o.l->>'description' AS description, (o.l->>'quantity')::numeric AS ordered, coalesce(done.q, 0) AS prior, sum(coalesce(nullif(x->>'quantity', ''), '0')::numeric - coalesce(nullif(x->>'rejected', ''), '0')::numeric) AS adding
    INTO over
    FROM jsonb_array_elements(v_lines) x
    JOIN LATERAL (SELECT po.line_items->((x->>'po_line')::int - 1) AS l) o ON true
    LEFT JOIN LATERAL (SELECT sum(rl.quantity - rl.rejected) AS q FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id
      WHERE rc.po_id = po.id AND rl.po_line = (x->>'po_line')::int) done ON true
    GROUP BY (x->>'po_line')::int, o.l, done.q
    HAVING coalesce(done.q, 0) + sum(coalesce(nullif(x->>'quantity', ''), '0')::numeric - coalesce(nullif(x->>'rejected', ''), '0')::numeric)
      > (o.l->>'quantity')::numeric * (1 + tol / 100)
    LIMIT 1;
  IF over.description IS NOT NULL THEN
    RAISE EXCEPTION '%: that would be % received, but % ordered on %', over.description, procure.num(over.prior + over.adding),
      procure.num(over.ordered), po.po_number;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 6903));
  SELECT coalesce(max(number), 0) + 1 INTO next_number FROM procure.receipts WHERE tenant_id = p_tenant;
  INSERT INTO procure.receipts (tenant_id, number, po_id, location_id, received_on, delivery_ref, notes, received_by)
    VALUES (p_tenant, next_number, po.id, place.id, v_date, nullif(btrim(coalesce(p_data->>'delivery_ref', '')), ''),
      nullif(btrim(coalesce(p_data->>'notes', '')), ''), auth.uid())
    RETURNING id INTO saved;
  INSERT INTO procure.receipt_lines (tenant_id, receipt_id, po_line, item_id, description, quantity, rejected, reject_reason, bin_id)
    SELECT p_tenant, saved, (x->>'po_line')::int,
      CASE WHEN procure.is_uuid(o->>'item_id') THEN (o->>'item_id')::uuid END, o->>'description',
      coalesce(nullif(x->>'quantity', ''), '0')::numeric, coalesce(nullif(x->>'rejected', ''), '0')::numeric,
      nullif(btrim(coalesce(x->>'reject_reason', '')), ''),
      CASE WHEN procure.is_uuid(x->>'bin_id') THEN (x->>'bin_id')::uuid END
    FROM jsonb_array_elements(v_lines) x, LATERAL (SELECT po.line_items->((x->>'po_line')::int - 1) AS o) ol;

  INSERT INTO procure.item_bins (tenant_id, item_id, location_id, bin_id)
    SELECT DISTINCT ON (rl.item_id) p_tenant, rl.item_id, place.id, rl.bin_id FROM procure.receipt_lines rl
    WHERE rl.receipt_id = saved AND rl.item_id IS NOT NULL AND rl.bin_id IS NOT NULL
    ON CONFLICT (item_id, location_id) DO NOTHING;

  FOR it IN SELECT DISTINCT item_id FROM procure.receipt_lines WHERE receipt_id = saved AND item_id IS NOT NULL ORDER BY 1 LOOP
    PERFORM procure.sync_grni(p_tenant, po.id, it.item_id, place.id, saved, NULL);
  END LOOP;
  RETURN json_build_object('id', saved, 'number', procure.ref('GR', next_number), 'po_number', po.po_number);
END;
$function$;
