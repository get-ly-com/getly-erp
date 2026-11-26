-- A purchase order on the Inventory account (1400) could never become a bill: the PO form only
-- offered accounts, and prepare_bill requires a stock item on Inventory lines ("Choose a stock item
-- for lines on the Inventory account"). Found by the 2026-11-17 workflow test.
-- PO lines may now carry item_id (a stock item, whole quantity, booked to 1400), and
-- bill_purchase_order passes item_id and quantity through to the bill. Applied to production 2026-11-17.

CREATE OR REPLACE FUNCTION accounting.save_purchase_order(p_tenant uuid, p_order uuid, p_vendor uuid, p_date date, p_expected date, p_currency text, p_rate numeric, p_lines jsonb, p_notes text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  home TEXT := accounting.base_currency(p_tenant);
  code TEXT := upper(coalesce(nullif(trim(p_currency), ''), home));
  stock_account UUID := accounting.account_by_code(p_tenant, '1400');
  total NUMERIC;
  next_number BIGINT;
  saved UUID := p_order;
BEGIN
  PERFORM accounting.require_member(p_tenant);

  IF code !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Enter a three-letter currency code';
  END IF;
  IF code <> home AND coalesce(p_rate, 0) <= 0 THEN
    RAISE EXCEPTION 'Enter an exchange rate';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Vendor not found';
  END IF;
  IF jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Add at least one line';
  END IF;

  -- Stock lines: check the item and book them to Inventory
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_lines) l
    LEFT JOIN inventory.items i ON i.id::text = l->>'item_id' AND i.tenant_id = p_tenant
    WHERE coalesce(l->>'item_id', '') <> '' AND i.id IS NULL
  ) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_lines) l
    WHERE coalesce(l->>'item_id', '') <> '' AND coalesce(l->>'quantity', '') !~ '^\d+$'
  ) THEN
    RAISE EXCEPTION 'Stock lines need a whole quantity';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_lines) l
    WHERE coalesce(l->>'item_id', '') = '' AND l->>'account_id' = stock_account::text
  ) THEN
    RAISE EXCEPTION 'Choose a stock item for lines on the Inventory account';
  END IF;
  SELECT jsonb_agg(CASE WHEN coalesce(l->>'item_id', '') <> ''
      THEN l || jsonb_build_object('account_id', stock_account)
      ELSE l - 'item_id' END ORDER BY n)
    INTO p_lines
    FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(l, n);

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_lines) l
    LEFT JOIN accounting.accounts a
      ON a.id::text = l->>'account_id' AND a.tenant_id = p_tenant
      AND a.type IN ('expense', 'asset') AND a.code NOT IN ('1200', '1590') AND NOT a.is_cash
    WHERE a.id IS NULL OR coalesce((l->>'quantity')::numeric, 0) <= 0 OR coalesce((l->>'unit_price')::numeric, -1) < 0
  ) THEN
    RAISE EXCEPTION 'Each line needs an expense or asset account, a quantity and a price';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_lines) l
    LEFT JOIN accounting.tax_rates t ON t.id::text = l->>'tax_rate_id' AND t.tenant_id = p_tenant
    WHERE coalesce(l->>'tax_rate_id', '') <> '' AND t.id IS NULL
  ) THEN
    RAISE EXCEPTION 'Tax rate not found';
  END IF;

  SELECT sum(base + round(base * coalesce(rate, 0) / 100, 2)) INTO total
    FROM (
      SELECT round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2) AS base, t.rate
      FROM jsonb_array_elements(p_lines) l
      LEFT JOIN accounting.tax_rates t ON t.id::text = l->>'tax_rate_id'
    ) lines;

  IF saved IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 6));
    SELECT coalesce(max(substring(po_number FROM '\d+$')::bigint), 0) + 1 INTO next_number
      FROM accounting.purchase_orders WHERE tenant_id = p_tenant;

    INSERT INTO accounting.purchase_orders
        (tenant_id, po_number, vendor_id, order_date, expected_date, currency, exchange_rate,
         line_items, amount, notes, requested_by)
      VALUES (
        p_tenant, 'PO-' || lpad(next_number::text, 4, '0'), p_vendor, p_date, p_expected, code,
        CASE WHEN code = home THEN 1 ELSE p_rate END, p_lines, total, nullif(trim(p_notes), ''), auth.uid()
      )
      RETURNING id INTO saved;
  ELSE
    UPDATE accounting.purchase_orders
      SET vendor_id = p_vendor, order_date = p_date, expected_date = p_expected, currency = code,
        exchange_rate = CASE WHEN code = home THEN 1 ELSE p_rate END,
        line_items = p_lines, amount = total, notes = nullif(trim(p_notes), ''),
        status = 'draft', requested_by = auth.uid(), decided_by = NULL, decided_at = NULL, decision_note = NULL
      WHERE id = saved AND tenant_id = p_tenant AND status IN ('draft', 'rejected');
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Only draft or rejected orders can be changed';
    END IF;
  END IF;

  RETURN saved;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_purchase_order(p_tenant uuid, p_order uuid)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  purchase accounting.purchase_orders;
  new_bill UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);

  SELECT * INTO purchase FROM accounting.purchase_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR purchase.status <> 'approved' THEN
    RAISE EXCEPTION 'Only approved orders can become bills';
  END IF;

  INSERT INTO accounting.bills
      (tenant_id, vendor_id, vendor_ref, bill_date, currency, exchange_rate, line_items, amount, notes, po_id)
    SELECT p_tenant, purchase.vendor_id, purchase.po_number, current_date, purchase.currency, purchase.exchange_rate,
      jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'description', l->>'description',
        'account_id', l->>'account_id',
        'item_id', nullif(l->>'item_id', ''),
        'quantity', CASE WHEN coalesce(l->>'item_id', '') <> '' THEN l->'quantity' END,
        'amount', round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2),
        'tax_rate_id', nullif(l->>'tax_rate_id', ''),
        'cost_center_id', nullif(l->>'cost_center_id', '')
      ))), purchase.amount, 'From ' || purchase.po_number, p_order
    FROM jsonb_array_elements(purchase.line_items) l
    RETURNING id INTO new_bill;

  UPDATE accounting.purchase_orders SET status = 'billed' WHERE id = p_order;
  RETURN new_bill;
END;
$function$;
