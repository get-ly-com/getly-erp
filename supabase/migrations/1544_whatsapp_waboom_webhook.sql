-- Waboom webhook: delivery, read and STOP replies for companies sending through Waboom.
-- Waboom forwards WhatsApp's own webhook data. A Waboom company may not have saved a phone number ID,
-- so the phone number filter only applies when one is saved. The route checks the company's secret key.

CREATE OR REPLACE FUNCTION marketing.wa_srv_webhook(p_key text, p_tenant uuid, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_pnid TEXT; v_provider TEXT; ch JSONB; st JSONB; msg JSONB; v_phone TEXT; err JSONB; n_status INT := 0; n_stop INT := 0; n INT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT phone_number_id, provider INTO v_pnid, v_provider FROM marketing.wa_connections WHERE tenant_id = p_tenant;
  IF (v_pnid IS NULL AND v_provider IS DISTINCT FROM 'waboom') OR jsonb_typeof(p_payload->'entry') IS DISTINCT FROM 'array' THEN
    RETURN jsonb_build_object('statuses', 0, 'opt_outs', 0);
  END IF;

  FOR ch IN SELECT c->'value' FROM jsonb_array_elements(p_payload->'entry') e, jsonb_array_elements(CASE WHEN jsonb_typeof(e->'changes') = 'array' THEN e->'changes' ELSE '[]'::jsonb END) c LOOP
    CONTINUE WHEN v_pnid IS NOT NULL AND ch->'metadata'->>'phone_number_id' IS DISTINCT FROM v_pnid;

    FOR st IN SELECT * FROM jsonb_array_elements(CASE WHEN jsonb_typeof(ch->'statuses') = 'array' THEN ch->'statuses' ELSE '[]'::jsonb END) LOOP
      IF st->>'status' = 'delivered' THEN
        UPDATE marketing.wa_messages SET status = 'delivered', delivered_at = now()
        WHERE tenant_id = p_tenant AND provider_message_id = st->>'id' AND status = 'sent';
      ELSIF st->>'status' = 'read' THEN
        UPDATE marketing.wa_messages SET status = 'read', read_at = now(), delivered_at = coalesce(delivered_at, now())
        WHERE tenant_id = p_tenant AND provider_message_id = st->>'id' AND status IN ('sent', 'delivered');
      ELSIF st->>'status' = 'failed' THEN
        err := st->'errors'->0;
        UPDATE marketing.wa_messages SET status = 'failed', error = left(CASE WHEN coalesce(err->>'title', err->'error_data'->>'details') IS NULL THEN 'WhatsApp reported a failure'
          ELSE coalesce('(#' || (err->>'code') || ') ', '') || concat_ws(': ', err->>'title', err->'error_data'->>'details') END, 500)
        WHERE tenant_id = p_tenant AND provider_message_id = st->>'id' AND status = 'sent';
      ELSE
        CONTINUE;
      END IF;
      GET DIAGNOSTICS n = ROW_COUNT;
      n_status := n_status + n;
    END LOOP;

    FOR msg IN SELECT * FROM jsonb_array_elements(CASE WHEN jsonb_typeof(ch->'messages') = 'array' THEN ch->'messages' ELSE '[]'::jsonb END) LOOP
      CONTINUE WHEN msg->>'type' IS DISTINCT FROM 'text' OR NOT marketing.wa_is_stop(msg->'text'->>'body');
      v_phone := marketing.wa_phone('+' || coalesce(msg->>'from', ''), NULL);
      CONTINUE WHEN v_phone IS NULL OR coalesce(msg->>'id', '') = '';
      INSERT INTO marketing.wa_events (tenant_id, external_id) VALUES (p_tenant, left(msg->>'id', 200)) ON CONFLICT DO NOTHING;
      GET DIAGNOSTICS n = ROW_COUNT;
      CONTINUE WHEN n = 0;
      INSERT INTO marketing.wa_consents (tenant_id, phone, status, source) VALUES (p_tenant, v_phone, 'opted_out', 'whatsapp-stop')
      ON CONFLICT (tenant_id, phone) DO UPDATE SET status = 'opted_out', source = 'whatsapp-stop', changed_at = now(), changed_by = NULL;
      n_stop := n_stop + 1;
    END LOOP;
  END LOOP;
  RETURN jsonb_build_object('statuses', n_status, 'opt_outs', n_stop);
END;
$function$;

CREATE OR REPLACE FUNCTION marketing.wa_srv_webhook_context(p_key text, p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE c marketing.wa_connections;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO c FROM marketing.wa_connections WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('verify_token', c.verify_token, 'phone_number_id', c.phone_number_id, 'provider', coalesce(c.provider, 'meta'),
    'app_secret', (SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = c.app_secret_id));
END;
$function$;
