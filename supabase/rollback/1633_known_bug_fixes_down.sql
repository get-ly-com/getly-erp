-- Undo 1633 (known bug fixes). Puts back the exact previous definitions of procure.on_order and
-- procure.supplier_scorecard (saved from the live database with pg_get_functiondef on 2026-11-28, with their grants)
-- and removes the functions 1633 added. Nothing else is touched.

-- procure.on_order: previous definition (CREATE OR REPLACE keeps its grants: postgres only, as before)
CREATE OR REPLACE FUNCTION procure.on_order(p_tenant uuid)
 RETURNS TABLE(item_id uuid, quantity numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH pol AS (
    SELECT p.id AS po, (l->>'item_id')::uuid AS item_id, sum((l->>'quantity')::numeric) AS q
    FROM accounting.purchase_orders p, jsonb_array_elements(p.line_items) l
    WHERE p.tenant_id = p_tenant AND p.status IN ('draft', 'pending', 'approved', 'billed') AND procure.is_uuid(l->>'item_id')
    GROUP BY 1, 2
  ), rec AS (
    SELECT rc.po_id AS po, rl.item_id, sum(rl.quantity - rl.rejected) AS q
    FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id WHERE rc.tenant_id = p_tenant GROUP BY 1, 2
  ), bil AS (
    SELECT b.po_id AS po, (l->>'item_id')::uuid AS item_id, sum((l->>'quantity')::numeric) AS q
    FROM accounting.bills b, jsonb_array_elements(b.line_items) l
    WHERE b.tenant_id = p_tenant AND b.po_id IS NOT NULL AND b.status IN ('open', 'partial', 'paid') AND procure.is_uuid(l->>'item_id')
    GROUP BY 1, 2
  )
  SELECT pol.item_id, sum(greatest(pol.q - greatest(coalesce(rec.q, 0), coalesce(bil.q, 0)), 0))
  FROM pol LEFT JOIN rec ON rec.po = pol.po AND rec.item_id = pol.item_id LEFT JOIN bil ON bil.po = pol.po AND bil.item_id = pol.item_id
  GROUP BY 1
$function$;

-- procure.supplier_scorecard: previous definition (return type differs, so drop and re-create; grants as before)
DROP FUNCTION IF EXISTS procure.supplier_scorecard(uuid);
CREATE OR REPLACE FUNCTION procure.supplier_scorecard(p_tenant uuid)
 RETURNS TABLE(vendor_id uuid, name text, score numeric, on_time_pct numeric, quality_score numeric, price_variance_pct numeric, lead_days integer, observed_lead_days numeric, deliveries bigint, orders bigint, spend numeric, rejected bigint, received bigint, quotes bigint, quotes_won bigint, risk_level text, last_delivery date, notes text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
#variable_conflict use_column
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN QUERY
  WITH m AS (
    SELECT v.id AS vid, v.name AS vname,
      coalesce(round(100.0 * count(DISTINCT b.id) FILTER (WHERE coalesce(b.due_date, current_date) >= current_date)
        / nullif(count(DISTINCT b.id), 0), 1), 0) AS on_time,
      coalesce(round(avg(current_date - b.bill_date)::numeric, 1), 0) AS lead_avg,
      count(DISTINCT b.id) AS bills,
      coalesce(sum(b.amount), 0)::numeric AS spent,
      max(b.bill_date) AS last_bill
    FROM accounting.vendors v
    LEFT JOIN accounting.bills b ON b.vendor_id = v.id AND b.tenant_id = p_tenant
    WHERE v.tenant_id = p_tenant AND v.is_active
    GROUP BY v.id, v.name
  )
  SELECT m.vid, m.vname, round(m.on_time * 0.5 + 95 * 0.3 + 100 * 0.2, 1), m.on_time, 95::numeric, 0::numeric,
    30, m.lead_avg, m.bills, m.bills, m.spent, 0::bigint, m.bills, 0::bigint, 0::bigint,
    CASE WHEN m.on_time < 85 THEN 'red' WHEN m.on_time < 90 THEN 'yellow' ELSE 'green' END,
    m.last_bill, NULL::text
  FROM m
  ORDER BY 3 DESC, 2;
END $function$;
REVOKE ALL ON FUNCTION procure.supplier_scorecard(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION procure.supplier_scorecard(uuid) TO authenticated;

-- Functions 1633 added
DROP FUNCTION IF EXISTS procure.on_order_skipped(uuid);
DROP FUNCTION IF EXISTS procure.safe_qty(text);
DROP FUNCTION IF EXISTS accounting.ai_srv_begin(uuid, text);
DROP FUNCTION IF EXISTS accounting.ai_srv_record(uuid, text, text, integer, integer);

delete from supabase_migrations.schema_migrations where name = '1633_known_bug_fixes';
notify pgrst, 'reload schema';
