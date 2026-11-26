-- 139: WhatsApp campaigns in Marketing (ported from the "Chirrup" prototype, rebuilt on the ERP's stack).
-- * Consent per phone number (marketing.wa_consents). Only opted-in numbers get campaigns, an import can
--   never undo an opt-out, and a STOP-style reply opts the number out automatically.
-- * One WhatsApp Business connection per company. The access token and app secret live in Supabase Vault,
--   like commerce.card_connectors, and are only read back by our server (functions that need the server
--   key, checked by einvoice.require_server). Test mode, which simulates sending, is the default.
-- * Templates, campaigns (audience by CRM tag or marketing list), a send queue with retries that re-checks
--   consent just before each send, and delivery/read updates from Meta's webhook.
-- * Revenue per campaign: invoices and shop orders whose phone got a delivered campaign message in the
--   7 days before. That is timing, not proof the campaign caused the sale.
-- * pg_cron runs marketing.wa_kick() every minute, which asks /api/whatsapp/send to work the queue.

-- =====================================================================================================
-- Pure helpers (also used by the checks at the bottom of this file)
-- =====================================================================================================

-- A phone number in international form (+ and digits), or NULL when it can't be a real number.
-- p_cc is the company's calling code (for example 92 or 44) for numbers written the local way.
-- Simpler than libphonenumber: it checks shape and length (8 to 15 digits), not each country's plan.
CREATE OR REPLACE FUNCTION marketing.wa_phone(p_raw TEXT, p_cc TEXT DEFAULT NULL)
RETURNS TEXT LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  s TEXT := btrim(coalesce(p_raw, ''));
  cc TEXT := nullif(regexp_replace(coalesce(p_cc, ''), '[^0-9]', '', 'g'), '');
  d TEXT;
BEGIN
  IF s = '' OR s !~ '^\+?[0-9 ()./-]+$' THEN RETURN NULL; END IF;
  d := regexp_replace(s, '[^0-9]', '', 'g');
  IF left(s, 1) = '+' THEN
    NULL;
  ELSIF left(d, 2) = '00' THEN
    d := substr(d, 3);
  ELSIF left(d, 1) = '0' THEN
    IF cc IS NULL THEN RETURN NULL; END IF;
    d := cc || substr(d, 2);
  ELSIF cc IS NOT NULL AND length(d) <= 10 THEN
    d := cc || d;
  END IF;
  IF d !~ '^[1-9][0-9]{7,14}$' THEN RETURN NULL; END IF;
  RETURN '+' || d;
END;
$$;

-- Replies that mean "stop messaging me", in several languages
CREATE OR REPLACE FUNCTION marketing.wa_is_stop(p_text TEXT)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT lower(btrim(coalesce(p_text, ''))) = ANY (ARRAY[
    'stop', 'unsubscribe', 'cancel', 'end', 'quit',
    'stopp', 'arret', 'arrêt', 'baja', 'parar', 'cancelar',
    'توقف', 'الغاء', 'إلغاء', 'रोकें', 'बंद', 'روکیں', 'بند']);
$$;

CREATE OR REPLACE FUNCTION marketing.wa_variable_count(p_body TEXT)
RETURNS INT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT coalesce(max(m[1]::int), 0) FROM regexp_matches(coalesce(p_body, ''), '\{\{(\d+)\}\}', 'g') AS m;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_template_errors(p_body TEXT)
RETURNS TEXT[] LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  nums INT[] := ARRAY(SELECT DISTINCT m[1]::int FROM regexp_matches(coalesce(p_body, ''), '\{\{(\d+)\}\}', 'g') AS m);
  t TEXT := btrim(coalesce(p_body, ''));
  errs TEXT[] := '{}';
BEGIN
  FOR n IN 1..coalesce(array_length(nums, 1), 0) LOOP
    IF NOT n = ANY (nums) THEN
      errs := errs || 'Variables must be numbered in order: {{1}}, {{2}}, {{3}}.'::text;
      EXIT;
    END IF;
  END LOOP;
  IF t ~ '^\{\{\d+\}\}' OR t ~ '\{\{\d+\}\}$' THEN
    errs := errs || 'WhatsApp does not allow a template to start or end with a variable.'::text;
  END IF;
  RETURN errs;
END;
$$;

-- Meta can bill a utility template at the marketing rate when it reads as promotional
CREATE OR REPLACE FUNCTION marketing.wa_reclass_risks(p_category TEXT, p_body TEXT)
RETURNS TEXT[] LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p_category IS DISTINCT FROM 'utility' THEN '{}'::text[] ELSE ARRAY(
    SELECT term FROM unnest(ARRAY['sale', 'discount', 'offer', '% off', 'coupon', 'promo', 'deal', 'buy now', 'shop now', 'limited time', 'free']) WITH ORDINALITY AS x(term, i)
    WHERE CASE WHEN left(term, 1) = '%' THEN position(term IN lower(coalesce(p_body, ''))) > 0
               ELSE lower(coalesce(p_body, '')) ~ ('(^|\W)' || term || '(\W|$)') END
    ORDER BY i) END;
$$;

-- =====================================================================================================
-- Tables (read and written through the functions below only)
-- =====================================================================================================

CREATE TABLE IF NOT EXISTS marketing.wa_connections (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  mode TEXT NOT NULL DEFAULT 'test' CHECK (mode IN ('test', 'live')),
  phone_number_id TEXT CHECK (phone_number_id ~ '^[0-9]{5,30}$'),
  waba_id TEXT CHECK (waba_id ~ '^[0-9]{5,30}$'),
  display_phone TEXT CHECK (char_length(display_phone) <= 40),
  token_secret_id UUID,
  app_secret_id UUID,
  verify_token TEXT NOT NULL DEFAULT encode(extensions.gen_random_bytes(16), 'hex'),
  country_code TEXT CHECK (country_code ~ '^[1-9][0-9]{0,3}$'),
  currency TEXT NOT NULL DEFAULT 'USD' CHECK (currency ~ '^[A-Z]{3}$'),
  marketing_rate NUMERIC(12,4) CHECK (marketing_rate >= 0),
  utility_rate NUMERIC(12,4) CHECK (utility_rate >= 0),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS marketing.wa_consents (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  phone TEXT NOT NULL CHECK (phone ~ '^\+[1-9][0-9]{7,14}$'),
  name TEXT CHECK (char_length(name) <= 200),
  status TEXT NOT NULL CHECK (status IN ('opted_in', 'opted_out', 'unknown')),
  source TEXT NOT NULL CHECK (char_length(source) <= 40),
  changed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  changed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  PRIMARY KEY (tenant_id, phone)
);

CREATE TABLE IF NOT EXISTS marketing.wa_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (name ~ '^[a-z0-9_]+$' AND char_length(name) <= 512),
  language TEXT NOT NULL CHECK (language ~ '^[a-z]{2,3}(_[A-Z]{2})?$'),
  category TEXT NOT NULL CHECK (category IN ('marketing', 'utility')),
  body TEXT NOT NULL CHECK (char_length(body) BETWEEN 1 AND 1024),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name, language)
);

CREATE TABLE IF NOT EXISTS marketing.wa_campaigns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 120),
  template_id UUID NOT NULL REFERENCES marketing.wa_templates(id),
  tag_id UUID REFERENCES crm.tags(id) ON DELETE SET NULL,
  list_id UUID REFERENCES marketing.lists(id) ON DELETE SET NULL,
  variable_values TEXT[] NOT NULL DEFAULT '{}',
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'sending', 'sent')),
  mode TEXT CHECK (mode IN ('test', 'live')),
  launched_at TIMESTAMPTZ,
  finished_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_wa_campaigns_tenant ON marketing.wa_campaigns (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS marketing.wa_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  campaign_id UUID NOT NULL REFERENCES marketing.wa_campaigns(id) ON DELETE CASCADE,
  phone TEXT NOT NULL,
  name TEXT,
  contact_id UUID,
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'sent', 'delivered', 'read', 'failed', 'skipped')),
  attempts INT NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  locked_at TIMESTAMPTZ,
  provider_message_id TEXT,
  simulated BOOLEAN NOT NULL DEFAULT false,
  error TEXT CHECK (char_length(error) <= 500),
  sent_at TIMESTAMPTZ,
  delivered_at TIMESTAMPTZ,
  read_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (campaign_id, phone)
);
CREATE INDEX IF NOT EXISTS idx_wa_messages_queue ON marketing.wa_messages (next_attempt_at) WHERE status = 'queued';
CREATE INDEX IF NOT EXISTS idx_wa_messages_sending ON marketing.wa_messages (locked_at) WHERE status = 'sending';
CREATE INDEX IF NOT EXISTS idx_wa_messages_touch ON marketing.wa_messages (tenant_id, phone, sent_at DESC) WHERE status IN ('delivered', 'read');
CREATE UNIQUE INDEX IF NOT EXISTS idx_wa_messages_provider ON marketing.wa_messages (tenant_id, provider_message_id) WHERE provider_message_id IS NOT NULL;

-- Inbound WhatsApp message ids already handled, so Meta's retries never repeat an opt-out
CREATE TABLE IF NOT EXISTS marketing.wa_events (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  external_id TEXT NOT NULL CHECK (char_length(external_id) <= 200),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, external_id)
);

ALTER TABLE marketing.wa_connections ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.wa_consents ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.wa_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.wa_campaigns ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.wa_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.wa_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.wa_connections, marketing.wa_consents, marketing.wa_templates, marketing.wa_campaigns,
  marketing.wa_messages, marketing.wa_events FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.wa_connections_secret_cleanup() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  DELETE FROM vault.secrets WHERE id IN (OLD.token_secret_id, OLD.app_secret_id);
  RETURN OLD;
END;
$$;
DROP TRIGGER IF EXISTS wa_connections_secret_cleanup ON marketing.wa_connections;
CREATE TRIGGER wa_connections_secret_cleanup AFTER DELETE ON marketing.wa_connections
  FOR EACH ROW EXECUTE FUNCTION marketing.wa_connections_secret_cleanup();

-- =====================================================================================================
-- Access helpers
-- =====================================================================================================

CREATE OR REPLACE FUNCTION marketing.wa_member(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN r;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_editor(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF marketing.wa_member(p_tenant) = 'viewer' THEN RAISE EXCEPTION 'Your role can only view this company'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_admin(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF marketing.wa_member(p_tenant) NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change the WhatsApp connection'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_cc(p_tenant UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT country_code FROM marketing.wa_connections WHERE tenant_id = p_tenant $$;

-- The people a campaign would reach: CRM contacts with the tag, or list members, by phone.
-- Every row says whether that phone is opted in.
CREATE OR REPLACE FUNCTION marketing.wa_audience_rows(p_tenant UUID, p_tag UUID, p_list UUID)
RETURNS TABLE (phone TEXT, name TEXT, contact_id UUID, opted_in BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH raw AS (
    SELECT marketing.wa_phone(c.phone, marketing.wa_cc(p_tenant)) AS phone, c.name, c.id AS contact_id
    FROM crm.contacts c
    WHERE p_tag IS NOT NULL AND c.tenant_id = p_tenant AND p_tag = ANY (c.tags)
    UNION ALL
    SELECT marketing.wa_phone(lm.phone, marketing.wa_cc(p_tenant)), lm.name, lm.contact_id
    FROM marketing.list_members lm
    WHERE p_list IS NOT NULL AND lm.tenant_id = p_tenant AND lm.list_id = p_list
  ), uniq AS (
    SELECT DISTINCT ON (r.phone) r.phone, r.name, r.contact_id FROM raw r WHERE r.phone IS NOT NULL ORDER BY r.phone, r.contact_id NULLS LAST
  )
  SELECT u.phone, u.name, u.contact_id,
    EXISTS (SELECT 1 FROM marketing.wa_consents k WHERE k.tenant_id = p_tenant AND k.phone = u.phone AND k.status = 'opted_in')
  FROM uniq u;
$$;

-- Sales credited to a campaign: the latest delivered or read campaign message to the same phone in the
-- 7 days before the sale. Shows timing, not proof.
CREATE OR REPLACE FUNCTION marketing.wa_attributed(p_tenant UUID)
RETURNS TABLE (campaign_id UUID, kind TEXT, ref_id UUID, label TEXT, phone TEXT, amount NUMERIC, currency TEXT, occurred_at TIMESTAMPTZ)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH sales AS (
    SELECT 'order'::text AS kind, o.id, 'Order #' || o.number AS label, marketing.wa_phone(o.phone, marketing.wa_cc(p_tenant)) AS phone,
      o.total AS amount, o.currency, o.created_at AS occurred_at
    FROM commerce.orders o
    WHERE o.tenant_id = p_tenant AND o.status NOT IN ('cancelled', 'refunded') AND o.phone IS NOT NULL
    UNION ALL
    SELECT 'invoice', i.id, 'Invoice ' || coalesce(i.invoice_number, ''), marketing.wa_phone(cu.phone, marketing.wa_cc(p_tenant)),
      i.amount, coalesce(i.currency, 'USD'), i.created_at::timestamptz
    FROM accounting.invoices i JOIN accounting.customers cu ON cu.id = i.customer_id AND cu.tenant_id = p_tenant
    WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND cu.phone IS NOT NULL
  )
  SELECT t.campaign_id, s.kind, s.id, s.label, s.phone, s.amount, s.currency, s.occurred_at
  FROM sales s
  CROSS JOIN LATERAL (
    SELECT m.campaign_id FROM marketing.wa_messages m
    WHERE m.tenant_id = p_tenant AND m.phone = s.phone AND m.status IN ('delivered', 'read')
      AND m.sent_at BETWEEN s.occurred_at - interval '7 days' AND s.occurred_at
    ORDER BY m.sent_at DESC LIMIT 1
  ) t
  WHERE s.phone IS NOT NULL;
$$;

-- =====================================================================================================
-- Functions for the pages (signed-in members)
-- =====================================================================================================

CREATE OR REPLACE FUNCTION marketing.wa_check_template(p_tenant UUID, p_category TEXT, p_body TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM marketing.wa_member(p_tenant);
  RETURN jsonb_build_object('errors', to_jsonb(marketing.wa_template_errors(p_body)),
    'risks', to_jsonb(marketing.wa_reclass_risks(p_category, p_body)), 'variables', marketing.wa_variable_count(p_body));
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_overview(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c marketing.wa_connections; v_role TEXT := marketing.wa_member(p_tenant);
BEGIN
  SELECT * INTO c FROM marketing.wa_connections WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'role', v_role,
    'connection', jsonb_build_object('saved', c.tenant_id IS NOT NULL, 'mode', coalesce(c.mode, 'test'), 'phone_number_id', c.phone_number_id, 'waba_id', c.waba_id,
      'display_phone', c.display_phone, 'has_token', c.token_secret_id IS NOT NULL, 'has_app_secret', c.app_secret_id IS NOT NULL,
      'verify_token', CASE WHEN v_role IN ('owner', 'admin') THEN c.verify_token END, 'country_code', c.country_code,
      'currency', coalesce(c.currency, 'USD'), 'marketing_rate', c.marketing_rate, 'utility_rate', c.utility_rate),
    'consent', (SELECT jsonb_build_object('opted_in', count(*) FILTER (WHERE status = 'opted_in'), 'opted_out', count(*) FILTER (WHERE status = 'opted_out'),
      'unknown', count(*) FILTER (WHERE status = 'unknown')) FROM marketing.wa_consents WHERE tenant_id = p_tenant),
    'templates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'language', t.language, 'category', t.category, 'body', t.body,
      'variables', marketing.wa_variable_count(t.body), 'risks', to_jsonb(marketing.wa_reclass_risks(t.category, t.body)),
      'in_use', EXISTS (SELECT 1 FROM marketing.wa_campaigns x WHERE x.template_id = t.id)) ORDER BY t.name, t.language)
      FROM marketing.wa_templates t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'campaigns', coalesce((SELECT jsonb_agg(jsonb_build_object('id', k.id, 'name', k.name, 'status', k.status, 'mode', k.mode, 'created_at', k.created_at,
      'launched_at', k.launched_at, 'template', t.name, 'total', s.total, 'queued', s.queued, 'sent', s.sent, 'delivered', s.delivered, 'read', s.read,
      'failed', s.failed, 'skipped', s.skipped) ORDER BY k.created_at DESC)
      FROM marketing.wa_campaigns k JOIN marketing.wa_templates t ON t.id = k.template_id
      CROSS JOIN LATERAL (SELECT count(*) AS total, count(*) FILTER (WHERE m.status IN ('queued', 'sending')) AS queued,
        count(*) FILTER (WHERE m.status IN ('sent', 'delivered', 'read')) AS sent, count(*) FILTER (WHERE m.status IN ('delivered', 'read')) AS delivered,
        count(*) FILTER (WHERE m.status = 'read') AS read, count(*) FILTER (WHERE m.status = 'failed') AS failed,
        count(*) FILTER (WHERE m.status = 'skipped') AS skipped FROM marketing.wa_messages m WHERE m.campaign_id = k.id) s
      WHERE k.tenant_id = p_tenant), '[]'::jsonb),
    'tags', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name) ORDER BY g.name) FROM crm.tags g WHERE g.tenant_id = p_tenant), '[]'::jsonb),
    'lists', coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name) ORDER BY l.name) FROM marketing.lists l WHERE l.tenant_id = p_tenant), '[]'::jsonb));
END;
$$;

-- Owners and admins. p_token / p_app_secret: NULL keeps what is saved, '' removes it.
CREATE OR REPLACE FUNCTION marketing.wa_save_connection(p_tenant UUID, p_data JSONB, p_token TEXT DEFAULT NULL, p_app_secret TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d JSONB := coalesce(p_data, '{}'::jsonb);
  v_mode TEXT := coalesce(d->>'mode', 'test');
  c marketing.wa_connections;
  v_mr NUMERIC := nullif(btrim(coalesce(d->>'marketing_rate', '')), '')::numeric;
  v_ur NUMERIC := nullif(btrim(coalesce(d->>'utility_rate', '')), '')::numeric;
BEGIN
  PERFORM marketing.wa_admin(p_tenant);
  IF v_mode NOT IN ('test', 'live') THEN RAISE EXCEPTION 'Choose test or live'; END IF;
  IF nullif(d->>'phone_number_id', '') !~ '^[0-9]{5,30}$' THEN RAISE EXCEPTION 'The Phone Number ID is the long number from Meta, digits only'; END IF;
  IF nullif(d->>'waba_id', '') !~ '^[0-9]{5,30}$' THEN RAISE EXCEPTION 'The WhatsApp Business Account ID is digits only'; END IF;
  IF nullif(d->>'country_code', '') !~ '^[1-9][0-9]{0,3}$' THEN RAISE EXCEPTION 'The country calling code is 1 to 4 digits, like 44 or 92'; END IF;
  IF coalesce(upper(d->>'currency'), 'USD') !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Use a three letter currency code, like USD'; END IF;
  IF v_mr < 0 OR v_ur < 0 THEN RAISE EXCEPTION 'Rates can’t be negative'; END IF;
  IF length(p_token) > 1000 OR length(p_app_secret) > 200 THEN RAISE EXCEPTION 'That key is too long'; END IF;

  INSERT INTO marketing.wa_connections (tenant_id, mode, phone_number_id, waba_id, display_phone, country_code, currency, marketing_rate, utility_rate, updated_by, updated_at)
  VALUES (p_tenant, v_mode, nullif(d->>'phone_number_id', ''), nullif(d->>'waba_id', ''), left(nullif(btrim(d->>'display_phone'), ''), 40),
    nullif(d->>'country_code', ''), coalesce(upper(d->>'currency'), 'USD'), v_mr, v_ur, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET mode = EXCLUDED.mode, phone_number_id = EXCLUDED.phone_number_id, waba_id = EXCLUDED.waba_id,
    display_phone = EXCLUDED.display_phone, country_code = EXCLUDED.country_code, currency = EXCLUDED.currency,
    marketing_rate = EXCLUDED.marketing_rate, utility_rate = EXCLUDED.utility_rate, updated_by = EXCLUDED.updated_by, updated_at = now()
  RETURNING * INTO c;

  IF p_token = '' AND c.token_secret_id IS NOT NULL THEN
    UPDATE marketing.wa_connections SET token_secret_id = NULL WHERE tenant_id = p_tenant;
    DELETE FROM vault.secrets WHERE id = c.token_secret_id;
  ELSIF coalesce(p_token, '') <> '' THEN
    IF c.token_secret_id IS NOT NULL THEN PERFORM vault.update_secret(c.token_secret_id, p_token);
    ELSE UPDATE marketing.wa_connections SET token_secret_id = vault.create_secret(p_token, 'wa_token_' || p_tenant, 'WhatsApp campaigns access token') WHERE tenant_id = p_tenant;
    END IF;
  END IF;
  IF p_app_secret = '' AND c.app_secret_id IS NOT NULL THEN
    UPDATE marketing.wa_connections SET app_secret_id = NULL WHERE tenant_id = p_tenant;
    DELETE FROM vault.secrets WHERE id = c.app_secret_id;
  ELSIF coalesce(p_app_secret, '') <> '' THEN
    IF c.app_secret_id IS NOT NULL THEN PERFORM vault.update_secret(c.app_secret_id, p_app_secret);
    ELSE UPDATE marketing.wa_connections SET app_secret_id = vault.create_secret(p_app_secret, 'wa_app_secret_' || p_tenant, 'WhatsApp campaigns app secret') WHERE tenant_id = p_tenant;
    END IF;
  END IF;

  SELECT * INTO c FROM marketing.wa_connections WHERE tenant_id = p_tenant;
  IF c.mode = 'live' AND (c.phone_number_id IS NULL OR c.waba_id IS NULL OR c.token_secret_id IS NULL OR c.app_secret_id IS NULL) THEN
    RAISE EXCEPTION 'To send real messages, fill in the Phone Number ID, Business Account ID, access token and app secret';
  END IF;
  RETURN jsonb_build_object('mode', c.mode);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_save_template(p_tenant UUID, p_id UUID, p_name TEXT, p_language TEXT, p_category TEXT, p_body TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id UUID; errs TEXT[] := marketing.wa_template_errors(p_body);
BEGIN
  PERFORM marketing.wa_editor(p_tenant);
  IF coalesce(btrim(p_name), '') !~ '^[a-z0-9_]+$' OR char_length(btrim(p_name)) > 512 THEN RAISE EXCEPTION 'Use the template name exactly as in WhatsApp Manager: lowercase letters, numbers and underscores'; END IF;
  IF coalesce(btrim(p_language), '') !~ '^[a-z]{2,3}(_[A-Z]{2})?$' THEN RAISE EXCEPTION 'Use the language code from WhatsApp Manager, like en or en_US'; END IF;
  IF p_category NOT IN ('marketing', 'utility') THEN RAISE EXCEPTION 'Choose marketing or utility'; END IF;
  IF char_length(btrim(coalesce(p_body, ''))) NOT BETWEEN 1 AND 1024 THEN RAISE EXCEPTION 'The message text needs 1 to 1024 characters'; END IF;
  IF array_length(errs, 1) > 0 THEN RAISE EXCEPTION '%', errs[1]; END IF;
  IF p_id IS NULL THEN
    INSERT INTO marketing.wa_templates (tenant_id, name, language, category, body, created_by)
    VALUES (p_tenant, btrim(p_name), btrim(p_language), p_category, btrim(p_body), auth.uid()) RETURNING id INTO v_id;
  ELSE
    IF EXISTS (SELECT 1 FROM marketing.wa_campaigns WHERE template_id = p_id AND status <> 'draft') THEN
      RAISE EXCEPTION 'This template has been sent, so it can’t be changed. Add a new one instead.';
    END IF;
    UPDATE marketing.wa_templates SET name = btrim(p_name), language = btrim(p_language), category = p_category, body = btrim(p_body)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id, 'risks', to_jsonb(marketing.wa_reclass_risks(p_category, p_body)));
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'A template with this name and language is already saved';
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_delete_template(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM marketing.wa_editor(p_tenant);
  IF EXISTS (SELECT 1 FROM marketing.wa_campaigns WHERE template_id = p_id) THEN RAISE EXCEPTION 'A campaign uses this template, so it can’t be removed'; END IF;
  DELETE FROM marketing.wa_templates WHERE id = p_id AND tenant_id = p_tenant;
END;
$$;

-- Consent for one number. Turning an opt-out back on needs an owner or admin and is recorded as such.
CREATE OR REPLACE FUNCTION marketing.wa_set_consent(p_tenant UUID, p_phone TEXT, p_status TEXT, p_name TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_phone TEXT := marketing.wa_phone(p_phone, marketing.wa_cc(p_tenant)); old TEXT; v_role TEXT := marketing.wa_member(p_tenant);
BEGIN
  IF v_role = 'viewer' THEN RAISE EXCEPTION 'Your role can only view this company'; END IF;
  IF v_phone IS NULL THEN RAISE EXCEPTION 'That phone number isn’t valid. Include the country code, like +44 7700 900123.'; END IF;
  IF p_status NOT IN ('opted_in', 'opted_out') THEN RAISE EXCEPTION 'Choose opted in or opted out'; END IF;
  SELECT status INTO old FROM marketing.wa_consents WHERE tenant_id = p_tenant AND phone = v_phone;
  IF old = 'opted_out' AND p_status = 'opted_in' AND v_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'This number opted out. Only an owner or admin can record that they agreed again.';
  END IF;
  INSERT INTO marketing.wa_consents (tenant_id, phone, name, status, source, changed_at, changed_by)
  VALUES (p_tenant, v_phone, left(nullif(btrim(p_name), ''), 200), p_status, CASE WHEN old = 'opted_out' AND p_status = 'opted_in' THEN 'manual-reconfirmed' ELSE 'manual' END, now(), auth.uid())
  ON CONFLICT (tenant_id, phone) DO UPDATE SET status = EXCLUDED.status, source = EXCLUDED.source, changed_at = now(), changed_by = auth.uid(),
    name = coalesce(EXCLUDED.name, marketing.wa_consents.name);
  RETURN jsonb_build_object('phone', v_phone, 'status', p_status);
END;
$$;

-- Import: [{phone, name, consent: true/false}]. Never undoes an opt-out; only grants consent to numbers
-- with no answer yet.
CREATE OR REPLACE FUNCTION marketing.wa_import_consents(p_tenant UUID, p_rows JSONB, p_source TEXT DEFAULT 'import')
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r JSONB; v_phone TEXT; old TEXT; yes BOOLEAN; i INT := 0;
  created INT := 0; updated INT := 0; invalid INT := 0; kept INT := 0; bad JSONB := '[]'::jsonb;
  v_source TEXT := left(coalesce(nullif(btrim(p_source), ''), 'import'), 40);
BEGIN
  PERFORM marketing.wa_editor(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) > 10000 THEN RAISE EXCEPTION 'Send up to 10,000 rows at a time'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    i := i + 1;
    v_phone := marketing.wa_phone(r->>'phone', marketing.wa_cc(p_tenant));
    IF v_phone IS NULL THEN
      invalid := invalid + 1;
      IF jsonb_array_length(bad) < 20 THEN bad := bad || jsonb_build_object('row', i, 'value', left(r->>'phone', 40)); END IF;
      CONTINUE;
    END IF;
    yes := lower(btrim(coalesce(r->>'consent', ''))) IN ('yes', 'y', 'true', '1', 'opted_in');
    SELECT status INTO old FROM marketing.wa_consents WHERE tenant_id = p_tenant AND phone = v_phone;
    IF NOT FOUND THEN
      INSERT INTO marketing.wa_consents (tenant_id, phone, name, status, source, changed_by)
      VALUES (p_tenant, v_phone, left(nullif(btrim(r->>'name'), ''), 200), CASE WHEN yes THEN 'opted_in' ELSE 'unknown' END, v_source, auth.uid())
      ON CONFLICT DO NOTHING;
      created := created + 1;
    ELSE
      IF old = 'opted_out' AND yes THEN kept := kept + 1; END IF;
      UPDATE marketing.wa_consents SET name = coalesce(left(nullif(btrim(r->>'name'), ''), 200), name),
        status = CASE WHEN yes AND status = 'unknown' THEN 'opted_in' ELSE status END,
        source = CASE WHEN yes AND status = 'unknown' THEN v_source ELSE source END,
        changed_at = CASE WHEN yes AND status = 'unknown' THEN now() ELSE changed_at END
      WHERE tenant_id = p_tenant AND phone = v_phone;
      updated := updated + 1;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('created', created, 'updated', updated, 'invalid', invalid, 'invalid_rows', bad, 'opt_outs_kept', kept);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_list_consents(p_tenant UUID, p_status TEXT DEFAULT NULL, p_search TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM marketing.wa_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(to_jsonb(x) - 'tenant_id' - 'changed_by' ORDER BY x.changed_at DESC) FROM (
    SELECT * FROM marketing.wa_consents k WHERE k.tenant_id = p_tenant AND (p_status IS NULL OR k.status = p_status)
      AND (coalesce(p_search, '') = '' OR (regexp_replace(p_search, '[^0-9]', '', 'g') <> '' AND k.phone LIKE '%' || regexp_replace(p_search, '[^0-9]', '', 'g') || '%') OR k.name ILIKE '%' || p_search || '%')
    ORDER BY k.changed_at DESC LIMIT 500) x), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_audience(p_tenant UUID, p_tag UUID DEFAULT NULL, p_list UUID DEFAULT NULL, p_category TEXT DEFAULT 'marketing')
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n_all INT; n_in INT; c marketing.wa_connections; rate NUMERIC;
BEGIN
  PERFORM marketing.wa_member(p_tenant);
  SELECT count(*), count(*) FILTER (WHERE opted_in) INTO n_all, n_in FROM marketing.wa_audience_rows(p_tenant, p_tag, p_list);
  SELECT * INTO c FROM marketing.wa_connections WHERE tenant_id = p_tenant;
  rate := CASE WHEN p_category = 'utility' THEN c.utility_rate ELSE c.marketing_rate END;
  RETURN jsonb_build_object('with_phone', n_all, 'opted_in', n_in, 'not_opted_in', n_all - n_in,
    'rate', rate, 'currency', coalesce(c.currency, 'USD'), 'estimate', CASE WHEN rate IS NULL THEN NULL ELSE round(rate * n_in, 2) END);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_create_campaign(p_tenant UUID, p_name TEXT, p_template UUID, p_tag UUID DEFAULT NULL, p_list UUID DEFAULT NULL, p_values TEXT[] DEFAULT '{}')
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE t marketing.wa_templates; v_id UUID;
BEGIN
  PERFORM marketing.wa_editor(p_tenant);
  SELECT * INTO t FROM marketing.wa_templates WHERE id = p_template AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a template'; END IF;
  IF char_length(btrim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Give the campaign a name'; END IF;
  IF (p_tag IS NULL) = (p_list IS NULL) THEN RAISE EXCEPTION 'Choose one CRM tag or one list as the audience'; END IF;
  IF p_tag IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.tags WHERE id = p_tag AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_list IS NOT NULL AND NOT EXISTS (SELECT 1 FROM marketing.lists WHERE id = p_list AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF coalesce(array_length(p_values, 1), 0) <> marketing.wa_variable_count(t.body)
     OR EXISTS (SELECT 1 FROM unnest(p_values) v WHERE btrim(coalesce(v, '')) = '' OR length(v) > 500) THEN
    RAISE EXCEPTION 'Fill in every template variable';
  END IF;
  INSERT INTO marketing.wa_campaigns (tenant_id, name, template_id, tag_id, list_id, variable_values, created_by)
  VALUES (p_tenant, btrim(p_name), p_template, p_tag, p_list, coalesce(p_values, '{}'), auth.uid()) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_delete_campaign(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM marketing.wa_editor(p_tenant);
  DELETE FROM marketing.wa_campaigns WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a draft campaign can be removed'; END IF;
END;
$$;

-- Queues one message per opted-in phone. Only one call can win the draft -> sending change.
CREATE OR REPLACE FUNCTION marketing.wa_launch_campaign(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k marketing.wa_campaigns; n INT; v_mode TEXT;
BEGIN
  PERFORM marketing.wa_editor(p_tenant);
  v_mode := coalesce((SELECT mode FROM marketing.wa_connections WHERE tenant_id = p_tenant), 'test');
  UPDATE marketing.wa_campaigns SET status = 'sending', launched_at = now(), mode = v_mode
  WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft' RETURNING * INTO k;
  IF NOT FOUND THEN RAISE EXCEPTION 'This campaign has already been launched'; END IF;
  INSERT INTO marketing.wa_messages (tenant_id, campaign_id, phone, name, contact_id)
  SELECT p_tenant, k.id, a.phone, a.name, a.contact_id FROM marketing.wa_audience_rows(p_tenant, k.tag_id, k.list_id) a WHERE a.opted_in;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'No opted-in numbers match this audience'; END IF;
  RETURN jsonb_build_object('queued', n, 'mode', v_mode);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_campaign(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k marketing.wa_campaigns; t marketing.wa_templates; c marketing.wa_connections; n_in INT; rate NUMERIC;
BEGIN
  PERFORM marketing.wa_member(p_tenant);
  SELECT * INTO k FROM marketing.wa_campaigns WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO t FROM marketing.wa_templates WHERE id = k.template_id;
  SELECT * INTO c FROM marketing.wa_connections WHERE tenant_id = p_tenant;
  rate := CASE WHEN t.category = 'utility' THEN c.utility_rate ELSE c.marketing_rate END;
  IF k.status = 'draft' THEN
    SELECT count(*) FILTER (WHERE opted_in) INTO n_in FROM marketing.wa_audience_rows(p_tenant, k.tag_id, k.list_id);
  ELSE
    SELECT count(*) FILTER (WHERE status NOT IN ('skipped')) INTO n_in FROM marketing.wa_messages WHERE campaign_id = k.id;
  END IF;
  RETURN jsonb_build_object(
    'campaign', to_jsonb(k) - 'tenant_id',
    'template', jsonb_build_object('id', t.id, 'name', t.name, 'language', t.language, 'category', t.category, 'body', t.body,
      'risks', to_jsonb(marketing.wa_reclass_risks(t.category, t.body))),
    'audience', CASE WHEN k.tag_id IS NOT NULL THEN 'Tag: ' || coalesce((SELECT name FROM crm.tags WHERE id = k.tag_id), 'removed')
      ELSE 'List: ' || coalesce((SELECT name FROM marketing.lists WHERE id = k.list_id), 'removed') END,
    'recipients', n_in, 'rate', rate, 'currency', coalesce(c.currency, 'USD'),
    'estimate', CASE WHEN rate IS NULL THEN NULL ELSE round(rate * n_in, 2) END,
    'connection_mode', coalesce(c.mode, 'test'),
    'counts', (SELECT jsonb_build_object('queued', count(*) FILTER (WHERE status IN ('queued', 'sending')),
      'sent', count(*) FILTER (WHERE status IN ('sent', 'delivered', 'read')), 'delivered', count(*) FILTER (WHERE status IN ('delivered', 'read')),
      'read', count(*) FILTER (WHERE status = 'read'), 'failed', count(*) FILTER (WHERE status = 'failed'), 'skipped', count(*) FILTER (WHERE status = 'skipped'))
      FROM marketing.wa_messages WHERE campaign_id = k.id),
    'revenue', coalesce((SELECT jsonb_agg(jsonb_build_object('currency', currency, 'amount', amount, 'sales', sales)) FROM (
      SELECT a.currency, sum(a.amount) AS amount, count(*) AS sales FROM marketing.wa_attributed(p_tenant) a WHERE a.campaign_id = k.id GROUP BY a.currency) r), '[]'::jsonb),
    'sales', coalesce((SELECT jsonb_agg(to_jsonb(a) - 'campaign_id' ORDER BY a.occurred_at DESC) FROM (
      SELECT * FROM marketing.wa_attributed(p_tenant) a WHERE a.campaign_id = k.id ORDER BY a.occurred_at DESC LIMIT 100) a), '[]'::jsonb),
    'messages', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'phone', m.phone, 'name', m.name, 'status', m.status, 'attempts', m.attempts,
      'error', m.error, 'simulated', m.simulated, 'sent_at', m.sent_at, 'delivered_at', m.delivered_at, 'read_at', m.read_at, 'next_attempt_at', m.next_attempt_at) ORDER BY m.created_at, m.phone)
      FROM (SELECT * FROM marketing.wa_messages WHERE campaign_id = k.id ORDER BY created_at, phone LIMIT 300) m), '[]'::jsonb));
END;
$$;

-- Lets a signed-in member's open campaign page ask our server to work the queue
CREATE OR REPLACE FUNCTION marketing.wa_can_send(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM marketing.wa_member(p_tenant);
  RETURN EXISTS (SELECT 1 FROM marketing.wa_messages WHERE tenant_id = p_tenant AND status IN ('queued', 'sending'));
END;
$$;

-- =====================================================================================================
-- Server only (needs the server key): the send queue and Meta's webhook
-- =====================================================================================================

-- Claims up to p_limit due messages (all companies, or one), re-checking consent just before sending.
-- Returns what the server needs to send each one, including the company's access token from Vault.
CREATE OR REPLACE FUNCTION marketing.wa_srv_claim(p_key TEXT, p_tenant UUID DEFAULT NULL, p_limit INT DEFAULT 20)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE ids UUID[];
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  -- A message stuck in sending means a run stopped mid-send. It may have gone out, so never resend it.
  UPDATE marketing.wa_messages SET status = 'failed', locked_at = NULL, error = 'Sending stopped part way; not retried to avoid a duplicate'
  WHERE status = 'sending' AND locked_at < now() - interval '5 minutes' AND (p_tenant IS NULL OR tenant_id = p_tenant);

  WITH due AS (
    SELECT id FROM marketing.wa_messages
    WHERE status = 'queued' AND next_attempt_at <= now() AND (p_tenant IS NULL OR tenant_id = p_tenant)
    ORDER BY created_at LIMIT least(greatest(coalesce(p_limit, 20), 1), 50)
    FOR UPDATE SKIP LOCKED
  ), claimed AS (
    UPDATE marketing.wa_messages m SET status = 'sending', locked_at = now(), attempts = m.attempts + 1
    FROM due WHERE m.id = due.id RETURNING m.id
  )
  SELECT array_agg(id) INTO ids FROM claimed;
  IF ids IS NULL THEN RETURN '[]'::jsonb; END IF;

  -- Consent is read again here because someone can opt out after the campaign is queued
  UPDATE marketing.wa_messages m SET status = 'skipped', locked_at = NULL, error = 'No longer opted in'
  WHERE m.id = ANY (ids) AND NOT EXISTS (SELECT 1 FROM marketing.wa_consents k WHERE k.tenant_id = m.tenant_id AND k.phone = m.phone AND k.status = 'opted_in');

  PERFORM marketing.wa_finish_campaigns();

  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
      'id', m.id, 'tenant_id', m.tenant_id, 'to', m.phone, 'template', t.name, 'language', t.language,
      'parameters', (SELECT coalesce(jsonb_agg(replace(v, '{name}', coalesce(nullif(split_part(btrim(coalesce(m.name, '')), ' ', 1), ''), 'there')) ORDER BY o), '[]'::jsonb)
                     FROM unnest(k.variable_values) WITH ORDINALITY AS u(v, o)),
      'mode', coalesce(k.mode, 'test'), 'phone_number_id', c.phone_number_id,
      'token', CASE WHEN k.mode = 'live' THEN (SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = c.token_secret_id) END))
    FROM marketing.wa_messages m
    JOIN marketing.wa_campaigns k ON k.id = m.campaign_id
    JOIN marketing.wa_templates t ON t.id = k.template_id
    LEFT JOIN marketing.wa_connections c ON c.tenant_id = m.tenant_id
    WHERE m.id = ANY (ids) AND m.status = 'sending'), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.wa_finish_campaigns()
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  UPDATE marketing.wa_campaigns k SET status = 'sent', finished_at = now()
  WHERE k.status = 'sending' AND NOT EXISTS (SELECT 1 FROM marketing.wa_messages m WHERE m.campaign_id = k.id AND m.status IN ('queued', 'sending'));
$$;

-- What happened to one claimed message. Retries up to 3 attempts with growing waits (30s, 60s).
CREATE OR REPLACE FUNCTION marketing.wa_srv_result(p_key TEXT, p_id UUID, p_wamid TEXT, p_simulated BOOLEAN, p_error TEXT DEFAULT NULL, p_retryable BOOLEAN DEFAULT false)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE m marketing.wa_messages; v_status TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO m FROM marketing.wa_messages WHERE id = p_id AND status = 'sending' FOR UPDATE;
  IF NOT FOUND THEN RETURN 'ignored'; END IF;
  IF p_error IS NULL AND coalesce(p_wamid, '') <> '' THEN
    v_status := CASE WHEN p_simulated THEN 'delivered' ELSE 'sent' END;
    UPDATE marketing.wa_messages SET status = v_status, provider_message_id = left(p_wamid, 200), simulated = coalesce(p_simulated, false),
      sent_at = now(), delivered_at = CASE WHEN p_simulated THEN now() END, locked_at = NULL, error = NULL
    WHERE id = p_id;
  ELSE
    v_status := CASE WHEN p_retryable AND m.attempts < 3 THEN 'queued' ELSE 'failed' END;
    UPDATE marketing.wa_messages SET status = v_status, locked_at = NULL, error = left(coalesce(p_error, 'WhatsApp gave no message id'), 500),
      next_attempt_at = now() + interval '30 seconds' * power(2, greatest(m.attempts - 1, 0))
    WHERE id = p_id;
  END IF;
  PERFORM marketing.wa_finish_campaigns();
  RETURN v_status;
END;
$$;

-- For the webhook route: the app secret to check Meta's signature, and the verify token
CREATE OR REPLACE FUNCTION marketing.wa_srv_webhook_context(p_key TEXT, p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c marketing.wa_connections;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO c FROM marketing.wa_connections WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('verify_token', c.verify_token, 'phone_number_id', c.phone_number_id,
    'app_secret', (SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = c.app_secret_id));
END;
$$;

-- A webhook payload the route has already verified. Status updates only move forwards; STOP replies opt out.
CREATE OR REPLACE FUNCTION marketing.wa_srv_webhook(p_key TEXT, p_tenant UUID, p_payload JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_pnid TEXT; ch JSONB; st JSONB; msg JSONB; v_phone TEXT; err JSONB; n_status INT := 0; n_stop INT := 0; n INT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT phone_number_id INTO v_pnid FROM marketing.wa_connections WHERE tenant_id = p_tenant;
  IF v_pnid IS NULL OR jsonb_typeof(p_payload->'entry') IS DISTINCT FROM 'array' THEN RETURN jsonb_build_object('statuses', 0, 'opt_outs', 0); END IF;

  FOR ch IN SELECT c->'value' FROM jsonb_array_elements(p_payload->'entry') e, jsonb_array_elements(CASE WHEN jsonb_typeof(e->'changes') = 'array' THEN e->'changes' ELSE '[]'::jsonb END) c LOOP
    CONTINUE WHEN ch->'metadata'->>'phone_number_id' IS DISTINCT FROM v_pnid;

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
$$;

-- pg_cron: when anything is due, ask our server to send a batch
CREATE OR REPLACE FUNCTION marketing.wa_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM marketing.wa_messages WHERE (status = 'queued' AND next_attempt_at <= now()) OR (status = 'sending' AND locked_at < now() - interval '5 minutes')
  ) THEN RETURN false; END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/whatsapp/send',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'marketing-whatsapp') THEN PERFORM cron.unschedule('marketing-whatsapp'); END IF;
  PERFORM cron.schedule('marketing-whatsapp', '* * * * *', 'SELECT marketing.wa_kick()');
END $$;

-- =====================================================================================================
-- Grants
-- =====================================================================================================
REVOKE ALL ON FUNCTION marketing.wa_phone(TEXT, TEXT), marketing.wa_is_stop(TEXT), marketing.wa_variable_count(TEXT),
  marketing.wa_template_errors(TEXT), marketing.wa_reclass_risks(TEXT, TEXT),
  marketing.wa_member(UUID), marketing.wa_editor(UUID), marketing.wa_admin(UUID), marketing.wa_cc(UUID),
  marketing.wa_audience_rows(UUID, UUID, UUID), marketing.wa_attributed(UUID), marketing.wa_finish_campaigns(), marketing.wa_kick(),
  marketing.wa_connections_secret_cleanup(),
  marketing.wa_check_template(UUID, TEXT, TEXT), marketing.wa_overview(UUID), marketing.wa_save_connection(UUID, JSONB, TEXT, TEXT),
  marketing.wa_save_template(UUID, UUID, TEXT, TEXT, TEXT, TEXT), marketing.wa_delete_template(UUID, UUID),
  marketing.wa_set_consent(UUID, TEXT, TEXT, TEXT), marketing.wa_import_consents(UUID, JSONB, TEXT), marketing.wa_list_consents(UUID, TEXT, TEXT),
  marketing.wa_audience(UUID, UUID, UUID, TEXT), marketing.wa_create_campaign(UUID, TEXT, UUID, UUID, UUID, TEXT[]),
  marketing.wa_delete_campaign(UUID, UUID), marketing.wa_launch_campaign(UUID, UUID), marketing.wa_campaign(UUID, UUID), marketing.wa_can_send(UUID),
  marketing.wa_srv_claim(TEXT, UUID, INT), marketing.wa_srv_result(TEXT, UUID, TEXT, BOOLEAN, TEXT, BOOLEAN),
  marketing.wa_srv_webhook_context(TEXT, UUID), marketing.wa_srv_webhook(TEXT, UUID, JSONB)
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION marketing.wa_check_template(UUID, TEXT, TEXT), marketing.wa_overview(UUID), marketing.wa_save_connection(UUID, JSONB, TEXT, TEXT),
  marketing.wa_save_template(UUID, UUID, TEXT, TEXT, TEXT, TEXT), marketing.wa_delete_template(UUID, UUID),
  marketing.wa_set_consent(UUID, TEXT, TEXT, TEXT), marketing.wa_import_consents(UUID, JSONB, TEXT), marketing.wa_list_consents(UUID, TEXT, TEXT),
  marketing.wa_audience(UUID, UUID, UUID, TEXT), marketing.wa_create_campaign(UUID, TEXT, UUID, UUID, UUID, TEXT[]),
  marketing.wa_delete_campaign(UUID, UUID), marketing.wa_launch_campaign(UUID, UUID), marketing.wa_campaign(UUID, UUID), marketing.wa_can_send(UUID)
  TO authenticated;
-- The server functions check the server key themselves; our API routes call them with the anon key.
GRANT EXECUTE ON FUNCTION marketing.wa_srv_claim(TEXT, UUID, INT), marketing.wa_srv_result(TEXT, UUID, TEXT, BOOLEAN, TEXT, BOOLEAN),
  marketing.wa_srv_webhook_context(TEXT, UUID), marketing.wa_srv_webhook(TEXT, UUID, JSONB)
  TO anon, service_role;

NOTIFY pgrst, 'reload schema';

-- Live fix applied as 139a_whatsapp_template_name_fix: regex repetition is capped at 255, so the name check
-- uses '+' with a separate length limit (already reflected above).
-- 139b_whatsapp_consent_search_fix: a name-only search no longer matches every phone (reflected above).
