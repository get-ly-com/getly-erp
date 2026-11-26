-- 911: per-company sending domain + email preference centre with topics
--
-- How email goes out today: every send cron (marketing.send_queue, accounting.send_reminders,
-- accounting.send_receipt_emails, accounting.ps_send_permit_emails, scheduler.send_booking_reminders,
-- chat.email_send_queue) posts to Resend with pg_net, using the Vault secrets 'resend_api_key' and
-- 'reminder_email_from' (a shared address on get-ly.com). accounting.email_connected() says both exist.
--
-- The Resend key in Vault is a SENDING-ONLY key (checked 2026-11-21: GET /domains answers 401
-- "restricted_api_key"). So this migration cannot add or verify domains in Resend by itself. It builds:
--   * core.email_domains: one sending domain per company, the DNS records to publish, and a status flow
--       waiting_provider -> awaiting_dns -> dns_found -> verified (or failed), plus paused.
--   * A real DNS check: core.email_domain_check asks Google public DNS (dns.google/resolve, no account)
--     for every record with pg_net, and core.email_domain_get reads the answers and moves the status.
--   * A Get-ly team step (platform admins only, sysadmin.require_admin): add the domain in the Resend
--     dashboard, paste the DKIM value it shows (core.email_domain_admin_set action 'ready'), then mark it
--     verified once Resend says so (action 'verified'). Nothing is ever bought or created automatically.
--   * core.email_sender_address(tenant, default): the company's own address when its domain is verified
--     and not paused, else the shared default. The six customer-facing send crons above are patched in
--     place (live definitions, one small replace) to use it, so 910 and 912 just use the existing queues.
--     Staff-only mail (core.notification_email_tick, planning reports, morning summary) stays on Get-ly.
--   * core.email_domain_events: history of every step.
--   * Preference centre: marketing.email_topics, marketing.topic_optouts, marketing.campaigns.topic_id.
--     marketing.send_queue skips a campaign send when the person opted out of that campaign's topic.
--     Public page /lp/preferences?t=<send token> (marketing.preferences_info / preferences_save).
--
-- To make it fully automatic later: put a full-access Resend key in Vault as 'resend_domains_api_key'
-- and wire POST /domains + POST /domains/{id}/verify into core.email_domain_admin_set. Not done here.
--
-- RPCs (company): core.email_domain_get, core.email_domain_save, core.email_domain_check,
--   core.email_domain_pause, core.email_domain_send_test, core.email_domain_remove (delete path).
-- RPCs (Get-ly team): core.email_domain_admin_list, core.email_domain_admin_set.
-- RPCs (topics): marketing.topics_get, marketing.topic_save, marketing.topic_delete (delete path),
--   marketing.campaign_set_topic. Public: marketing.preferences_info, marketing.preferences_save.
-- Pages: /saas/setup/email-sending, /saas/marketing/topics, /lp/preferences.

-- ---------------------------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS core.email_domains (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL UNIQUE REFERENCES public.tenants(id) ON DELETE CASCADE,
  domain text NOT NULL CHECK (domain ~ '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$' AND length(domain) <= 200),
  from_local text NOT NULL DEFAULT 'hello' CHECK (from_local ~ '^[a-z0-9]([a-z0-9._+-]{0,62}[a-z0-9])?$'),
  status text NOT NULL DEFAULT 'waiting_provider'
    CHECK (status IN ('waiting_provider', 'awaiting_dns', 'dns_found', 'verified', 'failed')),
  paused boolean NOT NULL DEFAULT false,
  ownership_token text NOT NULL DEFAULT replace(gen_random_uuid()::text, '-', ''),
  provider text NOT NULL DEFAULT 'resend',
  provider_region text NOT NULL DEFAULT 'us-east-1' CHECK (provider_region ~ '^[a-z]{2}-[a-z]+-[0-9]$'),
  provider_domain_id text CHECK (length(provider_domain_id) <= 100),
  dkim_value text CHECK (length(dkim_value) <= 2000),
  records jsonb NOT NULL DEFAULT '[]'::jsonb,
  dns_ok boolean NOT NULL DEFAULT false,
  dns_checked_at timestamptz,
  check_started_at timestamptz,
  last_error text CHECK (length(last_error) <= 500),
  requested_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  verified_at timestamptz,
  verified_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
-- One company per domain
CREATE UNIQUE INDEX IF NOT EXISTS uq_email_domains_domain ON core.email_domains (domain);

CREATE TABLE IF NOT EXISTS core.email_domain_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  domain_id uuid REFERENCES core.email_domains(id) ON DELETE CASCADE,
  event text NOT NULL CHECK (length(event) <= 60),
  detail text CHECK (length(detail) <= 500),
  actor uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_email_domain_events_tenant ON core.email_domain_events (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_email_domain_events_domain ON core.email_domain_events (domain_id);

ALTER TABLE core.email_domains ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.email_domain_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS member_read ON core.email_domains;
CREATE POLICY member_read ON core.email_domains FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = email_domains.tenant_id AND m.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS member_read ON core.email_domain_events;
CREATE POLICY member_read ON core.email_domain_events FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = email_domain_events.tenant_id AND m.user_id = (SELECT auth.uid())));
REVOKE ALL ON core.email_domains, core.email_domain_events FROM anon, authenticated;
GRANT SELECT ON core.email_domains, core.email_domain_events TO authenticated;

CREATE TABLE IF NOT EXISTS marketing.email_topics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  description text CHECK (length(description) <= 300),
  active boolean NOT NULL DEFAULT true,
  sort int NOT NULL DEFAULT 0,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_email_topics_name ON marketing.email_topics (tenant_id, lower(name));

CREATE TABLE IF NOT EXISTS marketing.topic_optouts (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  address text NOT NULL CHECK (length(address) <= 254),
  topic_id uuid NOT NULL REFERENCES marketing.email_topics(id) ON DELETE CASCADE,
  source text CHECK (length(source) <= 120),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, address, topic_id)
);
CREATE INDEX IF NOT EXISTS idx_topic_optouts_topic ON marketing.topic_optouts (topic_id);

ALTER TABLE marketing.campaigns ADD COLUMN IF NOT EXISTS topic_id uuid REFERENCES marketing.email_topics(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_campaigns_topic ON marketing.campaigns (topic_id) WHERE topic_id IS NOT NULL;

ALTER TABLE marketing.email_topics ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.topic_optouts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS member_read ON marketing.email_topics;
CREATE POLICY member_read ON marketing.email_topics FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = email_topics.tenant_id AND m.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS member_read ON marketing.topic_optouts;
CREATE POLICY member_read ON marketing.topic_optouts FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = topic_optouts.tenant_id AND m.user_id = (SELECT auth.uid())));
REVOKE ALL ON marketing.email_topics, marketing.topic_optouts FROM anon, authenticated;
GRANT SELECT ON marketing.email_topics, marketing.topic_optouts TO authenticated;

-- ---------------------------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------------------------
-- Owner or admin of the company (through the Access Brain gate)
CREATE OR REPLACE FUNCTION core.email_domain_require_admin(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only an owner or admin can change how email is sent');
END $$;

CREATE OR REPLACE FUNCTION core.email_domain_log(p_tenant uuid, p_domain uuid, p_event text, p_detail text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO core.email_domain_events (tenant_id, domain_id, event, detail, actor)
  VALUES (p_tenant, p_domain, p_event, left(p_detail, 500), auth.uid());
$$;

-- The records a company must publish. Names are relative to the domain; fqdn is what DNS is asked.
-- expect: the text that must appear in the answer (lower case, spaces removed).
CREATE OR REPLACE FUNCTION core.email_domain_records(p_domain text, p_token text, p_region text, p_dkim text, p_old jsonb DEFAULT '[]'::jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE v_mx text := 'feedback-smtp.' || p_region || '.amazonses.com'; v_list jsonb; v_out jsonb := '[]'::jsonb; r jsonb; o jsonb;
BEGIN
  v_list := jsonb_build_array(
    jsonb_build_object('key', 'ownership', 'purpose', 'Shows Get-ly that you own this domain', 'type', 'TXT', 'name', '_getly',
      'fqdn', '_getly.' || p_domain, 'value', 'getly-verify=' || p_token, 'expect', 'getly-verify=' || p_token, 'required', true),
    jsonb_build_object('key', 'spf_mx', 'purpose', 'Lets bounces come back to the email service', 'type', 'MX', 'name', 'send',
      'fqdn', 'send.' || p_domain, 'value', v_mx, 'priority', 10, 'expect', v_mx, 'required', true),
    jsonb_build_object('key', 'spf_txt', 'purpose', 'SPF: allows the email service to send for you', 'type', 'TXT', 'name', 'send',
      'fqdn', 'send.' || p_domain, 'value', 'v=spf1 include:amazonses.com ~all', 'expect', 'include:amazonses.com', 'required', true),
    jsonb_build_object('key', 'dkim', 'purpose', 'DKIM: signs every email so inboxes trust it', 'type', 'TXT', 'name', 'resend._domainkey',
      'fqdn', 'resend._domainkey.' || p_domain, 'value', p_dkim,
      'expect', CASE WHEN p_dkim IS NULL THEN NULL ELSE lower(regexp_replace(p_dkim, '[\s"]', '', 'g')) END, 'required', true),
    jsonb_build_object('key', 'dmarc', 'purpose', 'DMARC: recommended, tells inboxes what to do with fakes', 'type', 'TXT', 'name', '_dmarc',
      'fqdn', '_dmarc.' || p_domain, 'value', 'v=DMARC1; p=none;', 'expect', 'v=dmarc1', 'required', false)
  );
  FOR r IN SELECT * FROM jsonb_array_elements(v_list) LOOP
    SELECT x INTO o FROM jsonb_array_elements(coalesce(p_old, '[]'::jsonb)) x WHERE x->>'key' = r->>'key' AND x->>'fqdn' = r->>'fqdn'
      AND coalesce(x->>'expect', '') = coalesce(r->>'expect', '') LIMIT 1;
    -- Keep what the last check saw, if the record itself didn't change
    v_out := v_out || jsonb_build_array(r || jsonb_build_object('found', coalesce((o->>'found')::boolean, false),
      'seen', coalesce(o->'seen', '[]'::jsonb), 'checked_at', o->'checked_at'));
  END LOOP;
  RETURN v_out;
END $$;

-- The address a company's customer-facing email goes out from. Called by the send crons.
CREATE OR REPLACE FUNCTION core.email_sender_address(p_tenant uuid, p_default text)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((
    SELECT d.from_local || '@' || d.domain FROM core.email_domains d
    WHERE d.tenant_id = p_tenant AND d.status = 'verified' AND NOT d.paused
      AND NOT coalesce(demo.is_demo_tenant(p_tenant), false)
  ), p_default);
$$;

-- Read the DNS answers that came back and move the status. Internal.
CREATE OR REPLACE FUNCTION core.email_domain_collect(p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d core.email_domains; r jsonb; v_out jsonb := '[]'::jsonb; h record; v_json jsonb; v_seen jsonb; v_found boolean;
  v_pending boolean := false; v_all boolean := true; v_missing text[] := '{}'; v_status text; v_changed boolean := false;
BEGIN
  SELECT * INTO d FROM core.email_domains WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(d.records) LOOP
    IF r ? 'request_id' THEN
      SELECT status_code, content, error_msg, timed_out INTO h FROM net._http_response WHERE id = (r->>'request_id')::bigint;
      IF FOUND THEN
        v_changed := true;
        v_seen := '[]'::jsonb; v_found := false;
        IF h.status_code = 200 THEN
          BEGIN v_json := h.content::jsonb; EXCEPTION WHEN OTHERS THEN v_json := NULL; END;
          SELECT coalesce(jsonb_agg(left(val, 300)), '[]'::jsonb),
                 coalesce(bool_or(r->>'expect' IS NOT NULL AND position(r->>'expect' IN lower(regexp_replace(val, '[\s"]', '', 'g'))) > 0), false)
            INTO v_seen, v_found
            FROM (SELECT regexp_replace(regexp_replace(a->>'data', '"\s*"', '', 'g'), '^"|"$', '', 'g') AS val
                  FROM jsonb_array_elements(coalesce(v_json->'Answer', '[]'::jsonb)) a
                  WHERE (a->>'type')::int = CASE r->>'type' WHEN 'MX' THEN 15 ELSE 16 END LIMIT 5) z;
        END IF;
        r := (r - 'request_id') || jsonb_build_object('found', v_found, 'seen', v_seen, 'checked_at', now(),
          'lookup_error', CASE WHEN h.status_code = 200 THEN NULL ELSE coalesce('DNS lookup answered ' || h.status_code, h.error_msg, 'DNS lookup failed') END);
      ELSIF d.check_started_at < now() - interval '5 minutes' THEN
        v_changed := true;
        r := (r - 'request_id') || jsonb_build_object('found', false, 'checked_at', now(), 'lookup_error', 'No answer from DNS');
      ELSE
        v_pending := true;
      END IF;
    END IF;
    IF coalesce((r->>'required')::boolean, false) AND NOT coalesce((r->>'found')::boolean, false) THEN
      v_all := false; v_missing := v_missing || (r->>'type' || ' ' || (r->>'fqdn'));
    END IF;
    v_out := v_out || jsonb_build_array(r);
  END LOOP;
  IF NOT v_changed OR v_pending THEN
    IF v_changed THEN UPDATE core.email_domains SET records = v_out, updated_at = now() WHERE id = p_id; END IF;
    RETURN;
  END IF;
  v_status := CASE
    WHEN d.status IN ('verified', 'failed') THEN d.status
    WHEN d.dkim_value IS NULL THEN 'waiting_provider'
    WHEN v_all THEN 'dns_found'
    ELSE 'awaiting_dns' END;
  UPDATE core.email_domains SET records = v_out, dns_ok = v_all, dns_checked_at = now(), status = v_status,
    last_error = CASE WHEN v_all THEN NULL ELSE left('Not found yet: ' || array_to_string(v_missing, ', '), 500) END,
    updated_at = now()
  WHERE id = p_id;
  IF v_status <> d.status THEN
    PERFORM core.email_domain_log(d.tenant_id, d.id, 'status_' || v_status,
      CASE v_status WHEN 'dns_found' THEN 'Every record was found in DNS' ELSE NULL END);
  END IF;
  PERFORM core.email_domain_log(d.tenant_id, d.id, 'dns_checked',
    CASE WHEN v_all THEN 'All required records found' ELSE left('Not found yet: ' || array_to_string(v_missing, ', '), 500) END);
END $$;

CREATE OR REPLACE FUNCTION core.email_domain_json(d core.email_domains)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', d.id, 'domain', d.domain, 'from_local', d.from_local, 'from_address', d.from_local || '@' || d.domain,
    'status', d.status, 'paused', d.paused, 'records', (SELECT coalesce(jsonb_agg(x - 'request_id' - 'expect'
      || jsonb_build_object('checking', x ? 'request_id')), '[]'::jsonb) FROM jsonb_array_elements(d.records) x),
    'dns_ok', d.dns_ok, 'dns_checked_at', d.dns_checked_at,
    'checking', EXISTS (SELECT 1 FROM jsonb_array_elements(d.records) x WHERE x ? 'request_id'),
    'last_error', d.last_error, 'provider_region', d.provider_region, 'verified_at', d.verified_at,
    'in_use', d.status = 'verified' AND NOT d.paused, 'created_at', d.created_at, 'updated_at', d.updated_at);
$$;

-- ---------------------------------------------------------------------------------------------
-- Company RPCs
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.email_domain_get(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d core.email_domains; v_id uuid; v_role text; v_default text;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT id INTO v_id FROM core.email_domains WHERE tenant_id = p_tenant;
  IF v_id IS NOT NULL THEN PERFORM core.email_domain_collect(v_id); END IF;
  SELECT * INTO d FROM core.email_domains WHERE tenant_id = p_tenant;
  SELECT decrypted_secret INTO v_default FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1;
  RETURN jsonb_build_object(
    'domain', CASE WHEN d.id IS NULL THEN NULL ELSE core.email_domain_json(d) END,
    'shared_address', v_default,
    'sending_from', core.email_sender_address(p_tenant, v_default),
    'email_connected', accounting.email_connected(),
    'demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'can_manage', v_role IN ('owner', 'admin'),
    'platform_admin', EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = auth.uid()),
    'events', coalesce((SELECT jsonb_agg(jsonb_build_object('event', e.event, 'detail', e.detail, 'created_at', e.created_at,
        'by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = e.actor)) ORDER BY e.created_at DESC)
      FROM (SELECT * FROM core.email_domain_events WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 20) e), '[]'::jsonb),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id,
        'name', coalesce(u.raw_user_meta_data->>'full_name', u.email), 'role', m.role) ORDER BY m.role, u.email)
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id
      WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin')), '[]'::jsonb)
  );
END $$;

-- p_data: { domain, from_local }
CREATE OR REPLACE FUNCTION core.email_domain_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d core.email_domains; v_domain text; v_local text; v_token text;
BEGIN
  PERFORM core.email_domain_require_admin(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  v_domain := lower(btrim(coalesce(p_data->>'domain', '')));
  v_domain := regexp_replace(regexp_replace(v_domain, '^https?://', ''), '^www\.|/.*$', '', 'g');
  IF position('@' IN v_domain) > 0 THEN v_domain := split_part(v_domain, '@', 2); END IF;
  v_local := lower(btrim(coalesce(nullif(p_data->>'from_local', ''), 'hello')));
  IF v_domain = '' THEN RAISE EXCEPTION 'Enter the domain you send email from, like yourcompany.com'; END IF;
  IF v_domain !~ '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$' OR length(v_domain) > 200 THEN
    RAISE EXCEPTION 'That doesn''t look like a domain. Use something like yourcompany.com';
  END IF;
  IF v_domain IN ('gmail.com', 'googlemail.com', 'outlook.com', 'hotmail.com', 'live.com', 'yahoo.com', 'icloud.com', 'me.com',
      'aol.com', 'proton.me', 'protonmail.com', 'zoho.com', 'yandex.com', 'gmx.com', 'mail.com')
     OR v_domain = 'get-ly.com' OR v_domain LIKE '%.get-ly.com' OR v_domain LIKE '%.resend.dev' OR v_domain LIKE '%.vercel.app' THEN
    RAISE EXCEPTION 'Use a domain your company owns. Free email and shared domains can''t be used to send';
  END IF;
  IF v_local !~ '^[a-z0-9]([a-z0-9._+-]{0,62}[a-z0-9])?$' THEN
    RAISE EXCEPTION 'The part before the @ can use letters, numbers, dots and dashes only';
  END IF;
  IF EXISTS (SELECT 1 FROM core.email_domains WHERE domain = v_domain AND tenant_id <> p_tenant) THEN
    RAISE EXCEPTION 'Another company already uses that domain. Contact Get-ly support if it is yours';
  END IF;

  SELECT * INTO d FROM core.email_domains WHERE tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    v_token := replace(gen_random_uuid()::text, '-', '');
    INSERT INTO core.email_domains (tenant_id, domain, from_local, ownership_token, records, requested_by)
    VALUES (p_tenant, v_domain, v_local, v_token, core.email_domain_records(v_domain, v_token, 'us-east-1', NULL), auth.uid())
    RETURNING * INTO d;
    PERFORM core.email_domain_log(p_tenant, d.id, 'added', 'Domain ' || v_domain || ' added. Waiting for Get-ly to set it up with the email service');
  ELSIF d.domain <> v_domain THEN
    -- A new domain starts again from the beginning
    v_token := replace(gen_random_uuid()::text, '-', '');
    UPDATE core.email_domains SET domain = v_domain, from_local = v_local, ownership_token = v_token, status = 'waiting_provider',
      dkim_value = NULL, provider_domain_id = NULL, dns_ok = false, dns_checked_at = NULL, verified_at = NULL, verified_by = NULL,
      last_error = NULL, records = core.email_domain_records(v_domain, v_token, provider_region, NULL), requested_by = auth.uid(), updated_at = now()
    WHERE id = d.id;
    PERFORM core.email_domain_log(p_tenant, d.id, 'domain_changed', 'Changed from ' || d.domain || ' to ' || v_domain || '. Setup starts again');
  ELSIF d.from_local <> v_local THEN
    UPDATE core.email_domains SET from_local = v_local, updated_at = now() WHERE id = d.id;
    PERFORM core.email_domain_log(p_tenant, d.id, 'address_changed', 'Sending address is now ' || v_local || '@' || v_domain);
  END IF;
  RETURN core.email_domain_get(p_tenant);
END $$;

-- Ask public DNS for every record. Answers are read by email_domain_get a few seconds later.
CREATE OR REPLACE FUNCTION core.email_domain_check(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d core.email_domains; r jsonb; v_out jsonb := '[]'::jsonb; v_req bigint;
BEGIN
  PERFORM core.email_domain_require_admin(p_tenant);
  SELECT * INTO d FROM core.email_domains WHERE tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Add your domain first'; END IF;
  IF d.check_started_at > now() - interval '20 seconds' THEN RAISE EXCEPTION 'A check just ran. Give it a few seconds'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(d.records) LOOP
    IF r->>'expect' IS NOT NULL THEN
      v_req := net.http_get(
        url := 'https://dns.google/resolve?name=' || (r->>'fqdn') || '&type=' || (r->>'type'),
        headers := jsonb_build_object('Accept', 'application/dns-json'),
        timeout_milliseconds := 8000);
      r := r || jsonb_build_object('request_id', v_req);
    END IF;
    v_out := v_out || jsonb_build_array(r);
  END LOOP;
  UPDATE core.email_domains SET records = v_out, check_started_at = now(), updated_at = now() WHERE id = d.id;
  RETURN core.email_domain_get(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION core.email_domain_pause(p_tenant uuid, p_paused boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d core.email_domains;
BEGIN
  PERFORM core.email_domain_require_admin(p_tenant);
  SELECT * INTO d FROM core.email_domains WHERE tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Add your domain first'; END IF;
  IF d.paused IS DISTINCT FROM coalesce(p_paused, false) THEN
    UPDATE core.email_domains SET paused = coalesce(p_paused, false), updated_at = now() WHERE id = d.id;
    PERFORM core.email_domain_log(p_tenant, d.id, CASE WHEN p_paused THEN 'paused' ELSE 'resumed' END,
      CASE WHEN p_paused THEN 'Emails go from the shared Get-ly address again' ELSE 'Emails go from ' || d.from_local || '@' || d.domain || ' again' END);
  END IF;
  RETURN core.email_domain_get(p_tenant);
END $$;

-- A test email to yourself, through the same queue campaigns use, from the company address
CREATE OR REPLACE FUNCTION core.email_domain_send_test(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d core.email_domains; v_email text; v_from text;
BEGIN
  PERFORM core.email_domain_require_admin(p_tenant);
  SELECT * INTO d FROM core.email_domains WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Add your domain first'; END IF;
  IF d.status <> 'verified' THEN RAISE EXCEPTION 'You can send a test once the domain is verified'; END IF;
  IF d.paused THEN RAISE EXCEPTION 'Sending from your domain is paused. Turn it back on first'; END IF;
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN RAISE EXCEPTION 'Demo companies never send email'; END IF;
  IF NOT accounting.email_connected() THEN RAISE EXCEPTION 'Email isn''t connected yet'; END IF;
  IF EXISTS (SELECT 1 FROM core.email_domain_events WHERE tenant_id = p_tenant AND event = 'test_sent' AND created_at > now() - interval '1 minute') THEN
    RAISE EXCEPTION 'A test just went. Wait a minute before sending another';
  END IF;
  SELECT email INTO v_email FROM auth.users WHERE id = auth.uid();
  IF v_email IS NULL THEN RAISE EXCEPTION 'Your account has no email address'; END IF;
  v_from := d.from_local || '@' || d.domain;
  INSERT INTO marketing.sends (tenant_id, kind, channel, address, subject, html, text_body)
  VALUES (p_tenant, 'transactional', 'email', v_email, 'Test email from ' || v_from,
    '<p>This is a test from Get-ly.</p><p>If it reached your inbox, emails to your customers now go from <strong>' || v_from || '</strong>.</p>',
    'This is a test from Get-ly. If it reached your inbox, emails to your customers now go from ' || v_from || '.');
  PERFORM core.email_domain_log(p_tenant, d.id, 'test_sent', 'Test email queued to ' || v_email);
  RETURN core.email_domain_get(p_tenant);
END $$;

-- Delete path
CREATE OR REPLACE FUNCTION core.email_domain_remove(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d core.email_domains;
BEGIN
  PERFORM core.email_domain_require_admin(p_tenant);
  SELECT * INTO d FROM core.email_domains WHERE tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RETURN core.email_domain_get(p_tenant); END IF;
  DELETE FROM core.email_domains WHERE id = d.id;
  PERFORM core.email_domain_log(p_tenant, NULL, 'removed', 'Domain ' || d.domain || ' removed. Emails go from the shared Get-ly address');
  RETURN core.email_domain_get(p_tenant);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Get-ly team RPCs (platform admins, two-factor sign-in)
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.email_domain_admin_list()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN coalesce((SELECT jsonb_agg(core.email_domain_json(d) || jsonb_build_object('tenant_id', d.tenant_id, 'company', t.name,
      'provider_domain_id', d.provider_domain_id, 'has_dkim', d.dkim_value IS NOT NULL)
      ORDER BY CASE d.status WHEN 'waiting_provider' THEN 1 WHEN 'dns_found' THEN 2 WHEN 'awaiting_dns' THEN 3 ELSE 4 END, d.created_at)
    FROM core.email_domains d JOIN public.tenants t ON t.id = d.tenant_id), '[]'::jsonb);
END $$;

-- p_data: { action: 'ready' | 'verified' | 'failed' | 'reset', dkim_value, region, provider_domain_id, note }
--   ready: the domain was added in the Resend dashboard; save the DKIM value it shows.
--   verified: Resend shows the domain as verified. Sends switch to it straight away.
CREATE OR REPLACE FUNCTION core.email_domain_admin_set(p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d core.email_domains; v_action text := coalesce(p_data->>'action', ''); v_dkim text; v_region text; v_pid text; v_note text;
BEGIN
  PERFORM sysadmin.require_admin();
  SELECT * INTO d FROM core.email_domains WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  v_note := left(nullif(btrim(coalesce(p_data->>'note', '')), ''), 300);
  IF v_action = 'ready' THEN
    v_dkim := nullif(btrim(regexp_replace(coalesce(p_data->>'dkim_value', ''), '"', '', 'g')), '');
    IF v_dkim IS NULL OR v_dkim !~* '^p=[A-Za-z0-9+/=\s]{40,}$' THEN
      RAISE EXCEPTION 'Paste the DKIM value from the email service. It starts with p=';
    END IF;
    v_region := lower(coalesce(nullif(btrim(p_data->>'region'), ''), d.provider_region));
    IF v_region !~ '^[a-z]{2}-[a-z]+-[0-9]$' THEN RAISE EXCEPTION 'Region looks like us-east-1'; END IF;
    v_pid := left(nullif(btrim(coalesce(p_data->>'provider_domain_id', '')), ''), 100);
    UPDATE core.email_domains SET dkim_value = regexp_replace(v_dkim, '\s', '', 'g'), provider_region = v_region,
      provider_domain_id = coalesce(v_pid, provider_domain_id),
      status = CASE WHEN status = 'verified' THEN status ELSE 'awaiting_dns' END,
      records = core.email_domain_records(domain, ownership_token, v_region, regexp_replace(v_dkim, '\s', '', 'g'), records),
      last_error = NULL, updated_at = now()
    WHERE id = d.id;
    PERFORM core.email_domain_log(d.tenant_id, d.id, 'provider_ready', coalesce(v_note, 'Get-ly set up the domain with the email service. Publish the DNS records'));
  ELSIF v_action = 'verified' THEN
    IF d.dkim_value IS NULL THEN RAISE EXCEPTION 'Save the DKIM value first'; END IF;
    UPDATE core.email_domains SET status = 'verified', verified_at = now(), verified_by = auth.uid(), last_error = NULL, updated_at = now() WHERE id = d.id;
    PERFORM core.email_domain_log(d.tenant_id, d.id, 'status_verified', coalesce(v_note, 'The email service verified the domain. Emails now go from ' || d.from_local || '@' || d.domain));
  ELSIF v_action = 'failed' THEN
    IF v_note IS NULL THEN RAISE EXCEPTION 'Say what went wrong so the company knows what to fix'; END IF;
    UPDATE core.email_domains SET status = 'failed', last_error = v_note, updated_at = now() WHERE id = d.id;
    PERFORM core.email_domain_log(d.tenant_id, d.id, 'status_failed', v_note);
  ELSIF v_action = 'reset' THEN
    UPDATE core.email_domains SET status = CASE WHEN dkim_value IS NULL THEN 'waiting_provider' ELSE 'awaiting_dns' END,
      verified_at = NULL, verified_by = NULL, last_error = NULL, updated_at = now() WHERE id = d.id;
    PERFORM core.email_domain_log(d.tenant_id, d.id, 'reset', coalesce(v_note, 'Back to waiting for DNS'));
  ELSE
    RAISE EXCEPTION 'Unknown step';
  END IF;
  RETURN core.email_domain_admin_list();
END $$;

-- ---------------------------------------------------------------------------------------------
-- Topics and the preference centre
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION marketing.topics_get(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := marketing.role_in(p_tenant);
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'can_manage', v_role IN ('owner', 'admin'),
    'topics', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'description', t.description, 'active', t.active,
        'sort', t.sort, 'opted_out', (SELECT count(*) FROM marketing.topic_optouts o WHERE o.topic_id = t.id),
        'campaigns', (SELECT count(*) FROM marketing.campaigns c WHERE c.topic_id = t.id), 'created_at', t.created_at)
        ORDER BY t.sort, lower(t.name))
      FROM marketing.email_topics t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'campaigns', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'status', c.status, 'topic_id', c.topic_id,
        'updated_at', c.updated_at) ORDER BY c.updated_at DESC)
      FROM (SELECT * FROM marketing.campaigns WHERE tenant_id = p_tenant AND channel = 'email' ORDER BY updated_at DESC LIMIT 100) c), '[]'::jsonb)
  );
END $$;

-- p_data: { id?, name, description, active, sort }
CREATE OR REPLACE FUNCTION marketing.topic_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid; v_name text; v_desc text;
BEGIN
  PERFORM marketing.require_admin(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  v_id := nullif(p_data->>'id', '')::uuid;
  v_name := btrim(coalesce(p_data->>'name', ''));
  v_desc := nullif(btrim(coalesce(p_data->>'description', '')), '');
  IF v_name = '' THEN RAISE EXCEPTION 'Give the topic a name'; END IF;
  IF length(v_name) > 80 THEN RAISE EXCEPTION 'Keep the name under 80 characters'; END IF;
  IF length(v_desc) > 300 THEN RAISE EXCEPTION 'Keep the description under 300 characters'; END IF;
  IF EXISTS (SELECT 1 FROM marketing.email_topics WHERE tenant_id = p_tenant AND lower(name) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'There is already a topic with that name';
  END IF;
  IF v_id IS NULL THEN
    IF (SELECT count(*) FROM marketing.email_topics WHERE tenant_id = p_tenant) >= 30 THEN RAISE EXCEPTION 'Up to 30 topics. Combine some first'; END IF;
    INSERT INTO marketing.email_topics (tenant_id, name, description, active, sort)
    VALUES (p_tenant, v_name, v_desc, coalesce((p_data->>'active')::boolean, true),
      coalesce((p_data->>'sort')::int, (SELECT coalesce(max(sort), 0) + 1 FROM marketing.email_topics WHERE tenant_id = p_tenant)));
  ELSE
    UPDATE marketing.email_topics SET name = v_name, description = v_desc, active = coalesce((p_data->>'active')::boolean, active),
      sort = coalesce((p_data->>'sort')::int, sort), updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN marketing.topics_get(p_tenant);
END $$;

-- Delete path: campaigns keep going with no topic; the opt-outs for it go too
CREATE OR REPLACE FUNCTION marketing.topic_delete(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM marketing.require_admin(p_tenant);
  DELETE FROM marketing.email_topics WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN marketing.topics_get(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION marketing.campaign_set_topic(p_tenant uuid, p_campaign uuid, p_topic uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_status text;
BEGIN
  PERFORM marketing.require_admin(p_tenant);
  SELECT status INTO v_status FROM marketing.campaigns WHERE id = p_campaign AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_status = 'sent' THEN RAISE EXCEPTION 'That campaign has already gone out'; END IF;
  IF p_topic IS NOT NULL AND NOT EXISTS (SELECT 1 FROM marketing.email_topics WHERE id = p_topic AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE marketing.campaigns SET topic_id = p_topic, updated_at = now() WHERE id = p_campaign AND tenant_id = p_tenant;
  RETURN marketing.topics_get(p_tenant);
END $$;

-- Public: the preference page, from the token in any marketing email
CREATE OR REPLACE FUNCTION marketing.preferences_info(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s marketing.sends; v_addr text; v_status text; v_topic uuid;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RAISE EXCEPTION 'This link is not valid'; END IF;
  SELECT * INTO s FROM marketing.sends WHERE token = p_token AND kind <> 'transactional';
  IF NOT FOUND THEN RAISE EXCEPTION 'This link is not valid'; END IF;
  v_addr := coalesce(marketing.norm_email(s.address), s.address);
  SELECT status INTO v_status FROM marketing.consents WHERE tenant_id = s.tenant_id AND channel = 'email' AND address = v_addr;
  SELECT topic_id INTO v_topic FROM marketing.campaigns WHERE id = s.campaign_id;
  RETURN jsonb_build_object('company', marketing.company_name(s.tenant_id),
    'email', regexp_replace(s.address, '^(.).*(@.*)$', '\1•••\2'),
    'unsubscribed', coalesce(v_status, '') = 'unsubscribed',
    'bounced', coalesce(v_status, '') = 'bounced',
    'this_topic', v_topic,
    'topics', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'description', t.description,
        'subscribed', NOT EXISTS (SELECT 1 FROM marketing.topic_optouts o WHERE o.tenant_id = s.tenant_id AND o.address = v_addr AND o.topic_id = t.id))
        ORDER BY t.sort, lower(t.name))
      FROM marketing.email_topics t WHERE t.tenant_id = s.tenant_id AND t.active), '[]'::jsonb));
END $$;

-- p_data: { topics: [ids to keep getting], resubscribe: bool }
CREATE OR REPLACE FUNCTION marketing.preferences_save(p_token text, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s marketing.sends; v_addr text; v_keep uuid[]; v_status text;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RAISE EXCEPTION 'This link is not valid'; END IF;
  SELECT * INTO s FROM marketing.sends WHERE token = p_token AND kind <> 'transactional';
  IF NOT FOUND THEN RAISE EXCEPTION 'This link is not valid'; END IF;
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  v_addr := coalesce(marketing.norm_email(s.address), s.address);
  IF p_data ? 'topics' THEN
    IF jsonb_typeof(p_data->'topics') <> 'array' OR jsonb_array_length(p_data->'topics') > 50 THEN RAISE EXCEPTION 'Nothing to save'; END IF;
    SELECT coalesce(array_agg(x::uuid), '{}') INTO v_keep FROM jsonb_array_elements_text(p_data->'topics') x
      WHERE x ~ '^[0-9a-f-]{36}$';
    DELETE FROM marketing.topic_optouts o WHERE o.tenant_id = s.tenant_id AND o.address = v_addr AND o.topic_id = ANY (v_keep);
    INSERT INTO marketing.topic_optouts (tenant_id, address, topic_id, source)
    SELECT s.tenant_id, v_addr, t.id, 'Preference page'
    FROM marketing.email_topics t WHERE t.tenant_id = s.tenant_id AND t.active AND NOT (t.id = ANY (v_keep))
    ON CONFLICT DO NOTHING;
  END IF;
  IF coalesce((p_data->>'resubscribe')::boolean, false) THEN
    SELECT status INTO v_status FROM marketing.consents WHERE tenant_id = s.tenant_id AND channel = 'email' AND address = v_addr;
    IF v_status = 'bounced' THEN RAISE EXCEPTION 'Emails to this address bounced, so we can''t start them again from here';
    ELSIF v_status = 'unsubscribed' THEN
      UPDATE marketing.consents SET status = 'subscribed', source = 'Subscribed again on the preference page', updated_at = now()
      WHERE tenant_id = s.tenant_id AND channel = 'email' AND address = v_addr;
    END IF;
  END IF;
  RETURN marketing.preferences_info(p_token);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION core.email_domain_require_admin(uuid), core.email_domain_log(uuid, uuid, text, text),
  core.email_domain_records(text, text, text, text, jsonb), core.email_sender_address(uuid, text), core.email_domain_collect(uuid),
  core.email_domain_json(core.email_domains), core.email_domain_get(uuid), core.email_domain_save(uuid, jsonb),
  core.email_domain_check(uuid), core.email_domain_pause(uuid, boolean), core.email_domain_send_test(uuid),
  core.email_domain_remove(uuid), core.email_domain_admin_list(), core.email_domain_admin_set(uuid, jsonb),
  marketing.topics_get(uuid), marketing.topic_save(uuid, jsonb), marketing.topic_delete(uuid, uuid),
  marketing.campaign_set_topic(uuid, uuid, uuid), marketing.preferences_info(text), marketing.preferences_save(text, jsonb)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION core.email_domain_get(uuid), core.email_domain_save(uuid, jsonb), core.email_domain_check(uuid),
  core.email_domain_pause(uuid, boolean), core.email_domain_send_test(uuid), core.email_domain_remove(uuid),
  core.email_domain_admin_list(), core.email_domain_admin_set(uuid, jsonb),
  marketing.topics_get(uuid), marketing.topic_save(uuid, jsonb), marketing.topic_delete(uuid, uuid),
  marketing.campaign_set_topic(uuid, uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION marketing.preferences_info(text), marketing.preferences_save(text, jsonb) TO anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- Make the existing customer-facing send crons use the company's verified address.
-- Reads each live definition and swaps one expression, so other builders' changes are kept.
-- Idempotent: skips a function that already calls core.email_sender_address.
-- ---------------------------------------------------------------------------------------------
DO $patch$
DECLARE
  f record; v_def text; v_new text;
  v_pat constant text := $q$'" <' || sender || '>'$q$;
  v_anchor constant text := $q$AND marketing.suppressed(s.tenant_id, s.address);$q$;
BEGIN
  FOR f IN SELECT * FROM (VALUES
      ('accounting.send_reminders()', 'r.tenant_id'),
      ('accounting.send_receipt_emails()', 'r.tenant_id'),
      ('accounting.ps_send_permit_emails()', 'r.tenant_id'),
      ('scheduler.send_booking_reminders()', 'r.tenant_id'),
      ('chat.email_send_queue()', 'r.tenant_id'),
      ('marketing.send_queue()', 'one.tenant_id')) AS t(fn, tenant_expr)
  LOOP
    IF to_regprocedure(f.fn) IS NULL THEN RAISE NOTICE '911: % not found, skipped', f.fn; CONTINUE; END IF;
    v_def := pg_get_functiondef(to_regprocedure(f.fn));
    v_new := v_def;
    IF position('core.email_sender_address' IN v_new) = 0 THEN
      v_new := replace(v_new, v_pat, $q$'" <' || core.email_sender_address($q$ || f.tenant_expr || $q$, sender) || '>'$q$);
      IF v_new = v_def THEN RAISE NOTICE '911: sender expression not found in %, left as it was', f.fn; END IF;
    END IF;
    IF f.fn = 'marketing.send_queue()' AND position('marketing.topic_optouts' IN v_new) = 0 THEN
      IF position(v_anchor IN v_new) = 0 THEN
        RAISE NOTICE '911: suppression anchor not found in marketing.send_queue, topic skip not added';
      ELSE
        v_new := replace(v_new, v_anchor, v_anchor || $q$
  UPDATE marketing.sends s SET status = 'skipped', last_error = 'Opted out of this topic before it went out'
  WHERE s.status = 'queued' AND s.kind = 'campaign' AND EXISTS (
    SELECT 1 FROM marketing.campaigns c JOIN marketing.topic_optouts o ON o.topic_id = c.topic_id AND o.tenant_id = c.tenant_id
    WHERE c.id = s.campaign_id AND o.address = coalesce(marketing.norm_email(s.address), s.address));$q$);
      END IF;
    END IF;
    IF v_new <> v_def THEN EXECUTE v_new; END IF;
  END LOOP;
END $patch$;
