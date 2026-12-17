-- Gap 394-register item "Vendor compliance automation" (Vendor Management, MEDIUM priority).
--
-- What already exists, live, in the grc schema (checked in full before writing this):
--   grc.vendor_profiles        -- one row per supplier (criticality, data_access, rating, review
--                                  cadence, next_review_on) with grc.vendor_tier() deriving a
--                                  low/medium/high tier from criticality + data_access.
--   grc.vendor_evidence        -- a document per vendor: kind (soc2_type1, soc2_type2, iso27001,
--                                  dpa, pen_test, insurance, other), issued_on, expires_on,
--                                  file_path. Written by grc.save_vendor_evidence.
--   grc.vendor_risk_alerts()   -- a cron-callable function that already notifies on (a) a vendor
--                                  review past/near next_review_on, and (b) a vendor_evidence row
--                                  that already EXISTS and is expiring/expired within 30 days.
--   grc.screenings             -- separate sanctions/PEP/KYC screening register (vendor_id FK,
--                                  lists[], decision, rescreen_on) -- already its own automation,
--                                  untouched here.
--
-- What is genuinely missing, and added by this migration only:
--   1. There is no catalogue of which document kinds a vendor is actually REQUIRED to hold (today
--      grc.vendor_evidence is just a free list of whatever has been uploaded -- nothing says a
--      critical vendor must have insurance + a signed NDA, or that every vendor needs a W-9/tax
--      form on file). Two more evidence kinds this register specifically expects (W-9/tax form,
--      signed NDA/code-of-conduct) are not among the six existing kinds either.
--   2. Because there is no requirement catalogue, vendor_risk_alerts can only ever flag evidence
--      that was uploaded and is now stale -- it has no way to flag a REQUIRED document that was
--      never uploaded at all ("missing", not "expiring"). That gap is what this migration closes.
--
-- Design, kept deliberately small and additive:
--   - grc.vendor_compliance_requirements: one row per (tenant, kind) the tenant has decided to
--     require, scoped to a minimum vendor tier (low = every vendor, medium = medium+high tier
--     vendors, high = high-tier vendors only). Settings-style table: view for owner/admin/
--     accountant/viewer, write for owner/admin/accountant, delete for owner/admin -- same shape as
--     accounting.dunning_steps (migration 6348).
--   - grc.save_vendor_compliance_doc: writes a vendor_evidence row for one of the two new kinds
--     (w9, nda, code_of_conduct) plus the six existing kinds. A new function rather than editing
--     grc.save_vendor_evidence, which another in-flight piece of work may also be touching --
--     this migration never alters that function's body, its signature, or vendor_evidence's shape;
--     it only inserts into the existing table through a second, additive entry point.
--   - grc.vendor_compliance_status(tenant, profile): for one vendor, the full checklist -- every
--     active requirement that applies at that vendor's tier, each marked missing / expired /
--     expiring (<=30 days, matching vendor_risk_alerts' own 30-day window) / valid, with the most
--     recent evidence row for that kind if any.
--   - grc.vendor_compliance_flags(tenant): the fleet view -- one row per active vendor with any
--     missing or expired/expiring required document, with counts, for a dashboard. Read-only, no
--     cron, no notifications -- same shape as einvoice.compliance_dashboard (migration 6350):
--     the route calls it on request, so there is nothing here that can collide with another
--     agent's edits to vendor_risk_alerts' notification loop.
--
-- RLS roles are owner, admin, accountant, viewer only (no other tenant_members role is granted
-- access to this table), matching every other accounting/grc settings table added this wave.
--
-- Additive only. NOT APPLIED. Live database apply needs the founder's yes.
-- Undo: drop function grc.vendor_compliance_flags(uuid); drop function grc.vendor_compliance_status(uuid, uuid);
--       drop function grc.save_vendor_compliance_doc(uuid, uuid, jsonb); drop table grc.vendor_compliance_requirements;

CREATE TABLE IF NOT EXISTS grc.vendor_compliance_requirements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('soc2_type1', 'soc2_type2', 'iso27001', 'dpa', 'pen_test', 'insurance', 'w9', 'nda', 'code_of_conduct')),
  min_tier TEXT NOT NULL DEFAULT 'low' CHECK (min_tier IN ('low', 'medium', 'high')),
  title TEXT NOT NULL CHECK (char_length(title) BETWEEN 1 AND 200),
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, kind)
);

CREATE INDEX IF NOT EXISTS vendor_compliance_requirements_tenant_idx ON grc.vendor_compliance_requirements (tenant_id) WHERE active;

ALTER TABLE grc.vendor_compliance_requirements ENABLE ROW LEVEL SECURITY;

CREATE POLICY vendor_compliance_requirements_view ON grc.vendor_compliance_requirements FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY vendor_compliance_requirements_insert ON grc.vendor_compliance_requirements FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY vendor_compliance_requirements_update ON grc.vendor_compliance_requirements FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY vendor_compliance_requirements_delete ON grc.vendor_compliance_requirements FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, UPDATE, DELETE ON grc.vendor_compliance_requirements TO authenticated;

-- Writes a vendor_evidence row for any of the nine recognised kinds (the six grc.save_vendor_evidence
-- already supports, plus w9/nda/code_of_conduct). Same validation shape as save_vendor_evidence,
-- duplicated rather than shared so this migration never alters that function.
CREATE OR REPLACE FUNCTION grc.save_vendor_compliance_doc(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_profile UUID := grc.uuid_or_null(p_data->>'profile_id');
  v_kind TEXT := coalesce(p_data->>'kind', '');
  v_issued DATE := grc.date_or_null(p_data->>'issued_on');
  v_expires DATE := grc.date_or_null(p_data->>'expires_on');
  v_path TEXT := nullif(btrim(coalesce(p_data->>'file_path', '')), '');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_kind NOT IN ('soc2_type1', 'soc2_type2', 'iso27001', 'dpa', 'pen_test', 'insurance', 'w9', 'nda', 'code_of_conduct') THEN
    RAISE EXCEPTION 'Choose the kind of compliance document';
  END IF;
  IF v_expires IS NOT NULL AND v_issued IS NOT NULL AND v_expires < v_issued THEN RAISE EXCEPTION 'The expiry date must be after the issue date'; END IF;
  IF v_issued > current_date THEN RAISE EXCEPTION 'The issue date can''t be in the future'; END IF;
  IF v_path IS NOT NULL AND (split_part(v_path, '/', 1) <> p_tenant::text OR v_path !~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,200}$') THEN RAISE EXCEPTION 'Upload the file again'; END IF;
  IF length(coalesce(p_data->>'title', '')) > 200 OR length(coalesce(p_data->>'file_name', '')) > 200 THEN RAISE EXCEPTION 'Names can be up to 200 characters'; END IF;
  IF length(coalesce(p_data->>'note', '')) > 2000 THEN RAISE EXCEPTION 'The note can be up to 2,000 characters'; END IF;
  IF p_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM grc.vendor_profiles WHERE id = v_profile AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    INSERT INTO grc.vendor_evidence (tenant_id, profile_id, kind, title, issued_on, expires_on, file_path, file_name, note, created_by)
    VALUES (p_tenant, v_profile, v_kind, btrim(coalesce(p_data->>'title', '')), v_issued, v_expires, v_path,
      btrim(coalesce(p_data->>'file_name', '')), btrim(coalesce(p_data->>'note', '')), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.vendor_evidence SET kind = v_kind, title = btrim(coalesce(p_data->>'title', '')), issued_on = v_issued, expires_on = v_expires,
      file_path = CASE WHEN p_data ? 'file_path' THEN v_path ELSE file_path END,
      file_name = CASE WHEN p_data ? 'file_path' THEN btrim(coalesce(p_data->>'file_name', '')) ELSE file_name END,
      note = btrim(coalesce(p_data->>'note', '')), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant AND EXISTS (SELECT 1 FROM grc.vendor_profiles pr WHERE pr.id = vendor_evidence.profile_id AND pr.tenant_id = p_tenant)
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$function$;

REVOKE ALL ON FUNCTION grc.save_vendor_compliance_doc(uuid, uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION grc.save_vendor_compliance_doc(uuid, uuid, jsonb) TO authenticated;

-- Full checklist for one vendor: every active requirement that applies at that vendor's tier
-- (grc.vendor_tier, low/medium/high -- a requirement with min_tier 'low' applies to everyone,
-- 'medium' to medium+high tier vendors, 'high' to high-tier vendors only), each matched against
-- the vendor's most recent vendor_evidence row of that kind (by issued_on, nulls last).
CREATE OR REPLACE FUNCTION grc.vendor_compliance_status(p_tenant uuid, p_profile uuid)
RETURNS TABLE (
  kind text,
  title text,
  min_tier text,
  evidence_id uuid,
  issued_on date,
  expires_on date,
  status text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_tier TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT grc.vendor_tier(p.criticality, p.data_access) INTO v_tier FROM grc.vendor_profiles p WHERE p.id = p_profile AND p.tenant_id = p_tenant;
  IF v_tier IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;

  RETURN QUERY
  WITH latest AS (
    SELECT DISTINCT ON (e.kind) e.kind, e.id, e.issued_on, e.expires_on
    FROM grc.vendor_evidence e
    WHERE e.tenant_id = p_tenant AND e.profile_id = p_profile
    ORDER BY e.kind, e.issued_on DESC NULLS LAST, e.created_at DESC
  )
  SELECT r.kind, r.title, r.min_tier, l.id, l.issued_on, l.expires_on,
    CASE
      WHEN l.id IS NULL THEN 'missing'
      WHEN l.expires_on IS NOT NULL AND l.expires_on < current_date THEN 'expired'
      WHEN l.expires_on IS NOT NULL AND l.expires_on <= current_date + 30 THEN 'expiring'
      ELSE 'valid'
    END AS status
  FROM grc.vendor_compliance_requirements r
  LEFT JOIN latest l ON l.kind = r.kind
  WHERE r.tenant_id = p_tenant AND r.active
    AND (r.min_tier = 'low' OR (r.min_tier = 'medium' AND v_tier IN ('medium', 'high')) OR (r.min_tier = 'high' AND v_tier = 'high'))
  ORDER BY (CASE WHEN l.id IS NULL THEN 0 WHEN l.expires_on IS NOT NULL AND l.expires_on < current_date THEN 1
    WHEN l.expires_on IS NOT NULL AND l.expires_on <= current_date + 30 THEN 2 ELSE 3 END), r.title;
END;
$function$;

REVOKE ALL ON FUNCTION grc.vendor_compliance_status(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION grc.vendor_compliance_status(uuid, uuid) TO authenticated;

-- Fleet-wide flagging: one row per active vendor that has at least one missing, expired or
-- expiring required document, with counts -- the automation this register item is asking for.
-- Read-only, called on request (no cron, no notifications), same shape as
-- einvoice.compliance_dashboard (migration 6350).
CREATE OR REPLACE FUNCTION grc.vendor_compliance_flags(p_tenant uuid)
RETURNS TABLE (
  profile_id uuid,
  vendor_name text,
  tier text,
  missing_count integer,
  expired_count integer,
  expiring_count integer,
  worst_status text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);

  RETURN QUERY
  WITH tiered AS (
    SELECT p.id AS profile_id, v.name AS vendor_name, grc.vendor_tier(p.criticality, p.data_access) AS tier
    FROM grc.vendor_profiles p JOIN accounting.vendors v ON v.id = p.vendor_id
    WHERE p.tenant_id = p_tenant AND p.status = 'active'
  ),
  checklist AS (
    SELECT t.profile_id, t.vendor_name, t.tier, s.status
    FROM tiered t, LATERAL grc.vendor_compliance_status(p_tenant, t.profile_id) s
  )
  SELECT c.profile_id, c.vendor_name, c.tier,
    count(*) FILTER (WHERE c.status = 'missing')::integer,
    count(*) FILTER (WHERE c.status = 'expired')::integer,
    count(*) FILTER (WHERE c.status = 'expiring')::integer,
    (CASE WHEN count(*) FILTER (WHERE c.status = 'missing') > 0 THEN 'missing'
      WHEN count(*) FILTER (WHERE c.status = 'expired') > 0 THEN 'expired'
      WHEN count(*) FILTER (WHERE c.status = 'expiring') > 0 THEN 'expiring'
      ELSE 'valid' END) AS worst_status
  FROM checklist c
  GROUP BY c.profile_id, c.vendor_name, c.tier
  HAVING count(*) FILTER (WHERE c.status IN ('missing', 'expired', 'expiring')) > 0
  ORDER BY (CASE WHEN count(*) FILTER (WHERE c.status = 'missing') > 0 THEN 0
    WHEN count(*) FILTER (WHERE c.status = 'expired') > 0 THEN 1 ELSE 2 END), c.vendor_name;
END;
$function$;

REVOKE ALL ON FUNCTION grc.vendor_compliance_flags(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION grc.vendor_compliance_flags(uuid) TO authenticated;

COMMENT ON TABLE grc.vendor_compliance_requirements IS
  'Which vendor_evidence document kinds a tenant requires, and at which minimum vendor_tier. Drives grc.vendor_compliance_status / grc.vendor_compliance_flags.';
COMMENT ON FUNCTION grc.vendor_compliance_flags(uuid) IS
  'Every active vendor with a missing, expired, or soon-to-expire (<=30 days) required compliance document, with counts. Read-only automation for the Vendor compliance register item; access gated by accounting.require_member (owner/admin/accountant/viewer).';

NOTIFY pgrst, 'reload schema';
