-- 1552: Alipay as a built-in gateway, and address suggestions at checkout.
--
-- Alipay: the 'antom' adapter (frontend/lib/payAdapters.ts) signs requests to Antom, Ant International's merchant
-- API, with the company's OWN client id and RSA private key (kept in Vault like every other gateway key). It opens
-- Alipay's hosted checkout and the server confirms the payment by asking Antom (inquiryPayment). The catalogue
-- entries "Alipay+" and "Antom (Alipay+)" now point at the built-in adapter instead of "Your own API".
--
-- Address suggestions: Shop > Grow > Checkout. 'osm' uses free OpenStreetMap data (Photon), 'google' uses the shop's
-- own Google Places key, stored in Vault and read only by the server route /api/shop/address through
-- commerce.shop_address_context, which needs this server's key (einvoice.require_server).

-- ---------------------------------------------------------------------------------------------- Alipay (Antom)
-- The adapter/provider lists in the two CHECK constraints get 'antom' next to 'tamara'
DO $$
DECLARE r RECORD; v TEXT;
BEGIN
  FOR r IN SELECT conrelid::regclass AS tbl, conname, pg_get_constraintdef(oid) AS def FROM pg_constraint
           WHERE conname IN ('payment_partners_adapter_check', 'card_connectors_provider_check') LOOP
    IF position('''antom''' IN r.def) = 0 THEN
      v := replace(r.def, '''tamara''::text', '''tamara''::text, ''antom''::text');
      EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', r.tbl, r.conname);
      EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', r.tbl, r.conname, v);
    END IF;
  END LOOP;
END $$;

DO $$
DECLARE
  v_def TEXT := pg_get_functiondef('commerce.save_card_connector(uuid,text,text,jsonb,text,text,boolean)'::regprocedure);
BEGIN
  IF position('''antom''' IN v_def) = 0 THEN
    v_def := replace(v_def, '''komoju'', ''tabby'', ''tamara'', ''custom'') THEN', '''komoju'', ''tabby'', ''tamara'', ''antom'', ''custom'') THEN');
    v_def := replace(v_def, '  IF p_provider = ''tabby'' AND coalesce(p_config->>''merchant_code''',
      '  IF p_provider = ''antom'' THEN' || E'\n' ||
      '    IF coalesce(p_config->>''client_id'', '''') !~ ''^[A-Za-z0-9_-]{6,64}$'' THEN RAISE EXCEPTION ''Add your Antom client id (Antom dashboard > Developer)''; END IF;' || E'\n' ||
      '    IF p_mode = ''test'' AND (p_config->>''client_id'') !~ ''^SANDBOX_'' THEN RAISE EXCEPTION ''In test mode use your Antom sandbox client id (it starts with SANDBOX_)''; END IF;' || E'\n' ||
      '    IF p_mode = ''live'' AND (p_config->>''client_id'') ~ ''^SANDBOX_'' THEN RAISE EXCEPTION ''That is a sandbox client id. Use your live one, or switch to test.''; END IF;' || E'\n' ||
      '    IF coalesce(p_config->>''region'', ''sea'') NOT IN (''sea'', ''na'', ''de'', ''us'') THEN RAISE EXCEPTION ''Choose the Antom region your account is in''; END IF;' || E'\n' ||
      '    IF coalesce(p_config->>''method'', ''ALIPAY_CN'') NOT IN (''ALIPAY_CN'', ''ALIPAY_HK'', ''GCASH'', ''DANA'', ''KAKAOPAY'', ''TRUEMONEY'', ''TNG'', ''BOOST'', ''RABBIT_LINE_PAY'', ''EZLINK'', ''NAVERPAY'', ''TOSSPAY'', ''PAYPAY'') THEN RAISE EXCEPTION ''Choose the wallet shoppers pay with''; END IF;' || E'\n' ||
      '    IF coalesce(p_config->>''settlement_currency'', '''') <> '''' AND (p_config->>''settlement_currency'') !~ ''^[A-Z]{3}$'' THEN RAISE EXCEPTION ''The settlement currency is a 3-letter code, like USD''; END IF;' || E'\n' ||
      '    IF p_secret IS NOT NULL AND p_secret <> '''' AND regexp_replace(regexp_replace(p_secret, ''-----[A-Z ]+-----'', '''', ''g''), ''\s'', '''', ''g'') !~ ''^[A-Za-z0-9+/=]{200,}$'' THEN RAISE EXCEPTION ''Paste the RSA private key you generated for Antom (a long block of letters and numbers)''; END IF;' || E'\n' ||
      '  END IF;' || E'\n' ||
      '  IF p_provider = ''tabby'' AND coalesce(p_config->>''merchant_code''');
    IF position('''antom''' IN v_def) = 0 OR position('Add your Antom client id' IN v_def) = 0 THEN
      RAISE EXCEPTION 'save_card_connector did not match the expected text; not patched';
    END IF;
    EXECUTE v_def;
  END IF;
END $$;

UPDATE core.payment_partners SET adapter = 'antom' WHERE code IN ('alipay', 'antom');

-- ---------------------------------------------------------------------------------------------- address suggestions
ALTER TABLE commerce.shop_growth ADD COLUMN IF NOT EXISTS address_key_id UUID;

CREATE OR REPLACE FUNCTION commerce.address_settings_get(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'provider', coalesce(commerce.growth_config(p_tenant)#>>'{address,provider}', 'off'),
    'has_key', EXISTS (SELECT 1 FROM commerce.shop_growth WHERE tenant_id = p_tenant AND address_key_id IS NOT NULL));
END $$;

CREATE OR REPLACE FUNCTION commerce.address_settings_save(p_tenant UUID, p_provider TEXT, p_key TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE g commerce.shop_growth; k TEXT := btrim(coalesce(p_key, ''));
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_provider NOT IN ('off', 'osm', 'google') THEN RAISE EXCEPTION 'Choose how addresses are suggested'; END IF;
  IF k <> '' AND k !~ '^[A-Za-z0-9_-]{30,60}$' THEN RAISE EXCEPTION 'A Google API key is about 39 letters and numbers, starting with AIza'; END IF;
  INSERT INTO commerce.shop_growth (tenant_id) VALUES (p_tenant) ON CONFLICT (tenant_id) DO NOTHING;
  SELECT * INTO g FROM commerce.shop_growth WHERE tenant_id = p_tenant FOR UPDATE;
  IF k <> '' THEN
    IF g.address_key_id IS NULL THEN
      g.address_key_id := vault.create_secret(k, 'shop_address_' || p_tenant::text, 'Google Places key for shop address suggestions');
    ELSE
      PERFORM vault.update_secret(g.address_key_id, k);
    END IF;
  END IF;
  IF p_provider = 'google' AND g.address_key_id IS NULL THEN RAISE EXCEPTION 'Paste your Google API key to use Google address suggestions'; END IF;
  UPDATE commerce.shop_growth SET address_key_id = g.address_key_id,
    config = jsonb_set(config, '{address}', jsonb_build_object('provider', p_provider), true), updated_by = auth.uid(), updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN commerce.address_settings_get(p_tenant);
END $$;

-- Server route only: which lookup the shop uses, and its Google key
CREATE OR REPLACE FUNCTION commerce.shop_address_context(p_key TEXT, p_slug TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.growth_shop(p_slug); g commerce.shop_growth; v_secret TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, s.tenant_id);
  SELECT * INTO g FROM commerce.shop_growth WHERE tenant_id = s.tenant_id;
  IF g.address_key_id IS NOT NULL AND g.config#>>'{address,provider}' = 'google' THEN
    SELECT d.decrypted_secret INTO v_secret FROM vault.decrypted_secrets d WHERE d.id = g.address_key_id;
  END IF;
  RETURN jsonb_build_object('provider', coalesce(g.config#>>'{address,provider}', 'off'), 'google_key', v_secret);
END $$;

REVOKE ALL ON FUNCTION commerce.address_settings_get(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.address_settings_save(uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.shop_address_context(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION commerce.address_settings_get(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.address_settings_save(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.shop_address_context(text, text) TO anon, authenticated;
