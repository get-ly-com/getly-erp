-- 8689: margins net of credit notes + internal order settlement
--   a. margin_analysis takes off credit notes issued in the period (credit_date, not voided).
--      Credit notes have no lines of their own, so each is spread over its invoice's lines
--      pro rata, landing on the same product / customer / region / cost centre as the invoice.
--      The invoice itself may be from an earlier period; only its credit is counted then.
--      Credit notes do not reverse cost of sales, so cost is untouched. Output shape unchanged.
--   b. io_settle: one journal (source_type 'allocation', source_id = the order) moves the
--      order's net spend off the order: credit the same expense accounts, debit the same
--      accounts on a target cost centre, or one asset account (capitalise). Posted through
--      accounting.insert_entry (numbering, lock date, balancing). Lines are tagged
--      dims {internal_order, settlement:true} by pc_tag_line at insert time, because
--      insert_entry only accepts dimension-value ids in dims. Then the order is closed.
--      io_list leaves settlement lines out of 'spent' and shows what the order was settled to.

ALTER TABLE accounting.internal_orders ADD COLUMN IF NOT EXISTS settled_at TIMESTAMPTZ;
ALTER TABLE accounting.internal_orders ADD COLUMN IF NOT EXISTS settlement_entry_id UUID
  REFERENCES accounting.journal_entries(id) ON DELETE SET NULL;
ALTER TABLE accounting.internal_orders ADD COLUMN IF NOT EXISTS settled_to JSONB;

-- ---------------------------------------------------------------- a. margins
CREATE OR REPLACE FUNCTION accounting.margin_analysis(p_tenant UUID, p_from DATE, p_to DATE, p_by TEXT DEFAULT 'product')
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_rows JSONB; v_tot JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN RAISE EXCEPTION 'Choose a period'; END IF;
  IF p_to - p_from > 3660 THEN RAISE EXCEPTION 'Pick up to ten years'; END IF;
  IF p_by NOT IN ('product', 'customer', 'region', 'cost_centre') THEN RAISE EXCEPTION 'Group by product, customer, region or cost centre'; END IF;

  WITH cn AS (
    -- credit notes issued in the period, net of tax, in base currency at the invoice's rate
    SELECT n.invoice_id, sum(greatest(coalesce(n.amount, 0) - coalesce(n.tax_amount, 0), 0)) net
    FROM accounting.credit_notes n
    WHERE n.tenant_id = p_tenant AND n.voided_at IS NULL AND n.credit_date BETWEEN p_from AND p_to
    GROUP BY n.invoice_id
  ), inv AS (
    SELECT i.id, i.customer_id, coalesce(i.customer_name, 'No customer') customer_name, i.cost_center_id,
           coalesce(i.exchange_rate, 1) rate,
           coalesce(i.subtotal, coalesce(i.amount, 0) - coalesce(i.tax_amount, 0)) net,
           coalesce(i.invoice_date, i.created_at::date) BETWEEN p_from AND p_to in_period,
           coalesce(cn.net, 0) * coalesce(i.exchange_rate, 1) credited,
           CASE WHEN jsonb_typeof(i.line_items) = 'array' AND jsonb_array_length(i.line_items) > 0 THEN i.line_items
                ELSE jsonb_build_array(jsonb_build_object('quantity', 1, 'unit_price', coalesce(i.subtotal, i.amount, 0), 'description', coalesce(i.description, 'Invoice'))) END items
    FROM accounting.invoices i
    LEFT JOIN cn ON cn.invoice_id = i.id
    WHERE i.tenant_id = p_tenant
      AND ((i.status IN ('sent', 'partial', 'paid') AND coalesce(i.invoice_date, i.created_at::date) BETWEEN p_from AND p_to)
           OR (cn.invoice_id IS NOT NULL AND i.status NOT IN ('draft', 'void')))
  ), li AS (
    SELECT inv.*, ord,
           coalesce(nullif(e->>'quantity', '')::numeric, 1) qty,
           coalesce(nullif(e->>'quantity', '')::numeric, 1) * coalesce(nullif(e->>'unit_price', '')::numeric, 0) raw,
           CASE WHEN (e->>'item_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                THEN (e->>'item_id')::uuid END item_id,
           left(coalesce(e->>'description', ''), 80) descr
    FROM inv CROSS JOIN LATERAL jsonb_array_elements(inv.items) WITH ORDINALITY AS x(e, ord)
  ), li2 AS (
    SELECT li.*, it.name item_name, coalesce(it.standard_cost, it.avg_cost, 0) * li.qty est_cost,
           sum(li.raw) OVER (PARTITION BY li.id) inv_raw,
           count(*) OVER (PARTITION BY li.id) inv_lines
    FROM li LEFT JOIN inventory.items it ON it.id = li.item_id AND it.tenant_id = p_tenant
  ), cogs AS (
    SELECT e.source_id inv_id, sum(l.debit - l.credit) amt
    FROM inv
    JOIN accounting.journal_entries e ON e.source_type = 'invoice_cost' AND e.source_id = inv.id AND e.tenant_id = p_tenant
    JOIN accounting.journal_lines l ON l.entry_id = e.id
    JOIN accounting.accounts a ON a.id = l.account_id AND a.type IN ('expense', 'cost_of_sales')
    WHERE inv.in_period
    GROUP BY e.source_id
  ), shared AS (
    SELECT l.*, CASE WHEN l.inv_raw = 0 THEN 1.0 / l.inv_lines ELSE l.raw / l.inv_raw END share
    FROM li2 l
  ), lines AS (
    SELECT l.*,
      CASE WHEN l.in_period THEN l.share * l.net * l.rate ELSE 0 END - l.share * l.credited revenue,
      CASE WHEN NOT l.in_period THEN 0
           WHEN c.amt IS NOT NULL THEN
             c.amt * CASE WHEN sum(l.est_cost) OVER (PARTITION BY l.id) > 0
                          THEN l.est_cost / sum(l.est_cost) OVER (PARTITION BY l.id)
                          WHEN l.inv_raw > 0 THEN l.raw / l.inv_raw ELSE 0 END
           ELSE l.est_cost END cost,
      l.in_period AND c.amt IS NULL estimated
    FROM shared l LEFT JOIN cogs c ON c.inv_id = l.id
  ), keyed AS (
    SELECT CASE p_by
        WHEN 'product' THEN coalesce(l.item_id::text, 'other:' || lower(nullif(btrim(l.descr), '')), 'other')
        WHEN 'customer' THEN coalesce(l.customer_id::text, 'none')
        WHEN 'region' THEN lower(coalesce(cu.region, tp.country, 'Not set'))
        ELSE coalesce(coalesce(l.cost_center_id, cu.default_cost_center_id)::text, 'none') END k,
      CASE p_by
        WHEN 'product' THEN coalesce(l.item_name, nullif(btrim(l.descr), ''), 'Other lines')
        WHEN 'customer' THEN coalesce(cu.name, l.customer_name)
        WHEN 'region' THEN coalesce(cu.region, tp.country, 'Not set')
        ELSE coalesce((SELECT code || ' ' || name FROM accounting.cost_centers WHERE id = coalesce(l.cost_center_id, cu.default_cost_center_id)), 'No cost centre') END label,
      CASE WHEN l.in_period THEN l.id END inv_id, l.revenue, l.cost, l.estimated
    FROM lines l
    LEFT JOIN accounting.customers cu ON cu.id = l.customer_id AND cu.tenant_id = p_tenant
    LEFT JOIN LATERAL (SELECT country FROM accounting.tax_customer_profiles
      WHERE customer_id = l.customer_id AND tenant_id = p_tenant ORDER BY updated_at DESC NULLS LAST LIMIT 1) tp ON true
  ), grouped AS (
    SELECT k, min(label) label, round(sum(revenue), 2) revenue, round(sum(cost), 2) cost,
           count(DISTINCT inv_id) invoices, bool_or(estimated) has_estimate
    FROM keyed GROUP BY k
  )
  SELECT
    coalesce((SELECT jsonb_agg(jsonb_build_object('key', k, 'label', label, 'revenue', revenue, 'cost', cost,
        'margin', revenue - cost, 'margin_pct', CASE WHEN revenue = 0 THEN NULL ELSE round(100 * (revenue - cost) / revenue, 1) END,
        'invoices', invoices, 'estimated', has_estimate) ORDER BY revenue DESC)
      FROM (SELECT * FROM grouped ORDER BY revenue DESC LIMIT 500) g), '[]'::jsonb),
    (SELECT jsonb_build_object('revenue', coalesce(sum(revenue), 0), 'cost', coalesce(sum(cost), 0),
        'margin', coalesce(sum(revenue) - sum(cost), 0),
        'margin_pct', CASE WHEN coalesce(sum(revenue), 0) = 0 THEN NULL ELSE round(100 * (sum(revenue) - sum(cost)) / sum(revenue), 1) END,
        'groups', count(*)) FROM grouped)
  INTO v_rows, v_tot;

  RETURN jsonb_build_object('by', p_by, 'from', p_from, 'to', p_to, 'rows', v_rows, 'totals', v_tot,
    'currency', accounting.base_currency(p_tenant));
END $function$;

-- ---------------------------------------------------------------- b. settlement tagging
-- Same as 8680, plus: lines of an order settlement entry (source 'allocation', source_id = an
-- internal order of this company) get {internal_order, settlement:true}.
CREATE OR REPLACE FUNCTION accounting.pc_tag_line()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_io UUID;
BEGIN
  SELECT o.id INTO v_io
    FROM accounting.journal_entries e
    JOIN accounting.internal_orders o ON o.id = e.source_id AND o.tenant_id = e.tenant_id
   WHERE e.id = NEW.entry_id AND e.tenant_id = NEW.tenant_id AND e.source_type = 'allocation';
  IF v_io IS NOT NULL THEN
    NEW.dims := coalesce(NEW.dims, '{}'::jsonb) || jsonb_build_object('internal_order', v_io, 'settlement', true);
    IF NEW.cost_center_id IS NULL THEN
      NEW.cost_center_id := accounting.pc_derive(NEW.tenant_id, NEW.entry_id, NEW.account_id);
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.cost_center_id IS NULL THEN
    NEW.cost_center_id := accounting.pc_derive(NEW.tenant_id, NEW.entry_id, NEW.account_id);
  END IF;
  IF NEW.dims IS NULL OR NOT (NEW.dims ? 'internal_order') THEN
    v_io := accounting.io_for_entry(NEW.tenant_id, NEW.entry_id);
    IF v_io IS NOT NULL THEN
      NEW.dims := coalesce(NEW.dims, '{}'::jsonb) || jsonb_build_object('internal_order', v_io);
    END IF;
  END IF;
  RETURN NEW;
END $function$;

-- ---------------------------------------------------------------- b. settle and close
CREATE OR REPLACE FUNCTION accounting.io_settle(p_tenant UUID, p_id UUID, p_target_kind TEXT, p_target UUID, p_date DATE)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  o accounting.internal_orders;
  v_lines JSONB;
  v_total NUMERIC;
  v_entry UUID;
  v_label TEXT;
  v_lock DATE;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_target_kind NOT IN ('cost_centre', 'asset_account') THEN RAISE EXCEPTION 'Settle to a cost centre or an asset account'; END IF;
  IF p_target IS NULL THEN RAISE EXCEPTION 'Choose where to settle the order'; END IF;
  IF p_date IS NULL THEN RAISE EXCEPTION 'Choose a settlement date'; END IF;

  SELECT * INTO o FROM accounting.internal_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Internal order not found'; END IF;
  IF o.settled_at IS NOT NULL OR o.settlement_entry_id IS NOT NULL THEN RAISE EXCEPTION 'This order is already settled'; END IF;

  SELECT lock_date INTO v_lock FROM accounting.settings WHERE tenant_id = p_tenant;
  IF v_lock IS NOT NULL AND p_date <= v_lock THEN
    RAISE EXCEPTION 'The books are locked through %. Use a later date.', v_lock;
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.close_periods cp WHERE cp.tenant_id = p_tenant
              AND cp.period_month = date_trunc('month', p_date)::date AND cp.status = 'closed') THEN
    RAISE EXCEPTION 'That month is closed. Use a date in an open month.';
  END IF;

  IF p_target_kind = 'cost_centre' THEN
    SELECT code || ' ' || name INTO v_label FROM accounting.cost_centers WHERE id = p_target AND tenant_id = p_tenant AND is_active;
    IF v_label IS NULL THEN RAISE EXCEPTION 'Cost centre not found'; END IF;
  ELSE
    SELECT coalesce(code || ' ', '') || name INTO v_label FROM accounting.accounts
     WHERE id = p_target AND tenant_id = p_tenant AND type = 'asset' AND is_active;
    IF v_label IS NULL THEN RAISE EXCEPTION 'Choose an asset account'; END IF;
  END IF;

  -- Net spend on the order, by expense account and cost centre (settlement lines left out)
  WITH net AS (
    SELECT l.account_id, l.cost_center_id, round(sum(l.debit - l.credit), 2) amt
    FROM accounting.journal_lines l
    JOIN accounting.accounts a ON a.id = l.account_id AND a.tenant_id = p_tenant
     AND a.type IN ('expense', 'cost_of_sales', 'other_expense')
    WHERE l.tenant_id = p_tenant AND l.dims->>'internal_order' = p_id::text
      AND NOT coalesce((l.dims->>'settlement')::boolean, false)
    GROUP BY l.account_id, l.cost_center_id
    HAVING round(sum(l.debit - l.credit), 2) <> 0
  ), off AS (   -- take it off the order
    SELECT jsonb_build_object('account_id', account_id, 'cost_center_id', cost_center_id,
             'debit', greatest(-amt, 0), 'credit', greatest(amt, 0)) j FROM net
  ), onto AS (  -- put it on the target
    SELECT jsonb_build_object('account_id', account_id, 'cost_center_id', p_target,
             'debit', greatest(sum(amt), 0), 'credit', greatest(-sum(amt), 0)) j
      FROM net WHERE p_target_kind = 'cost_centre' GROUP BY account_id HAVING sum(amt) <> 0
    UNION ALL
    SELECT jsonb_build_object('account_id', p_target,
             'debit', greatest(sum(amt), 0), 'credit', greatest(-sum(amt), 0))
      FROM net WHERE p_target_kind = 'asset_account' HAVING coalesce(sum(amt), 0) <> 0
  )
  SELECT (SELECT jsonb_agg(j) FROM (SELECT j FROM off UNION ALL SELECT j FROM onto) q),
         (SELECT coalesce(sum(amt), 0) FROM net)
  INTO v_lines, v_total;

  IF v_lines IS NULL OR v_total <= 0 THEN RAISE EXCEPTION 'Nothing to settle on this order'; END IF;

  v_entry := accounting.insert_entry(p_tenant, p_date,
    left('Settle internal order ' || o.code || ' to ' || v_label, 500),
    'allocation', p_id, NULL, v_lines);

  UPDATE accounting.internal_orders
     SET settled_at = now(), settlement_entry_id = v_entry,
         settled_to = jsonb_build_object('kind', p_target_kind, 'id', p_target, 'label', v_label, 'amount', v_total, 'date', p_date),
         status = 'closed', closed_at = coalesce(closed_at, now())
   WHERE id = p_id AND tenant_id = p_tenant;

  RETURN jsonb_build_object('entry_id', v_entry, 'amount', v_total, 'settled_to', v_label);
END $function$;

-- ---------------------------------------------------------------- io_list (settlement aware)
CREATE OR REPLACE FUNCTION accounting.io_list(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('id', o.id, 'code', o.code, 'name', o.name, 'budget', o.budget, 'status', o.status,
      'cost_center_id', o.cost_center_id, 'start_date', o.start_date, 'end_date', o.end_date, 'notes', o.notes,
      'spent', coalesce(s.spent, 0), 'left', o.budget - coalesce(s.spent, 0),
      'used_pct', CASE WHEN o.budget = 0 THEN NULL ELSE round(100 * coalesce(s.spent, 0) / o.budget, 1) END,
      'settled_at', o.settled_at, 'settlement_entry_id', o.settlement_entry_id, 'settled_to', o.settled_to,
      'docs', (SELECT count(*) FROM accounting.expenses x WHERE x.internal_order_id = o.id)
            + (SELECT count(*) FROM accounting.bills b WHERE b.internal_order_id = o.id))
      ORDER BY o.status, o.code)
    FROM accounting.internal_orders o
    LEFT JOIN LATERAL (
      SELECT sum(l.debit - l.credit) spent FROM accounting.journal_lines l
      JOIN accounting.accounts a ON a.id = l.account_id AND a.type IN ('expense', 'cost_of_sales', 'other_expense')
      WHERE l.tenant_id = p_tenant AND l.dims->>'internal_order' = o.id::text
        AND NOT coalesce((l.dims->>'settlement')::boolean, false)) s ON true
    WHERE o.tenant_id = p_tenant), '[]'::jsonb);
END $function$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION accounting.pc_tag_line() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.margin_analysis(UUID, DATE, DATE, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.io_list(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.io_settle(UUID, UUID, TEXT, UUID, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.margin_analysis(UUID, DATE, DATE, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.io_list(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.io_settle(UUID, UUID, TEXT, UUID, DATE) TO authenticated;
