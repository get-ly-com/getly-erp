-- 1521: E-invoices for shop orders (read only).
-- Every online order already makes an invoice in Accounting (commerce.orders.invoice_id). This function lists recent
-- online orders with that invoice and the latest e-invoice record the existing e-invoicing module holds for it, and
-- says which e-invoicing schemes the company has set up. Nothing is sent from here and no status is invented: when
-- there is no record, the state is "none" and the page explains why (not sent yet, not set up, or not required).
--
-- Tables read (all from earlier migrations, all present in the live database on 2026-11-24):
--   einvoice.documents (067, ZATCA)            einvoice.ksef_documents (995, KSeF)
--   einvoice.direct_submissions (1000/1115-1119: ETA, eTIMS, VERI*FACTU, myDATA, DIAN; invoice rows only)
--   einvoice.fbr_documents (1005, kind di)     einvoice.my_documents (1020)     einvoice.gst_documents (1025)
--   einvoice.uae_submissions (1031)            einvoice.sdi_documents (1070)    einvoice.fr_flows (1071)
--   einvoice.gateway_submissions (119)
-- Mexico CFDI (1065) and Turkey / Nigeria (1085) are left out on purpose: those migrations are not applied live
-- and they have no send route in the app.
--
-- state: accepted | waiting | problem | cancelled | demo | checked (FBR validated only, no FBR number) | none

CREATE OR REPLACE FUNCTION commerce.shop_einvoice_orders(p_tenant uuid, p_days integer DEFAULT 90)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_days integer := least(greatest(coalesce(p_days, 90), 1), 365);
  v_country text;
  v_pack jsonb;
  v_country_name text;
  v_schemes jsonb;
  v_orders jsonb;
BEGIN
  PERFORM commerce.require_reader(p_tenant);

  SELECT tp.code INTO v_country FROM accounting.tenant_packs tp
   WHERE tp.tenant_id = p_tenant AND tp.kind = 'country' ORDER BY tp.installed_at DESC LIMIT 1;
  SELECT cp.name, cp.pack->'einvoicing' INTO v_country_name, v_pack FROM accounting.country_packs cp WHERE cp.country = v_country;

  -- What the company has set up in each scheme ("ready" means the existing send path will accept an invoice)
  SELECT coalesce(jsonb_agg(x ORDER BY x->>'code'), '[]') INTO v_schemes FROM (
    SELECT jsonb_build_object('code', 'zatca', 'environment', p.environment, 'ready', p.status = 'active', 'step', p.status) x
      FROM einvoice.profiles p WHERE p.tenant_id = p_tenant AND p.scheme = 'zatca'
    UNION ALL
    SELECT jsonb_build_object('code', 'ksef', 'environment', k.environment,
             'ready', coalesce(k.token_hint ? k.environment, false), 'step', CASE WHEN k.token_hint ? k.environment THEN 'connected' ELSE 'no_token' END)
      FROM einvoice.ksef_settings k WHERE k.tenant_id = p_tenant
    UNION ALL
    SELECT jsonb_build_object('code', d.scheme, 'environment', d.environment, 'ready', d.status IN ('ready', 'active'), 'step', d.status)
      FROM einvoice.direct_profiles d WHERE d.tenant_id = p_tenant
    UNION ALL
    SELECT jsonb_build_object('code', 'fbr', 'environment', f.environment, 'ready', f.di_enabled, 'step', CASE WHEN f.di_enabled THEN 'on' ELSE 'off' END)
      FROM einvoice.fbr_settings f WHERE f.tenant_id = p_tenant
    UNION ALL
    SELECT jsonb_build_object('code', 'myinvois', 'environment', m.environment, 'ready', m.enabled, 'step', CASE WHEN m.enabled THEN 'on' ELSE 'off' END)
      FROM einvoice.my_settings m WHERE m.tenant_id = p_tenant
    UNION ALL
    SELECT jsonb_build_object('code', 'gst', 'environment', g.environment, 'ready', g.enabled AND g.gstin IS NOT NULL, 'step', CASE WHEN g.enabled THEN 'on' ELSE 'off' END)
      FROM einvoice.gst_settings g WHERE g.tenant_id = p_tenant
    UNION ALL
    SELECT jsonb_build_object('code', 'uae', 'environment', u.asp_environment, 'ready', u.asp IS NOT NULL AND u.trn IS NOT NULL, 'step', coalesce(u.asp, 'no_provider'))
      FROM einvoice.uae_profiles u WHERE u.tenant_id = p_tenant
    UNION ALL
    SELECT jsonb_build_object('code', 'italy', 'environment', i.environment, 'ready', i.provider IS NOT NULL, 'step', coalesce(i.provider, 'no_provider'))
      FROM einvoice.it_profiles i WHERE i.tenant_id = p_tenant
    UNION ALL
    SELECT jsonb_build_object('code', 'france', 'environment', r.environment, 'ready', r.pdp IS NOT NULL, 'step', coalesce(r.pdp, 'no_provider'))
      FROM einvoice.fr_profiles r WHERE r.tenant_id = p_tenant
    UNION ALL
    SELECT jsonb_build_object('code', 'gateway', 'environment', w.environment, 'ready', w.enabled, 'step', w.provider)
      FROM einvoice.gateway_settings w WHERE w.tenant_id = p_tenant
  ) s;

  SELECT coalesce(jsonb_agg(row_to_json(o)::jsonb ORDER BY o.created_at DESC), '[]') INTO v_orders FROM (
    SELECT ord.id, ord.number, ord.created_at, ord.status, ord.total, ord.currency, ord.customer_name, ord.country,
           ord.invoice_id, inv.invoice_number, inv.status AS invoice_status, inv.invoice_date,
           e.scheme AS ei_scheme, e.raw_status AS ei_status, coalesce(e.state, 'none') AS ei_state, e.environment AS ei_environment,
           e.official AS ei_official, e.message AS ei_message, e.at AS ei_at, e.records AS ei_records
      FROM commerce.orders ord
      LEFT JOIN accounting.invoices inv ON inv.id = ord.invoice_id AND inv.tenant_id = ord.tenant_id
      LEFT JOIN LATERAL (
        SELECT z.*, count(*) OVER () AS records FROM (
          SELECT 'zatca'::text scheme, d.status raw_status, d.environment, d.number official, d.updated_at at,
                 coalesce(d.errors->0->>'plain', d.errors->0->>'message') message,
                 CASE WHEN d.status IN ('cleared', 'reported') THEN 'accepted' WHEN d.status = 'demo' THEN 'demo'
                      WHEN d.status = 'rejected' OR (d.status = 'failed' AND d.next_attempt_at IS NULL) THEN 'problem' ELSE 'waiting' END state
            FROM einvoice.documents d WHERE d.tenant_id = p_tenant AND d.source_type = 'invoice' AND d.source_id = ord.invoice_id
          UNION ALL
          SELECT 'ksef', k.status, k.environment, k.ksef_number, k.updated_at, coalesce(k.message, k.errors->0->>'plain'),
                 CASE WHEN k.status = 'accepted' THEN 'accepted' WHEN k.status IN ('rejected', 'failed') THEN 'problem' ELSE 'waiting' END
            FROM einvoice.ksef_documents k WHERE k.tenant_id = p_tenant AND k.source_type = 'invoice' AND k.source_id = ord.invoice_id
          UNION ALL
          SELECT s.scheme, s.status, s.environment, coalesce(s.official_id, s.long_id), s.updated_at,
                 coalesce(s.errors->0->>'plain', s.errors->0->>'message'),
                 CASE WHEN s.status = 'valid' THEN 'accepted' WHEN s.status = 'demo' THEN 'demo' WHEN s.status = 'cancelled' THEN 'cancelled'
                      WHEN s.status IN ('invalid', 'rejected', 'failed') THEN 'problem' ELSE 'waiting' END
            FROM einvoice.direct_submissions s WHERE s.tenant_id = p_tenant AND s.invoice_id = ord.invoice_id AND s.credit_note_id IS NULL
          UNION ALL
          SELECT 'fbr', f.status, f.environment, f.fbr_number, f.updated_at, coalesce(f.errors->0->>'plain', f.errors->0->>'message'),
                 CASE WHEN f.status = 'accepted' THEN 'accepted' WHEN f.status = 'demo' THEN 'demo' WHEN f.status = 'valid' THEN 'checked'
                      WHEN f.status IN ('rejected', 'failed') THEN 'problem' ELSE 'waiting' END
            FROM einvoice.fbr_documents f WHERE f.tenant_id = p_tenant AND f.kind = 'di' AND f.source_id = ord.invoice_id
          UNION ALL
          SELECT 'myinvois', m.status, m.environment, m.uuid, m.updated_at, coalesce(m.errors->0->>'plain', m.errors->0->>'message'),
                 CASE WHEN m.status = 'valid' THEN 'accepted' WHEN m.status = 'demo' THEN 'demo' WHEN m.status = 'cancelled' THEN 'cancelled'
                      WHEN m.status IN ('invalid', 'rejected', 'failed') THEN 'problem' ELSE 'waiting' END
            FROM einvoice.my_documents m WHERE m.tenant_id = p_tenant AND m.source_type = 'invoice' AND m.source_id = ord.invoice_id
          UNION ALL
          SELECT 'gst', g.status, g.environment, g.irn, g.updated_at, coalesce(g.errors->0->>'plain', g.errors->0->>'message'),
                 CASE WHEN g.status = 'registered' THEN 'accepted' WHEN g.status = 'demo' THEN 'demo' WHEN g.status = 'cancelled' THEN 'cancelled'
                      WHEN g.status IN ('rejected', 'failed') THEN 'problem' ELSE 'waiting' END
            FROM einvoice.gst_documents g WHERE g.tenant_id = p_tenant AND g.source_type = 'invoice' AND g.source_id = ord.invoice_id
          UNION ALL
          SELECT 'uae', u.status, u.environment, u.provider_ref, u.updated_at, u.error,
                 CASE WHEN u.status = 'accepted' THEN 'accepted' WHEN u.asp = 'demo' THEN 'demo'
                      WHEN u.status IN ('rejected', 'failed') THEN 'problem' ELSE 'waiting' END
            FROM einvoice.uae_submissions u WHERE u.tenant_id = p_tenant AND u.kind = 'invoice' AND u.ref_id = ord.invoice_id
          UNION ALL
          SELECT 'italy', i.status, i.environment, i.sdi_id, i.updated_at, i.error,
                 CASE WHEN i.status IN ('delivered', 'not_delivered', 'accepted') THEN 'accepted'
                      WHEN i.status IN ('rejected', 'refused', 'failed') THEN 'problem' ELSE 'waiting' END
            FROM einvoice.sdi_documents i WHERE i.tenant_id = p_tenant AND i.kind = 'invoice' AND i.ref_id = ord.invoice_id
          UNION ALL
          SELECT 'france', r.status, r.environment, r.provider_ref, r.updated_at, r.error,
                 CASE WHEN r.status IN ('queued', 'submitted') THEN 'waiting'
                      WHEN r.status IN ('refused', 'rejected', 'failed', 'disputed', 'suspended') THEN 'problem' ELSE 'accepted' END
            FROM einvoice.fr_flows r WHERE r.tenant_id = p_tenant AND r.kind = 'invoice' AND r.ref_id = ord.invoice_id
          UNION ALL
          SELECT 'gateway', w.status, w.environment, w.provider_ref, w.updated_at, coalesce(w.errors->0->>'plain', w.errors->0->>'message'),
                 CASE WHEN w.status = 'accepted' THEN 'accepted' WHEN w.status = 'cancelled' THEN 'cancelled'
                      WHEN w.status = 'rejected' THEN 'problem' WHEN w.provider = 'sandbox' THEN 'demo' ELSE 'waiting' END
            FROM einvoice.gateway_submissions w WHERE w.tenant_id = p_tenant AND w.invoice_id = ord.invoice_id
        ) z
        ORDER BY z.at DESC NULLS LAST LIMIT 1
      ) e ON ord.invoice_id IS NOT NULL
     WHERE ord.tenant_id = p_tenant AND ord.channel = 'online' AND ord.created_at >= now() - make_interval(days => v_days)
     ORDER BY ord.created_at DESC
     LIMIT 500
  ) o;

  RETURN jsonb_build_object(
    'days', v_days,
    'country', v_country,
    'country_name', v_country_name,
    'mandate', coalesce(v_pack->>'mandate', CASE WHEN v_country IS NULL THEN NULL ELSE 'unknown' END),
    'mandate_from', v_pack->>'from',
    'mandate_system', v_pack->>'system',
    'mandate_format', v_pack->>'format',
    'mandate_note', v_pack->>'mandate_note',
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'eu_seller_saved', EXISTS (SELECT 1 FROM einvoice.eu_seller es WHERE es.tenant_id = p_tenant),
    'schemes', v_schemes,
    'orders', v_orders);
END;
$$;

REVOKE ALL ON FUNCTION commerce.shop_einvoice_orders(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.shop_einvoice_orders(uuid, integer) TO authenticated;
