-- 887: notification preferences (per category, in-app, email, daily digest)
--
-- Every module writes straight into crm.notifications. This adds:
--   * crm.notifications.category (nullable). Filled from the link path when the writer leaves it out.
--   * core.notification_prefs: per user, per company, per category: in-app on/off and email off/instant/daily.
--   * core.notification_settings: per user digest hour and time zone, and when the last digest went.
--   * A BEFORE INSERT trigger on crm.notifications that sets the category, queues an email when the
--     person asked for one, and drops the in-app row when they muted that category. Security alerts
--     (access, platform, setup) can't be muted in the app.
--   * core.notification_outbox + core.notification_emails, sent by core.notification_email_tick() every
--     5 minutes through Resend (same vault keys as accounting.send_receipt_emails). Demo companies never send.
-- RPCs: core.notification_prefs_get, core.notification_prefs_save, core.notification_prefs_reset (delete path).
-- Page: /saas/setup/notifications.

ALTER TABLE crm.notifications ADD COLUMN IF NOT EXISTS category text;

-- One place that knows the categories and their order on the settings page
CREATE OR REPLACE FUNCTION core.notification_categories()
RETURNS TABLE (key text, label text, hint text, locked boolean, sort int)
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  VALUES
    ('sales', 'Sales and customers', 'Deals, quotes, leads, customer health and partners', false, 1),
    ('finance', 'Money', 'Invoices, bills, payments, spend and travel', false, 2),
    ('people', 'People and HR', 'Leave, overtime, loans, rota, reviews and contractors', false, 3),
    ('operations', 'Stock and operations', 'Stock, orders, the shop, field jobs and devices', false, 4),
    ('projects', 'Projects and calendar', 'Projects, tasks, time and bookings', false, 5),
    ('documents', 'Documents and contracts', 'Contracts, signatures and shared files', false, 6),
    ('governance', 'Governance and risk', 'Policies, risks, incidents and speak-up cases', false, 7),
    ('messages', 'Messages and social', 'Chat, the team inbox, discussions and social posts', false, 8),
    ('marketing', 'Marketing', 'Campaigns, events and journeys', false, 9),
    ('system', 'Assistant and connections', 'Suggestions from the assistant, connected apps and reports', false, 10),
    ('security', 'Security and access', 'Access changes and account alerts. These always show in the app', true, 11),
    ('general', 'Everything else', 'Alerts that don''t belong to one area', false, 12)
$$;

-- Category from the link: /saas/<module>/...
CREATE OR REPLACE FUNCTION core.notification_category(p_link text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE
    WHEN seg IN ('crm', 'partners', 'revenue', 'subscriptions', 'discovery', 'engagement') THEN 'sales'
    WHEN seg IN ('accounting', 'finance', 'spend', 'travel') THEN 'finance'
    WHEN seg IN ('hr', 'workforce', 'compensation', 'school') THEN 'people'
    WHEN seg IN ('inventory', 'shop', 'field', 'manufacturing', 'iot', 'industries') THEN 'operations'
    WHEN seg IN ('projects', 'scheduler') THEN 'projects'
    WHEN seg IN ('docs') THEN 'documents'
    WHEN seg IN ('governance') THEN 'governance'
    WHEN seg IN ('chat', 'social', 'discuss', 'video') THEN 'messages'
    WHEN seg IN ('marketing') THEN 'marketing'
    WHEN seg IN ('brain', 'assistant', 'integrations', 'analytics', 'api', 'app') THEN 'system'
    WHEN seg IN ('access', 'platform', 'setup') THEN 'security'
    ELSE 'general' END
  FROM (SELECT lower(split_part(split_part(split_part(
    CASE WHEN coalesce(p_link, '') LIKE '/saas/%' THEN substr(p_link, 7) ELSE '' END, '?', 1), '#', 1), '/', 1)) AS seg) s;
$$;

CREATE TABLE IF NOT EXISTS core.notification_prefs (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  category text NOT NULL,
  in_app boolean NOT NULL DEFAULT true,
  email text NOT NULL DEFAULT 'off' CHECK (email IN ('off', 'instant', 'daily')),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id, category)
);

CREATE TABLE IF NOT EXISTS core.notification_settings (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  digest_hour int NOT NULL DEFAULT 8 CHECK (digest_hour BETWEEN 0 AND 23),
  time_zone text NOT NULL DEFAULT 'UTC',
  last_digest_on date,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);

CREATE TABLE IF NOT EXISTS core.notification_emails (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('instant', 'digest')),
  to_address text NOT NULL,
  subject text NOT NULL,
  body text NOT NULL,
  item_count int NOT NULL DEFAULT 1,
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'sent', 'failed', 'skipped')),
  request_id bigint,
  attempts int NOT NULL DEFAULT 0,
  sent_at timestamptz,
  error text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_notification_emails_status ON core.notification_emails (status, created_at);
CREATE INDEX IF NOT EXISTS idx_notification_emails_user ON core.notification_emails (tenant_id, user_id, created_at DESC);

CREATE TABLE IF NOT EXISTS core.notification_outbox (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  category text NOT NULL,
  mode text NOT NULL CHECK (mode IN ('instant', 'daily')),
  title text NOT NULL,
  body text,
  link text,
  dedupe_key text,
  email_id uuid REFERENCES core.notification_emails(id) ON DELETE SET NULL,
  done_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_notification_outbox_waiting ON core.notification_outbox (mode, created_at) WHERE done_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_notification_outbox_user ON core.notification_outbox (tenant_id, user_id);
CREATE INDEX IF NOT EXISTS idx_notification_outbox_email ON core.notification_outbox (email_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_notification_outbox_dedupe ON core.notification_outbox (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL;

ALTER TABLE core.notification_prefs ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.notification_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.notification_emails ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.notification_outbox ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS own_rows ON core.notification_prefs;
CREATE POLICY own_rows ON core.notification_prefs FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS own_rows ON core.notification_settings;
CREATE POLICY own_rows ON core.notification_settings FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS own_rows ON core.notification_emails;
CREATE POLICY own_rows ON core.notification_emails FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS own_rows ON core.notification_outbox;
CREATE POLICY own_rows ON core.notification_outbox FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()));

REVOKE ALL ON core.notification_prefs, core.notification_settings, core.notification_emails, core.notification_outbox FROM anon, authenticated;
GRANT SELECT ON core.notification_prefs, core.notification_settings, core.notification_emails, core.notification_outbox TO authenticated;

-- BEFORE INSERT on crm.notifications: set the category, queue email, drop muted in-app rows.
-- It never blocks the insert: anything unexpected just lets the row through as before.
CREATE OR REPLACE FUNCTION core.notification_route()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p core.notification_prefs;
BEGIN
  NEW.category := coalesce(nullif(btrim(NEW.category), ''), core.notification_category(NEW.link));
  BEGIN
    SELECT * INTO p FROM core.notification_prefs
      WHERE tenant_id = NEW.tenant_id AND user_id = NEW.user_id AND category = NEW.category;
    IF NOT FOUND THEN RETURN NEW; END IF;
    -- A repeat of a dedupe key that is already there: the insert will be skipped, so queue nothing
    IF NEW.dedupe_key IS NOT NULL AND EXISTS (SELECT 1 FROM crm.notifications n
        WHERE n.tenant_id = NEW.tenant_id AND n.user_id = NEW.user_id AND n.dedupe_key = NEW.dedupe_key) THEN
      RETURN NEW;
    END IF;
    IF p.email IN ('instant', 'daily') THEN
      INSERT INTO core.notification_outbox (tenant_id, user_id, category, mode, title, body, link, dedupe_key)
      VALUES (NEW.tenant_id, NEW.user_id, NEW.category, p.email, left(NEW.title, 200), left(NEW.body, 1000), left(NEW.link, 500), NEW.dedupe_key)
      ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
    END IF;
    IF NOT p.in_app AND NEW.category <> 'security' THEN
      RETURN NULL;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Notification preferences were skipped: %', SQLERRM;
  END;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS a_notification_route ON crm.notifications;
CREATE TRIGGER a_notification_route BEFORE INSERT ON crm.notifications
  FOR EACH ROW EXECUTE FUNCTION core.notification_route();

-- Fill the category on rows already there
UPDATE crm.notifications SET category = core.notification_category(link) WHERE category IS NULL;

CREATE OR REPLACE FUNCTION core.notification_tz_ok(p_tz text)
RETURNS boolean LANGUAGE plpgsql STABLE SET search_path = '' AS $$
BEGIN
  PERFORM now() AT TIME ZONE p_tz;
  RETURN p_tz IS NOT NULL AND length(p_tz) <= 64;
EXCEPTION WHEN OTHERS THEN RETURN false;
END $$;

-- The settings page
CREATE OR REPLACE FUNCTION core.notification_prefs_get(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE me uuid := auth.uid(); s core.notification_settings; v_email text; v_connected boolean;
BEGIN
  PERFORM core.today_require_member(p_tenant);
  SELECT * INTO s FROM core.notification_settings WHERE tenant_id = p_tenant AND user_id = me;
  SELECT email INTO v_email FROM auth.users WHERE id = me;
  v_connected := EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'resend_api_key')
    AND EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'reminder_email_from')
    AND NOT coalesce(demo.is_demo_tenant(p_tenant), false);
  RETURN jsonb_build_object(
    'categories', (SELECT jsonb_agg(jsonb_build_object('key', c.key, 'label', c.label, 'hint', c.hint, 'locked', c.locked,
        'in_app', coalesce(p.in_app, true), 'email', coalesce(p.email, 'off'),
        'last_30_days', (SELECT count(*) FROM crm.notifications n WHERE n.tenant_id = p_tenant AND n.user_id = me
           AND n.category = c.key AND n.created_at > now() - interval '30 days')) ORDER BY c.sort)
      FROM core.notification_categories() c
      LEFT JOIN core.notification_prefs p ON p.tenant_id = p_tenant AND p.user_id = me AND p.category = c.key),
    'digest_hour', coalesce(s.digest_hour, 8),
    'time_zone', coalesce(s.time_zone, 'UTC'),
    'last_digest_on', s.last_digest_on,
    'email_address', v_email,
    'email_connected', v_connected,
    'recent_emails', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'kind', e.kind, 'subject', e.subject, 'status', e.status,
        'items', e.item_count, 'created_at', e.created_at, 'sent_at', e.sent_at) ORDER BY e.created_at DESC)
      FROM (SELECT * FROM core.notification_emails WHERE tenant_id = p_tenant AND user_id = me ORDER BY created_at DESC LIMIT 10) e), '[]'::jsonb),
    'waiting_for_digest', (SELECT count(*) FROM core.notification_outbox o WHERE o.tenant_id = p_tenant AND o.user_id = me
      AND o.mode = 'daily' AND o.done_at IS NULL)
  );
END $$;

-- p_data: { prefs: [{category, in_app, email}], digest_hour, time_zone }
CREATE OR REPLACE FUNCTION core.notification_prefs_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me uuid := auth.uid(); r jsonb; v_cat text; v_email text; v_in boolean; v_hour int; v_tz text;
BEGIN
  PERFORM core.today_require_member(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF p_data ? 'prefs' THEN
    IF jsonb_typeof(p_data->'prefs') <> 'array' THEN RAISE EXCEPTION 'Send the choices as a list'; END IF;
    IF jsonb_array_length(p_data->'prefs') > 50 THEN RAISE EXCEPTION 'Too many choices at once'; END IF;
    FOR r IN SELECT * FROM jsonb_array_elements(p_data->'prefs') LOOP
      v_cat := r->>'category';
      IF NOT EXISTS (SELECT 1 FROM core.notification_categories() c WHERE c.key = v_cat) THEN
        RAISE EXCEPTION 'Unknown alert type %', coalesce(v_cat, '(blank)');
      END IF;
      v_email := coalesce(r->>'email', 'off');
      IF v_email NOT IN ('off', 'instant', 'daily') THEN RAISE EXCEPTION 'Email must be off, right away or in the daily digest'; END IF;
      v_in := coalesce((r->>'in_app')::boolean, true);
      IF v_cat = 'security' THEN v_in := true; END IF;
      INSERT INTO core.notification_prefs (tenant_id, user_id, category, in_app, email, updated_at)
      VALUES (p_tenant, me, v_cat, v_in, v_email, now())
      ON CONFLICT (tenant_id, user_id, category) DO UPDATE SET in_app = EXCLUDED.in_app, email = EXCLUDED.email, updated_at = now();
    END LOOP;
  END IF;
  IF p_data ? 'digest_hour' OR p_data ? 'time_zone' THEN
    v_hour := coalesce((p_data->>'digest_hour')::int, (SELECT digest_hour FROM core.notification_settings WHERE tenant_id = p_tenant AND user_id = me), 8);
    IF v_hour NOT BETWEEN 0 AND 23 THEN RAISE EXCEPTION 'Pick an hour between 0 and 23'; END IF;
    v_tz := coalesce(nullif(btrim(p_data->>'time_zone'), ''), (SELECT time_zone FROM core.notification_settings WHERE tenant_id = p_tenant AND user_id = me), 'UTC');
    IF NOT core.notification_tz_ok(v_tz) THEN RAISE EXCEPTION 'That time zone isn''t one we know'; END IF;
    INSERT INTO core.notification_settings (tenant_id, user_id, digest_hour, time_zone, updated_at)
    VALUES (p_tenant, me, v_hour, v_tz, now())
    ON CONFLICT (tenant_id, user_id) DO UPDATE SET digest_hour = EXCLUDED.digest_hour, time_zone = EXCLUDED.time_zone, updated_at = now();
  END IF;
  -- Emails waiting for a category that is now off are dropped
  UPDATE core.notification_outbox o SET done_at = now()
    WHERE o.tenant_id = p_tenant AND o.user_id = me AND o.done_at IS NULL
      AND NOT EXISTS (SELECT 1 FROM core.notification_prefs p WHERE p.tenant_id = o.tenant_id AND p.user_id = o.user_id
        AND p.category = o.category AND p.email = o.mode);
  RETURN core.notification_prefs_get(p_tenant);
END $$;

-- Delete path: back to the defaults (everything in the app, no email)
CREATE OR REPLACE FUNCTION core.notification_prefs_reset(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me uuid := auth.uid();
BEGIN
  PERFORM core.today_require_member(p_tenant);
  DELETE FROM core.notification_prefs WHERE tenant_id = p_tenant AND user_id = me;
  DELETE FROM core.notification_settings WHERE tenant_id = p_tenant AND user_id = me;
  UPDATE core.notification_outbox SET done_at = now() WHERE tenant_id = p_tenant AND user_id = me AND done_at IS NULL;
  RETURN core.notification_prefs_get(p_tenant);
END $$;

-- Builds and sends the emails. Runs every 5 minutes.
CREATE OR REPLACE FUNCTION core.notification_email_tick()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r record; api_key text; sender text; sent int := 0; built int := 0; digests int := 0; request bigint;
  v_email uuid; v_to text; v_local timestamp; v_body text; v_count int;
  base_url constant text := 'https://api.get-ly.com';
BEGIN
  -- 1. Answers from the email service
  FOR r IN SELECT g.id, g.sent_at, h.status_code, h.content, h.error_msg, h.timed_out
    FROM core.notification_emails g LEFT JOIN net._http_response h ON h.id = g.request_id WHERE g.status = 'sending' LOOP
    IF r.status_code BETWEEN 200 AND 299 THEN UPDATE core.notification_emails SET status = 'sent', error = NULL WHERE id = r.id;
    ELSIF r.status_code IS NOT NULL OR r.timed_out OR r.error_msg IS NOT NULL THEN
      UPDATE core.notification_emails SET status = 'failed', error = left(coalesce('The email service answered ' || r.status_code || ': ' || r.content, r.error_msg, 'No answer'), 300) WHERE id = r.id;
    ELSIF r.sent_at < now() - interval '30 minutes' THEN UPDATE core.notification_emails SET status = 'failed', error = 'No answer from the email service' WHERE id = r.id;
    END IF;
  END LOOP;

  -- 2. Right-away emails: one per alert
  FOR r IN SELECT o.*, u.email AS to_address, t.name AS org FROM core.notification_outbox o
      JOIN auth.users u ON u.id = o.user_id JOIN public.tenants t ON t.id = o.tenant_id
      WHERE o.mode = 'instant' AND o.done_at IS NULL ORDER BY o.created_at LIMIT 200 LOOP
    IF r.to_address IS NULL OR r.created_at < now() - interval '1 day'
       OR NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = r.tenant_id AND m.user_id = r.user_id) THEN
      UPDATE core.notification_outbox SET done_at = now() WHERE id = r.id;
      CONTINUE;
    END IF;
    INSERT INTO core.notification_emails (tenant_id, user_id, kind, to_address, subject, body, item_count)
    VALUES (r.tenant_id, r.user_id, 'instant', r.to_address, left(r.org || ': ' || r.title, 200),
      r.title || E'\n\n' || coalesce(r.body || E'\n\n', '') || CASE WHEN r.link LIKE '/%' THEN 'Open it: ' || base_url || r.link || E'\n\n' ELSE '' END
        || 'You get this because email is on for ' || (SELECT c.label FROM core.notification_categories() c WHERE c.key = r.category)
        || '. Change it in Setup > Notifications: ' || base_url || '/saas/setup/notifications', 1)
    RETURNING id INTO v_email;
    UPDATE core.notification_outbox SET email_id = v_email, done_at = now() WHERE id = r.id;
    built := built + 1;
  END LOOP;

  -- 3. Daily digests: once a day per person, at their hour in their time zone
  FOR r IN SELECT o.tenant_id, o.user_id, u.email AS to_address, t.name AS org,
        coalesce(s.digest_hour, 8) AS digest_hour, coalesce(s.time_zone, 'UTC') AS tz, s.last_digest_on
      FROM (SELECT DISTINCT tenant_id, user_id FROM core.notification_outbox WHERE mode = 'daily' AND done_at IS NULL) o
      JOIN auth.users u ON u.id = o.user_id JOIN public.tenants t ON t.id = o.tenant_id
      LEFT JOIN core.notification_settings s ON s.tenant_id = o.tenant_id AND s.user_id = o.user_id LOOP
    v_local := now() AT TIME ZONE (CASE WHEN core.notification_tz_ok(r.tz) THEN r.tz ELSE 'UTC' END);
    IF extract(hour FROM v_local) < r.digest_hour OR r.last_digest_on >= v_local::date THEN CONTINUE; END IF;
    IF r.to_address IS NULL OR NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = r.tenant_id AND m.user_id = r.user_id) THEN
      UPDATE core.notification_outbox SET done_at = now() WHERE tenant_id = r.tenant_id AND user_id = r.user_id AND mode = 'daily' AND done_at IS NULL;
      CONTINUE;
    END IF;
    SELECT count(*), string_agg('- ' || q.title || coalesce(' (' || left(q.body, 140) || ')', '')
        || CASE WHEN q.link LIKE '/%' THEN E'\n  ' || base_url || q.link ELSE '' END, E'\n' ORDER BY q.created_at)
      INTO v_count, v_body
      FROM (SELECT * FROM core.notification_outbox WHERE tenant_id = r.tenant_id AND user_id = r.user_id AND mode = 'daily' AND done_at IS NULL
            ORDER BY created_at LIMIT 60) q;
    v_to := r.to_address;
    INSERT INTO core.notification_emails (tenant_id, user_id, kind, to_address, subject, body, item_count)
    VALUES (r.tenant_id, r.user_id, 'digest', v_to,
      left(r.org || ': your daily summary, ' || v_count || CASE WHEN v_count = 1 THEN ' alert' ELSE ' alerts' END, 200),
      'Here is what happened since your last summary.' || E'\n\n' || v_body || E'\n\n'
        || 'Change what goes in this summary in Setup > Notifications: ' || base_url || '/saas/setup/notifications', v_count)
    RETURNING id INTO v_email;
    UPDATE core.notification_outbox SET email_id = v_email, done_at = now()
      WHERE tenant_id = r.tenant_id AND user_id = r.user_id AND mode = 'daily' AND done_at IS NULL;
    INSERT INTO core.notification_settings (tenant_id, user_id, last_digest_on) VALUES (r.tenant_id, r.user_id, v_local::date)
      ON CONFLICT (tenant_id, user_id) DO UPDATE SET last_digest_on = EXCLUDED.last_digest_on;
    digests := digests + 1;
  END LOOP;

  -- 4. Send what is queued
  UPDATE core.notification_emails SET status = 'skipped', error = 'Demo companies don''t send email'
    WHERE status = 'queued' AND coalesce(demo.is_demo_tenant(tenant_id), false);
  SELECT decrypted_secret INTO api_key FROM vault.decrypted_secrets WHERE name = 'resend_api_key' LIMIT 1;
  SELECT decrypted_secret INTO sender FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1;
  IF api_key IS NOT NULL AND sender IS NOT NULL THEN
    FOR r IN SELECT g.*, t.name AS org FROM core.notification_emails g JOIN public.tenants t ON t.id = g.tenant_id
        WHERE g.status = 'queued' ORDER BY g.created_at LIMIT 50 LOOP
      request := net.http_post(url := 'https://api.resend.com/emails',
        body := jsonb_build_object('from', '"' || replace(left(r.org, 80), '"', '') || ' via Get-ly" <' || sender || '>',
          'to', jsonb_build_array(r.to_address), 'subject', r.subject, 'text', r.body),
        headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'), timeout_milliseconds := 8000);
      UPDATE core.notification_emails SET status = 'sending', request_id = request, sent_at = now(), attempts = attempts + 1 WHERE id = r.id;
      sent := sent + 1;
    END LOOP;
  END IF;

  -- 5. Tidy: keep 90 days
  DELETE FROM core.notification_outbox WHERE created_at < now() - interval '90 days';
  DELETE FROM core.notification_emails WHERE created_at < now() - interval '90 days';

  RETURN jsonb_build_object('built', built, 'digests', digests, 'sent', sent, 'connected', api_key IS NOT NULL AND sender IS NOT NULL);
END $$;

REVOKE ALL ON FUNCTION core.notification_route() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.notification_email_tick() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.notification_prefs_get(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.notification_prefs_save(uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.notification_prefs_reset(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.notification_prefs_get(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION core.notification_prefs_save(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION core.notification_prefs_reset(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION core.notification_categories() TO authenticated;
GRANT EXECUTE ON FUNCTION core.notification_category(text) TO authenticated;

DO $$
BEGIN
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'notification-emails';
  PERFORM cron.schedule('notification-emails', '*/5 * * * *', 'SELECT core.notification_email_tick()');
END $$;
