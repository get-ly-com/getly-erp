-- Enterprise readiness: new webhook events (bill.created, agent.proposal), single sign-on
-- settings per company, and a sandbox company for each sandbox developer key.
-- Additive: the webhook event list is widened (same constraint name), nothing is dropped.

-- 1. Webhook events -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION integrations.event_names()
RETURNS TEXT[]
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT ARRAY['invoice.created', 'invoice.paid', 'contact.created', 'lead.created',
    'deal.won', 'deal.lost', 'leave.approved', 'payrun.approved',
    'booking.created', 'booking.cancelled', 'chat.started', 'chat.handed_over', 'social.posted',
    'bill.created', 'agent.proposal'];
$$;

ALTER TABLE integrations.webhooks DROP CONSTRAINT IF EXISTS webhooks_events_check;
ALTER TABLE integrations.webhooks ADD CONSTRAINT webhooks_events_check
  CHECK (cardinality(events) BETWEEN 1 AND 20 AND events <@ integrations.event_names());

CREATE OR REPLACE FUNCTION integrations.save_webhook(p_tenant uuid, p_webhook uuid, p_name text, p_url text, p_events text[])
RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  problem TEXT := integrations.url_problem(trim(coalesce(p_url, '')));
  chosen TEXT[];
  new_id UUID := gen_random_uuid();
  signing_secret TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(trim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 80 THEN
    RAISE EXCEPTION 'Enter a name of up to 80 characters';
  END IF;
  IF problem IS NOT NULL THEN
    RAISE EXCEPTION '%', problem;
  END IF;
  SELECT array_agg(DISTINCT e ORDER BY e) INTO chosen FROM unnest(p_events) e;
  IF chosen IS NULL OR NOT chosen <@ integrations.event_names() THEN
    RAISE EXCEPTION 'Choose at least one event';
  END IF;

  IF p_webhook IS NOT NULL THEN
    UPDATE integrations.webhooks SET name = trim(p_name), url = trim(p_url), events = chosen, updated_at = now()
      WHERE id = p_webhook AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Webhook not found';
    END IF;
    RETURN json_build_object('id', p_webhook);
  END IF;

  IF (SELECT count(*) FROM integrations.webhooks w WHERE w.tenant_id = p_tenant) >= (integrations.limits()->>'webhooks_per_company')::int THEN
    RAISE EXCEPTION 'A company can have up to % webhooks', integrations.limits()->>'webhooks_per_company';
  END IF;

  signing_secret := 'whsec_' || encode(extensions.gen_random_bytes(24), 'hex');
  INSERT INTO integrations.webhooks (id, tenant_id, name, url, events, secret_id, secret_hint, created_by)
    VALUES (new_id, p_tenant, trim(p_name), trim(p_url), chosen,
      vault.create_secret(signing_secret, 'integrations_webhook_' || new_id, 'Webhook signing secret'),
      right(signing_secret, 4), auth.uid());
  RETURN json_build_object('id', new_id, 'secret', signing_secret);
END;
$function$;

CREATE OR REPLACE FUNCTION integrations.on_bill()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM integrations.safe_enqueue(NEW.tenant_id, 'bill.created', jsonb_build_object(
    'id', NEW.id, 'bill_number', NEW.bill_number, 'vendor_id', NEW.vendor_id, 'vendor_ref', NEW.vendor_ref,
    'status', NEW.status, 'amount', NEW.amount, 'currency', NEW.currency,
    'bill_date', NEW.bill_date, 'due_date', NEW.due_date));
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION integrations.on_proposal()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM integrations.safe_enqueue(NEW.tenant_id, 'agent.proposal', jsonb_build_object(
    'id', NEW.id, 'title', NEW.title, 'category', NEW.category, 'summary', NEW.summary,
    'expected_impact', NEW.expected_impact, 'effort', NEW.effort, 'source', NEW.source,
    'status', NEW.status, 'expires_at', NEW.expires_at, 'created_at', NEW.created_at));
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS zz_webhooks ON accounting.bills;
CREATE TRIGGER zz_webhooks AFTER INSERT ON accounting.bills
  FOR EACH ROW EXECUTE FUNCTION integrations.on_bill();
DROP TRIGGER IF EXISTS zz_webhooks ON brain.proposals;
CREATE TRIGGER zz_webhooks AFTER INSERT ON brain.proposals
  FOR EACH ROW EXECUTE FUNCTION integrations.on_proposal();

-- 2. Single sign-on --------------------------------------------------------------------------
-- One SSO setup per company. The identity provider itself is registered with Supabase Auth
-- (SAML via the Management API); this keeps the company's settings and the provider id.
CREATE TABLE IF NOT EXISTS integrations.sso_configs (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  protocol TEXT NOT NULL DEFAULT 'saml' CHECK (protocol IN ('saml', 'oidc')),
  domains TEXT[] NOT NULL DEFAULT '{}' CHECK (cardinality(domains) <= 10),
  metadata_url TEXT CHECK (metadata_url IS NULL OR metadata_url ~ '^https://'),
  metadata_xml TEXT CHECK (metadata_xml IS NULL OR length(metadata_xml) <= 200000),
  oidc_issuer TEXT CHECK (oidc_issuer IS NULL OR oidc_issuer ~ '^https://'),
  oidc_client_id TEXT,
  default_role TEXT NOT NULL DEFAULT 'member' CHECK (default_role IN ('member', 'admin')),
  enforce_sso BOOLEAN NOT NULL DEFAULT false,
  provider_id TEXT,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'registered', 'error')),
  last_error TEXT,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now()
);
ALTER TABLE integrations.sso_configs ENABLE ROW LEVEL SECURITY;
-- No direct table access: everything goes through the functions below.

CREATE OR REPLACE FUNCTION integrations.sso_get(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r JSON;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT row_to_json(c) INTO r FROM (
    SELECT protocol, domains, metadata_url, metadata_xml IS NOT NULL AS has_metadata_xml, oidc_issuer,
      oidc_client_id, default_role, enforce_sso, provider_id, status, last_error, updated_at
    FROM integrations.sso_configs WHERE tenant_id = p_tenant) c;
  RETURN r;
END;
$$;

CREATE OR REPLACE FUNCTION integrations.sso_save(p_tenant UUID, p JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  doms TEXT[];
  d TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT array_agg(DISTINCT lower(trim(x))) INTO doms
    FROM jsonb_array_elements_text(coalesce(p->'domains', '[]'::jsonb)) x WHERE trim(x) <> '';
  FOREACH d IN ARRAY coalesce(doms, '{}') LOOP
    IF d !~ '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$' THEN
      RAISE EXCEPTION '% is not a valid email domain', d;
    END IF;
    IF EXISTS (SELECT 1 FROM integrations.sso_configs s WHERE d = ANY (s.domains) AND s.tenant_id <> p_tenant) THEN
      RAISE EXCEPTION '% is already used by another company', d;
    END IF;
  END LOOP;
  IF coalesce(p->>'protocol', 'saml') = 'saml' AND nullif(p->>'metadata_url', '') IS NULL AND nullif(p->>'metadata_xml', '') IS NULL
     AND NOT EXISTS (SELECT 1 FROM integrations.sso_configs WHERE tenant_id = p_tenant AND metadata_xml IS NOT NULL) THEN
    RAISE EXCEPTION 'Add the metadata address or the metadata XML from your identity provider';
  END IF;

  INSERT INTO integrations.sso_configs AS s (tenant_id, protocol, domains, metadata_url, metadata_xml,
      oidc_issuer, oidc_client_id, default_role, enforce_sso, updated_by)
    VALUES (p_tenant, coalesce(p->>'protocol', 'saml'), coalesce(doms, '{}'), nullif(p->>'metadata_url', ''),
      nullif(p->>'metadata_xml', ''), nullif(p->>'oidc_issuer', ''), nullif(p->>'oidc_client_id', ''),
      coalesce(p->>'default_role', 'member'), coalesce((p->>'enforce_sso')::boolean, false), auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET protocol = EXCLUDED.protocol, domains = EXCLUDED.domains,
    metadata_url = EXCLUDED.metadata_url, metadata_xml = coalesce(EXCLUDED.metadata_xml, s.metadata_xml),
    oidc_issuer = EXCLUDED.oidc_issuer, oidc_client_id = EXCLUDED.oidc_client_id,
    default_role = EXCLUDED.default_role, enforce_sso = EXCLUDED.enforce_sso,
    updated_by = auth.uid(), updated_at = now();
  RETURN integrations.sso_get(p_tenant);
END;
$$;

-- Called by the server (service role) after it registers the provider with Supabase Auth
CREATE OR REPLACE FUNCTION integrations.sso_mark(p_tenant UUID, p_provider TEXT, p_error TEXT)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  UPDATE integrations.sso_configs SET
    provider_id = coalesce(p_provider, provider_id),
    status = CASE WHEN p_error IS NULL THEN 'registered' ELSE 'error' END,
    last_error = p_error, updated_at = now()
  WHERE tenant_id = p_tenant;
$$;

-- Login page: which company (if any) handles this email domain with SSO
CREATE OR REPLACE FUNCTION integrations.sso_lookup(p_email TEXT)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object('sso', true, 'enforced', s.enforce_sso, 'domain', split_part(lower(p_email), '@', 2))
  FROM integrations.sso_configs s
  WHERE s.status = 'registered' AND split_part(lower(p_email), '@', 2) = ANY (s.domains)
  LIMIT 1;
$$;

REVOKE ALL ON FUNCTION integrations.sso_mark(UUID, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION integrations.sso_mark(UUID, TEXT, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION integrations.sso_get(UUID), integrations.sso_save(UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION integrations.sso_lookup(TEXT) TO anon, authenticated;

-- 3. Sandbox companies -----------------------------------------------------------------------
-- Each sandbox key gets its own empty company, so developers never touch live books.
CREATE TABLE IF NOT EXISTS integrations.sandboxes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  parent_tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sandbox_tenant_id UUID NOT NULL UNIQUE REFERENCES public.tenants(id) ON DELETE CASCADE,
  key_id UUID REFERENCES integrations.api_keys(id) ON DELETE SET NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_integrations_sandboxes_parent ON integrations.sandboxes (parent_tenant_id);
ALTER TABLE integrations.sandboxes ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION integrations.make_sandbox_key(p_tenant UUID, p_name TEXT, p_scope TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  parent_name TEXT;
  sandbox UUID;
  made JSON;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  IF EXISTS (SELECT 1 FROM integrations.sandboxes WHERE sandbox_tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'This is already a sandbox company';
  END IF;
  IF (SELECT count(*) FROM integrations.sandboxes WHERE parent_tenant_id = p_tenant) >= 5 THEN
    RAISE EXCEPTION 'A company can have up to 5 sandbox companies';
  END IF;
  SELECT name INTO parent_name FROM public.tenants WHERE id = p_tenant;
  INSERT INTO public.tenants (name) VALUES (left(coalesce(parent_name, 'Company') || ' (Sandbox)', 120))
    RETURNING id INTO sandbox;
  INSERT INTO public.tenant_members (tenant_id, user_id, role) VALUES (sandbox, auth.uid(), 'owner');
  made := integrations.make_api_key(sandbox, coalesce(nullif(trim(p_name), ''), 'Sandbox key'), coalesce(p_scope, 'write'));
  INSERT INTO integrations.sandboxes (parent_tenant_id, sandbox_tenant_id, key_id, created_by)
    VALUES (p_tenant, sandbox, (made->>'id')::uuid, auth.uid());
  RETURN (made::jsonb || jsonb_build_object('sandbox_company_id', sandbox, 'sandbox', true))::json;
END;
$$;

CREATE OR REPLACE FUNCTION integrations.list_sandboxes(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('id', s.id, 'company_id', s.sandbox_tenant_id, 'company', t.name,
      'key_prefix', k.prefix, 'key_revoked', k.revoked_at IS NOT NULL, 'created_at', s.created_at) ORDER BY s.created_at DESC)
    FROM integrations.sandboxes s JOIN public.tenants t ON t.id = s.sandbox_tenant_id
    LEFT JOIN integrations.api_keys k ON k.id = s.key_id
    WHERE s.parent_tenant_id = p_tenant), '[]'::json);
END;
$$;

GRANT EXECUTE ON FUNCTION integrations.make_sandbox_key(UUID, TEXT, TEXT), integrations.list_sandboxes(UUID) TO authenticated;

-- 4. Signed request preview -------------------------------------------------------------------
-- Builds exactly what dispatch() would send (same body bytes and signature), without sending.
-- Service role only: used by scripts/webhook-relay.mjs to replay a delivery to a local receiver.
CREATE OR REPLACE FUNCTION integrations.signed_request(p_delivery UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d RECORD;
  signing_secret TEXT;
  stamp TEXT := extract(epoch FROM now())::bigint::text;
  body TEXT;
BEGIN
  SELECT x.id, x.event, x.payload, w.url, w.secret_id INTO d
    FROM integrations.deliveries x JOIN integrations.webhooks w ON w.id = x.webhook_id WHERE x.id = p_delivery;
  IF NOT FOUND THEN RAISE EXCEPTION 'Delivery not found'; END IF;
  SELECT s.decrypted_secret INTO signing_secret FROM vault.decrypted_secrets s WHERE s.id = d.secret_id;
  body := d.payload::text;
  RETURN json_build_object('url', d.url, 'body', body, 'headers', json_build_object(
    'Content-Type', 'application/json', 'User-Agent', 'Getly-Webhooks/1.0',
    'X-Webhook-Id', d.id::text, 'X-Webhook-Event', d.event, 'X-Webhook-Timestamp', stamp,
    'X-Webhook-Signature', 'sha256=' || encode(extensions.hmac(stamp || '.' || body, signing_secret, 'sha256'), 'hex')));
END;
$$;
REVOKE ALL ON FUNCTION integrations.signed_request(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION integrations.signed_request(UUID) TO service_role;

-- 5. Joining on first SSO sign-in --------------------------------------------------------------
-- After signing in through a company's identity provider, the person joins that company with
-- its default role (once). Only for accounts that really came through SSO.
CREATE OR REPLACE FUNCTION integrations.sso_join()
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me UUID := auth.uid();
  mail TEXT;
  cfg RECORD;
BEGIN
  IF me IS NULL THEN RETURN NULL; END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.identities i WHERE i.user_id = me AND i.provider LIKE 'sso:%') THEN RETURN NULL; END IF;
  SELECT lower(email) INTO mail FROM auth.users WHERE id = me;
  SELECT s.tenant_id, s.default_role INTO cfg FROM integrations.sso_configs s
    WHERE s.status = 'registered' AND split_part(mail, '@', 2) = ANY (s.domains) LIMIT 1;
  IF NOT FOUND THEN RETURN NULL; END IF;
  INSERT INTO public.tenant_members (tenant_id, user_id, role)
    SELECT cfg.tenant_id, me, cfg.default_role
    WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = cfg.tenant_id AND m.user_id = me);
  RETURN json_build_object('company_id', cfg.tenant_id);
END;
$$;
REVOKE ALL ON FUNCTION integrations.sso_join() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION integrations.sso_join() TO authenticated;
