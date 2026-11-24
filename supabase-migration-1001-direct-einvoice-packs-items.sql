-- 1001: Egypt and Kenya country packs corrected from the authorities' own pages, and the Egypt /
-- Kenya e-invoicing screen gets the list of items used on recent invoices (to give each its code).
--
-- Kenya: eTIMS is not "phased". KRA public notices: every person carrying on business, VAT
-- registered or not, must issue electronic tax invoices through eTIMS from 1 September 2023, and
-- business costs without an eTIMS invoice are not deductible from 1 January 2024
--   https://www.kra.go.ke/news-center/public-notices/2077-electronic-tax-invoicing-for-non-vat-registered-persons
--   https://www.kra.go.ke/news-center/public-notices/2071-on-boarding-of-non-vat-taxpayers-on-etims
--   https://www.kra.go.ke/images/publications/OSCU_Specification_Document_v2.0.pdf (OSCU/VSCU JSON API)
-- Egypt: the ETA says the stages obliging all taxpayers to issue e-invoices were completed on
-- 15 December 2022 (Ministerial Decision 188 of 2020); the pack had July 2023 from a secondary source
--   https://www.eta.gov.eg/en/home
--   https://sdk.invoicing.eta.gov.eg/documents/invoice-v1-0/ (JSON or XML, CAdES-BES signature)

UPDATE accounting.country_packs SET
  pack = jsonb_set(jsonb_set(pack, '{einvoicing}', coalesce(pack->'einvoicing', '{}') || jsonb_build_object(
      'system', 'KRA eTIMS (OSCU / VSCU system-to-system, or eTIMS Lite and the portal)',
      'mandate', 'live',
      'from', '2023-09-01',
      'format', 'JSON over the KRA eTIMS OSCU/VSCU API; each sale returns a KRA receipt number, signature and QR',
      'aggregator_supported', true,
      'note', 'All businesses, VAT registered or not. Costs without an eTIMS invoice are not tax-deductible from 1 January 2024.')),
    '{sources}', coalesce(pack->'sources', '[]') || jsonb_build_array(
      'https://www.kra.go.ke/news-center/public-notices/2077-electronic-tax-invoicing-for-non-vat-registered-persons (eTIMS for all businesses from 1 Sep 2023, checked 2026-11-22)',
      'https://www.kra.go.ke/news-center/public-notices/2071-on-boarding-of-non-vat-taxpayers-on-etims (costs without eTIMS invoice not deductible from 1 Jan 2024, checked 2026-11-22)',
      'https://www.kra.go.ke/images/publications/OSCU_Specification_Document_v2.0.pdf (OSCU API, checked 2026-11-22)')),
  updated_at = now()
WHERE country = 'KE';

UPDATE accounting.country_packs SET
  pack = jsonb_set(jsonb_set(pack, '{einvoicing}', coalesce(pack->'einvoicing', '{}') || jsonb_build_object(
      'system', 'ETA e-Invoice (B2B/B2G) and e-Receipt (B2C)',
      'mandate', 'live',
      'from', '2022-12-15',
      'format', 'JSON or XML document v1.0 submitted to the ETA API, signed CAdES-BES with an Egyptian e-seal certificate',
      'note', 'All taxpayers issue e-invoices since 15 December 2022. e-Receipts for B2C sales are rolled out in waves.')),
    '{sources}', coalesce(pack->'sources', '[]') || jsonb_build_array(
      'https://www.eta.gov.eg/en/home (all taxpayers obliged to issue e-invoices as of 15 Dec 2022, checked 2026-11-22)',
      'https://sdk.invoicing.eta.gov.eg/documents/invoice-v1-0/ (document v1.0, signature, checked 2026-11-22)')),
  updated_at = now()
WHERE country = 'EG';

-- Items seen on the company's recent invoices, so each can get its ETA / eTIMS code
CREATE OR REPLACE FUNCTION einvoice.direct_items(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('item_id', item_id, 'description', description, 'price', price, 'uses', uses) ORDER BY uses DESC, description)
    FROM (SELECT l->>'item_id' AS item_id, (array_agg(l->>'description' ORDER BY i.created_at DESC))[1] AS description,
                 (array_agg(nullif(l->>'unit_price', '')::numeric ORDER BY i.created_at DESC))[1] AS price, count(*) AS uses
            FROM (SELECT * FROM accounting.invoices WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 300) i,
                 jsonb_array_elements(CASE WHEN jsonb_typeof(i.line_items) = 'array' THEN i.line_items ELSE '[]' END) l
           WHERE coalesce(l->>'item_id', '') ~* '^[0-9a-f-]{36}$'
           GROUP BY l->>'item_id' LIMIT 200) x), '[]');
END $$;
REVOKE ALL ON FUNCTION einvoice.direct_items(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION einvoice.direct_items(uuid) TO authenticated;

-- The serialised ETA document waiting for a hand signature (not secret: it is the invoice itself)
CREATE OR REPLACE FUNCTION einvoice.direct_to_sign(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v jsonb;
BEGIN
  PERFORM einvoice.direct_require_manager(p_tenant);
  SELECT jsonb_build_object('to_sign', to_sign, 'sha256', payload->>'sha256') INTO v
    FROM einvoice.direct_submissions WHERE id = p_id AND tenant_id = p_tenant AND status = 'awaiting_signature' AND to_sign IS NOT NULL;
  IF v IS NULL THEN RAISE EXCEPTION 'This document isn''t waiting for a signature'; END IF;
  RETURN v;
END $$;
REVOKE ALL ON FUNCTION einvoice.direct_to_sign(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION einvoice.direct_to_sign(uuid, uuid) TO authenticated;
