-- Run after supabase-migration-062a.
-- Engagement: email campaigns, landing pages and attribution (Marketing); the customer and supplier
-- portal; and the mobile app's offline sync and push notifications.
--
-- Builds on the marketing tables that are already in the database (settings, consents, campaigns,
-- sends, clicks) and only adds to them.
--
-- Email
-- * Sent from the database the same way as payment reminders (migration 062): pg_cron and pg_net
--   through Resend, with the key and sender address in Vault ('resend_api_key',
--   'reminder_email_from'). accounting.email_connected() says whether email is ready.
-- * Its own queue (marketing.sends) and cron jobs: 'marketing-campaigns' (every minute) turns due
--   campaigns into one queued email per person; 'marketing-send' (every 2 minutes) sends the queue in
--   batches of up to 100 through Resend's batch endpoint, within each company's daily limit.
-- * The suppression list (marketing.consents with status unsubscribed or bounced) is checked when a
--   campaign is queued and again just before each email goes out. Every marketing email carries an
--   unsubscribe link, a one-click List-Unsubscribe header and the company's postal address.
-- * Demo companies never send. Opens come from a pixel and clicks from /api/m/<token>; Resend's
--   bounce and complaint webhooks arrive at /api/m/events, signed with the Vault secret
--   'resend_webhook_secret'.
--
-- Portal
-- * Customers and suppliers sign in with a one-time link by email. Only a hash of each link and
--   session is stored. Links expire after 15 minutes and work once. The session token lives in an
--   httpOnly cookie set by a Next API route, which calls the portal_* functions below. Every portal
--   function finds the person from their session and only ever reads that person's own records.
-- * Staff can open a read-only "view as customer" preview without any email.
--
-- Mobile
-- * Offline clock-ins and field service updates are replayed with a client-made id, so a retry
--   never counts twice (marketing.offline_ops).
-- * Web Push: the VAPID public key is in marketing.push_public_key(); the private key is in Vault as
--   'vapid_private_key' with 'push_dispatch_secret'. App alerts (crm.notifications) are queued for
--   people who turned notifications on; 'marketing-push' asks /api/push/dispatch to deliver them.
--   Push stays off for a company until an owner or admin switches it on.

-- ================================================================ Additions to existing tables

ALTER TABLE marketing.campaigns
  ADD COLUMN audience JSONB NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(audience) = 'object'),
  ADD COLUMN utm_campaign TEXT CHECK (utm_campaign IS NULL OR utm_campaign ~ '^[a-z0-9][a-z0-9_.-]{0,99}$'),
  ADD COLUMN cost NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (cost >= 0 AND cost <= 100000000),
  ADD COLUMN test_sent_at TIMESTAMPTZ;

ALTER TABLE marketing.sends
  ADD COLUMN request_id BIGINT,
  ADD COLUMN batch_index INT,
  ADD COLUMN complained_at TIMESTAMPTZ;
CREATE INDEX idx_marketing_sends_sending ON marketing.sends (request_id) WHERE status = 'sending';

-- Sign-in emails hold a one-time link until they are sent, so staff never read them
CREATE POLICY hide_sign_in_emails ON marketing.sends AS RESTRICTIVE FOR SELECT TO authenticated USING (kind <> 'transactional');

ALTER TABLE marketing.settings ADD COLUMN push_enabled BOOLEAN NOT NULL DEFAULT false;

-- ================================================================ New tables

CREATE TABLE marketing.landing_pages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  slug TEXT NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9][a-z0-9-]{1,58}[a-z0-9]$'),
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 150),
  description TEXT CHECK (length(description) <= 300),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'published')),
  blocks JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(blocks) = 'array' AND jsonb_array_length(blocks) <= 30),
  thanks TEXT CHECK (length(thanks) <= 500),
  utm_campaign TEXT CHECK (utm_campaign IS NULL OR utm_campaign ~ '^[a-z0-9][a-z0-9_.-]{0,99}$'),
  views INT NOT NULL DEFAULT 0,
  leads INT NOT NULL DEFAULT 0,
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  published_at TIMESTAMPTZ
);
CREATE INDEX idx_marketing_pages_tenant ON marketing.landing_pages (tenant_id, created_at DESC);
CREATE INDEX idx_marketing_pages_created_by ON marketing.landing_pages (created_by);

-- Every way a person reached the company: a landing page visit, a form, a click in an email
CREATE TABLE marketing.touches (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('visit', 'form', 'email_click')),
  visitor_id TEXT CHECK (visitor_id IS NULL OR visitor_id ~ '^[0-9a-f-]{16,40}$'),
  email TEXT CHECK (email IS NULL OR length(email) <= 254),
  lead_id UUID REFERENCES crm.leads(id) ON DELETE SET NULL,
  contact_id UUID REFERENCES crm.contacts(id) ON DELETE SET NULL,
  utm_source TEXT CHECK (length(utm_source) <= 100),
  utm_medium TEXT CHECK (length(utm_medium) <= 100),
  utm_campaign TEXT CHECK (length(utm_campaign) <= 100),
  utm_content TEXT CHECK (length(utm_content) <= 100),
  utm_term TEXT CHECK (length(utm_term) <= 100),
  referrer TEXT CHECK (length(referrer) <= 300),
  landing_page_id UUID REFERENCES marketing.landing_pages(id) ON DELETE SET NULL,
  campaign_id UUID REFERENCES marketing.campaigns(id) ON DELETE SET NULL,
  at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_marketing_touches_email ON marketing.touches (tenant_id, email);
CREATE INDEX idx_marketing_touches_visitor ON marketing.touches (tenant_id, visitor_id) WHERE visitor_id IS NOT NULL;
CREATE INDEX idx_marketing_touches_lead ON marketing.touches (lead_id);
CREATE INDEX idx_marketing_touches_contact ON marketing.touches (contact_id);
CREATE INDEX idx_marketing_touches_page ON marketing.touches (landing_page_id, at);
CREATE INDEX idx_marketing_touches_campaign ON marketing.touches (campaign_id);

-- Money spent on a campaign outside the app (ads, printing), for the ROI report
CREATE TABLE marketing.spend (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  utm_campaign TEXT NOT NULL CHECK (utm_campaign ~ '^[a-z0-9][a-z0-9_.-]{0,99}$'),
  amount NUMERIC(12, 2) NOT NULL CHECK (amount > 0 AND amount <= 100000000),
  spent_on DATE NOT NULL,
  note TEXT CHECK (length(note) <= 200),
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_marketing_spend_tenant ON marketing.spend (tenant_id, spent_on);
CREATE INDEX idx_marketing_spend_created_by ON marketing.spend (created_by);

CREATE TABLE marketing.portal_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  key TEXT NOT NULL UNIQUE DEFAULT marketing.new_token(6),
  enabled BOOLEAN NOT NULL DEFAULT true,
  welcome TEXT CHECK (length(welcome) <= 500),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE marketing.portal_users (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('customer', 'supplier')),
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE CASCADE,
  contact_id UUID REFERENCES crm.contacts(id) ON DELETE CASCADE,
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  email TEXT NOT NULL CHECK (marketing.norm_email(email) = email),
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'disabled')),
  invited_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  invited_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  invite_sent_at TIMESTAMPTZ,
  last_login_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, email),
  CHECK ((kind = 'supplier' AND vendor_id IS NOT NULL AND customer_id IS NULL)
      OR (kind = 'customer' AND vendor_id IS NULL AND (customer_id IS NOT NULL OR contact_id IS NOT NULL)))
);
CREATE INDEX idx_marketing_portal_users_customer ON marketing.portal_users (customer_id);
CREATE INDEX idx_marketing_portal_users_contact ON marketing.portal_users (contact_id);
CREATE INDEX idx_marketing_portal_users_vendor ON marketing.portal_users (vendor_id);
CREATE INDEX idx_marketing_portal_users_invited_by ON marketing.portal_users (invited_by);

-- One-time sign-in links. Only the SHA-256 of the link's token is kept.
CREATE TABLE marketing.portal_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES marketing.portal_users(id) ON DELETE CASCADE,
  token_hash TEXT NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  preview BOOLEAN NOT NULL DEFAULT false,
  expires_at TIMESTAMPTZ NOT NULL,
  used_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_marketing_portal_tokens_user ON marketing.portal_tokens (user_id, created_at);
CREATE INDEX idx_marketing_portal_tokens_tenant ON marketing.portal_tokens (tenant_id, created_at);
CREATE INDEX idx_marketing_portal_tokens_created_by ON marketing.portal_tokens (created_by);

CREATE TABLE marketing.portal_sessions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES marketing.portal_users(id) ON DELETE CASCADE,
  token_hash TEXT NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  preview BOOLEAN NOT NULL DEFAULT false,
  expires_at TIMESTAMPTZ NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  revoked_at TIMESTAMPTZ
);
CREATE INDEX idx_marketing_portal_sessions_user ON marketing.portal_sessions (user_id);
CREATE INDEX idx_marketing_portal_sessions_tenant ON marketing.portal_sessions (tenant_id);

CREATE TABLE marketing.push_subscriptions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  endpoint TEXT NOT NULL UNIQUE CHECK (endpoint ~ '^https://[^\s]+$' AND length(endpoint) <= 1000),
  p256dh TEXT NOT NULL CHECK (p256dh ~ '^[A-Za-z0-9_-]{80,100}$'),
  auth TEXT NOT NULL CHECK (auth ~ '^[A-Za-z0-9_-]{16,32}$'),
  user_agent TEXT CHECK (length(user_agent) <= 300),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_ok_at TIMESTAMPTZ
);
CREATE INDEX idx_marketing_push_subs_user ON marketing.push_subscriptions (user_id, tenant_id);
CREATE INDEX idx_marketing_push_subs_tenant ON marketing.push_subscriptions (tenant_id);

CREATE TABLE marketing.push_queue (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subscription_id UUID NOT NULL REFERENCES marketing.push_subscriptions(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(title) <= 200),
  body TEXT CHECK (length(body) <= 500),
  link TEXT CHECK (length(link) <= 500),
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'sent', 'failed')),
  attempts INT NOT NULL DEFAULT 0,
  error TEXT CHECK (length(error) <= 300),
  claimed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  sent_at TIMESTAMPTZ
);
CREATE INDEX idx_marketing_push_queue_status ON marketing.push_queue (status, created_at);
CREATE INDEX idx_marketing_push_queue_sub ON marketing.push_queue (subscription_id);
CREATE INDEX idx_marketing_push_queue_tenant ON marketing.push_queue (tenant_id);

-- Offline actions already applied, by the id the device made for them
CREATE TABLE marketing.offline_ops (
  id UUID PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('clock', 'job')),
  result JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_marketing_offline_ops_user ON marketing.offline_ops (user_id, created_at);
CREATE INDEX idx_marketing_offline_ops_tenant ON marketing.offline_ops (tenant_id);

ALTER TABLE marketing.landing_pages ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.touches ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.spend ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.portal_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.portal_users ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.portal_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.portal_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.push_subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.push_queue ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.offline_ops ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON marketing.landing_pages FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
CREATE POLICY tenant_rows ON marketing.touches FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
CREATE POLICY tenant_rows ON marketing.spend FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
CREATE POLICY tenant_rows ON marketing.portal_settings FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
CREATE POLICY tenant_rows ON marketing.portal_users FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
CREATE POLICY own_rows ON marketing.push_subscriptions FOR SELECT TO authenticated USING (user_id = (select auth.uid()));
CREATE POLICY own_rows ON marketing.offline_ops FOR SELECT TO authenticated USING (user_id = (select auth.uid()));
-- portal_tokens, portal_sessions and push_queue: no policies, functions only
REVOKE ALL ON marketing.landing_pages, marketing.touches, marketing.spend, marketing.portal_settings, marketing.portal_users,
  marketing.portal_tokens, marketing.portal_sessions, marketing.push_subscriptions, marketing.push_queue, marketing.offline_ops
  FROM anon, authenticated;
GRANT SELECT ON marketing.landing_pages, marketing.touches, marketing.spend, marketing.portal_settings, marketing.portal_users,
  marketing.push_subscriptions, marketing.offline_ops TO authenticated;

-- ================================================================ Helpers

CREATE FUNCTION marketing.sha(p_value TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT encode(extensions.digest(p_value, 'sha256'), 'hex') $$;

CREATE FUNCTION marketing.esc(p_value TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT replace(replace(replace(replace(replace(coalesce(p_value, ''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;'), '''', '&#39;');
$$;

CREATE FUNCTION marketing.try_json(p_value TEXT)
RETURNS JSONB LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
BEGIN
  RETURN p_value::jsonb;
EXCEPTION WHEN others THEN
  RETURN NULL;
END;
$$;

-- A campaign tag as it appears in links: lower case, letters, numbers, dashes
CREATE FUNCTION marketing.utm_key(p_value TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT nullif(left(trim(BOTH '-' FROM regexp_replace(lower(btrim(coalesce(p_value, ''))), '[^a-z0-9_.]+', '-', 'g')), 100), '');
$$;

CREATE FUNCTION marketing.utm_part(p_utm JSONB, p_key TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT nullif(left(lower(btrim(coalesce(p_utm->>p_key, ''))), 100), '');
$$;

CREATE FUNCTION marketing.suppressed(p_tenant UUID, p_email TEXT)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM marketing.consents c WHERE c.tenant_id = p_tenant AND c.channel = 'email'
    AND c.address = marketing.norm_email(p_email) AND c.status IN ('unsubscribed', 'bounced'));
$$;

CREATE FUNCTION marketing.company_name(p_tenant UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT regexp_replace(name, '\s*\(Demo\)$', '') FROM public.tenants WHERE id = p_tenant $$;

-- Blocks to email HTML and text. Links become {{link:N}} and are swapped for tracking links per person.
CREATE FUNCTION marketing.render_email(p_tenant UUID, p_subject TEXT, p_preheader TEXT, p_blocks JSONB,
  OUT html TEXT, OUT text_body TEXT, OUT links JSONB)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st marketing.settings;
  b JSONB;
  body TEXT := '';
  txt TEXT := '';
  para TEXT;
  n INT := 0;
  t TEXT;
  company TEXT := marketing.company_name(p_tenant);
  button TEXT;
  font TEXT := 'font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;';
BEGIN
  SELECT * INTO st FROM marketing.settings WHERE tenant_id = p_tenant;
  button := coalesce(st.button_color, '#5145e5');
  links := '[]'::jsonb;
  FOR b IN SELECT x FROM jsonb_array_elements(coalesce(p_blocks, '[]'::jsonb)) x LOOP
    -- Only these merge tags survive in what people type
    t := regexp_replace(coalesce(b->>'text', ''), '\{\{(?!(first_name|name|company)\}\})', '{&#8203;{', 'g');
    CASE b->>'type'
      WHEN 'heading' THEN
        body := body || '<h2 style="margin:0 0 12px;font-size:22px;line-height:1.3;color:#17171c;">' || marketing.esc(t) || '</h2>';
        txt := txt || upper(t) || E'\n\n';
      WHEN 'text' THEN
        FOR para IN SELECT p FROM regexp_split_to_table(t, '\n\s*\n') p WHERE btrim(p) <> '' LOOP
          body := body || '<p style="margin:0 0 16px;">' || replace(marketing.esc(btrim(para)), E'\n', '<br>') || '</p>';
          txt := txt || btrim(para) || E'\n\n';
        END LOOP;
      WHEN 'image' THEN
        IF b->>'link' IS NOT NULL AND marketing.is_web_link(b->>'link') THEN
          links := links || jsonb_build_array(jsonb_build_object('url', b->>'link', 'label', coalesce(nullif(b->>'alt', ''), 'Image')));
          body := body || '<p style="margin:0 0 16px;"><a href="{{link:' || n || '}}"><img src="' || marketing.esc(b->>'url') || '" alt="' || marketing.esc(b->>'alt')
            || '" width="536" style="display:block;width:100%;max-width:536px;height:auto;border:0;border-radius:8px;"></a></p>';
          txt := txt || coalesce(nullif(b->>'alt', ''), 'Image') || ': {{link:' || n || '}}' || E'\n\n';
          n := n + 1;
        ELSE
          body := body || '<p style="margin:0 0 16px;"><img src="' || marketing.esc(b->>'url') || '" alt="' || marketing.esc(b->>'alt')
            || '" width="536" style="display:block;width:100%;max-width:536px;height:auto;border:0;border-radius:8px;"></p>';
        END IF;
      WHEN 'button' THEN
        links := links || jsonb_build_array(jsonb_build_object('url', b->>'url', 'label', b->>'label'));
        body := body || '<table role="presentation" cellpadding="0" cellspacing="0" style="margin:8px 0 20px;"><tr><td style="border-radius:8px;background:'
          || button || ';"><a href="{{link:' || n || '}}" style="display:inline-block;padding:12px 22px;' || font
          || 'font-size:15px;color:#ffffff;text-decoration:none;font-weight:600;border-radius:8px;">' || marketing.esc(b->>'label') || '</a></td></tr></table>';
        txt := txt || (b->>'label') || ': {{link:' || n || '}}' || E'\n\n';
        n := n + 1;
      WHEN 'divider' THEN
        body := body || '<hr style="border:0;border-top:1px solid #e6e6eb;margin:24px 0;">';
        txt := txt || E'----\n\n';
      ELSE NULL;
    END CASE;
  END LOOP;

  html := '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>'
    || marketing.esc(p_subject) || '</title></head><body style="margin:0;padding:0;background:#f4f4f7;">'
    || '<span style="display:none;max-height:0;overflow:hidden;opacity:0;">' || marketing.esc(p_preheader) || '</span>'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f4f4f7;"><tr><td align="center" style="padding:24px 12px;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:600px;background:#ffffff;border-radius:12px;">'
    || '<tr><td style="padding:28px 32px;' || font || 'color:#17171c;font-size:16px;line-height:1.6;">' || body || '</td></tr></table>'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:600px;"><tr><td style="padding:16px 32px;' || font
    || 'font-size:12px;line-height:1.5;color:#6b6b7a;text-align:center;">You are getting this email from ' || marketing.esc(company) || '.<br>'
    || marketing.esc(coalesce(st.physical_address, '')) || '<br><a href="{{unsubscribe}}" style="color:#6b6b7a;">Unsubscribe</a> from these emails.'
    || '</td></tr></table></td></tr></table><img src="{{open}}" width="1" height="1" alt="" style="display:block;border:0;width:1px;height:1px;"></body></html>';
  text_body := txt || E'--\n' || company || E'\n' || coalesce(st.physical_address, '') || E'\nUnsubscribe: {{unsubscribe}}';
END;
$$;

-- One person's copy: merge tags, tracking links, the open pixel and their own unsubscribe link
CREATE FUNCTION marketing.personalize(p_value TEXT, p_send marketing.sends, p_links INT, p_html BOOLEAN)
RETURNS TEXT LANGUAGE plpgsql STABLE SET search_path = ''
AS $$
DECLARE
  v TEXT := coalesce(p_value, '');
  base TEXT := accounting.app_url();
  first_name TEXT := coalesce(nullif(p_send.fields->>'first_name', ''), marketing.first_name(p_send.name), 'there');
  i INT;
BEGIN
  v := replace(v, '{{first_name}}', CASE WHEN p_html THEN marketing.esc(first_name) ELSE first_name END);
  v := replace(v, '{{name}}', CASE WHEN p_html THEN marketing.esc(coalesce(p_send.name, 'there')) ELSE coalesce(p_send.name, 'there') END);
  v := replace(v, '{{company}}', CASE WHEN p_html THEN marketing.esc(coalesce(p_send.fields->>'company', '')) ELSE coalesce(p_send.fields->>'company', '') END);
  FOR i IN 0 .. coalesce(p_links, 0) - 1 LOOP
    v := replace(v, '{{link:' || i || '}}', base || '/api/m/' || p_send.token || '?l=' || i);
  END LOOP;
  v := replace(v, '{{unsubscribe}}', base || '/lp/unsubscribe?t=' || p_send.token);
  v := replace(v, '{{open}}', base || '/api/m/' || p_send.token || '?o=1');
  RETURN v;
END;
$$;

CREATE FUNCTION marketing.check_blocks(p_blocks JSONB)
RETURNS VOID LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  b JSONB;
BEGIN
  IF jsonb_typeof(p_blocks) <> 'array' THEN RAISE EXCEPTION 'The email content is not in the right shape'; END IF;
  IF jsonb_array_length(p_blocks) > 40 THEN RAISE EXCEPTION 'An email can have up to 40 blocks'; END IF;
  FOR b IN SELECT x FROM jsonb_array_elements(p_blocks) x LOOP
    IF coalesce(b->>'type', '') NOT IN ('heading', 'text', 'image', 'button', 'divider') THEN
      RAISE EXCEPTION 'Each block is a heading, text, image, button or divider';
    END IF;
    IF b->>'type' IN ('heading', 'text') AND length(coalesce(b->>'text', '')) > 5000 THEN
      RAISE EXCEPTION 'A text block can be up to 5000 characters';
    END IF;
    IF b->>'type' = 'image' AND NOT marketing.is_web_link(b->>'url') THEN
      RAISE EXCEPTION 'Each image needs a web address starting with https://';
    END IF;
    IF b->>'type' = 'image' AND nullif(b->>'link', '') IS NOT NULL AND NOT marketing.is_web_link(b->>'link') THEN
      RAISE EXCEPTION 'An image link must be a web address starting with https://';
    END IF;
    IF b->>'type' = 'button' AND (length(btrim(coalesce(b->>'label', ''))) NOT BETWEEN 1 AND 60 OR NOT marketing.is_web_link(b->>'url')) THEN
      RAISE EXCEPTION 'Each button needs a label (up to 60 characters) and a web address starting with https://';
    END IF;
  END LOOP;
END;
$$;

-- Who an audience reaches: everyone matching, one per email address, minus the suppression list
CREATE FUNCTION marketing.audience_people(p_tenant UUID, p_filters JSONB)
RETURNS TABLE (email TEXT, name TEXT, contact_id UUID, lead_id UUID, fields JSONB, suppressed BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT DISTINCT ON (marketing.norm_email(p.email)) marketing.norm_email(p.email), p.name, p.contact_id, p.lead_id, p.fields,
    marketing.suppressed(p_tenant, p.email)
  FROM marketing.segment_people(p_tenant, coalesce(p_filters, '{}'::jsonb)) p
  WHERE marketing.norm_email(p.email) IS NOT NULL
  ORDER BY marketing.norm_email(p.email), p.contact_id NULLS LAST;
$$;

CREATE FUNCTION marketing.campaign_stats(p_campaign UUID)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object(
    'recipients', count(*),
    'queued', count(*) FILTER (WHERE status IN ('queued', 'held', 'sending')),
    'sent', count(*) FILTER (WHERE status IN ('sent', 'bounced')),
    'delivered', count(*) FILTER (WHERE status = 'sent'),
    'opened', count(*) FILTER (WHERE opened_at IS NOT NULL),
    'clicked', count(*) FILTER (WHERE clicked_at IS NOT NULL),
    'bounced', count(*) FILTER (WHERE status = 'bounced'),
    'unsubscribed', count(*) FILTER (WHERE unsubscribed_at IS NOT NULL),
    'skipped', count(*) FILTER (WHERE status = 'skipped'),
    'failed', count(*) FILTER (WHERE status = 'failed'))
  FROM marketing.sends WHERE campaign_id = p_campaign AND kind = 'campaign';
$$;

-- ================================================================ Campaigns (staff)

CREATE FUNCTION marketing.overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st marketing.settings;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO st FROM marketing.settings WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'email_connected', accounting.email_connected(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'address_set', nullif(btrim(coalesce(st.physical_address, '')), '') IS NOT NULL,
    'daily_limit', coalesce(st.daily_limit, 5000),
    'suppressed', (SELECT count(*) FROM marketing.consents WHERE tenant_id = p_tenant AND channel = 'email' AND status IN ('unsubscribed', 'bounced')),
    'last_30', (SELECT json_build_object('sent', count(*) FILTER (WHERE status IN ('sent', 'bounced')),
        'opened', count(*) FILTER (WHERE opened_at IS NOT NULL), 'clicked', count(*) FILTER (WHERE clicked_at IS NOT NULL))
      FROM marketing.sends WHERE tenant_id = p_tenant AND kind = 'campaign' AND sent_at > now() - interval '30 days'),
    'campaigns', coalesce((SELECT json_agg(json_build_object('id', c.id, 'name', c.name, 'subject', c.subject, 'status', c.status,
        'scheduled_at', c.scheduled_at, 'sent_at', c.sent_at, 'started_at', c.started_at, 'updated_at', c.updated_at, 'problem', c.problem,
        'stats', marketing.campaign_stats(c.id)) ORDER BY coalesce(c.sent_at, c.scheduled_at, c.updated_at) DESC)
      FROM marketing.campaigns c WHERE c.tenant_id = p_tenant AND c.channel = 'email'), '[]'::json)
  );
END;
$$;

CREATE FUNCTION marketing.campaign_detail(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c marketing.campaigns;
  st marketing.settings;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO st FROM marketing.settings WHERE tenant_id = p_tenant;
  IF p_id IS NOT NULL THEN
    SELECT * INTO c FROM marketing.campaigns WHERE id = p_id AND tenant_id = p_tenant AND channel = 'email';
    IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  END IF;
  RETURN json_build_object(
    'campaign', CASE WHEN c.id IS NULL THEN NULL ELSE json_build_object('id', c.id, 'name', c.name, 'status', c.status, 'subject', c.subject,
      'preheader', c.preheader, 'from_name', c.from_name, 'blocks', c.blocks, 'audience', c.audience, 'utm_campaign', c.utm_campaign,
      'cost', c.cost, 'scheduled_at', c.scheduled_at, 'started_at', c.started_at, 'sent_at', c.sent_at, 'problem', c.problem,
      'test_sent_at', c.test_sent_at, 'created_at', c.created_at) END,
    'stats', CASE WHEN c.id IS NULL THEN NULL ELSE marketing.campaign_stats(c.id) END,
    'links', CASE WHEN c.id IS NULL THEN '[]'::json ELSE coalesce((SELECT json_agg(json_build_object('url', l.value->>'url', 'label', l.value->>'label',
        'clicks', (SELECT count(*) FROM marketing.clicks k JOIN marketing.sends s ON s.id = k.send_id WHERE s.campaign_id = c.id AND s.kind = 'campaign' AND k.link_index = l.ord - 1),
        'people', (SELECT count(DISTINCT k.send_id) FROM marketing.clicks k JOIN marketing.sends s ON s.id = k.send_id WHERE s.campaign_id = c.id AND s.kind = 'campaign' AND k.link_index = l.ord - 1))
        ORDER BY l.ord) FROM jsonb_array_elements(c.links) WITH ORDINALITY l(value, ord)), '[]'::json) END,
    'recent', CASE WHEN c.id IS NULL THEN '[]'::json ELSE coalesce((SELECT json_agg(r) FROM (
        SELECT s.address, s.name, s.status, s.sent_at, s.opened_at, s.clicked_at, s.unsubscribed_at, s.bounced_at, s.last_error
        FROM marketing.sends s WHERE s.campaign_id = c.id AND s.kind = 'campaign' ORDER BY coalesce(s.clicked_at, s.opened_at, s.sent_at, s.created_at) DESC LIMIT 50) r), '[]'::json) END,
    'tags', coalesce((SELECT json_agg(json_build_object('id', t.id, 'name', t.name) ORDER BY t.name) FROM crm.tags t WHERE t.tenant_id = p_tenant), '[]'::json),
    'email_connected', accounting.email_connected(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'address', st.physical_address,
    'from_name', coalesce(st.from_name, marketing.company_name(p_tenant)),
    'me', (SELECT email FROM auth.users WHERE id = auth.uid())
  );
END;
$$;

CREATE FUNCTION marketing.audience_count(p_tenant UUID, p_filters JSONB)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF jsonb_typeof(coalesce(p_filters, '{}'::jsonb)) <> 'object' THEN RAISE EXCEPTION 'Choose who gets this campaign'; END IF;
  RETURN (
    WITH people AS (SELECT * FROM marketing.audience_people(p_tenant, p_filters))
    SELECT json_build_object(
      'reachable', count(*) FILTER (WHERE NOT suppressed),
      'suppressed', count(*) FILTER (WHERE suppressed),
      'sample', coalesce((SELECT json_agg(json_build_object('name', s.name, 'email', s.email, 'kind', CASE WHEN s.lead_id IS NOT NULL THEN 'lead' ELSE 'contact' END))
        FROM (SELECT * FROM people WHERE NOT suppressed ORDER BY name LIMIT 8) s), '[]'::json))
    FROM people
  );
END;
$$;

-- The exact email, rendered from what is in the editor (saved or not), for the preview
CREATE FUNCTION marketing.preview_email(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r RECORD;
  fake marketing.sends;
  me RECORD;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM marketing.check_blocks(coalesce(p_data->'blocks', '[]'::jsonb));
  SELECT * INTO r FROM marketing.render_email(p_tenant, p_data->>'subject', p_data->>'preheader', coalesce(p_data->'blocks', '[]'::jsonb));
  fake.token := 'preview';
  fake.name := coalesce(nullif(p_data->>'sample_name', ''), 'Alex Morgan');
  fake.fields := jsonb_build_object('first_name', marketing.first_name(fake.name), 'company', 'Acme Ltd');
  RETURN json_build_object('html', replace(replace(marketing.personalize(r.html, fake, jsonb_array_length(r.links), true),
      accounting.app_url() || '/api/m/preview?o=1', ''), accounting.app_url() || '/api/m/preview', '#'),
    'text', marketing.personalize(r.text_body, fake, jsonb_array_length(r.links), false), 'links', r.links);
END;
$$;

CREATE FUNCTION marketing.save_campaign(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c marketing.campaigns;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_subject TEXT := nullif(btrim(coalesce(p_data->>'subject', '')), '');
  v_pre TEXT := nullif(btrim(coalesce(p_data->>'preheader', '')), '');
  v_from TEXT := nullif(btrim(coalesce(p_data->>'from_name', '')), '');
  v_blocks JSONB := coalesce(p_data->'blocks', '[]'::jsonb);
  v_audience JSONB := coalesce(p_data->'audience', '{}'::jsonb);
  v_utm TEXT := marketing.utm_key(coalesce(nullif(p_data->>'utm_campaign', ''), p_data->>'name'));
  v_cost NUMERIC := coalesce(nullif(p_data->>'cost', '')::numeric, 0);
  r RECORD;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 150 THEN RAISE EXCEPTION 'Give the campaign a name (up to 150 characters)'; END IF;
  IF length(v_subject) > 200 OR length(v_pre) > 200 THEN RAISE EXCEPTION 'Keep the subject and preview line under 200 characters'; END IF;
  IF length(v_from) > 100 THEN RAISE EXCEPTION 'Keep the sender name under 100 characters'; END IF;
  IF v_cost < 0 OR v_cost > 100000000 THEN RAISE EXCEPTION 'Enter what the campaign cost, or 0'; END IF;
  IF jsonb_typeof(v_audience) <> 'object' THEN RAISE EXCEPTION 'Choose who gets this campaign'; END IF;
  PERFORM marketing.check_blocks(v_blocks);

  IF p_id IS NOT NULL THEN
    SELECT * INTO c FROM marketing.campaigns WHERE id = p_id AND tenant_id = p_tenant AND channel = 'email' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found'; END IF;
    IF c.status NOT IN ('draft', 'scheduled') THEN
      -- What went out can't change; the name, tag and cost can, for reporting
      UPDATE marketing.campaigns SET name = v_name, utm_campaign = v_utm, cost = v_cost, updated_at = now() WHERE id = c.id;
      RETURN c.id;
    END IF;
  ELSE
    IF (SELECT count(*) FROM marketing.campaigns WHERE tenant_id = p_tenant) >= 2000 THEN
      RAISE EXCEPTION 'You have 2000 campaigns. Delete old drafts to make room.';
    END IF;
  END IF;

  SELECT * INTO r FROM marketing.render_email(p_tenant, v_subject, v_pre, v_blocks);
  IF p_id IS NULL THEN
    INSERT INTO marketing.campaigns (tenant_id, channel, name, subject, preheader, from_name, blocks, html, text_body, links, audience, utm_campaign, cost)
    VALUES (p_tenant, 'email', v_name, v_subject, v_pre, v_from, v_blocks, r.html, r.text_body, r.links, v_audience, v_utm, v_cost)
    RETURNING id INTO v_id;
  ELSE
    UPDATE marketing.campaigns SET name = v_name, subject = v_subject, preheader = v_pre, from_name = v_from, blocks = v_blocks,
      html = r.html, text_body = r.text_body, links = r.links, audience = v_audience, utm_campaign = v_utm, cost = v_cost, updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

-- Things that must be true before anything goes out
CREATE FUNCTION marketing.ready_to_send(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN
    RAISE EXCEPTION 'The demo account never sends email. The preview shows exactly what people would get.';
  END IF;
  IF NOT accounting.email_connected() THEN
    RAISE EXCEPTION 'Email sending isn''t connected for this workspace yet, so nothing can go out. The preview shows exactly what people will get.';
  END IF;
END;
$$;

CREATE FUNCTION marketing.send_test(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c marketing.campaigns;
  v_email TEXT;
  v_name TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM marketing.campaigns WHERE id = p_id AND tenant_id = p_tenant AND channel = 'email';
  IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  PERFORM marketing.ready_to_send(p_tenant);
  IF c.subject IS NULL OR jsonb_array_length(c.blocks) = 0 THEN RAISE EXCEPTION 'Add a subject and some content first'; END IF;
  SELECT marketing.norm_email(email), coalesce(raw_user_meta_data->>'full_name', raw_user_meta_data->>'name') INTO v_email, v_name
    FROM auth.users WHERE id = auth.uid();
  IF v_email IS NULL THEN RAISE EXCEPTION 'Your sign-in has no email address to send the test to'; END IF;
  IF (SELECT count(*) FROM marketing.sends WHERE tenant_id = p_tenant AND kind = 'test' AND created_at > now() - interval '1 day') >= 25 THEN
    RAISE EXCEPTION 'That is 25 tests today. Use the preview, or try again tomorrow.';
  END IF;
  INSERT INTO marketing.sends (tenant_id, kind, channel, campaign_id, address, name, fields)
  VALUES (p_tenant, 'test', 'email', c.id, v_email, coalesce(v_name, v_email),
    jsonb_strip_nulls(jsonb_build_object('first_name', marketing.first_name(v_name))));
  UPDATE marketing.campaigns SET test_sent_at = now() WHERE id = c.id;
  RETURN json_build_object('to', v_email);
END;
$$;

CREATE FUNCTION marketing.schedule_campaign(p_tenant UUID, p_id UUID, p_at TIMESTAMPTZ)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c marketing.campaigns;
  v_at TIMESTAMPTZ := coalesce(p_at, now());
  reach INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM marketing.campaigns WHERE id = p_id AND tenant_id = p_tenant AND channel = 'email' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  IF c.status NOT IN ('draft', 'scheduled') THEN RAISE EXCEPTION 'This campaign has already gone out'; END IF;
  IF c.subject IS NULL THEN RAISE EXCEPTION 'Add a subject line first'; END IF;
  IF jsonb_array_length(c.blocks) = 0 THEN RAISE EXCEPTION 'Add some content to the email first'; END IF;
  IF nullif(btrim(coalesce((SELECT physical_address FROM marketing.settings WHERE tenant_id = p_tenant), '')), '') IS NULL THEN
    RAISE EXCEPTION 'Add your company''s postal address in Marketing settings first. The law requires it in every marketing email.';
  END IF;
  PERFORM marketing.ready_to_send(p_tenant);
  IF v_at < now() - interval '5 minutes' THEN RAISE EXCEPTION 'Pick a time that hasn''t passed yet'; END IF;
  IF v_at > now() + interval '365 days' THEN RAISE EXCEPTION 'Pick a time within the next year'; END IF;
  SELECT count(*) INTO reach FROM marketing.audience_people(p_tenant, c.audience) WHERE NOT suppressed;
  IF reach = 0 THEN RAISE EXCEPTION 'Nobody in this audience can be emailed. Change who gets it.'; END IF;
  UPDATE marketing.campaigns SET status = 'scheduled', scheduled_at = v_at, problem = NULL, updated_at = now() WHERE id = c.id;
  RETURN json_build_object('scheduled_at', v_at, 'reach', reach);
END;
$$;

CREATE FUNCTION marketing.cancel_campaign(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c marketing.campaigns;
  stopped INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM marketing.campaigns WHERE id = p_id AND tenant_id = p_tenant AND channel = 'email' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  IF c.status = 'scheduled' THEN
    UPDATE marketing.campaigns SET status = 'draft', scheduled_at = NULL, updated_at = now() WHERE id = c.id;
  ELSIF c.status = 'sending' THEN
    UPDATE marketing.sends SET status = 'cancelled' WHERE campaign_id = c.id AND kind = 'campaign' AND status IN ('queued', 'held');
    GET DIAGNOSTICS stopped = ROW_COUNT;
    UPDATE marketing.campaigns SET status = 'cancelled', updated_at = now(), sent_at = now() WHERE id = c.id;
  ELSE
    RAISE EXCEPTION 'Only a scheduled or sending campaign can be stopped';
  END IF;
  RETURN json_build_object('stopped', stopped);
END;
$$;

CREATE FUNCTION marketing.duplicate_campaign(p_tenant UUID, p_id UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  INSERT INTO marketing.campaigns (tenant_id, channel, name, subject, preheader, from_name, blocks, html, text_body, links, audience, utm_campaign)
  SELECT tenant_id, 'email', left(name || ' (copy)', 150), subject, preheader, from_name, blocks, html, text_body, links, audience, utm_campaign
  FROM marketing.campaigns WHERE id = p_id AND tenant_id = p_tenant AND channel = 'email'
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION marketing.delete_campaign(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_status TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT status INTO v_status FROM marketing.campaigns WHERE id = p_id AND tenant_id = p_tenant AND channel = 'email';
  IF v_status IS NULL THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  IF v_status NOT IN ('draft', 'cancelled') THEN RAISE EXCEPTION 'Only drafts can be deleted. Sent campaigns stay for your records.'; END IF;
  DELETE FROM marketing.campaigns WHERE id = p_id;
END;
$$;

-- ---------------------------------------------------------------- Settings and the suppression list

CREATE FUNCTION marketing.get_settings(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st marketing.settings;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO st FROM marketing.settings WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'from_name', st.from_name, 'reply_to', st.reply_to, 'physical_address', st.physical_address,
    'daily_limit', coalesce(st.daily_limit, 500), 'button_color', coalesce(st.button_color, '#5145e5'),
    'push_enabled', coalesce(st.push_enabled, false), 'company', marketing.company_name(p_tenant),
    'email_connected', accounting.email_connected(), 'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'role', marketing.role_in(p_tenant),
    'sent_today', (SELECT count(*) FROM marketing.sends WHERE tenant_id = p_tenant AND kind IN ('campaign', 'test') AND sent_at >= date_trunc('day', now())));
END;
$$;

CREATE FUNCTION marketing.save_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_from TEXT := nullif(btrim(coalesce(p_data->>'from_name', '')), '');
  v_reply TEXT := nullif(btrim(coalesce(p_data->>'reply_to', '')), '');
  v_address TEXT := nullif(btrim(coalesce(p_data->>'physical_address', '')), '');
  v_limit INT := coalesce(nullif(p_data->>'daily_limit', '')::int, 500);
  v_button TEXT := coalesce(nullif(p_data->>'button_color', ''), '#5145e5');
BEGIN
  PERFORM marketing.require_admin(p_tenant);
  IF length(v_from) > 100 THEN RAISE EXCEPTION 'Keep the sender name under 100 characters'; END IF;
  IF v_reply IS NOT NULL AND marketing.norm_email(v_reply) IS NULL THEN RAISE EXCEPTION 'Enter a valid reply-to email address'; END IF;
  IF length(v_address) > 300 THEN RAISE EXCEPTION 'Keep the postal address under 300 characters'; END IF;
  IF v_limit NOT BETWEEN 1 AND 5000 THEN RAISE EXCEPTION 'Choose a daily limit between 1 and 5000 emails'; END IF;
  IF v_button !~ '^#[0-9a-fA-F]{6}$' THEN RAISE EXCEPTION 'Choose a button colour like #5145e5'; END IF;
  INSERT INTO marketing.settings (tenant_id, from_name, reply_to, physical_address, daily_limit, button_color, push_enabled)
  VALUES (p_tenant, v_from, marketing.norm_email(v_reply), v_address, v_limit, v_button, coalesce((p_data->>'push_enabled')::boolean, false))
  ON CONFLICT (tenant_id) DO UPDATE SET from_name = excluded.from_name, reply_to = excluded.reply_to,
    physical_address = excluded.physical_address, daily_limit = excluded.daily_limit, button_color = excluded.button_color,
    push_enabled = excluded.push_enabled, updated_at = now();
  -- Drafts pick up the new footer and button colour
  UPDATE marketing.campaigns c SET html = r.html, text_body = r.text_body, links = r.links
  FROM marketing.campaigns c2 CROSS JOIN LATERAL marketing.render_email(c2.tenant_id, c2.subject, c2.preheader, c2.blocks) r
  WHERE c.id = c2.id AND c.tenant_id = p_tenant AND c.status IN ('draft', 'scheduled') AND c.channel = 'email';
END;
$$;

CREATE FUNCTION marketing.suppression_list(p_tenant UUID, p_search TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  q TEXT := lower(btrim(coalesce(p_search, '')));
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'total', (SELECT count(*) FROM marketing.consents WHERE tenant_id = p_tenant AND channel = 'email' AND status IN ('unsubscribed', 'bounced')),
    'subscribed', (SELECT count(*) FROM marketing.consents WHERE tenant_id = p_tenant AND channel = 'email' AND status = 'subscribed'),
    'rows', coalesce((SELECT json_agg(r) FROM (
      SELECT c.address, c.name, c.status, c.source, c.updated_at, c.source LIKE 'Added by %' OR c.status = 'bounced' AS removable
      FROM marketing.consents c
      WHERE c.tenant_id = p_tenant AND c.channel = 'email' AND c.status IN ('unsubscribed', 'bounced')
        AND (q = '' OR position(q IN c.address) > 0 OR position(q IN lower(coalesce(c.name, ''))) > 0)
      ORDER BY c.updated_at DESC LIMIT 200) r), '[]'::json));
END;
$$;

CREATE FUNCTION marketing.add_suppression(p_tenant UUID, p_emails TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  who TEXT;
  added INT := 0;
  bad INT := 0;
  e TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT coalesce(raw_user_meta_data->>'full_name', email) INTO who FROM auth.users WHERE id = auth.uid();
  IF length(coalesce(p_emails, '')) > 100000 THEN RAISE EXCEPTION 'Add up to 1000 addresses at a time'; END IF;
  FOR e IN SELECT DISTINCT btrim(x) FROM regexp_split_to_table(coalesce(p_emails, ''), '[\s,;]+') x WHERE btrim(x) <> '' LIMIT 1000 LOOP
    IF marketing.norm_email(e) IS NULL THEN bad := bad + 1; CONTINUE; END IF;
    INSERT INTO marketing.consents (tenant_id, channel, address, status, source, changed_by)
    VALUES (p_tenant, 'email', marketing.norm_email(e), 'unsubscribed', left('Added by ' || coalesce(who, 'staff'), 300), auth.uid())
    ON CONFLICT (tenant_id, channel, address) DO UPDATE SET status = CASE WHEN marketing.consents.status = 'bounced' THEN 'bounced' ELSE 'unsubscribed' END,
      source = CASE WHEN marketing.consents.status = 'subscribed' THEN excluded.source ELSE marketing.consents.source END,
      changed_by = auth.uid(), updated_at = now();
    added := added + 1;
  END LOOP;
  IF added = 0 AND bad > 0 THEN RAISE EXCEPTION 'Those don''t look like email addresses'; END IF;
  RETURN json_build_object('added', added, 'skipped', bad);
END;
$$;

CREATE FUNCTION marketing.remove_suppression(p_tenant UUID, p_email TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c marketing.consents;
BEGIN
  PERFORM marketing.require_admin(p_tenant);
  SELECT * INTO c FROM marketing.consents WHERE tenant_id = p_tenant AND channel = 'email' AND address = marketing.norm_email(p_email);
  IF NOT FOUND OR c.status = 'subscribed' THEN RAISE EXCEPTION 'That address isn''t on the list'; END IF;
  IF c.status = 'unsubscribed' AND c.source NOT LIKE 'Added by %' THEN
    RAISE EXCEPTION 'This person unsubscribed themselves, so only they can sign up again.';
  END IF;
  DELETE FROM marketing.consents WHERE id = c.id;
END;
$$;

-- ---------------------------------------------------------------- Sending (pg_cron)

-- Every minute: due campaigns become one queued email per person who can be emailed
CREATE FUNCTION marketing.queue_due_campaigns()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c marketing.campaigns;
  n INT;
  total INT := 0;
BEGIN
  FOR c IN SELECT * FROM marketing.campaigns WHERE status = 'scheduled' AND channel = 'email' AND scheduled_at <= now() ORDER BY scheduled_at FOR UPDATE SKIP LOCKED LOOP
    BEGIN
      IF coalesce(demo.is_demo_tenant(c.tenant_id), false) THEN
        UPDATE marketing.campaigns SET status = 'draft', problem = 'Demo companies never send email' WHERE id = c.id;
        CONTINUE;
      END IF;
      IF NOT accounting.email_connected() THEN
        UPDATE marketing.campaigns SET problem = 'Waiting for email sending to be connected' WHERE id = c.id AND problem IS DISTINCT FROM 'Waiting for email sending to be connected';
        CONTINUE;
      END IF;
      IF nullif(btrim(coalesce((SELECT physical_address FROM marketing.settings WHERE tenant_id = c.tenant_id), '')), '') IS NULL THEN
        UPDATE marketing.campaigns SET status = 'draft', problem = 'Add your postal address in Marketing settings, then schedule it again' WHERE id = c.id;
        CONTINUE;
      END IF;
      INSERT INTO marketing.sends (tenant_id, kind, channel, campaign_id, address, name, contact_id, lead_id, fields, created_by)
      SELECT c.tenant_id, 'campaign', 'email', c.id, p.email, left(p.name, 200), p.contact_id, p.lead_id, p.fields, c.created_by
      FROM marketing.audience_people(c.tenant_id, c.audience) p
      WHERE NOT p.suppressed
      ON CONFLICT DO NOTHING;
      GET DIAGNOSTICS n = ROW_COUNT;
      UPDATE marketing.campaigns SET status = CASE WHEN n = 0 THEN 'sent' ELSE 'sending' END, started_at = now(), recipients = n,
        sent_at = CASE WHEN n = 0 THEN now() END, problem = CASE WHEN n = 0 THEN 'Nobody in the audience could be emailed' END, updated_at = now()
      WHERE id = c.id;
      total := total + n;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Campaign % could not be queued: %', c.id, SQLERRM;
    END;
  END LOOP;
  RETURN total;
END;
$$;

-- Every 2 minutes: record Resend's answers, then send the next batch within each company's daily limit
CREATE FUNCTION marketing.send_queue()
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r RECORD;
  answer JSONB;
  api_key TEXT;
  sender TEXT;
  ids BIGINT[];
  payload JSONB := '[]'::jsonb;
  idx INT := -1;
  request BIGINT;
  collected INT := 0;
  v_html TEXT;
  v_text TEXT;
  v_subject TEXT;
  v_from TEXT;
  n_links INT;
  unsub TEXT;
  one marketing.sends;
BEGIN
  -- Answers for what was sent
  FOR r IN
    SELECT s.id, s.kind, s.batch_index, s.sent_at, s.attempts, h.status_code, h.content, h.error_msg, h.timed_out
    FROM marketing.sends s LEFT JOIN net._http_response h ON h.id = s.request_id
    WHERE s.status = 'sending' AND s.channel = 'email' AND s.request_id IS NOT NULL
  LOOP
    IF r.status_code BETWEEN 200 AND 299 THEN
      answer := marketing.try_json(r.content);
      UPDATE marketing.sends SET status = 'sent', last_error = NULL, provider_id = left(answer->'data'->(r.batch_index)->>'id', 200),
        html = CASE WHEN kind = 'transactional' THEN NULL ELSE html END, text_body = CASE WHEN kind = 'transactional' THEN NULL ELSE text_body END
      WHERE id = r.id;
      collected := collected + 1;
    ELSIF r.status_code = 429 OR r.status_code >= 500 OR r.timed_out OR r.error_msg IS NOT NULL
        OR (r.status_code IS NULL AND r.sent_at < now() - interval '30 minutes') THEN
      IF r.attempts < 3 THEN
        UPDATE marketing.sends SET status = 'queued', request_id = NULL, next_at = now() + r.attempts * interval '10 minutes',
          last_error = left(coalesce('The email service answered ' || r.status_code, r.error_msg, 'No answer from the email service') || '. Trying again.', 500)
        WHERE id = r.id;
      ELSE
        UPDATE marketing.sends SET status = 'failed', html = CASE WHEN kind = 'transactional' THEN NULL ELSE html END,
          text_body = CASE WHEN kind = 'transactional' THEN NULL ELSE text_body END,
          last_error = left(coalesce('The email service answered ' || r.status_code || ': ' || r.content, r.error_msg, 'No answer from the email service'), 500)
        WHERE id = r.id;
      END IF;
      collected := collected + 1;
    ELSIF r.status_code IS NOT NULL THEN
      UPDATE marketing.sends SET status = 'failed', html = CASE WHEN kind = 'transactional' THEN NULL ELSE html END,
        text_body = CASE WHEN kind = 'transactional' THEN NULL ELSE text_body END,
        last_error = left('The email service answered ' || r.status_code || ': ' || coalesce(r.content, ''), 500)
      WHERE id = r.id;
      collected := collected + 1;
    END IF;
  END LOOP;

  -- Campaigns with nothing left to send are done
  UPDATE marketing.campaigns c SET status = 'sent', sent_at = now(), updated_at = now()
  WHERE c.status = 'sending' AND NOT EXISTS (
    SELECT 1 FROM marketing.sends s WHERE s.campaign_id = c.id AND s.kind = 'campaign' AND s.status IN ('queued', 'held', 'sending'));

  -- Never to demo companies, never to anyone on the suppression list
  UPDATE marketing.sends SET status = 'skipped', last_error = 'Demo companies never send email', html = NULL, text_body = NULL
  WHERE status = 'queued' AND coalesce(demo.is_demo_tenant(tenant_id), false);
  UPDATE marketing.sends s SET status = 'skipped', last_error = 'Unsubscribed or bounced before it went out'
  WHERE s.status = 'queued' AND s.kind IN ('campaign', 'journey', 'followup') AND marketing.suppressed(s.tenant_id, s.address);

  IF NOT accounting.email_connected() THEN
    RETURN json_build_object('collected', collected, 'sent', 0, 'connected', false);
  END IF;
  SELECT decrypted_secret INTO api_key FROM vault.decrypted_secrets WHERE name = 'resend_api_key' LIMIT 1;
  SELECT decrypted_secret INTO sender FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1;

  -- Sign-in links first; marketing within what is left of each company's daily limit
  WITH quota AS (
    SELECT q.tenant_id, greatest(coalesce(st.daily_limit, 500) - (SELECT count(*) FROM marketing.sends x WHERE x.tenant_id = q.tenant_id
      AND x.kind <> 'transactional' AND x.sent_at >= date_trunc('day', now())), 0) AS room
    FROM (SELECT DISTINCT tenant_id FROM marketing.sends WHERE status = 'queued' AND channel = 'email') q
    LEFT JOIN marketing.settings st ON st.tenant_id = q.tenant_id
  ), ranked AS (
    SELECT s.id, s.kind, s.next_at, q.room,
      row_number() OVER (PARTITION BY s.tenant_id, s.kind = 'transactional' ORDER BY s.next_at, s.id) AS n
    FROM marketing.sends s JOIN quota q ON q.tenant_id = s.tenant_id
    WHERE s.status = 'queued' AND s.channel = 'email' AND s.next_at <= now() AND s.kind IN ('campaign', 'test', 'transactional')
  )
  SELECT array_agg(id) INTO ids FROM (
    SELECT id FROM ranked WHERE kind = 'transactional' OR n <= room
    ORDER BY (kind = 'transactional') DESC, next_at, id LIMIT 100) z;
  IF ids IS NULL THEN
    RETURN json_build_object('collected', collected, 'sent', 0, 'connected', true);
  END IF;

  FOR r IN
    SELECT s AS snd, s.id, s.kind, s.token, s.address, s.subject, s.html, s.text_body, s.links,
      c.subject AS c_subject, c.html AS c_html, c.text_body AS c_text, c.links AS c_links, c.from_name AS c_from,
      st.from_name AS st_from, st.reply_to, marketing.company_name(s.tenant_id) AS company
    FROM marketing.sends s
    LEFT JOIN marketing.campaigns c ON c.id = s.campaign_id
    LEFT JOIN marketing.settings st ON st.tenant_id = s.tenant_id
    WHERE s.id = ANY (ids) ORDER BY s.id
  LOOP
    idx := idx + 1;
    one := r.snd;
    n_links := jsonb_array_length(coalesce(r.links, r.c_links, '[]'::jsonb));
    v_html := marketing.personalize(coalesce(r.html, r.c_html), one, n_links, true);
    v_text := marketing.personalize(coalesce(r.text_body, r.c_text), one, n_links, false);
    v_subject := marketing.personalize(coalesce(r.subject, r.c_subject, r.company), one, 0, false);
    IF r.kind = 'test' THEN v_subject := '[Test] ' || v_subject; END IF;
    v_from := replace(left(coalesce(r.c_from, r.st_from, r.company), 80), '"', '');
    unsub := accounting.app_url() || '/api/m/' || r.token || '?u=1';
    payload := payload || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
      'from', '"' || v_from || '" <' || sender || '>',
      'to', jsonb_build_array(r.address),
      'subject', left(v_subject, 250),
      'html', v_html,
      'text', v_text,
      'reply_to', r.reply_to,
      'headers', CASE WHEN r.kind <> 'transactional' THEN jsonb_build_object('List-Unsubscribe', '<' || unsub || '>',
        'List-Unsubscribe-Post', 'List-Unsubscribe=One-Click') END)));
    UPDATE marketing.sends SET batch_index = idx WHERE id = r.id;
  END LOOP;

  request := net.http_post(
    url := 'https://api.resend.com/emails/batch',
    body := payload,
    headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'),
    timeout_milliseconds := 20000
  );
  UPDATE marketing.sends SET status = 'sending', request_id = request, sent_at = now(), attempts = attempts + 1 WHERE id = ANY (ids);
  RETURN json_build_object('collected', collected, 'sent', cardinality(ids), 'connected', true);
END;
$$;

-- ---------------------------------------------------------------- Tracking (public, by the email's own token)

CREATE FUNCTION marketing.track_open(p_token TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RETURN; END IF;
  UPDATE marketing.sends SET opens = least(opens + 1, 10000), opened_at = coalesce(opened_at, now())
  WHERE token = p_token AND kind <> 'transactional' AND status IN ('sent', 'sending');
END;
$$;

-- The web address behind link N of an email, after counting the click. Null if there is none.
CREATE FUNCTION marketing.track_click(p_token TEXT, p_link INT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s marketing.sends;
  c marketing.campaigns;
  v_url TEXT;
  v_utm TEXT;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' OR p_link IS NULL OR p_link < 0 OR p_link > 200 THEN RETURN NULL; END IF;
  SELECT * INTO s FROM marketing.sends WHERE token = p_token AND kind <> 'transactional';
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO c FROM marketing.campaigns WHERE id = s.campaign_id;
  v_url := coalesce(s.links, c.links)->p_link->>'url';
  IF NOT marketing.is_web_link(v_url) THEN RETURN NULL; END IF;
  v_utm := coalesce(c.utm_campaign, marketing.utm_key(c.name));
  IF s.clicks < 1000 THEN
    INSERT INTO marketing.clicks (tenant_id, send_id, link_index, url) VALUES (s.tenant_id, s.id, p_link, left(v_url, 1000));
  END IF;
  UPDATE marketing.sends SET clicks = least(clicks + 1, 10000), clicked_at = coalesce(clicked_at, now()), opened_at = coalesce(opened_at, now())
  WHERE id = s.id;
  -- One touch per email, for attribution
  IF s.kind = 'campaign' AND s.clicked_at IS NULL THEN
    INSERT INTO marketing.touches (tenant_id, kind, email, lead_id, contact_id, utm_source, utm_medium, utm_campaign, campaign_id)
    VALUES (s.tenant_id, 'email_click', s.address, s.lead_id, s.contact_id, 'email', 'email', v_utm, c.id);
  END IF;
  -- Tag the link so a landing page knows where the visit came from
  IF v_url !~* '[?&]utm_' AND v_utm IS NOT NULL AND v_url !~ '#' THEN
    v_url := v_url || CASE WHEN position('?' IN v_url) > 0 THEN '&' ELSE '?' END || 'utm_source=email&utm_medium=email&utm_campaign=' || v_utm;
  END IF;
  RETURN v_url;
END;
$$;

CREATE FUNCTION marketing.unsubscribe_info(p_token TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s marketing.sends;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RAISE EXCEPTION 'This unsubscribe link is not valid'; END IF;
  SELECT * INTO s FROM marketing.sends WHERE token = p_token AND kind <> 'transactional';
  IF NOT FOUND THEN RAISE EXCEPTION 'This unsubscribe link is not valid'; END IF;
  RETURN json_build_object('company', marketing.company_name(s.tenant_id),
    'email', regexp_replace(s.address, '^(.).*(@.*)$', '\1•••\2'),
    'done', marketing.suppressed(s.tenant_id, s.address));
END;
$$;

CREATE FUNCTION marketing.unsubscribe(p_token TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s marketing.sends;
  v_name TEXT;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RAISE EXCEPTION 'This unsubscribe link is not valid'; END IF;
  SELECT * INTO s FROM marketing.sends WHERE token = p_token AND kind <> 'transactional';
  IF NOT FOUND THEN RAISE EXCEPTION 'This unsubscribe link is not valid'; END IF;
  SELECT name INTO v_name FROM marketing.campaigns WHERE id = s.campaign_id;
  INSERT INTO marketing.consents (tenant_id, channel, address, status, source, name)
  VALUES (s.tenant_id, 'email', s.address, 'unsubscribed', left('Unsubscribe link in ' || coalesce('"' || v_name || '"', 'an email'), 300), left(s.name, 200))
  ON CONFLICT (tenant_id, channel, address) DO UPDATE SET
    status = CASE WHEN marketing.consents.status = 'bounced' THEN 'bounced' ELSE 'unsubscribed' END,
    source = CASE WHEN marketing.consents.status = 'subscribed' THEN excluded.source ELSE marketing.consents.source END, updated_at = now();
  UPDATE marketing.sends SET unsubscribed_at = coalesce(unsubscribed_at, now()) WHERE id = s.id;
  RETURN json_build_object('company', marketing.company_name(s.tenant_id), 'done', true);
END;
$$;

-- Resend's webhook (bounces, complaints, deliveries), checked against the signing secret in Vault
CREATE FUNCTION marketing.provider_event(p_id TEXT, p_timestamp TEXT, p_signature TEXT, p_body TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  secret TEXT;
  expected TEXT;
  ev JSONB;
  s marketing.sends;
  v_type TEXT;
BEGIN
  SELECT decrypted_secret INTO secret FROM vault.decrypted_secrets WHERE name = 'resend_webhook_secret' LIMIT 1;
  IF secret IS NULL THEN RAISE EXCEPTION 'Webhooks are not set up'; END IF;
  IF coalesce(p_timestamp, '') !~ '^[0-9]{9,11}$' OR abs(extract(epoch FROM now()) - p_timestamp::bigint) > 300 THEN
    RAISE EXCEPTION 'This event is too old';
  END IF;
  IF length(coalesce(p_body, '')) > 100000 OR length(coalesce(p_id, '')) > 200 THEN RAISE EXCEPTION 'This event is too large'; END IF;
  expected := encode(extensions.hmac(convert_to(p_id || '.' || p_timestamp || '.' || p_body, 'UTF8'),
    decode(regexp_replace(secret, '^whsec_', ''), 'base64'), 'sha256'), 'base64');
  IF NOT expected = ANY (SELECT split_part(x, ',', 2) FROM unnest(string_to_array(coalesce(p_signature, ''), ' ')) x) THEN
    RAISE EXCEPTION 'The signature does not match';
  END IF;
  ev := marketing.try_json(p_body);
  v_type := ev->>'type';
  SELECT * INTO s FROM marketing.sends WHERE provider_id = ev->'data'->>'email_id' LIMIT 1;
  IF NOT FOUND THEN RETURN json_build_object('ok', true, 'matched', false); END IF;
  IF v_type = 'email.delivered' THEN
    UPDATE marketing.sends SET delivered_at = coalesce(delivered_at, now()) WHERE id = s.id;
  ELSIF v_type = 'email.bounced' AND coalesce(ev->'data'->'bounce'->>'type', 'Permanent') NOT ILIKE 'transient' THEN
    UPDATE marketing.sends SET status = 'bounced', bounced_at = now(), last_error = left(coalesce(ev->'data'->'bounce'->>'message', 'The address bounced'), 500) WHERE id = s.id;
    INSERT INTO marketing.consents (tenant_id, channel, address, status, source, name)
    VALUES (s.tenant_id, 'email', s.address, 'bounced', 'Email bounced', left(s.name, 200))
    ON CONFLICT (tenant_id, channel, address) DO UPDATE SET status = 'bounced', source = 'Email bounced', updated_at = now();
  ELSIF v_type = 'email.complained' THEN
    UPDATE marketing.sends SET complained_at = now(), unsubscribed_at = coalesce(unsubscribed_at, now()) WHERE id = s.id;
    INSERT INTO marketing.consents (tenant_id, channel, address, status, source, name)
    VALUES (s.tenant_id, 'email', s.address, 'unsubscribed', 'Marked as spam', left(s.name, 200))
    ON CONFLICT (tenant_id, channel, address) DO UPDATE SET status = CASE WHEN marketing.consents.status = 'bounced' THEN 'bounced' ELSE 'unsubscribed' END,
      source = 'Marked as spam', updated_at = now();
  END IF;
  RETURN json_build_object('ok', true, 'matched', true);
END;
$$;

-- ================================================================ Landing pages

CREATE FUNCTION marketing.check_page_blocks(p_blocks JSONB)
RETURNS VOID LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  b JSONB;
  forms INT := 0;
BEGIN
  IF jsonb_typeof(p_blocks) <> 'array' THEN RAISE EXCEPTION 'The page content is not in the right shape'; END IF;
  IF jsonb_array_length(p_blocks) > 30 THEN RAISE EXCEPTION 'A page can have up to 30 blocks'; END IF;
  FOR b IN SELECT x FROM jsonb_array_elements(p_blocks) x LOOP
    IF coalesce(b->>'type', '') NOT IN ('hero', 'text', 'image', 'form') THEN RAISE EXCEPTION 'Each block is a hero, text, image or form'; END IF;
    IF length(coalesce(b->>'heading', '')) > 200 OR length(coalesce(b->>'text', '')) > 5000 THEN
      RAISE EXCEPTION 'Keep headings under 200 characters and text under 5000';
    END IF;
    IF b->>'type' IN ('hero', 'image') AND nullif(b->>'image', '') IS NOT NULL AND NOT marketing.is_web_link(b->>'image') THEN
      RAISE EXCEPTION 'Each image needs a web address starting with https://';
    END IF;
    IF b->>'type' = 'form' THEN
      forms := forms + 1;
      IF jsonb_typeof(coalesce(b->'fields', '[]'::jsonb)) <> 'array'
        OR EXISTS (SELECT 1 FROM jsonb_array_elements_text(coalesce(b->'fields', '[]'::jsonb)) f WHERE f NOT IN ('name', 'email', 'phone', 'company', 'message')) THEN
        RAISE EXCEPTION 'Form fields can be name, email, phone, company and message';
      END IF;
      IF length(coalesce(b->>'button', '')) > 60 OR length(coalesce(b->>'consent', '')) > 300 THEN
        RAISE EXCEPTION 'Keep the button under 60 characters and the consent line under 300';
      END IF;
    END IF;
  END LOOP;
  IF forms > 1 THEN RAISE EXCEPTION 'A page can have one form'; END IF;
END;
$$;

CREATE FUNCTION marketing.page_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object('pages', coalesce((SELECT json_agg(json_build_object('id', p.id, 'slug', p.slug, 'title', p.title, 'status', p.status,
      'views', p.views, 'leads', p.leads, 'utm_campaign', p.utm_campaign, 'updated_at', p.updated_at, 'published_at', p.published_at,
      'visitors', (SELECT count(DISTINCT visitor_id) FROM marketing.touches t WHERE t.landing_page_id = p.id AND t.kind = 'visit'))
      ORDER BY p.updated_at DESC) FROM marketing.landing_pages p WHERE p.tenant_id = p_tenant), '[]'::json),
    'url', accounting.app_url() || '/lp/');
END;
$$;

CREATE FUNCTION marketing.page_detail(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p marketing.landing_pages;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO p FROM marketing.landing_pages WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Page not found'; END IF;
  RETURN json_build_object('page', row_to_json(p), 'url', accounting.app_url() || '/lp/' || p.slug,
    'company', marketing.company_name(p_tenant),
    'leads', coalesce((SELECT json_agg(r) FROM (
      SELECT l.id, l.name, l.email, l.status, t.at, t.utm_source, t.utm_campaign
      FROM marketing.touches t JOIN crm.leads l ON l.id = t.lead_id
      WHERE t.landing_page_id = p.id AND t.kind = 'form' ORDER BY t.at DESC LIMIT 50) r), '[]'::json),
    'sources', coalesce((SELECT json_agg(r) FROM (
      SELECT coalesce(utm_source, 'direct') AS source, count(*) FILTER (WHERE kind = 'visit') AS visits, count(*) FILTER (WHERE kind = 'form') AS leads
      FROM marketing.touches WHERE landing_page_id = p.id GROUP BY 1 ORDER BY 2 DESC LIMIT 10) r), '[]'::json));
END;
$$;

CREATE FUNCTION marketing.save_page(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_slug TEXT := lower(btrim(coalesce(p_data->>'slug', '')));
  v_blocks JSONB := coalesce(p_data->'blocks', '[]'::jsonb);
  v_desc TEXT := nullif(btrim(coalesce(p_data->>'description', '')), '');
  v_thanks TEXT := nullif(btrim(coalesce(p_data->>'thanks', '')), '');
  v_utm TEXT := marketing.utm_key(p_data->>'utm_campaign');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 150 THEN RAISE EXCEPTION 'Give the page a title (up to 150 characters)'; END IF;
  IF v_slug !~ '^[a-z0-9][a-z0-9-]{1,58}[a-z0-9]$' THEN
    RAISE EXCEPTION 'The web address can use lower case letters, numbers and dashes (3 to 60 characters)';
  END IF;
  IF length(v_desc) > 300 OR length(v_thanks) > 500 THEN RAISE EXCEPTION 'Keep the description under 300 characters and the thank-you note under 500'; END IF;
  PERFORM marketing.check_page_blocks(v_blocks);
  BEGIN
    IF p_id IS NULL THEN
      IF (SELECT count(*) FROM marketing.landing_pages WHERE tenant_id = p_tenant) >= 200 THEN RAISE EXCEPTION 'You have 200 pages. Delete some to make room.'; END IF;
      INSERT INTO marketing.landing_pages (tenant_id, slug, title, description, blocks, thanks, utm_campaign)
      VALUES (p_tenant, v_slug, v_title, v_desc, v_blocks, v_thanks, v_utm) RETURNING id INTO v_id;
    ELSE
      UPDATE marketing.landing_pages SET slug = v_slug, title = v_title, description = v_desc, blocks = v_blocks, thanks = v_thanks,
        utm_campaign = v_utm, updated_at = now()
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
      IF v_id IS NULL THEN RAISE EXCEPTION 'Page not found'; END IF;
    END IF;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'That web address is taken. Try another.';
  END;
  RETURN v_id;
END;
$$;

CREATE FUNCTION marketing.publish_page(p_tenant UUID, p_id UUID, p_publish BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE marketing.landing_pages SET status = CASE WHEN p_publish THEN 'published' ELSE 'draft' END,
    published_at = CASE WHEN p_publish THEN coalesce(published_at, now()) ELSE published_at END, updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Page not found'; END IF;
END;
$$;

CREATE FUNCTION marketing.delete_page(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM marketing.landing_pages WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Page not found'; END IF;
END;
$$;

-- Public: a published page, as the visitor sees it
CREATE FUNCTION marketing.public_page(p_slug TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p marketing.landing_pages;
  st marketing.settings;
BEGIN
  SELECT * INTO p FROM marketing.landing_pages WHERE slug = lower(coalesce(p_slug, '')) AND status = 'published';
  IF NOT FOUND THEN RAISE EXCEPTION 'Page not found'; END IF;
  SELECT * INTO st FROM marketing.settings WHERE tenant_id = p.tenant_id;
  RETURN json_build_object('slug', p.slug, 'title', p.title, 'description', p.description, 'blocks', p.blocks,
    'thanks', coalesce(p.thanks, 'Thanks. We''ll be in touch soon.'), 'company', marketing.company_name(p.tenant_id),
    'button_color', coalesce(st.button_color, '#5145e5'), 'address', st.physical_address);
END;
$$;

CREATE FUNCTION marketing.page_view(p_slug TEXT, p_visitor TEXT, p_utm JSONB, p_referrer TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p marketing.landing_pages;
  v_visitor TEXT := CASE WHEN coalesce(p_visitor, '') ~ '^[0-9a-f-]{16,40}$' THEN p_visitor END;
BEGIN
  SELECT * INTO p FROM marketing.landing_pages WHERE slug = lower(coalesce(p_slug, '')) AND status = 'published';
  IF NOT FOUND THEN RETURN; END IF;
  UPDATE marketing.landing_pages SET views = views + 1 WHERE id = p.id;
  -- One visit per visitor every 30 minutes, and a daily ceiling so a page can't be flooded
  IF v_visitor IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM marketing.touches WHERE tenant_id = p.tenant_id AND visitor_id = v_visitor AND landing_page_id = p.id AND kind = 'visit' AND at > now() - interval '30 minutes')
    AND (SELECT count(*) FROM marketing.touches WHERE landing_page_id = p.id AND kind = 'visit' AND at > now() - interval '1 day') < 20000 THEN
    INSERT INTO marketing.touches (tenant_id, kind, visitor_id, utm_source, utm_medium, utm_campaign, utm_content, utm_term, referrer, landing_page_id)
    VALUES (p.tenant_id, 'visit', v_visitor, marketing.utm_part(p_utm, 'utm_source'), marketing.utm_part(p_utm, 'utm_medium'),
      coalesce(marketing.utm_part(p_utm, 'utm_campaign'), p.utm_campaign), marketing.utm_part(p_utm, 'utm_content'), marketing.utm_part(p_utm, 'utm_term'),
      left(nullif(btrim(coalesce(p_referrer, '')), ''), 300), p.id);
  END IF;
END;
$$;

-- Public: the form on a landing page. Creates a CRM lead and records where the person came from.
CREATE FUNCTION marketing.page_submit(p_slug TEXT, p_visitor TEXT, p_data JSONB, p_utm JSONB, p_referrer TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p marketing.landing_pages;
  v_visitor TEXT := CASE WHEN coalesce(p_visitor, '') ~ '^[0-9a-f-]{16,40}$' THEN p_visitor END;
  v_email TEXT := marketing.norm_email(p_data->>'email');
  v_name TEXT := left(nullif(btrim(coalesce(p_data->>'name', '')), ''), 200);
  v_phone TEXT := left(nullif(btrim(coalesce(p_data->>'phone', '')), ''), 40);
  v_company TEXT := left(nullif(btrim(coalesce(p_data->>'company', '')), ''), 200);
  v_message TEXT := left(nullif(btrim(coalesce(p_data->>'message', '')), ''), 4000);
  v_campaign TEXT;
  v_lead UUID;
  v_consent TEXT;
BEGIN
  SELECT * INTO p FROM marketing.landing_pages WHERE slug = lower(coalesce(p_slug, '')) AND status = 'published';
  IF NOT FOUND THEN RAISE EXCEPTION 'This page is no longer taking sign-ups'; END IF;
  IF v_email IS NULL THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF (SELECT count(*) FROM marketing.touches WHERE landing_page_id = p.id AND kind = 'form' AND at > now() - interval '1 hour') >= 300 THEN
    RAISE EXCEPTION 'Lots of people are signing up right now. Please try again in a few minutes.';
  END IF;
  IF (SELECT count(*) FROM marketing.touches WHERE landing_page_id = p.id AND kind = 'form' AND email = v_email AND at > now() - interval '1 day') >= 3 THEN
    RETURN json_build_object('thanks', coalesce(p.thanks, 'Thanks. We''ll be in touch soon.'));
  END IF;
  v_campaign := coalesce(marketing.utm_part(p_utm, 'utm_campaign'), p.utm_campaign,
    (SELECT t.utm_campaign FROM marketing.touches t WHERE v_visitor IS NOT NULL AND t.tenant_id = p.tenant_id AND t.visitor_id = v_visitor AND t.utm_campaign IS NOT NULL ORDER BY t.at LIMIT 1));

  -- Someone already being worked on gets a note, not a second lead
  SELECT id INTO v_lead FROM crm.leads WHERE tenant_id = p.tenant_id AND lower(email) = v_email AND status IN ('new', 'working')
    ORDER BY created_at DESC LIMIT 1;
  IF v_lead IS NULL THEN
    INSERT INTO crm.leads (tenant_id, name, email, phone, company_name, source, notes, status, from_form, campaign)
    VALUES (p.tenant_id, coalesce(v_name, split_part(v_email, '@', 1)), v_email, v_phone, v_company, 'Landing page',
      left(coalesce(v_message || E'\n\n', '') || 'Signed up on "' || p.title || '"', 4000), 'new', true, left(v_campaign, 100))
    RETURNING id INTO v_lead;
    UPDATE marketing.landing_pages SET leads = leads + 1 WHERE id = p.id;
  ELSE
    UPDATE crm.leads SET notes = left(coalesce(notes || E'\n\n', '') || 'Signed up again on "' || p.title || '"' || coalesce(': ' || v_message, ''), 4000),
      updated_at = now() WHERE id = v_lead;
  END IF;

  INSERT INTO marketing.touches (tenant_id, kind, visitor_id, email, lead_id, utm_source, utm_medium, utm_campaign, utm_content, utm_term, referrer, landing_page_id)
  VALUES (p.tenant_id, 'form', v_visitor, v_email, v_lead, marketing.utm_part(p_utm, 'utm_source'), marketing.utm_part(p_utm, 'utm_medium'),
    v_campaign, marketing.utm_part(p_utm, 'utm_content'), marketing.utm_part(p_utm, 'utm_term'), left(nullif(btrim(coalesce(p_referrer, '')), ''), 300), p.id);
  -- Earlier visits by the same browser now belong to this person, so first touch is right
  IF v_visitor IS NOT NULL THEN
    UPDATE marketing.touches SET email = v_email, lead_id = coalesce(lead_id, v_lead)
    WHERE tenant_id = p.tenant_id AND visitor_id = v_visitor AND email IS NULL;
  END IF;

  IF coalesce((p_data->>'consent')::boolean, false) THEN
    SELECT status INTO v_consent FROM marketing.consents WHERE tenant_id = p.tenant_id AND channel = 'email' AND address = v_email;
    IF v_consent IS DISTINCT FROM 'bounced' THEN
      INSERT INTO marketing.consents (tenant_id, channel, address, status, source, name)
      VALUES (p.tenant_id, 'email', v_email, 'subscribed', left('Landing page: ' || p.title, 300), v_name)
      ON CONFLICT (tenant_id, channel, address) DO UPDATE SET status = 'subscribed', source = excluded.source, updated_at = now();
    END IF;
  END IF;
  RETURN json_build_object('thanks', coalesce(p.thanks, 'Thanks. We''ll be in touch soon.'));
END;
$$;

-- ================================================================ Attribution and ROI

CREATE FUNCTION marketing.attribution(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN RAISE EXCEPTION 'Choose a start date on or before the end date'; END IF;
  WITH won AS (
    SELECT d.id, d.title, coalesce(d.value, 0) AS value, coalesce(d.closed_at, d.updated_at) AS closed_at, d.contact_id,
      lower(ct.email) AS c_email, marketing.utm_key(ct.campaign) AS c_campaign, ct.created_at AS c_created, ct.name AS contact
    FROM crm.deals d
    JOIN crm.stages s ON s.id = d.stage_id AND s.kind = 'won'
    LEFT JOIN crm.contacts ct ON ct.id = d.contact_id
    WHERE d.tenant_id = p_tenant AND coalesce(d.closed_at, d.updated_at)::date BETWEEN p_from AND p_to
  ), leads_for AS (
    SELECT w.id AS deal_id, l.id AS lead_id, marketing.utm_key(l.campaign) AS campaign, l.created_at
    FROM won w JOIN crm.leads l ON l.tenant_id = p_tenant
      AND (l.converted_deal_id = w.id OR (w.contact_id IS NOT NULL AND l.converted_contact_id = w.contact_id))
  ), t AS (
    SELECT w.id AS deal_id, x.utm_campaign AS key, x.at
    FROM won w JOIN marketing.touches x ON x.tenant_id = p_tenant AND x.at <= w.closed_at::timestamptz AND x.utm_campaign IS NOT NULL
      AND (x.contact_id = w.contact_id OR (w.c_email IS NOT NULL AND x.email = w.c_email)
        OR x.lead_id IN (SELECT lf.lead_id FROM leads_for lf WHERE lf.deal_id = w.id))
    UNION ALL
    -- The campaign saved on the CRM record counts as a touch when the record was made
    SELECT w.id, w.c_campaign, w.c_created::timestamptz FROM won w WHERE w.c_campaign IS NOT NULL
    UNION ALL
    SELECT lf.deal_id, lf.campaign, lf.created_at::timestamptz FROM leads_for lf WHERE lf.campaign IS NOT NULL
  ), firsts AS (
    SELECT DISTINCT ON (deal_id) deal_id, key FROM t ORDER BY deal_id, at ASC
  ), lasts AS (
    SELECT DISTINCT ON (deal_id) deal_id, key FROM t ORDER BY deal_id, at DESC
  ), spend AS (
    SELECT utm_campaign AS key, sum(amount) AS amount FROM marketing.spend
    WHERE tenant_id = p_tenant AND spent_on BETWEEN p_from AND p_to GROUP BY 1
    UNION ALL
    SELECT coalesce(utm_campaign, marketing.utm_key(name)), sum(cost) FROM marketing.campaigns
    WHERE tenant_id = p_tenant AND cost > 0 AND coalesce(sent_at, started_at, created_at)::date BETWEEN p_from AND p_to GROUP BY 1
  ), leads_by AS (
    SELECT utm_campaign AS key, count(DISTINCT coalesce(lead_id::text, email)) AS leads FROM marketing.touches
    WHERE tenant_id = p_tenant AND kind = 'form' AND utm_campaign IS NOT NULL AND at::date BETWEEN p_from AND p_to GROUP BY 1
  ), keys AS (
    SELECT key FROM firsts UNION SELECT key FROM lasts UNION SELECT key FROM spend UNION SELECT key FROM leads_by
  ), agg AS (
    SELECT k.key,
      coalesce((SELECT c.name FROM marketing.campaigns c WHERE c.tenant_id = p_tenant AND coalesce(c.utm_campaign, marketing.utm_key(c.name)) = k.key ORDER BY c.created_at DESC LIMIT 1),
        (SELECT p.title FROM marketing.landing_pages p WHERE p.tenant_id = p_tenant AND p.utm_campaign = k.key LIMIT 1)) AS label,
      (SELECT count(*) FROM firsts f WHERE f.key = k.key) AS first_deals,
      coalesce((SELECT sum(w.value) FROM firsts f JOIN won w ON w.id = f.deal_id WHERE f.key = k.key), 0) AS first_revenue,
      (SELECT count(*) FROM lasts l WHERE l.key = k.key) AS last_deals,
      coalesce((SELECT sum(w.value) FROM lasts l JOIN won w ON w.id = l.deal_id WHERE l.key = k.key), 0) AS last_revenue,
      coalesce((SELECT sum(s.amount) FROM spend s WHERE s.key = k.key), 0) AS spend,
      coalesce((SELECT b.leads FROM leads_by b WHERE b.key = k.key), 0) AS leads,
      (SELECT json_build_object('sent', sum((marketing.campaign_stats(c.id)->>'sent')::int), 'opened', sum((marketing.campaign_stats(c.id)->>'opened')::int),
         'clicked', sum((marketing.campaign_stats(c.id)->>'clicked')::int))
       FROM marketing.campaigns c WHERE c.tenant_id = p_tenant AND c.status IN ('sending', 'sent') AND coalesce(c.utm_campaign, marketing.utm_key(c.name)) = k.key) AS email
    FROM keys k WHERE k.key IS NOT NULL
  )
  SELECT json_build_object(
    'from', p_from, 'to', p_to,
    'currency', accounting.base_currency(p_tenant),
    'won', (SELECT count(*) FROM won),
    'revenue', coalesce((SELECT sum(value) FROM won), 0),
    'attributed', (SELECT count(*) FROM firsts),
    'spend', coalesce((SELECT sum(amount) FROM spend), 0),
    'campaigns', coalesce((SELECT json_agg(json_build_object('key', r.key, 'label', r.label, 'first_deals', r.first_deals, 'first_revenue', r.first_revenue,
        'last_deals', r.last_deals, 'last_revenue', r.last_revenue, 'spend', r.spend, 'leads', r.leads, 'email', r.email,
        'roi_first', CASE WHEN r.spend > 0 THEN round((r.first_revenue - r.spend) / r.spend, 4) END,
        'roi_last', CASE WHEN r.spend > 0 THEN round((r.last_revenue - r.spend) / r.spend, 4) END)
      ORDER BY greatest(r.first_revenue, r.last_revenue) DESC, r.spend DESC, r.key) FROM agg r), '[]'::json),
    'deals', coalesce((SELECT json_agg(json_build_object('id', w.id, 'title', w.title, 'contact', w.contact, 'value', w.value, 'closed_at', w.closed_at,
        'first', (SELECT f.key FROM firsts f WHERE f.deal_id = w.id), 'last', (SELECT l.key FROM lasts l WHERE l.deal_id = w.id),
        'touches', (SELECT count(*) FROM t WHERE t.deal_id = w.id)) ORDER BY w.closed_at DESC) FROM won w), '[]'::json),
    'spend_rows', coalesce((SELECT json_agg(json_build_object('id', s.id, 'utm_campaign', s.utm_campaign, 'amount', s.amount, 'spent_on', s.spent_on, 'note', s.note)
      ORDER BY s.spent_on DESC) FROM marketing.spend s WHERE s.tenant_id = p_tenant AND s.spent_on BETWEEN p_from AND p_to), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION marketing.save_spend(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_key TEXT := marketing.utm_key(p_data->>'utm_campaign');
  v_amount NUMERIC := nullif(p_data->>'amount', '')::numeric;
  v_on DATE := coalesce(nullif(p_data->>'spent_on', '')::date, current_date);
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_key IS NULL THEN RAISE EXCEPTION 'Enter the campaign tag, the utm_campaign in your links'; END IF;
  IF v_amount IS NULL OR v_amount <= 0 OR v_amount > 100000000 THEN RAISE EXCEPTION 'Enter how much was spent'; END IF;
  IF length(p_data->>'note') > 200 THEN RAISE EXCEPTION 'Keep the note under 200 characters'; END IF;
  INSERT INTO marketing.spend (tenant_id, utm_campaign, amount, spent_on, note)
  VALUES (p_tenant, v_key, round(v_amount, 2), v_on, nullif(btrim(coalesce(p_data->>'note', '')), '')) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE FUNCTION marketing.delete_spend(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM marketing.spend WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- ================================================================ Portal

CREATE FUNCTION marketing.portal_url(p_key TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT accounting.app_url() || '/portal?c=' || p_key $$;

CREATE FUNCTION marketing.portal_settings_row(p_tenant UUID)
RETURNS marketing.portal_settings LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  ps marketing.portal_settings;
BEGIN
  INSERT INTO marketing.portal_settings (tenant_id) VALUES (p_tenant) ON CONFLICT (tenant_id) DO NOTHING;
  SELECT * INTO ps FROM marketing.portal_settings WHERE tenant_id = p_tenant;
  RETURN ps;
END;
$$;

CREATE FUNCTION marketing.portal_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  ps marketing.portal_settings;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  ps := marketing.portal_settings_row(p_tenant);
  RETURN json_build_object(
    'settings', json_build_object('key', ps.key, 'enabled', ps.enabled, 'welcome', ps.welcome, 'url', marketing.portal_url(ps.key)),
    'email_connected', accounting.email_connected(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'role', marketing.role_in(p_tenant),
    'users', coalesce((SELECT json_agg(json_build_object('id', u.id, 'kind', u.kind, 'name', u.name, 'email', u.email, 'status', u.status,
        'customer', cu.name, 'contact', ct.name, 'vendor', v.name, 'invited_at', u.invited_at, 'invite_sent_at', u.invite_sent_at,
        'last_login_at', u.last_login_at) ORDER BY u.kind, u.name)
      FROM marketing.portal_users u
      LEFT JOIN accounting.customers cu ON cu.id = u.customer_id
      LEFT JOIN crm.contacts ct ON ct.id = u.contact_id
      LEFT JOIN accounting.vendors v ON v.id = u.vendor_id
      WHERE u.tenant_id = p_tenant), '[]'::json),
    'customers', coalesce((SELECT json_agg(json_build_object('id', c.id, 'name', c.name, 'email', c.email) ORDER BY c.name)
      FROM accounting.customers c WHERE c.tenant_id = p_tenant AND c.is_active), '[]'::json),
    'contacts', coalesce((SELECT json_agg(json_build_object('id', c.id, 'name', c.name, 'email', c.email, 'customer_id', c.customer_id) ORDER BY c.name)
      FROM crm.contacts c WHERE c.tenant_id = p_tenant AND c.email IS NOT NULL), '[]'::json),
    'vendors', coalesce((SELECT json_agg(json_build_object('id', v.id, 'name', v.name, 'email', v.email) ORDER BY v.name)
      FROM accounting.vendors v WHERE v.tenant_id = p_tenant AND v.is_active), '[]'::json)
  );
END;
$$;

CREATE FUNCTION marketing.portal_save_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_welcome TEXT := nullif(btrim(coalesce(p_data->>'welcome', '')), '');
BEGIN
  PERFORM marketing.require_admin(p_tenant);
  IF length(v_welcome) > 500 THEN RAISE EXCEPTION 'Keep the welcome note under 500 characters'; END IF;
  PERFORM marketing.portal_settings_row(p_tenant);
  UPDATE marketing.portal_settings SET enabled = coalesce((p_data->>'enabled')::boolean, enabled), welcome = v_welcome, updated_at = now()
  WHERE tenant_id = p_tenant;
  IF NOT coalesce((p_data->>'enabled')::boolean, true) THEN
    UPDATE marketing.portal_sessions SET revoked_at = now() WHERE tenant_id = p_tenant AND revoked_at IS NULL;
  END IF;
END;
$$;

-- Queues the email that tells someone they can use the portal (or their sign-in link)
CREATE FUNCTION marketing.portal_email(p_user marketing.portal_users, p_link TEXT, p_invite BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  company TEXT := marketing.company_name(p_user.tenant_id);
  hello TEXT := 'Hello ' || coalesce(marketing.first_name(p_user.name), 'there') || ',';
  v_subject TEXT;
  v_text TEXT;
  v_button TEXT;
  v_line TEXT;
BEGIN
  IF p_invite THEN
    v_subject := company || ' has given you access to their portal';
    v_line := 'You can now see your ' || CASE WHEN p_user.kind = 'supplier' THEN 'purchase orders, bills and payments' ELSE 'invoices, statements and payments' END
      || ' with ' || company || ' online, any time. Sign in with this email address and we will send you a one-time link. No password needed.';
    v_button := 'Open the portal';
  ELSE
    v_subject := 'Your sign-in link for ' || company;
    v_line := 'Use the button below to sign in to the ' || company || ' portal. The link works once and expires in 15 minutes. If you didn''t ask for it, you can ignore this email.';
    v_button := 'Sign in';
  END IF;
  v_text := hello || E'\n\n' || v_line || E'\n\n' || v_button || ': ' || p_link || E'\n\n' || company;
  INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
  VALUES (p_user.tenant_id, 'transactional', 'email', p_user.email, p_user.name, v_subject, v_text,
    '<!doctype html><html lang="en"><body style="margin:0;padding:24px 12px;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;color:#17171c;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;margin:0 auto;background:#ffffff;border-radius:12px;"><tr><td style="padding:28px 32px;font-size:16px;line-height:1.6;">'
    || '<p style="margin:0 0 16px;">' || marketing.esc(hello) || '</p><p style="margin:0 0 20px;">' || marketing.esc(v_line) || '</p>'
    || '<p style="margin:0 0 24px;"><a href="' || marketing.esc(p_link) || '" style="display:inline-block;padding:12px 22px;background:#5145e5;color:#ffffff;text-decoration:none;font-weight:600;border-radius:8px;">'
    || v_button || '</a></p><p style="margin:0;color:#6b6b7a;font-size:13px;">' || marketing.esc(company) || '</p></td></tr></table></body></html>',
    NULL);
END;
$$;

CREATE FUNCTION marketing.portal_invite(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_kind TEXT := p_data->>'kind';
  v_customer UUID := marketing.uuid_or_null(p_data->>'customer_id');
  v_contact UUID := marketing.uuid_or_null(p_data->>'contact_id');
  v_vendor UUID := marketing.uuid_or_null(p_data->>'vendor_id');
  v_email TEXT := marketing.norm_email(p_data->>'email');
  v_name TEXT := nullif(btrim(coalesce(p_data->>'name', '')), '');
  v_send BOOLEAN := coalesce((p_data->>'send')::boolean, true);
  ps marketing.portal_settings;
  u marketing.portal_users;
  emailed BOOLEAN := false;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_kind NOT IN ('customer', 'supplier') THEN RAISE EXCEPTION 'Choose a customer or a supplier'; END IF;
  IF v_kind = 'supplier' THEN
    SELECT coalesce(v_name, name), coalesce(v_email, marketing.norm_email(email)) INTO v_name, v_email FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose a supplier'; END IF;
    v_customer := NULL; v_contact := NULL;
  ELSIF v_contact IS NOT NULL THEN
    SELECT coalesce(v_name, name), coalesce(v_email, marketing.norm_email(email)), coalesce(v_customer, customer_id)
      INTO v_name, v_email, v_customer FROM crm.contacts WHERE id = v_contact AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose a contact'; END IF;
    v_vendor := NULL;
  ELSE
    SELECT coalesce(v_name, name), coalesce(v_email, marketing.norm_email(email)) INTO v_name, v_email FROM accounting.customers WHERE id = v_customer AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose a customer or contact'; END IF;
    SELECT id INTO v_contact FROM crm.contacts WHERE tenant_id = p_tenant AND customer_id = v_customer AND lower(email) = v_email LIMIT 1;
    v_vendor := NULL;
  END IF;
  IF v_customer IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_customer AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;
  IF v_email IS NULL THEN RAISE EXCEPTION 'Add an email address. It is how they sign in.'; END IF;
  IF (SELECT count(*) FROM marketing.portal_users WHERE tenant_id = p_tenant) >= 5000 THEN RAISE EXCEPTION 'You have 5000 portal users. Remove some to make room.'; END IF;

  ps := marketing.portal_settings_row(p_tenant);
  BEGIN
    INSERT INTO marketing.portal_users (tenant_id, kind, customer_id, contact_id, vendor_id, email, name)
    VALUES (p_tenant, v_kind, v_customer, v_contact, v_vendor, v_email, left(v_name, 200))
    RETURNING * INTO u;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION '% already has portal access', v_email;
  END;

  IF v_send AND NOT coalesce(demo.is_demo_tenant(p_tenant), false) AND accounting.email_connected()
    AND (SELECT count(*) FROM marketing.portal_users WHERE tenant_id = p_tenant AND invite_sent_at > now() - interval '1 day') < 200 THEN
    PERFORM marketing.portal_email(u, marketing.portal_url(ps.key), true);
    UPDATE marketing.portal_users SET invite_sent_at = now() WHERE id = u.id;
    emailed := true;
  END IF;
  RETURN json_build_object('id', u.id, 'emailed', emailed, 'url', marketing.portal_url(ps.key));
END;
$$;

CREATE FUNCTION marketing.portal_set_status(p_tenant UUID, p_user UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('active', 'disabled') THEN RAISE EXCEPTION 'Choose active or turned off'; END IF;
  UPDATE marketing.portal_users SET status = p_status WHERE id = p_user AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_status = 'disabled' THEN
    UPDATE marketing.portal_sessions SET revoked_at = now() WHERE user_id = p_user AND revoked_at IS NULL;
    DELETE FROM marketing.portal_tokens WHERE user_id = p_user AND used_at IS NULL;
  END IF;
END;
$$;

CREATE FUNCTION marketing.portal_remove(p_tenant UUID, p_user UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM marketing.portal_users WHERE id = p_user AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

CREATE FUNCTION marketing.portal_resend_invite(p_tenant UUID, p_user UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  u marketing.portal_users;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO u FROM marketing.portal_users WHERE id = p_user AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF u.status <> 'active' THEN RAISE EXCEPTION 'Turn their access back on first'; END IF;
  PERFORM marketing.ready_to_send(p_tenant);
  IF u.invite_sent_at > now() - interval '10 minutes' THEN RAISE EXCEPTION 'An invitation went out a few minutes ago. Give it a little time.'; END IF;
  PERFORM marketing.portal_email(u, marketing.portal_url((marketing.portal_settings_row(p_tenant)).key), true);
  UPDATE marketing.portal_users SET invite_sent_at = now() WHERE id = u.id;
END;
$$;

-- Staff: a read-only look at the portal exactly as this person sees it. No email involved.
CREATE FUNCTION marketing.portal_preview(p_tenant UUID, p_user UUID)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  raw TEXT := marketing.new_token(32);
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM marketing.portal_users WHERE id = p_user AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM marketing.portal_settings_row(p_tenant);
  INSERT INTO marketing.portal_tokens (tenant_id, user_id, token_hash, preview, expires_at, created_by)
  VALUES (p_tenant, p_user, marketing.sha(raw), true, now() + interval '15 minutes', auth.uid());
  RETURN raw;
END;
$$;

-- ---------------------------------------------------------------- Portal: public side

CREATE FUNCTION marketing.portal_company(p_key TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  ps marketing.portal_settings;
BEGIN
  SELECT * INTO ps FROM marketing.portal_settings WHERE key = coalesce(p_key, '') AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This portal is not available'; END IF;
  RETURN json_build_object('company', marketing.company_name(ps.tenant_id), 'welcome', ps.welcome,
    'is_demo', coalesce(demo.is_demo_tenant(ps.tenant_id), false));
END;
$$;

-- Always answers the same way, so nobody can find out who has access
CREATE FUNCTION marketing.portal_request_link(p_key TEXT, p_email TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  ps marketing.portal_settings;
  u marketing.portal_users;
  v_email TEXT := marketing.norm_email(p_email);
  raw TEXT;
  is_demo BOOLEAN;
BEGIN
  SELECT * INTO ps FROM marketing.portal_settings WHERE key = coalesce(p_key, '') AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This portal is not available'; END IF;
  IF v_email IS NULL THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  is_demo := coalesce(demo.is_demo_tenant(ps.tenant_id), false);
  SELECT * INTO u FROM marketing.portal_users WHERE tenant_id = ps.tenant_id AND email = v_email AND status = 'active';
  IF FOUND AND NOT is_demo AND accounting.email_connected()
    AND (SELECT count(*) FROM marketing.portal_tokens WHERE user_id = u.id AND NOT preview AND created_at > now() - interval '15 minutes') < 3
    AND (SELECT count(*) FROM marketing.portal_tokens WHERE tenant_id = ps.tenant_id AND NOT preview AND created_at > now() - interval '1 hour') < 300 THEN
    raw := marketing.new_token(32);
    INSERT INTO marketing.portal_tokens (tenant_id, user_id, token_hash, expires_at)
    VALUES (ps.tenant_id, u.id, marketing.sha(raw), now() + interval '15 minutes');
    PERFORM marketing.portal_email(u, accounting.app_url() || '/portal/verify?t=' || raw, false);
  END IF;
  RETURN json_build_object('ok', true, 'demo', is_demo);
END;
$$;

CREATE FUNCTION marketing.portal_verify(p_token TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  tk marketing.portal_tokens;
  raw TEXT;
  v_expires TIMESTAMPTZ;
  v_key TEXT;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This sign-in link is not valid. Ask for a new one.'; END IF;
  SELECT * INTO tk FROM marketing.portal_tokens WHERE token_hash = marketing.sha(p_token) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This sign-in link is not valid. Ask for a new one.'; END IF;
  IF tk.used_at IS NOT NULL THEN RAISE EXCEPTION 'This sign-in link has already been used. Ask for a new one.'; END IF;
  IF tk.expires_at < now() THEN RAISE EXCEPTION 'This sign-in link has expired. Links work for 15 minutes, so ask for a new one.'; END IF;
  SELECT ps.key INTO v_key FROM marketing.portal_users u JOIN marketing.portal_settings ps ON ps.tenant_id = u.tenant_id
  WHERE u.id = tk.user_id AND u.status = 'active' AND ps.enabled;
  IF v_key IS NULL THEN RAISE EXCEPTION 'Your access to this portal has been turned off'; END IF;
  UPDATE marketing.portal_tokens SET used_at = now() WHERE id = tk.id;
  raw := marketing.new_token(32);
  v_expires := now() + CASE WHEN tk.preview THEN interval '1 hour' ELSE interval '7 days' END;
  INSERT INTO marketing.portal_sessions (tenant_id, user_id, token_hash, preview, expires_at)
  VALUES (tk.tenant_id, tk.user_id, marketing.sha(raw), tk.preview, v_expires);
  IF NOT tk.preview THEN UPDATE marketing.portal_users SET last_login_at = now() WHERE id = tk.user_id; END IF;
  RETURN json_build_object('session', raw, 'expires_at', v_expires, 'preview', tk.preview, 'key', v_key);
END;
$$;

-- The signed-in portal user, from their session token. Everything below starts here.
CREATE FUNCTION marketing.portal_who(p_session TEXT)
RETURNS TABLE (w_user UUID, w_tenant UUID, w_kind TEXT, w_customer UUID, w_contact UUID, w_vendor UUID, w_email TEXT, w_name TEXT,
  w_preview BOOLEAN, w_session UUID, w_key TEXT)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF coalesce(p_session, '') !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Please sign in again' USING ERRCODE = '28000'; END IF;
  RETURN QUERY
    SELECT u.id, u.tenant_id, u.kind, u.customer_id, u.contact_id, u.vendor_id, u.email, u.name, s.preview, s.id, ps.key
    FROM marketing.portal_sessions s
    JOIN marketing.portal_users u ON u.id = s.user_id AND u.status = 'active'
    JOIN marketing.portal_settings ps ON ps.tenant_id = u.tenant_id AND ps.enabled
    WHERE s.token_hash = marketing.sha(p_session) AND s.revoked_at IS NULL AND s.expires_at > now();
  IF NOT FOUND THEN RAISE EXCEPTION 'Please sign in again' USING ERRCODE = '28000'; END IF;
  UPDATE marketing.portal_sessions SET last_seen_at = now() WHERE token_hash = marketing.sha(p_session) AND last_seen_at < now() - interval '5 minutes';
END;
$$;

CREATE FUNCTION marketing.portal_me(p_session TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  RETURN json_build_object('kind', me.w_kind, 'name', me.w_name, 'email', me.w_email, 'preview', me.w_preview, 'key', me.w_key,
    'company', marketing.company_name(me.w_tenant),
    'welcome', (SELECT welcome FROM marketing.portal_settings WHERE tenant_id = me.w_tenant),
    'address', (SELECT physical_address FROM marketing.settings WHERE tenant_id = me.w_tenant),
    'has_account', me.w_customer IS NOT NULL OR me.w_vendor IS NOT NULL,
    'currency', accounting.base_currency(me.w_tenant),
    'owed', CASE WHEN me.w_kind = 'customer' THEN (SELECT coalesce(sum(i.amount - i.amount_paid - i.amount_credited), 0) FROM accounting.invoices i
      WHERE i.tenant_id = me.w_tenant AND i.customer_id = me.w_customer AND i.status IN ('sent', 'partial')) END,
    'overdue', CASE WHEN me.w_kind = 'customer' THEN (SELECT count(*) FROM accounting.invoices i
      WHERE i.tenant_id = me.w_tenant AND i.customer_id = me.w_customer AND i.status IN ('sent', 'partial') AND coalesce(i.due_date, i.invoice_date) < current_date) END,
    'unpaid_bills', CASE WHEN me.w_kind = 'supplier' THEN (SELECT coalesce(sum(b.amount - b.amount_paid), 0) FROM accounting.bills b
      WHERE b.tenant_id = me.w_tenant AND b.vendor_id = me.w_vendor AND b.status IN ('open', 'partial')) END,
    'open_orders', CASE WHEN me.w_kind = 'supplier' THEN (SELECT count(*) FROM accounting.purchase_orders p
      WHERE p.tenant_id = me.w_tenant AND p.vendor_id = me.w_vendor AND p.status NOT IN ('draft', 'billed', 'cancelled', 'rejected')) END);
END;
$$;

CREATE FUNCTION marketing.portal_invoices(p_session TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me RECORD;
  online BOOLEAN;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'customer' OR me.w_customer IS NULL THEN RETURN '[]'::json; END IF;
  online := accounting.online_payments_on(me.w_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('id', i.id, 'number', i.invoice_number, 'date', i.invoice_date, 'due', i.due_date,
      'amount', i.amount, 'paid', i.amount_paid + i.amount_credited, 'balance', i.amount - i.amount_paid - i.amount_credited,
      'currency', coalesce(nullif(i.currency, ''), accounting.base_currency(me.w_tenant)), 'status', i.status,
      'overdue', i.status IN ('sent', 'partial') AND coalesce(i.due_date, i.invoice_date) < current_date,
      'pay_url', CASE WHEN online AND i.status IN ('sent', 'partial') AND i.amount - i.amount_paid - i.amount_credited > 0
        THEN '/pay/' || accounting.pay_token(me.w_tenant, i.id) END)
    ORDER BY i.invoice_date DESC, i.invoice_number DESC)
    FROM accounting.invoices i
    WHERE i.tenant_id = me.w_tenant AND i.customer_id = me.w_customer AND i.status IN ('sent', 'partial', 'paid')), '[]'::json);
END;
$$;

CREATE FUNCTION marketing.portal_invoice(p_session TEXT, p_id UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me RECORD;
  i accounting.invoices;
  cu accounting.customers;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  SELECT * INTO i FROM accounting.invoices
  WHERE id = p_id AND tenant_id = me.w_tenant AND customer_id = me.w_customer AND me.w_kind = 'customer' AND status IN ('sent', 'partial', 'paid');
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  SELECT * INTO cu FROM accounting.customers WHERE id = i.customer_id;
  RETURN json_build_object('id', i.id, 'number', i.invoice_number, 'date', i.invoice_date, 'due', i.due_date, 'status', i.status,
    'description', i.description, 'lines', coalesce(i.line_items, '[]'::jsonb), 'subtotal', coalesce(i.subtotal, i.amount), 'tax', coalesce(i.tax_amount, 0),
    'amount', i.amount, 'paid', i.amount_paid + i.amount_credited, 'balance', i.amount - i.amount_paid - i.amount_credited,
    'currency', coalesce(nullif(i.currency, ''), accounting.base_currency(me.w_tenant)),
    'customer', json_build_object('name', coalesce(cu.name, i.customer_name), 'email', coalesce(cu.email, i.customer_email), 'address', cu.address),
    'company', marketing.company_name(me.w_tenant),
    'company_address', (SELECT physical_address FROM marketing.settings WHERE tenant_id = me.w_tenant),
    'pay_url', CASE WHEN accounting.online_payments_on(me.w_tenant) AND i.status IN ('sent', 'partial') AND i.amount - i.amount_paid - i.amount_credited > 0
      THEN '/pay/' || accounting.pay_token(me.w_tenant, i.id) END);
END;
$$;

CREATE FUNCTION marketing.portal_statement(p_session TEXT, p_from DATE, p_to DATE)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'customer' OR me.w_customer IS NULL THEN RAISE EXCEPTION 'There is no account to show a statement for'; END IF;
  IF coalesce(p_to, current_date) - coalesce(p_from, current_date - 365) > 1100 THEN RAISE EXCEPTION 'Choose up to three years at a time'; END IF;
  RETURN accounting.customer_statement(me.w_tenant, me.w_customer, coalesce(p_from, current_date - 365), coalesce(p_to, current_date));
END;
$$;

CREATE FUNCTION marketing.portal_payments(p_session TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind = 'customer' THEN
    RETURN coalesce((SELECT json_agg(json_build_object('date', p.payment_date, 'amount', p.amount, 'reference', p.reference, 'number', i.invoice_number,
        'currency', coalesce(nullif(i.currency, ''), accounting.base_currency(me.w_tenant))) ORDER BY p.payment_date DESC, p.created_at DESC)
      FROM accounting.payments p JOIN accounting.invoices i ON i.id = p.invoice_id
      WHERE p.tenant_id = me.w_tenant AND i.customer_id = me.w_customer AND p.voided_at IS NULL AND NOT coalesce(p.is_write_off, false)), '[]'::json);
  END IF;
  RETURN coalesce((SELECT json_agg(json_build_object('date', p.payment_date, 'amount', p.amount, 'reference', p.reference, 'number', b.bill_number,
      'vendor_ref', b.vendor_ref, 'currency', coalesce(nullif(b.currency, ''), accounting.base_currency(me.w_tenant))) ORDER BY p.payment_date DESC, p.created_at DESC)
    FROM accounting.payments p JOIN accounting.bills b ON b.id = p.bill_id
    WHERE p.tenant_id = me.w_tenant AND b.vendor_id = me.w_vendor AND p.voided_at IS NULL AND NOT coalesce(p.is_write_off, false)), '[]'::json);
END;
$$;

CREATE FUNCTION marketing.portal_tickets(p_session TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  RETURN coalesce((SELECT json_agg(json_build_object('number', t.number, 'subject', t.subject, 'status', t.status,
      'created_at', t.created_at, 'updated_at', t.updated_at) ORDER BY t.created_at DESC)
    FROM chat.tickets t
    WHERE t.tenant_id = me.w_tenant AND t.merged_into IS NULL
      AND ((me.w_contact IS NOT NULL AND t.contact_id = me.w_contact) OR lower(t.customer_email) = me.w_email)), '[]'::json);
END;
$$;

CREATE FUNCTION marketing.portal_raise_ticket(p_session TEXT, p_subject TEXT, p_description TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me RECORD;
  made chat.tickets;
  v_subject TEXT := btrim(coalesce(p_subject, ''));
  v_body TEXT := btrim(coalesce(p_description, ''));
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_preview THEN RAISE EXCEPTION 'This is a preview, so nothing is sent or saved'; END IF;
  IF length(v_subject) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Add a short subject (up to 200 characters)'; END IF;
  IF length(v_body) > 4000 THEN RAISE EXCEPTION 'Keep the message under 4000 characters'; END IF;
  IF (SELECT count(*) FROM chat.tickets WHERE tenant_id = me.w_tenant AND channel = 'web' AND lower(customer_email) = me.w_email
      AND created_at > now() - interval '1 day') >= 10 THEN
    RAISE EXCEPTION 'You have sent 10 requests today. We''ll get back to you on those first.';
  END IF;
  made := chat.create_ticket(me.w_tenant, jsonb_build_object('subject', v_subject, 'description', nullif(v_body, ''), 'priority', 'normal',
    'type', 'question', 'channel', 'web', 'customer_name', left(me.w_name, 100), 'customer_email', me.w_email,
    'contact_id', me.w_contact, 'tags', jsonb_build_array('portal')), NULL);
  RETURN json_build_object('number', made.number);
END;
$$;

CREATE FUNCTION marketing.portal_supplier(p_session TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me RECORD;
  v accounting.vendors;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'supplier' THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO v FROM accounting.vendors WHERE id = me.w_vendor AND tenant_id = me.w_tenant;
  RETURN json_build_object(
    'vendor', json_build_object('name', v.name, 'email', v.email, 'phone', v.phone, 'address', v.address),
    'orders', coalesce((SELECT json_agg(json_build_object('id', p.id, 'number', p.po_number, 'date', p.order_date, 'expected', p.expected_date,
        'status', p.status, 'amount', p.amount, 'currency', coalesce(nullif(p.currency, ''), accounting.base_currency(me.w_tenant)),
        'lines', coalesce(p.line_items, '[]'::jsonb), 'notes', p.notes) ORDER BY p.order_date DESC, p.po_number DESC)
      FROM accounting.purchase_orders p WHERE p.tenant_id = me.w_tenant AND p.vendor_id = me.w_vendor AND p.status <> 'draft'), '[]'::json),
    'bills', coalesce((SELECT json_agg(json_build_object('id', b.id, 'number', b.bill_number, 'vendor_ref', b.vendor_ref, 'date', b.bill_date,
        'due', b.due_date, 'status', b.status, 'amount', b.amount, 'paid', b.amount_paid, 'balance', b.amount - b.amount_paid,
        'currency', coalesce(nullif(b.currency, ''), accounting.base_currency(me.w_tenant)),
        'po', (SELECT po_number FROM accounting.purchase_orders WHERE id = b.po_id)) ORDER BY b.bill_date DESC)
      FROM accounting.bills b WHERE b.tenant_id = me.w_tenant AND b.vendor_id = me.w_vendor AND b.status <> 'draft'), '[]'::json));
END;
$$;

CREATE FUNCTION marketing.portal_update_vendor(p_session TEXT, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me RECORD;
  v_email TEXT := nullif(btrim(coalesce(p_data->>'email', '')), '');
  v_phone TEXT := nullif(btrim(coalesce(p_data->>'phone', '')), '');
  v_address TEXT := nullif(btrim(coalesce(p_data->>'address', '')), '');
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'supplier' THEN RAISE EXCEPTION 'Not found'; END IF;
  IF me.w_preview THEN RAISE EXCEPTION 'This is a preview, so nothing is saved'; END IF;
  IF v_email IS NOT NULL AND marketing.norm_email(v_email) IS NULL THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF length(v_phone) > 40 THEN RAISE EXCEPTION 'Keep the phone number under 40 characters'; END IF;
  IF length(v_address) > 500 THEN RAISE EXCEPTION 'Keep the address under 500 characters'; END IF;
  UPDATE accounting.vendors SET email = coalesce(marketing.norm_email(v_email), email), phone = v_phone, address = v_address
  WHERE id = me.w_vendor AND tenant_id = me.w_tenant;
END;
$$;

CREATE FUNCTION marketing.portal_logout(p_session TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF coalesce(p_session, '') !~ '^[0-9a-f]{64}$' THEN RETURN; END IF;
  UPDATE marketing.portal_sessions SET revoked_at = now() WHERE token_hash = marketing.sha(p_session) AND revoked_at IS NULL;
END;
$$;

-- ================================================================ Mobile: push notifications

-- Not a secret: browsers need it to subscribe
CREATE FUNCTION marketing.push_public_key()
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT 'BPVOXiCeeCNNDyKrovXFtIvjzf-tG87E2kYIElAuOW3odx-nh4gdhg0KOj07phzbVUq7tXPF13UmjIHe4jmMvlg'::text $$;

CREATE FUNCTION marketing.push_ready()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'vapid_private_key')
     AND EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'push_dispatch_secret');
$$;

CREATE FUNCTION marketing.push_status(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'company_enabled', coalesce((SELECT push_enabled FROM marketing.settings WHERE tenant_id = p_tenant), false),
    'platform_ready', marketing.push_ready(),
    'public_key', marketing.push_public_key(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'role', marketing.role_in(p_tenant),
    'devices', coalesce((SELECT json_agg(json_build_object('endpoint', s.endpoint, 'user_agent', s.user_agent, 'created_at', s.created_at, 'last_ok_at', s.last_ok_at)
      ORDER BY s.created_at DESC) FROM marketing.push_subscriptions s WHERE s.tenant_id = p_tenant AND s.user_id = auth.uid()), '[]'::json),
    'offline_synced', (SELECT count(*) FROM marketing.offline_ops WHERE tenant_id = p_tenant AND user_id = auth.uid() AND created_at > now() - interval '30 days'));
END;
$$;

CREATE FUNCTION marketing.push_set_company(p_tenant UUID, p_enabled BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM marketing.require_admin(p_tenant);
  INSERT INTO marketing.settings (tenant_id, push_enabled) VALUES (p_tenant, coalesce(p_enabled, false))
  ON CONFLICT (tenant_id) DO UPDATE SET push_enabled = excluded.push_enabled, updated_at = now();
  IF NOT coalesce(p_enabled, false) THEN
    DELETE FROM marketing.push_queue WHERE tenant_id = p_tenant AND status = 'queued';
  END IF;
END;
$$;

CREATE FUNCTION marketing.push_subscribe(p_tenant UUID, p_endpoint TEXT, p_p256dh TEXT, p_auth TEXT, p_agent TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN RAISE EXCEPTION 'Notifications are turned off in the demo account'; END IF;
  IF NOT coalesce((SELECT push_enabled FROM marketing.settings WHERE tenant_id = p_tenant), false) THEN
    RAISE EXCEPTION 'Notifications are switched off for this company. An owner or admin can turn them on.';
  END IF;
  IF coalesce(p_endpoint, '') !~ '^https://[^\s]+$' OR length(p_endpoint) > 1000
    OR coalesce(p_p256dh, '') !~ '^[A-Za-z0-9_-]{80,100}$' OR coalesce(p_auth, '') !~ '^[A-Za-z0-9_-]{16,32}$' THEN
    RAISE EXCEPTION 'This browser gave an address notifications can''t use';
  END IF;
  IF (SELECT count(*) FROM marketing.push_subscriptions WHERE user_id = auth.uid() AND endpoint <> p_endpoint) >= 10 THEN
    RAISE EXCEPTION 'Notifications are on for 10 devices. Turn them off on one first.';
  END IF;
  INSERT INTO marketing.push_subscriptions (tenant_id, user_id, endpoint, p256dh, auth, user_agent)
  VALUES (p_tenant, auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_agent, 300))
  ON CONFLICT (endpoint) DO UPDATE SET tenant_id = excluded.tenant_id, user_id = excluded.user_id, p256dh = excluded.p256dh,
    auth = excluded.auth, user_agent = excluded.user_agent;
END;
$$;

CREATE FUNCTION marketing.push_unsubscribe(p_endpoint TEXT)
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$ DELETE FROM marketing.push_subscriptions WHERE endpoint = p_endpoint AND user_id = auth.uid() $$;

CREATE FUNCTION marketing.push_test(p_tenant UUID)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT marketing.push_ready() THEN RAISE EXCEPTION 'Push isn''t set up for this workspace yet'; END IF;
  INSERT INTO marketing.push_queue (tenant_id, subscription_id, title, body, link)
  SELECT p_tenant, s.id, 'Notifications are working', 'You''ll get approvals and alerts here.', '/saas/today'
  FROM marketing.push_subscriptions s WHERE s.tenant_id = p_tenant AND s.user_id = auth.uid();
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'Turn notifications on for this device first'; END IF;
  RETURN n;
END;
$$;

-- App alerts (approvals, mentions, reminders) also go to the person's devices
CREATE FUNCTION marketing.push_from_notification()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  BEGIN
    IF NEW.user_id IS NOT NULL AND coalesce((SELECT push_enabled FROM marketing.settings WHERE tenant_id = NEW.tenant_id), false) THEN
      INSERT INTO marketing.push_queue (tenant_id, subscription_id, title, body, link)
      SELECT NEW.tenant_id, s.id, left(coalesce(NEW.title, 'Get-ly'), 200), left(NEW.body, 500), left(NEW.link, 500)
      FROM marketing.push_subscriptions s WHERE s.tenant_id = NEW.tenant_id AND s.user_id = NEW.user_id;
    END IF;
  EXCEPTION WHEN others THEN
    -- A notification must never fail because of push
    RAISE WARNING 'Push for notification % was skipped: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$$;
CREATE TRIGGER marketing_push AFTER INSERT ON crm.notifications FOR EACH ROW EXECUTE FUNCTION marketing.push_from_notification();

-- pg_cron, every minute: when something is waiting, ask the app to deliver it
CREATE FUNCTION marketing.push_dispatch()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  secret TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM marketing.push_queue WHERE status = 'queued' OR (status = 'sending' AND claimed_at < now() - interval '5 minutes')) THEN
    RETURN false;
  END IF;
  IF NOT marketing.push_ready() THEN RETURN false; END IF;
  SELECT decrypted_secret INTO secret FROM vault.decrypted_secrets WHERE name = 'push_dispatch_secret' LIMIT 1;
  PERFORM net.http_post(url := accounting.app_url() || '/api/push/dispatch', body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-dispatch-secret', secret), timeout_milliseconds := 20000);
  RETURN true;
END;
$$;

CREATE FUNCTION marketing.push_secret_ok(p_secret TEXT)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(length(p_secret) >= 32, false) AND EXISTS (
    SELECT 1 FROM vault.decrypted_secrets WHERE name = 'push_dispatch_secret' AND decrypted_secret = p_secret);
$$;

-- Called by /api/push/dispatch with the shared secret: the next notifications and the key to sign them
CREATE FUNCTION marketing.push_claim(p_secret TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  items JSON;
BEGIN
  IF NOT marketing.push_secret_ok(p_secret) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  WITH picked AS (
    SELECT q.id FROM marketing.push_queue q
    WHERE q.status = 'queued' OR (q.status = 'sending' AND q.claimed_at < now() - interval '5 minutes')
    ORDER BY q.id LIMIT 100 FOR UPDATE SKIP LOCKED
  ), claimed AS (
    UPDATE marketing.push_queue q SET status = 'sending', claimed_at = now(), attempts = attempts + 1
    FROM picked WHERE q.id = picked.id RETURNING q.*
  )
  SELECT json_agg(json_build_object('id', c.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth,
    'payload', json_build_object('title', c.title, 'body', c.body, 'link', c.link, 'tag', 'getly-' || c.id)))
  INTO items FROM claimed c JOIN marketing.push_subscriptions s ON s.id = c.subscription_id;
  RETURN json_build_object(
    'public_key', marketing.push_public_key(),
    'private_jwk', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'vapid_private_key' LIMIT 1),
    'subject', 'mailto:' || coalesce((SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1), 'support@get-ly.com'),
    'items', coalesce(items, '[]'::json));
END;
$$;

CREATE FUNCTION marketing.push_finish(p_secret TEXT, p_results JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r JSONB;
  q marketing.push_queue;
  sent INT := 0;
  gone INT := 0;
BEGIN
  IF NOT marketing.push_secret_ok(p_secret) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  IF jsonb_typeof(p_results) <> 'array' THEN RAISE EXCEPTION 'Results must be a list'; END IF;
  FOR r IN SELECT x FROM jsonb_array_elements(p_results) x LIMIT 200 LOOP
    SELECT * INTO q FROM marketing.push_queue WHERE id = (r->>'id')::bigint AND status = 'sending';
    CONTINUE WHEN NOT FOUND;
    IF coalesce((r->>'ok')::boolean, false) THEN
      UPDATE marketing.push_queue SET status = 'sent', sent_at = now(), error = NULL WHERE id = q.id;
      UPDATE marketing.push_subscriptions SET last_ok_at = now() WHERE id = q.subscription_id;
      sent := sent + 1;
    ELSIF (r->>'status') IN ('404', '410') THEN
      -- The browser dropped this subscription
      DELETE FROM marketing.push_subscriptions WHERE id = q.subscription_id;
      gone := gone + 1;
    ELSE
      UPDATE marketing.push_queue SET status = CASE WHEN q.attempts >= 3 THEN 'failed' ELSE 'queued' END,
        error = left(coalesce(r->>'error', 'The push service answered ' || coalesce(r->>'status', 'nothing')), 300) WHERE id = q.id;
    END IF;
  END LOOP;
  RETURN json_build_object('sent', sent, 'gone', gone);
END;
$$;

-- ================================================================ Mobile: offline actions

CREATE FUNCTION marketing.offline_seen(p_op UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  o marketing.offline_ops;
BEGIN
  IF p_op IS NULL THEN RAISE EXCEPTION 'Each offline action needs its id'; END IF;
  SELECT * INTO o FROM marketing.offline_ops WHERE id = p_op;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF o.user_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN o.result || jsonb_build_object('duplicate', true);
END;
$$;

-- Clock in or out, possibly from a while ago when the phone had no signal. Safe to send twice.
CREATE FUNCTION marketing.sync_clock(p_tenant UUID, p_op UUID, p_action TEXT, p_at TIMESTAMPTZ, p_tz TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  seen JSONB := marketing.offline_seen(p_op);
  person hr.employees;
  open_entry hr.attendance;
  v_at TIMESTAMPTZ := least(now(), greatest(coalesce(p_at, now()), now() - interval '12 hours'));
  prev_out TIMESTAMPTZ;
  result JSONB;
BEGIN
  IF seen IS NOT NULL THEN RETURN seen; END IF;
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_action NOT IN ('in', 'out') THEN RAISE EXCEPTION 'Choose clock in or clock out'; END IF;
  person := hr.my_employee(p_tenant);
  IF person.id IS NOT NULL THEN
    SELECT * INTO open_entry FROM hr.attendance WHERE employee_id = person.id AND check_out IS NULL;
  END IF;
  IF person.id IS NOT NULL AND ((p_action = 'in' AND open_entry.id IS NOT NULL) OR (p_action = 'out' AND open_entry.id IS NULL)) THEN
    result := jsonb_build_object('status', p_action, 'already', true, 'at', v_at);
  ELSE
    result := hr.clock(p_tenant, p_tz)::jsonb;
    IF p_action = 'in' THEN
      SELECT max(check_out) INTO prev_out FROM hr.attendance WHERE employee_id = person.id AND check_out IS NOT NULL;
      v_at := greatest(v_at, coalesce(prev_out, v_at));
      UPDATE hr.attendance SET check_in = v_at, work_date = (v_at AT TIME ZONE hr.valid_tz(p_tz))::date, note = coalesce(note, 'Clocked in offline')
      WHERE employee_id = person.id AND check_out IS NULL AND check_in > v_at + interval '1 minute';
    ELSE
      UPDATE hr.attendance SET check_out = greatest(v_at, check_in + interval '1 minute'), note = coalesce(note, 'Clocked out offline')
      WHERE id = open_entry.id AND check_out > v_at + interval '1 minute';
    END IF;
    result := result || jsonb_build_object('at', v_at);
  END IF;
  INSERT INTO marketing.offline_ops (id, tenant_id, user_id, kind, result) VALUES (p_op, p_tenant, auth.uid(), 'clock', result);
  RETURN result;
END;
$$;

-- A field service "my day" step (on my way, arrived, completed), possibly from a while ago. Safe to send twice.
CREATE FUNCTION marketing.sync_job(p_tenant UUID, p_op UUID, p_job UUID, p_status TEXT, p_data JSONB, p_at TIMESTAMPTZ)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  seen JSONB := marketing.offline_seen(p_op);
  j field.jobs;
  v_at TIMESTAMPTZ := least(now(), greatest(coalesce(p_at, now()), now() - interval '12 hours'));
  data JSONB := coalesce(p_data, '{}'::jsonb);
  rank_now INT;
  rank_new INT;
  detail JSONB;
  result JSONB;
BEGIN
  IF seen IS NOT NULL THEN RETURN seen; END IF;
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  rank_now := CASE j.status WHEN 'travelling' THEN 2 WHEN 'on_site' THEN 3 WHEN 'completed' THEN 4 WHEN 'cancelled' THEN 5 ELSE 1 END;
  rank_new := CASE p_status WHEN 'travelling' THEN 2 WHEN 'on_site' THEN 3 WHEN 'completed' THEN 4 ELSE 0 END;
  IF rank_new = 0 THEN RAISE EXCEPTION 'Choose on my way, arrived or completed'; END IF;
  IF rank_now >= rank_new THEN
    result := jsonb_build_object('status', j.status, 'already', true, 'at', v_at);
  ELSE
    IF p_status = 'completed' AND nullif(data->>'labour_minutes', '') IS NULL AND j.arrived_at IS NOT NULL THEN
      data := data || jsonb_build_object('labour_minutes', greatest(1, ceil(extract(epoch FROM v_at - j.arrived_at) / 60))::int);
    END IF;
    detail := field.set_status(p_tenant, p_job, p_status, data);
    IF v_at < now() - interval '1 minute' THEN
      UPDATE field.jobs SET
        travel_at = CASE WHEN p_status = 'travelling' THEN v_at ELSE travel_at END,
        eta_at = CASE WHEN p_status = 'travelling' AND nullif(data->>'eta_minutes', '') IS NOT NULL THEN v_at + (data->>'eta_minutes')::int * interval '1 minute' ELSE eta_at END,
        arrived_at = CASE WHEN p_status = 'on_site' OR (p_status = 'completed' AND j.arrived_at IS NULL) THEN v_at ELSE arrived_at END,
        completed_at = CASE WHEN p_status = 'completed' THEN v_at ELSE completed_at END
      WHERE id = p_job;
    END IF;
    result := jsonb_build_object('status', p_status, 'at', v_at, 'invoice', detail->'invoice', 'invoice_note', detail->'invoice_note',
      'follow_up_id', detail->'follow_up_id');
  END IF;
  INSERT INTO marketing.offline_ops (id, tenant_id, user_id, kind, result) VALUES (p_op, p_tenant, auth.uid(), 'job', result);
  RETURN result;
END;
$$;

-- ================================================================ Housekeeping

CREATE FUNCTION marketing.engagement_cleanup()
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  DELETE FROM marketing.portal_tokens WHERE expires_at < now() - interval '1 day';
  DELETE FROM marketing.portal_sessions WHERE expires_at < now() - interval '1 day' OR revoked_at < now() - interval '1 day';
  DELETE FROM marketing.offline_ops WHERE created_at < now() - interval '30 days';
  DELETE FROM marketing.push_queue WHERE status IN ('sent', 'failed') AND created_at < now() - interval '7 days';
  UPDATE marketing.sends SET html = NULL, text_body = NULL WHERE kind = 'transactional' AND html IS NOT NULL AND created_at < now() - interval '1 day';
$$;

-- ================================================================ Access

DO $$
DECLARE
  f RECORD;
BEGIN
  FOR f IN
    SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'marketing' AND p.proname IN (
      'sha', 'esc', 'try_json', 'utm_key', 'utm_part', 'suppressed', 'company_name', 'render_email', 'personalize', 'check_blocks',
      'audience_people', 'campaign_stats', 'overview', 'campaign_detail', 'audience_count', 'preview_email', 'save_campaign', 'ready_to_send',
      'send_test', 'schedule_campaign', 'cancel_campaign', 'duplicate_campaign', 'delete_campaign', 'get_settings', 'save_settings',
      'suppression_list', 'add_suppression', 'remove_suppression', 'queue_due_campaigns', 'send_queue', 'track_open', 'track_click',
      'unsubscribe_info', 'unsubscribe', 'provider_event', 'check_page_blocks', 'page_list', 'page_detail', 'save_page', 'publish_page',
      'delete_page', 'public_page', 'page_view', 'page_submit', 'attribution', 'save_spend', 'delete_spend', 'portal_url',
      'portal_settings_row', 'portal_overview', 'portal_save_settings', 'portal_email', 'portal_invite', 'portal_set_status', 'portal_remove',
      'portal_resend_invite', 'portal_preview', 'portal_company', 'portal_request_link', 'portal_verify', 'portal_who', 'portal_me',
      'portal_invoices', 'portal_invoice', 'portal_statement', 'portal_payments', 'portal_tickets', 'portal_raise_ticket', 'portal_supplier',
      'portal_update_vendor', 'portal_logout', 'push_public_key', 'push_ready', 'push_status', 'push_set_company', 'push_subscribe',
      'push_unsubscribe', 'push_test', 'push_from_notification', 'push_dispatch', 'push_secret_ok', 'push_claim', 'push_finish',
      'offline_seen', 'sync_clock', 'sync_job', 'engagement_cleanup')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM public, anon, authenticated', f.sig);
  END LOOP;
END;
$$;

-- Staff, signed in
GRANT EXECUTE ON FUNCTION
  marketing.overview(UUID), marketing.campaign_detail(UUID, UUID), marketing.audience_count(UUID, JSONB), marketing.preview_email(UUID, JSONB),
  marketing.save_campaign(UUID, UUID, JSONB), marketing.send_test(UUID, UUID), marketing.schedule_campaign(UUID, UUID, TIMESTAMPTZ),
  marketing.cancel_campaign(UUID, UUID), marketing.duplicate_campaign(UUID, UUID), marketing.delete_campaign(UUID, UUID),
  marketing.get_settings(UUID), marketing.save_settings(UUID, JSONB), marketing.suppression_list(UUID, TEXT),
  marketing.add_suppression(UUID, TEXT), marketing.remove_suppression(UUID, TEXT),
  marketing.page_list(UUID), marketing.page_detail(UUID, UUID), marketing.save_page(UUID, UUID, JSONB), marketing.publish_page(UUID, UUID, BOOLEAN),
  marketing.delete_page(UUID, UUID), marketing.attribution(UUID, DATE, DATE), marketing.save_spend(UUID, JSONB), marketing.delete_spend(UUID, UUID),
  marketing.portal_overview(UUID), marketing.portal_save_settings(UUID, JSONB), marketing.portal_invite(UUID, JSONB),
  marketing.portal_set_status(UUID, UUID, TEXT), marketing.portal_remove(UUID, UUID), marketing.portal_resend_invite(UUID, UUID),
  marketing.portal_preview(UUID, UUID),
  marketing.push_status(UUID), marketing.push_set_company(UUID, BOOLEAN), marketing.push_subscribe(UUID, TEXT, TEXT, TEXT, TEXT),
  marketing.push_unsubscribe(TEXT), marketing.push_test(UUID),
  marketing.sync_clock(UUID, UUID, TEXT, TIMESTAMPTZ, TEXT), marketing.sync_job(UUID, UUID, UUID, TEXT, JSONB, TIMESTAMPTZ)
TO authenticated;

-- Public pages and the app's own API routes. Each checks its token, link or secret.
GRANT EXECUTE ON FUNCTION
  marketing.track_open(TEXT), marketing.track_click(TEXT, INT), marketing.unsubscribe_info(TEXT), marketing.unsubscribe(TEXT),
  marketing.provider_event(TEXT, TEXT, TEXT, TEXT),
  marketing.public_page(TEXT), marketing.page_view(TEXT, TEXT, JSONB, TEXT), marketing.page_submit(TEXT, TEXT, JSONB, JSONB, TEXT),
  marketing.portal_company(TEXT), marketing.portal_request_link(TEXT, TEXT), marketing.portal_verify(TEXT), marketing.portal_me(TEXT),
  marketing.portal_invoices(TEXT), marketing.portal_invoice(TEXT, UUID), marketing.portal_statement(TEXT, DATE, DATE),
  marketing.portal_payments(TEXT), marketing.portal_tickets(TEXT), marketing.portal_raise_ticket(TEXT, TEXT, TEXT),
  marketing.portal_supplier(TEXT), marketing.portal_update_vendor(TEXT, JSONB), marketing.portal_logout(TEXT),
  marketing.push_public_key(), marketing.push_claim(TEXT), marketing.push_finish(TEXT, JSONB)
TO anon, authenticated;

-- ================================================================ Schedules and the dispatch secret

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'push_dispatch_secret') THEN
    PERFORM vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'push_dispatch_secret',
      'Shared between the database and /api/push/dispatch for Web Push delivery');
  END IF;
END;
$$;

SELECT cron.schedule('marketing-campaigns', '* * * * *', 'SELECT marketing.queue_due_campaigns()');
SELECT cron.schedule('marketing-send', '*/2 * * * *', 'SELECT marketing.send_queue()');
SELECT cron.schedule('marketing-push', '* * * * *', 'SELECT marketing.push_dispatch()');
SELECT cron.schedule('marketing-cleanup', '40 3 * * *', 'SELECT marketing.engagement_cleanup()');

NOTIFY pgrst, 'reload schema';


-- ================================================================ Follow-up (applied as part 6)

-- /lp/unsubscribe is the unsubscribe page, so no landing page can use that address
CREATE FUNCTION marketing.reserved_slug()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = ''
AS $$
BEGIN
  IF NEW.slug IN ('unsubscribe') THEN RAISE EXCEPTION 'That web address is taken. Try another.'; END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION marketing.reserved_slug() FROM public, anon, authenticated;
CREATE TRIGGER marketing_reserved_slug BEFORE INSERT OR UPDATE OF slug ON marketing.landing_pages
  FOR EACH ROW EXECUTE FUNCTION marketing.reserved_slug();

-- New companies start at 500 marketing emails a day (Resend's paid plans allow far more; raise it in settings)
ALTER TABLE marketing.settings ALTER COLUMN daily_limit SET DEFAULT 500;
CREATE OR REPLACE FUNCTION marketing.overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st marketing.settings;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO st FROM marketing.settings WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'email_connected', accounting.email_connected(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'address_set', nullif(btrim(coalesce(st.physical_address, '')), '') IS NOT NULL,
    'daily_limit', coalesce(st.daily_limit, 500),
    'suppressed', (SELECT count(*) FROM marketing.consents WHERE tenant_id = p_tenant AND channel = 'email' AND status IN ('unsubscribed', 'bounced')),
    'last_30', (SELECT json_build_object('sent', count(*) FILTER (WHERE status IN ('sent', 'bounced')),
        'opened', count(*) FILTER (WHERE opened_at IS NOT NULL), 'clicked', count(*) FILTER (WHERE clicked_at IS NOT NULL))
      FROM marketing.sends WHERE tenant_id = p_tenant AND kind = 'campaign' AND sent_at > now() - interval '30 days'),
    'campaigns', coalesce((SELECT json_agg(json_build_object('id', c.id, 'name', c.name, 'subject', c.subject, 'status', c.status,
        'scheduled_at', c.scheduled_at, 'sent_at', c.sent_at, 'started_at', c.started_at, 'updated_at', c.updated_at, 'problem', c.problem,
        'stats', marketing.campaign_stats(c.id)) ORDER BY coalesce(c.sent_at, c.scheduled_at, c.updated_at) DESC)
      FROM marketing.campaigns c WHERE c.tenant_id = p_tenant AND c.channel = 'email'), '[]'::json)
  );
END;
$$;

NOTIFY pgrst, 'reload schema';
