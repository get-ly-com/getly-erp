-- 1026: India GST e-invoice: the production API URL. The IRP gives production hosts only on its production
-- API portal after a company's IPs are whitelisted (no public list), so each company saves the URL it was given.
-- The sandbox hosts (einv1api / einv2api.gstsandbox.nic.in) are built into frontend/lib/gstIrp/api.ts.
ALTER TABLE einvoice.gst_settings ADD COLUMN IF NOT EXISTS production_url text
  CHECK (production_url IS NULL OR production_url ~* '^https://[a-z0-9.-]+(:[0-9]+)?$');

CREATE OR REPLACE FUNCTION einvoice.gst_save_production_url(p_tenant uuid, p_url text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v text := nullif(regexp_replace(btrim(coalesce(p_url, '')), '/+$', ''), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v IS NOT NULL AND v !~* '^https://[a-z0-9.-]+(:[0-9]+)?$' THEN
    RAISE EXCEPTION 'The production API URL should look like https://host.example.gov.in (https, no path)';
  END IF;
  INSERT INTO einvoice.gst_settings (tenant_id, updated_by) VALUES (p_tenant, auth.uid()) ON CONFLICT (tenant_id) DO NOTHING;
  UPDATE einvoice.gst_settings SET production_url = v, updated_at = now(), updated_by = auth.uid() WHERE tenant_id = p_tenant;
  RETURN einvoice.gst_overview(p_tenant);
END;
$$;
REVOKE ALL ON FUNCTION einvoice.gst_save_production_url(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gst_save_production_url(uuid, text) TO authenticated;

-- IN country pack: e-invoicing details checked against official sources (2026-11-22). Mandate stays
-- 'phased' (live above the turnover threshold, not for everyone). B2C invoices are out of scope.
UPDATE accounting.country_packs
SET pack = jsonb_set(pack, '{einvoicing}', coalesce(pack->'einvoicing', '{}'::jsonb) || jsonb_build_object(
      'mandate', 'phased',
      'threshold', 'Aggregate annual turnover above INR 5 crore in any year since 2017-18 (Notification 10/2023-Central Tax, from 1 Aug 2023)',
      'scope', 'B2B, SEZ, export and deemed-export invoices, credit notes and debit notes; not B2C',
      'reporting_limit', 'Within 30 days of the document date for turnover of INR 10 crore or more (from 1 Apr 2025)',
      'cancel_window', 'An IRN can be cancelled within 24 hours, not after an e-way bill is made from it',
      'irps', jsonb_build_array('NIC IRP-1 (einvoice1.gst.gov.in)', 'NIC IRP-2 (einvoice2.gst.gov.in)'),
      'eway_bill', 'Needed for goods movements above INR 50,000; can be made from the IRN',
      'direct_in_erp', true)),
    updated_at = now()
WHERE country = 'IN';
