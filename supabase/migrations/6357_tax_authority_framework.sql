-- Tax Compliance gap: tax authority API integration framework.
-- Migration 6357.
-- "Tax authority API integrations" from the 394-item gap register asked for live connections to
-- government VAT/GST and corporate-tax filing systems. Those need real, per-jurisdiction credentials
-- this project does not have and is not meant to fabricate (bring-your-own, test-mode only - same
-- stance as the Stripe/payment gateway integrations elsewhere in accounting-service). What IS built
-- here is the integration FRAMEWORK a real connector would plug into:
--   1. accounting.tax_authority_connectors - a per-jurisdiction registry (which authority, which tax
--      type, which auth method a real connector would use, enabled/disabled, last sync status).
--      credentials_configured is a boolean flag only; no secret value is ever stored in this table -
--      a real integration would keep the actual key/certificate in a secret manager and flip this
--      flag once it has one.
--   2. accounting.tax_submissions - a submission queue/log: what would be sent to the authority, when,
--      and the result (pending/submitted/accepted/rejected/failed) with the authority's own reference,
--      exactly the shape a real connector would write into after calling a live API.
-- Nothing here calls any government API. There is no connector today that can set last_sync_status
-- to anything but the values a person or a future integration writes by hand; "accepted"/"rejected"
-- from mark-result below is the retry-and-history surface the product needs once a real connector
-- exists, not a claim that one does.
-- This is intentionally separate from the einvoice schema's own tax_returns table (e-invoicing /
-- return-document generation, covered elsewhere) - this is the authority-connector + submission-log
-- layer that a filing feature would sit behind, for VAT/GST returns, corporate tax e-filing, and
-- similar periodic authority submissions.
-- RLS roles: owner, admin, accountant, viewer only (no vendor/external surface here).
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Per-jurisdiction connector registry.
CREATE TABLE IF NOT EXISTS accounting.tax_authority_connectors (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 120),
  jurisdiction TEXT NOT NULL CHECK (jurisdiction ~ '^[A-Z]{2}$'),
  tax_type TEXT NOT NULL CHECK (tax_type IN ('vat', 'gst', 'corporate_tax', 'withholding_tax', 'other')),
  auth_method TEXT NOT NULL DEFAULT 'api_key' CHECK (auth_method IN ('api_key', 'oauth2', 'certificate', 'manual')),
  -- Flag only: whether a real secret has been provisioned elsewhere (e.g. a secret manager). Never
  -- a credential value itself.
  credentials_configured BOOLEAN NOT NULL DEFAULT false,
  enabled BOOLEAN NOT NULL DEFAULT false,
  last_sync_status TEXT NOT NULL DEFAULT 'never_synced'
    CHECK (last_sync_status IN ('never_synced', 'pending', 'success', 'failed')),
  last_sync_at TIMESTAMPTZ,
  notes TEXT CHECK (notes IS NULL OR char_length(notes) <= 2000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, jurisdiction, tax_type, name)
);

CREATE INDEX IF NOT EXISTS tax_authority_connectors_tenant_idx
  ON accounting.tax_authority_connectors (tenant_id, enabled);

-- 2. Submission queue / log: what a real connector would send, and the result it would record.
CREATE TABLE IF NOT EXISTS accounting.tax_submissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  connector_id UUID NOT NULL REFERENCES accounting.tax_authority_connectors(id) ON DELETE CASCADE,
  submission_type TEXT NOT NULL CHECK (submission_type IN ('vat_return', 'gst_return', 'corporate_tax', 'withholding_tax', 'other')),
  period_from DATE NOT NULL,
  period_to DATE NOT NULL CHECK (period_to >= period_from),
  payload_snapshot JSONB,
  status TEXT NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'submitted', 'accepted', 'rejected', 'failed')),
  submitted_at TIMESTAMPTZ,
  response_reference TEXT CHECK (response_reference IS NULL OR char_length(response_reference) <= 200),
  response_message TEXT CHECK (response_message IS NULL OR char_length(response_message) <= 2000),
  retry_count SMALLINT NOT NULL DEFAULT 0 CHECK (retry_count >= 0),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS tax_submissions_tenant_idx ON accounting.tax_submissions (tenant_id, status);
CREATE INDEX IF NOT EXISTS tax_submissions_connector_idx ON accounting.tax_submissions (connector_id, created_at DESC);

-- 3. Row level security: tenant members only, same four roles as the rest of accounting.
--    Viewer can read both tables; owner/admin/accountant can manage connectors and submissions;
--    only owner/admin can delete a connector (deleting history is a bigger step than editing it).
ALTER TABLE accounting.tax_authority_connectors ENABLE ROW LEVEL SECURITY;
CREATE POLICY tax_authority_connectors_view ON accounting.tax_authority_connectors FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY tax_authority_connectors_insert ON accounting.tax_authority_connectors FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY tax_authority_connectors_update ON accounting.tax_authority_connectors FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY tax_authority_connectors_delete ON accounting.tax_authority_connectors FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.tax_authority_connectors TO authenticated;

ALTER TABLE accounting.tax_submissions ENABLE ROW LEVEL SECURITY;
CREATE POLICY tax_submissions_view ON accounting.tax_submissions FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY tax_submissions_insert ON accounting.tax_submissions FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY tax_submissions_update ON accounting.tax_submissions FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY tax_submissions_delete ON accounting.tax_submissions FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.tax_submissions TO authenticated;

-- Keep updated_at current on both tables.
CREATE OR REPLACE FUNCTION accounting.tax_authority_touch_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS a_touch_updated_at ON accounting.tax_authority_connectors;
CREATE TRIGGER a_touch_updated_at BEFORE UPDATE ON accounting.tax_authority_connectors
  FOR EACH ROW EXECUTE FUNCTION accounting.tax_authority_touch_updated_at();

DROP TRIGGER IF EXISTS a_touch_updated_at ON accounting.tax_submissions;
CREATE TRIGGER a_touch_updated_at BEFORE UPDATE ON accounting.tax_submissions
  FOR EACH ROW EXECUTE FUNCTION accounting.tax_authority_touch_updated_at();
