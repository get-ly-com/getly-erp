-- 1006: FBR Pakistan follow-ups to 1005, from FBR's DI API v1.12 spec and the Sales Tax Rules.
--   * Buyer NTN may also be 9 digits (DI error 0002 accepts 7- or 9-digit NTN, or 13-digit CNIC).
--   * The receipt needs the seller's name and sales tax registration number next to the FBR number
--     (Sales Tax Rules 150ZEB(6)), so einvoice.fbr_for_source returns them.
--   * PK country pack: Digital Invoicing is mandatory for every sales-tax-registered person since
--     31 Dec 2025 (SRO 1852(I)/2025), so the mandate is live, not phased.

ALTER TABLE einvoice.fbr_buyers DROP CONSTRAINT IF EXISTS fbr_buyers_ntn_cnic_check;
ALTER TABLE einvoice.fbr_buyers ADD CONSTRAINT fbr_buyers_ntn_cnic_check
  CHECK (ntn_cnic IS NULL OR ntn_cnic ~ '^([0-9]{7}|[0-9]{9}|[0-9]{13})$');

CREATE OR REPLACE FUNCTION einvoice.fbr_save_buyer(p_tenant uuid, p_customer uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_id text := nullif(regexp_replace(coalesce(p_data->>'ntn_cnic', ''), '[^0-9]', '', 'g'), '');
  v_reg text := CASE WHEN p_data->>'registration' = 'Registered' THEN 'Registered' ELSE 'Unregistered' END;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_id IS NOT NULL AND v_id !~ '^([0-9]{7}|[0-9]{9}|[0-9]{13})$' THEN RAISE EXCEPTION 'An NTN has 7 (or 9) digits and a CNIC has 13'; END IF;
  IF v_reg = 'Registered' AND v_id IS NULL THEN RAISE EXCEPTION 'A registered buyer needs their NTN or CNIC'; END IF;
  INSERT INTO einvoice.fbr_buyers (customer_id, tenant_id, registration, ntn_cnic, province)
  VALUES (p_customer, p_tenant, v_reg, v_id, nullif(upper(btrim(p_data->>'province')), ''))
  ON CONFLICT (customer_id) DO UPDATE SET registration = EXCLUDED.registration, ntn_cnic = EXCLUDED.ntn_cnic,
    province = EXCLUDED.province, updated_at = now();
  RETURN (SELECT to_jsonb(b) FROM einvoice.fbr_buyers b WHERE b.customer_id = p_customer);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fbr_for_source(p_tenant uuid, p_source uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT jsonb_build_object('status', d.status, 'fbr_number', d.fbr_number, 'environment', d.environment, 'kind', d.kind,
    'fee', CASE WHEN d.kind = 'pos' THEN (d.payload->>'POSFee') END,
    'seller_name', s.business_name, 'seller_ntn', s.seller_ntn, 'seller_strn', s.seller_strn, 'pos_id', s.pos_id)
  FROM einvoice.fbr_documents d
  JOIN einvoice.fbr_settings s ON s.tenant_id = d.tenant_id AND s.environment = d.environment
  WHERE d.tenant_id = p_tenant AND d.source_id = p_source
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid())
  ORDER BY d.updated_at DESC LIMIT 1
$$;
REVOKE ALL ON FUNCTION einvoice.fbr_for_source(uuid, uuid), einvoice.fbr_save_buyer(uuid, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION einvoice.fbr_for_source(uuid, uuid), einvoice.fbr_save_buyer(uuid, uuid, jsonb) TO authenticated;

UPDATE accounting.country_packs
SET pack = jsonb_set(jsonb_set(pack, '{einvoicing}', coalesce(pack->'einvoicing', '{}') || jsonb_build_object(
      'mandate', 'live',
      'from', '2025-07-01',
      'system', 'FBR Digital Invoicing (sales tax invoices, through PRAL or a licensed integrator) and FBR POS integration for Tier-1 retailers',
      'format', 'JSON to the FBR DI API (Technical Specification v1.12); FBR returns the invoice number, printed with a QR code and the DI logo',
      'note', 'Every sales-tax-registered person must issue invoices through FBR Digital Invoicing; SRO 1852(I)/2025 phased the last group in by 31 December 2025. Tier-1 retailers also report every till sale through FBR POS integration (Sales Tax Rules Chapter XIV-AA).',
      'aggregator_supported', true)),
    '{sources}', coalesce(pack->'sources', '[]') || jsonb_build_array(
      jsonb_build_object('url', 'https://download1.fbr.gov.pk/Docs/20257301172130815TechnicalDocumentationforDIAPIV1.12.pdf', 'checked', '2026-11-22'),
      jsonb_build_object('url', 'https://download1.fbr.gov.pk/SROs/2025924149054920SRO1852.pdf', 'checked', '2026-11-22'),
      jsonb_build_object('url', 'https://download1.fbr.gov.pk/SROs/2025423124414622SRO709dated22April,2025.pdf', 'checked', '2026-11-22'))),
  updated_at = now()
WHERE country = 'PK';
