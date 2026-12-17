-- Gap 394-register item "E-invoicing for 30+ countries" (Tax Compliance, CRITICAL).
--
-- The einvoice schema already runs eleven live country adapters (ZATCA/SA, ETA/EG, eTIMS/KE,
-- KSeF/PL, FBR Digital Invoicing + POS/PK, MyInvois/MY, GST-IRP/IN, VERI*FACTU/ES, myDATA/GR,
-- DIAN/CO) plus Italy SDI, UAE and two generic frameworks (direct_submissions, gateway_submissions)
-- for everything else, each with its own claim/attempts/next_attempt_at retry queue and its own
-- per-scheme "_overview"/"_srv_due" functions. What is missing is a single place for an accountant
-- to see every stuck or overdue e-invoice across every scheme at once -- today they would have to
-- check nine different tables one at a time. This migration adds that one read-only view: no new
-- table, reuses the existing einvoice.require_viewer() membership check used by every other
-- einvoice function, so it carries the same access rule (any tenant member, i.e. owner/admin/
-- accountant/viewer) as the rest of this schema.

CREATE OR REPLACE FUNCTION einvoice.compliance_dashboard(p_tenant uuid, p_stuck_after_hours integer DEFAULT 24)
RETURNS TABLE (
  scheme text,
  document_number text,
  status text,
  attempts integer,
  next_attempt_at timestamptz,
  created_at timestamptz,
  hours_waiting numeric,
  severity text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  IF p_stuck_after_hours IS NULL OR p_stuck_after_hours < 1 OR p_stuck_after_hours > 720 THEN
    RAISE EXCEPTION 'p_stuck_after_hours must be from 1 to 720' USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  WITH rows AS (
    SELECT d.scheme, d.number AS document_number, d.status, d.attempts, d.next_attempt_at, d.created_at
    FROM einvoice.documents d WHERE d.tenant_id = p_tenant
    UNION ALL
    SELECT s.scheme, s.number, s.status, s.attempts, s.next_attempt_at, s.created_at
    FROM einvoice.direct_submissions s WHERE s.tenant_id = p_tenant
    UNION ALL
    SELECT 'gateway:' || g.provider, g.invoice_number, g.status, g.attempts, NULL::timestamptz, g.created_at
    FROM einvoice.gateway_submissions g WHERE g.tenant_id = p_tenant
    UNION ALL
    SELECT 'fbr_di', f.number, f.status, f.attempts, f.next_attempt_at, f.created_at
    FROM einvoice.fbr_documents f WHERE f.tenant_id = p_tenant
    UNION ALL
    SELECT 'gst_irp', g.number, g.status, g.attempts, g.next_attempt_at, g.created_at
    FROM einvoice.gst_documents g WHERE g.tenant_id = p_tenant
    UNION ALL
    SELECT 'ksef', k.number, k.status, k.attempts, k.next_attempt_at, k.created_at
    FROM einvoice.ksef_documents k WHERE k.tenant_id = p_tenant
    UNION ALL
    SELECT 'myinvois', m.number, m.status, m.attempts, m.next_attempt_at, m.created_at
    FROM einvoice.my_documents m WHERE m.tenant_id = p_tenant
    UNION ALL
    SELECT 'it_sdi', i.number, i.status, i.attempts, NULL::timestamptz, i.created_at
    FROM einvoice.sdi_documents i WHERE i.tenant_id = p_tenant
    UNION ALL
    SELECT 'uae', u.number, u.status, u.attempts, NULL::timestamptz, u.created_at
    FROM einvoice.uae_submissions u WHERE u.tenant_id = p_tenant
  )
  SELECT
    rows.scheme,
    rows.document_number,
    rows.status,
    rows.attempts,
    rows.next_attempt_at,
    rows.created_at,
    ROUND(EXTRACT(EPOCH FROM (now() - rows.created_at)) / 3600.0, 1) AS hours_waiting,
    CASE
      WHEN rows.status IN ('failed', 'error', 'rejected') THEN 'failed'
      WHEN rows.next_attempt_at IS NOT NULL AND rows.next_attempt_at < now() THEN 'overdue'
      WHEN rows.status NOT IN ('sent', 'accepted', 'cleared', 'confirmed', 'completed')
        AND rows.created_at < now() - make_interval(hours => p_stuck_after_hours) THEN 'stuck'
      ELSE 'ok'
    END AS severity
  FROM rows
  WHERE rows.status NOT IN ('sent', 'accepted', 'cleared', 'confirmed', 'completed')
     OR (rows.next_attempt_at IS NOT NULL AND rows.next_attempt_at < now())
  ORDER BY
    CASE
      WHEN rows.status IN ('failed', 'error', 'rejected') THEN 0
      WHEN rows.next_attempt_at IS NOT NULL AND rows.next_attempt_at < now() THEN 1
      ELSE 2
    END,
    rows.created_at ASC;
END;
$function$;

GRANT EXECUTE ON FUNCTION einvoice.compliance_dashboard(uuid, integer) TO authenticated;

COMMENT ON FUNCTION einvoice.compliance_dashboard(uuid, integer) IS
  'Cross-scheme view of e-invoices that are failed, overdue for retry, or stuck past p_stuck_after_hours, across every einvoice adapter table for one tenant. Read-only; access gated by einvoice.require_viewer (any tenant member).';
