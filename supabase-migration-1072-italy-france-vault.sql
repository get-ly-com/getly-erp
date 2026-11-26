-- 1072: Vault for the Italian SDI intermediary and French PDP (plateforme agréée) credentials, plus the grants for
-- the Italy (1070) and France (1071) functions.
-- Each company's sandbox or production login at its intermediary / platform is stored in Vault, named
-- itfr_<country>_<tenant>_<env>_<kind>. Only the einvoice.itfr_srv_* functions read or write them, and they need the
-- server key (einvoice.require_server, migration 067), so the values go browser -> API route -> Vault and back to
-- server code only. The browser only ever learns whether a value is saved (einvoice.itfr_secrets_status).

CREATE OR REPLACE FUNCTION einvoice.itfr_secret_name(p_tenant uuid, p_country text, p_env text, p_kind text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT 'itfr_' || lower(p_country) || '_' || p_tenant::text || '_' || p_env || '_' || p_kind
$$;

-- Which credential kinds each provider uses
CREATE OR REPLACE FUNCTION einvoice.itfr_secret_kinds(p_country text, p_provider text)
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE
    WHEN p_country = 'IT' AND p_provider = 'acube' THEN ARRAY['username', 'password', 'webhook_secret']
    WHEN p_country = 'IT' AND p_provider = 'openapi' THEN ARRAY['username', 'api_key', 'webhook_secret']
    WHEN p_country = 'FR' AND p_provider = 'superpdp' THEN ARRAY['client_id', 'client_secret']
    WHEN p_country = 'FR' AND p_provider = 'iopole' THEN ARRAY['client_id', 'client_secret']
    WHEN p_country = 'FR' AND p_provider = 'b2brouter' THEN ARRAY['api_key', 'account_id']
    ELSE ARRAY[]::text[] END
$$;

CREATE OR REPLACE FUNCTION einvoice.itfr_provider(p_tenant uuid, p_country text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT CASE WHEN p_country = 'IT' THEN (SELECT jsonb_build_object('provider', provider, 'environment', environment) FROM einvoice.it_profiles WHERE tenant_id = p_tenant)
              ELSE (SELECT jsonb_build_object('provider', pdp, 'environment', environment) FROM einvoice.fr_profiles WHERE tenant_id = p_tenant) END
$$;

-- Which credentials are saved for the chosen provider, per environment (never the values)
CREATE OR REPLACE FUNCTION einvoice.itfr_secrets_status(p_tenant uuid, p_country text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE pv jsonb := einvoice.itfr_provider(p_tenant, p_country); k text; e text; out jsonb := '{}'::jsonb;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF pv->>'provider' IS NULL THEN RETURN out; END IF;
  FOREACH e IN ARRAY ARRAY['sandbox', 'production'] LOOP
    out := out || jsonb_build_object(e, '{}'::jsonb);
    FOREACH k IN ARRAY einvoice.itfr_secret_kinds(p_country, pv->>'provider') LOOP
      out := jsonb_set(out, ARRAY[e, k], to_jsonb(einvoice.has_secret(einvoice.itfr_secret_name(p_tenant, p_country, e, k))));
    END LOOP;
  END LOOP;
  RETURN out;
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.itfr_srv_put_secret(p_key text, p_tenant uuid, p_country text, p_env text, p_kind text, p_value text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_name text; sid uuid; pv jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  IF p_country NOT IN ('IT', 'FR') OR p_env NOT IN ('sandbox', 'production') THEN RAISE EXCEPTION 'Unknown credential'; END IF;
  pv := einvoice.itfr_provider(p_tenant, p_country);
  IF pv->>'provider' IS NULL THEN RAISE EXCEPTION 'Choose the provider in the company details first'; END IF;
  IF NOT p_kind = ANY (einvoice.itfr_secret_kinds(p_country, pv->>'provider')) THEN RAISE EXCEPTION 'Unknown credential'; END IF;
  IF p_value IS NOT NULL AND (length(p_value) < 3 OR length(p_value) > 4000) THEN RAISE EXCEPTION 'That doesn''t look right. Paste it exactly as the provider gave it.'; END IF;
  v_name := einvoice.itfr_secret_name(p_tenant, p_country, p_env, p_kind);
  sid := (SELECT id FROM vault.secrets WHERE name = v_name LIMIT 1);
  IF p_value IS NULL THEN
    DELETE FROM vault.secrets WHERE name = v_name;
  ELSIF sid IS NULL THEN
    PERFORM vault.create_secret(p_value, v_name, 'Italy SDI / France PDP credential, written by einvoice.itfr_srv_put_secret');
  ELSE
    PERFORM vault.update_secret(sid, p_value);
  END IF;
END;
$$;

-- Provider, environment and the saved credentials for this company: server code only
CREATE OR REPLACE FUNCTION einvoice.itfr_srv_context(p_key text, p_tenant uuid, p_country text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE pv jsonb; k text; secrets jsonb := '{}'::jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF p_country NOT IN ('IT', 'FR') THEN RAISE EXCEPTION 'Unknown country'; END IF;
  pv := einvoice.itfr_provider(p_tenant, p_country);
  IF pv->>'provider' IS NOT NULL THEN
    FOREACH k IN ARRAY einvoice.itfr_secret_kinds(p_country, pv->>'provider') LOOP
      secrets := secrets || jsonb_build_object(k, einvoice.get_secret(einvoice.itfr_secret_name(p_tenant, p_country, pv->>'environment', k)));
    END LOOP;
  END IF;
  RETURN coalesce(pv, '{}'::jsonb) || jsonb_build_object('secrets', secrets, 'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false));
END;
$$;

-- Webhooks from an intermediary or platform carry no signed-in user. The API route checks the provider's signature
-- with the company's webhook secret (read here with the server key) before it records anything.
CREATE OR REPLACE FUNCTION einvoice.itfr_srv_webhook_secret(p_key text, p_tenant uuid, p_country text)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE pv jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  pv := einvoice.itfr_provider(p_tenant, p_country);
  RETURN einvoice.get_secret(einvoice.itfr_secret_name(p_tenant, p_country, coalesce(pv->>'environment', 'sandbox'), 'webhook_secret'));
END;
$$;

-- Records an SDI receipt that arrived by webhook (server key, no user)
CREATE OR REPLACE FUNCTION einvoice.it_srv_receipt(p_key text, p_tenant uuid, p_provider_ref text, p_receipt jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r einvoice.sdi_documents; v_status text;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO r FROM einvoice.sdi_documents WHERE tenant_id = p_tenant AND provider_ref = p_provider_ref ORDER BY created_at DESC LIMIT 1;
  IF r.id IS NULL THEN RETURN NULL; END IF;
  v_status := CASE p_receipt->>'type' WHEN 'RC' THEN 'delivered' WHEN 'MC' THEN 'not_delivered' WHEN 'AT' THEN 'not_delivered' WHEN 'NS' THEN 'rejected'
    WHEN 'DT' THEN 'delivered' WHEN 'NE' THEN CASE WHEN p_receipt->>'outcome' = 'EC02' THEN 'refused' ELSE 'accepted' END ELSE r.status END;
  UPDATE einvoice.sdi_documents SET status = v_status, sdi_id = coalesce(left(p_receipt->>'sdi_id', 50), sdi_id),
    receipts = receipts || jsonb_build_array(p_receipt - 'xml'),
    error = CASE WHEN v_status = 'rejected' THEN left(coalesce(p_receipt->>'message', 'Rejected by SDI'), 2000) ELSE NULL END, updated_at = now()
  WHERE id = r.id RETURNING * INTO r;
  RETURN jsonb_build_object('id', r.id, 'status', r.status);
END;
$$;

-- ---------- Grants ----------
DO $$
DECLARE f text;
BEGIN
  -- Signed-in people
  FOREACH f IN ARRAY ARRAY['einvoice.it_data(uuid, text, uuid)', 'einvoice.it_batch(uuid)', 'einvoice.it_overview(uuid)',
      'einvoice.it_save_profile(uuid, jsonb)', 'einvoice.it_save_buyer(uuid, uuid, jsonb)', 'einvoice.it_save_natura(uuid, uuid, text, text)',
      'einvoice.it_next_progressive(uuid)', 'einvoice.it_document_save(uuid, jsonb)', 'einvoice.it_document_get(uuid, uuid)',
      'einvoice.fr_data(uuid, text, uuid)', 'einvoice.fr_batch(uuid)', 'einvoice.fr_overview(uuid)', 'einvoice.fr_save_profile(uuid, jsonb)',
      'einvoice.fr_save_buyer(uuid, uuid, jsonb)', 'einvoice.fr_flow_save(uuid, jsonb)', 'einvoice.fr_flow_get(uuid, uuid)',
      'einvoice.fr_inbound_add(uuid, jsonb)', 'einvoice.itfr_secrets_status(uuid, text)',
      -- Server key checked inside
      'einvoice.itfr_srv_put_secret(text, uuid, text, text, text, text)', 'einvoice.itfr_srv_context(text, uuid, text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  -- Internal helpers and webhook-only functions: no direct access from the browser
  FOREACH f IN ARRAY ARRAY['einvoice.it_doc(uuid, text, uuid)', 'einvoice.fr_doc(uuid, text, uuid)', 'einvoice.itfr_provider(uuid, text)',
      'einvoice.itfr_srv_webhook_secret(text, uuid, text)', 'einvoice.it_srv_receipt(text, uuid, text, jsonb)', 'einvoice.fr_srv_status(text, uuid, text, jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  EXECUTE 'GRANT EXECUTE ON FUNCTION einvoice.itfr_srv_webhook_secret(text, uuid, text) TO service_role';
  EXECUTE 'GRANT EXECUTE ON FUNCTION einvoice.it_srv_receipt(text, uuid, text, jsonb) TO service_role';
  EXECUTE 'GRANT EXECUTE ON FUNCTION einvoice.fr_srv_status(text, uuid, text, jsonb) TO service_role';
END $$;

NOTIFY pgrst, 'reload schema';
