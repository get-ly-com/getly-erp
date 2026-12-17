-- Quality Management gap register: supplier quality management (MEDIUM priority).
-- migration 6390.
--
-- Context (read before touching this file): procure.supplier_scorecard(uuid) and
-- procure.supplier_360(uuid,uuid) ARE live -- they are functions, not tables or views, which is
-- why an earlier check of this migration (looking only at information_schema tables/views) missed
-- them and wrongly concluded they didn't exist. Verified directly: both functions exist. They give
-- on-time/quality/price scoring and a full per-vendor drill-down, but neither one tracks a
-- corrective-action lifecycle or a quality-certification record, which is the gap this migration
-- actually closes. Also live: core_automation.supplier_performance (an aggregate
-- quality_score per supplier, currently unused by any backend route) and inventory.supplier_returns
-- / supplier_return_lines (vendor returns, also unwired). The quality schema (inspection_plans /
-- inspections / plan_characteristics / inspection_measurements, wired live via
-- accounting-service/quality-inspection.js) is a generic lot/SPC sampling module keyed on a free-text
-- lot_ref -- it has no vendor_id, po_id or any supplier linkage at all, so it is not "incoming goods
-- inspection tied to a vendor" despite the name.
--
-- The genuine gap: nothing tracks a supplier-caused quality issue as a record with a lifecycle
-- (corrective action request / CAPA against a specific vendor) or a supplier quality audit/
-- certification. This migration adds exactly those two tables, both keyed on accounting.vendors
-- (the live, wired vendor identity used by vendor-risk.js and supplier-portal.js), and a read-only
-- summary function that reuses the existing inventory.supplier_returns signal rather than
-- duplicating it. It does not touch core_automation.supplier_performance, inventory.supplier_returns,
-- procure.receipt_lines or the quality schema -- those stay exactly as they are.
--
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Supplier corrective action requests (CAPA), one per quality issue raised against a vendor.
CREATE TABLE IF NOT EXISTS accounting.supplier_capas (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 200),
  source TEXT NOT NULL DEFAULT 'other'
    CHECK (source IN ('receiving_rejection', 'return', 'audit', 'customer_complaint', 'other')),
  severity TEXT NOT NULL DEFAULT 'medium' CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  status TEXT NOT NULL DEFAULT 'open'
    CHECK (status IN ('open', 'investigating', 'corrective_action', 'verifying', 'closed')),
  description TEXT CHECK (description IS NULL OR length(description) <= 4000),
  root_cause TEXT CHECK (root_cause IS NULL OR length(root_cause) <= 4000),
  corrective_action TEXT CHECK (corrective_action IS NULL OR length(corrective_action) <= 4000),
  preventive_action TEXT CHECK (preventive_action IS NULL OR length(preventive_action) <= 4000),
  due_on DATE,
  owner_id UUID,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  closed_at TIMESTAMPTZ,
  CHECK (closed_at IS NULL OR status = 'closed')
);
CREATE INDEX IF NOT EXISTS idx_supplier_capas_tenant ON accounting.supplier_capas (tenant_id, status);
CREATE INDEX IF NOT EXISTS idx_supplier_capas_vendor ON accounting.supplier_capas (vendor_id);

CREATE OR REPLACE FUNCTION accounting.supplier_capas_touch()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
BEGIN
  NEW.updated_at := now();
  IF NEW.status = 'closed' AND (OLD.status IS DISTINCT FROM 'closed') THEN
    NEW.closed_at := now();
  ELSIF NEW.status <> 'closed' THEN
    NEW.closed_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS a_supplier_capas_touch ON accounting.supplier_capas;
CREATE TRIGGER a_supplier_capas_touch BEFORE UPDATE ON accounting.supplier_capas
  FOR EACH ROW EXECUTE FUNCTION accounting.supplier_capas_touch();

-- 2. Supplier quality audits / certifications on file (ISO9001, a site audit, etc).
CREATE TABLE IF NOT EXISTS accounting.supplier_quality_audits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  audited_on DATE NOT NULL,
  auditor_name TEXT CHECK (auditor_name IS NULL OR length(auditor_name) <= 200),
  certification TEXT CHECK (certification IS NULL OR length(certification) <= 120),
  certificate_expires_on DATE,
  score NUMERIC(5, 2) CHECK (score IS NULL OR (score >= 0 AND score <= 100)),
  result TEXT NOT NULL DEFAULT 'pass' CHECK (result IN ('pass', 'conditional', 'fail')),
  notes TEXT CHECK (notes IS NULL OR length(notes) <= 4000),
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (certificate_expires_on IS NULL OR certificate_expires_on >= audited_on)
);
CREATE INDEX IF NOT EXISTS idx_supplier_quality_audits_tenant ON accounting.supplier_quality_audits (tenant_id);
CREATE INDEX IF NOT EXISTS idx_supplier_quality_audits_vendor ON accounting.supplier_quality_audits (vendor_id, audited_on DESC);

-- 3. Row level security: tenant members only, same four roles as the rest of accounting
--    (owner, admin, accountant, viewer from public.tenant_members). Viewer reads only; writes and
--    deletes need owner/admin/accountant, matching vendor-risk.js's access shape for supplier records.
DO $$
DECLARE
  target TEXT;
BEGIN
  FOREACH target IN ARRAY ARRAY['supplier_capas', 'supplier_quality_audits'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_view', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR SELECT TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'', ''viewer'')))',
      target || '_view', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_insert', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR INSERT TO authenticated
         WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_insert', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_update', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR UPDATE TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))
         WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_update', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_delete', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR DELETE TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_delete', target);
    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.%I TO authenticated', target);
  END LOOP;
END;
$$;

-- 4. Read-only summary per supplier: open/closed CAPA counts, the most recent audit, and the
--    existing inventory.supplier_returns signal (count + stock cost in the last 12 months) --
--    reused, not duplicated. SECURITY INVOKER: relies on the caller's own RLS on every table it
--    touches, same as the rest of this service's RPCs.
CREATE OR REPLACE FUNCTION accounting.supplier_quality_summary(p_tenant UUID, p_vendor_id UUID)
RETURNS TABLE (
  vendor_id UUID,
  open_capas BIGINT,
  closed_capas BIGINT,
  critical_open_capas BIGINT,
  last_audit_on DATE,
  last_audit_result TEXT,
  last_audit_score NUMERIC,
  returns_last_12m BIGINT,
  returns_value_last_12m NUMERIC
)
LANGUAGE sql SECURITY INVOKER SET search_path = '' STABLE AS $$
  SELECT
    p_vendor_id,
    (SELECT count(*) FROM accounting.supplier_capas c
       WHERE c.tenant_id = p_tenant AND c.vendor_id = p_vendor_id AND c.status <> 'closed'),
    (SELECT count(*) FROM accounting.supplier_capas c
       WHERE c.tenant_id = p_tenant AND c.vendor_id = p_vendor_id AND c.status = 'closed'),
    (SELECT count(*) FROM accounting.supplier_capas c
       WHERE c.tenant_id = p_tenant AND c.vendor_id = p_vendor_id AND c.status <> 'closed' AND c.severity = 'critical'),
    (SELECT a.audited_on FROM accounting.supplier_quality_audits a
       WHERE a.tenant_id = p_tenant AND a.vendor_id = p_vendor_id ORDER BY a.audited_on DESC, a.created_at DESC LIMIT 1),
    (SELECT a.result FROM accounting.supplier_quality_audits a
       WHERE a.tenant_id = p_tenant AND a.vendor_id = p_vendor_id ORDER BY a.audited_on DESC, a.created_at DESC LIMIT 1),
    (SELECT a.score FROM accounting.supplier_quality_audits a
       WHERE a.tenant_id = p_tenant AND a.vendor_id = p_vendor_id ORDER BY a.audited_on DESC, a.created_at DESC LIMIT 1),
    (SELECT count(*) FROM inventory.supplier_returns r
       WHERE r.tenant_id = p_tenant AND r.vendor_id = p_vendor_id AND r.created_at >= now() - INTERVAL '12 months'),
    (SELECT COALESCE(sum(r.stock_cost), 0) FROM inventory.supplier_returns r
       WHERE r.tenant_id = p_tenant AND r.vendor_id = p_vendor_id AND r.created_at >= now() - INTERVAL '12 months');
$$;
REVOKE ALL ON FUNCTION accounting.supplier_quality_summary(UUID, UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION accounting.supplier_quality_summary(UUID, UUID) TO authenticated;
