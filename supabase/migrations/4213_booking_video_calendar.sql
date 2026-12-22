-- 4213: booking video links and two-way calendar sync (schema scheduler)
--
-- Additive. Adds:
--   * scheduler.calendar_apps          each company's own Google / Microsoft / Zoom app (client id + secret in Vault).
--                                      Own table: social.network_apps only allows meta/linkedin/x and its functions
--                                      treat every row as a social network, so it is not reused.
--   * scheduler.calendar_oauth_states  one-time sign-in states (hashed)
--   * scheduler.calendar_connections   a person's connected Google or Outlook calendar (tokens in Vault)
--   * scheduler.video_settings         company default video provider (zoom | google_meet | teams | custom_link)
--   * services.video_provider          per-service override (NULL = company default)
--   * bookings.video_url, video_provider, external_event_ids, ext_sync_hash, ext_sync_error, ext_sync_attempts
--   * busy_blocks.connection_id        busy times pulled from a connected calendar go into the SAME busy_blocks the
--                                      ICS feeds use (feed_id becomes nullable; exactly one of feed_id/connection_id
--                                      is set), so free_slots and away_during respect them unchanged.
-- Changes (CREATE OR REPLACE, same signatures and behaviour plus the video link):
--   * scheduler.booking_json         also returns video_url / video_provider; room_url falls back to video_url so every
--                                    screen that already shows "Join video call" shows the calendar/Zoom link.
--   * scheduler.queue_booking_reminders  the appointment reminder includes the video link when there is one.
--   * sysadmin.server_scopes         the 'automations' key also opens scheduler.cal_srv_* and scheduler.booking_srv_*;
--                                    existing 'automations' keys get the same scopes.
-- Server-only functions (p_key, automations key): cal_srv_due, cal_srv_tokens, cal_srv_put_tokens, cal_srv_save_busy,
--   cal_srv_oauth_app, cal_srv_oauth_complete, booking_srv_pending_sync, booking_srv_set_external, booking_srv_sync_failed.
-- pg_cron 'scheduler-calendar-sync' wakes /api/scheduler/calendar/sync every 5 minutes.
-- Undo: supabase/rollback/4213_booking_video_calendar_down.sql

-- ------------------------------------------------------------------ tables and columns
CREATE TABLE IF NOT EXISTS scheduler.calendar_apps (
  tenant_id        uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider         text NOT NULL CHECK (provider IN ('google', 'microsoft', 'zoom')),
  client_id        text NOT NULL CHECK (length(btrim(client_id)) BETWEEN 1 AND 200),
  client_secret_id uuid,
  account_id       text CHECK (length(account_id) <= 100),
  updated_by       uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at       timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, provider)
);
ALTER TABLE scheduler.calendar_apps ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE scheduler.calendar_apps FROM public, anon, authenticated;

CREATE TABLE IF NOT EXISTS scheduler.calendar_oauth_states (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id     uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  provider    text NOT NULL CHECK (provider IN ('google', 'microsoft')),
  state_hash  text NOT NULL UNIQUE CHECK (length(state_hash) = 64),
  created_at  timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE scheduler.calendar_oauth_states ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE scheduler.calendar_oauth_states FROM public, anon, authenticated;

CREATE TABLE IF NOT EXISTS scheduler.calendar_connections (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id          uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  provider         text NOT NULL CHECK (provider IN ('google', 'microsoft')),
  email            text CHECK (length(email) <= 254),
  token_secret_id  uuid,
  calendar_id      text NOT NULL DEFAULT 'primary' CHECK (length(calendar_id) BETWEEN 1 AND 300),
  read_busy        boolean NOT NULL DEFAULT true,
  write_events     boolean NOT NULL DEFAULT true,
  sync_cursor      text CHECK (length(sync_cursor) <= 2000),
  status           text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'error', 'disconnected')),
  busy_count       integer NOT NULL DEFAULT 0,
  checked_at       timestamptz,
  last_sync_at     timestamptz,
  last_error       text CHECK (length(last_error) <= 300),
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, user_id, provider)
);
CREATE INDEX IF NOT EXISTS idx_calendar_connections_due ON scheduler.calendar_connections (checked_at NULLS FIRST);
CREATE INDEX IF NOT EXISTS idx_calendar_connections_user ON scheduler.calendar_connections (user_id);
ALTER TABLE scheduler.calendar_connections ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE scheduler.calendar_connections FROM public, anon, authenticated;

CREATE TABLE IF NOT EXISTS scheduler.video_settings (
  tenant_id    uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider     text NOT NULL DEFAULT 'google_meet' CHECK (provider IN ('zoom', 'google_meet', 'teams', 'custom_link')),
  custom_link  text CHECK (custom_link ~ '^https://[^\s]{4,995}$'),
  updated_by   uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at   timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE scheduler.video_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE scheduler.video_settings FROM public, anon, authenticated;

ALTER TABLE scheduler.services ADD COLUMN IF NOT EXISTS video_provider text
  CHECK (video_provider IN ('zoom', 'google_meet', 'teams', 'custom_link'));

ALTER TABLE scheduler.bookings
  ADD COLUMN IF NOT EXISTS video_url text CHECK (video_url ~ '^https://[^\s]{4,995}$'),
  ADD COLUMN IF NOT EXISTS video_provider text CHECK (video_provider IN ('zoom', 'google_meet', 'teams', 'custom_link')),
  ADD COLUMN IF NOT EXISTS external_event_ids jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(external_event_ids) = 'object'),
  ADD COLUMN IF NOT EXISTS ext_sync_hash text,
  ADD COLUMN IF NOT EXISTS ext_sync_error text CHECK (length(ext_sync_error) <= 300),
  ADD COLUMN IF NOT EXISTS ext_sync_attempts smallint NOT NULL DEFAULT 0;

ALTER TABLE scheduler.busy_blocks
  ADD COLUMN IF NOT EXISTS connection_id uuid REFERENCES scheduler.calendar_connections(id) ON DELETE CASCADE;
ALTER TABLE scheduler.busy_blocks ALTER COLUMN feed_id DROP NOT NULL;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'busy_blocks_one_source' AND conrelid = 'scheduler.busy_blocks'::regclass) THEN
    ALTER TABLE scheduler.busy_blocks ADD CONSTRAINT busy_blocks_one_source CHECK ((feed_id IS NULL) <> (connection_id IS NULL));
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS idx_scheduler_busy_blocks_connection ON scheduler.busy_blocks (connection_id);

-- Secrets go with their rows
CREATE OR REPLACE FUNCTION scheduler.drop_calendar_secret()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF TG_TABLE_NAME = 'calendar_connections' THEN DELETE FROM vault.secrets WHERE id = OLD.token_secret_id;
  ELSE DELETE FROM vault.secrets WHERE id = OLD.client_secret_id; END IF;
  RETURN OLD;
END;
$$;
REVOKE ALL ON FUNCTION scheduler.drop_calendar_secret() FROM public, anon, authenticated;
DROP TRIGGER IF EXISTS drop_calendar_secret ON scheduler.calendar_connections;
CREATE TRIGGER drop_calendar_secret AFTER DELETE ON scheduler.calendar_connections FOR EACH ROW EXECUTE FUNCTION scheduler.drop_calendar_secret();
DROP TRIGGER IF EXISTS drop_calendar_app_secret ON scheduler.calendar_apps;
CREATE TRIGGER drop_calendar_app_secret AFTER DELETE ON scheduler.calendar_apps FOR EACH ROW EXECUTE FUNCTION scheduler.drop_calendar_secret();

-- ------------------------------------------------------------------ server key scope
CREATE OR REPLACE FUNCTION sysadmin.server_scopes(p_service text)
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case p_service
    when 'einvoice'    then array['einvoice.']
    when 'messaging'   then array['marketing.', 'crm.email_reply_srv_', 'chat.srv_', 'chat.inbound_channel_message',
                                  'crm.mailbox_srv_', 'crm.call_srv_']
    when 'automations' then array['planning.morning_srv_', 'planning.report_srv_', 'planning.social_srv_', 'planning.slack_act',
                                  'scheduler.cal_srv_', 'scheduler.booking_srv_']
    when 'payments'    then array['public.paylink_', 'public.savecard_', 'public.statement_link_', 'public.feecharge_',
                                  'commerce.', 'accounting.mm_srv_', 'market.connect_', 'spend.issuing_', 'revenue.',
                                  'public.spend_issuing_']
    when 'logistics'   then array['procure.courier_']
    when 'discovery'   then array['discovery.']
    when 'docs'        then array['docs.']
    when 'guard'       then array['public.guard_']
    when 'billing'     then array['public.platform_billing_ingest', 'public.platform_billing_refusal']
  end || array['public.srv_rate_hit'];
$function$;
REVOKE ALL ON FUNCTION sysadmin.server_scopes(text) FROM PUBLIC, anon, authenticated;

UPDATE sysadmin.server_keys SET scopes = scopes || ARRAY['scheduler.cal_srv_', 'scheduler.booking_srv_']
WHERE name = 'automations' AND NOT ('scheduler.cal_srv_' = ANY (scopes));

-- ------------------------------------------------------------------ helpers
-- The video provider a booking's service uses (service override, else company default), or NULL when not a video service
CREATE OR REPLACE FUNCTION scheduler.video_provider_for(p_service uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT CASE WHEN s.location_type = 'video'
    THEN coalesce(s.video_provider, (SELECT v.provider FROM scheduler.video_settings v WHERE v.tenant_id = s.tenant_id), 'google_meet') END
  FROM scheduler.services s WHERE s.id = p_service;
$$;
REVOKE ALL ON FUNCTION scheduler.video_provider_for(uuid) FROM public, anon, authenticated;

-- What a calendar event depends on; when this changes the event is pushed again
CREATE OR REPLACE FUNCTION scheduler.booking_sync_hash(b scheduler.bookings)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT md5(concat_ws('|', b.starts_at, b.ends_at, b.status, b.staff_id, b.service_id, b.customer_name, b.customer_email, b.video_url));
$$;
REVOKE ALL ON FUNCTION scheduler.booking_sync_hash(scheduler.bookings) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION scheduler.calendar_connection_json(c scheduler.calendar_connections)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT jsonb_build_object('id', c.id, 'user_id', c.user_id, 'provider', c.provider, 'email', c.email, 'calendar_id', c.calendar_id,
    'read_busy', c.read_busy, 'write_events', c.write_events, 'status', c.status, 'busy_count', c.busy_count,
    'last_sync_at', c.last_sync_at, 'last_error', c.last_error, 'created_at', c.created_at,
    'staff_name', coalesce((SELECT st.display_name FROM scheduler.staff st WHERE st.tenant_id = c.tenant_id AND st.user_id = c.user_id),
                           (SELECT u.email FROM auth.users u WHERE u.id = c.user_id), 'Team member'),
    'mine', c.user_id = auth.uid());
$$;
REVOKE ALL ON FUNCTION scheduler.calendar_connection_json(scheduler.calendar_connections) FROM public, anon, authenticated;

-- The connection, if the caller may change it (their own, or any for owners and admins)
CREATE OR REPLACE FUNCTION scheduler.calendar_connection_mine(p_tenant uuid, p_id uuid)
RETURNS scheduler.calendar_connections LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c scheduler.calendar_connections;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO c FROM scheduler.calendar_connections WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND OR (c.user_id <> auth.uid() AND NOT scheduler.is_manager(p_tenant)) THEN RAISE EXCEPTION 'Calendar not found'; END IF;
  RETURN c;
END;
$$;
REVOKE ALL ON FUNCTION scheduler.calendar_connection_mine(uuid, uuid) FROM public, anon, authenticated;

-- ------------------------------------------------------------------ apps (owners and admins)
CREATE OR REPLACE FUNCTION scheduler.calendar_apps_json(p_tenant uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT coalesce(jsonb_object_agg(a.provider, jsonb_build_object('client_id', a.client_id, 'has_secret', a.client_secret_id IS NOT NULL,
    'account_id', a.account_id, 'updated_at', a.updated_at)), '{}'::jsonb)
  FROM scheduler.calendar_apps a WHERE a.tenant_id = p_tenant;
$$;
REVOKE ALL ON FUNCTION scheduler.calendar_apps_json(uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION scheduler.calendar_app_save(p_tenant uuid, p_provider text, p_client_id text, p_client_secret text, p_account_id text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id text := btrim(coalesce(p_client_id, '')); v_secret text := btrim(coalesce(p_client_secret, ''));
  v_account text := nullif(btrim(coalesce(p_account_id, '')), '');
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF p_provider NOT IN ('google', 'microsoft', 'zoom') THEN RAISE EXCEPTION 'Choose Google, Microsoft or Zoom'; END IF;
  IF length(v_id) NOT BETWEEN 1 AND 200 OR v_id !~ '^[A-Za-z0-9._~-]+$' THEN RAISE EXCEPTION 'Paste the app''s client ID'; END IF;
  IF length(v_secret) > 500 THEN RAISE EXCEPTION 'That secret looks too long'; END IF;
  IF p_provider = 'zoom' AND (v_account IS NULL OR v_account !~ '^[A-Za-z0-9_-]{5,100}$') THEN RAISE EXCEPTION 'Paste the Zoom account ID too'; END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.calendar_apps WHERE tenant_id = p_tenant AND provider = p_provider) AND v_secret = '' THEN
    RAISE EXCEPTION 'Paste the app''s client secret too';
  END IF;
  INSERT INTO scheduler.calendar_apps (tenant_id, provider, client_id, client_secret_id, account_id, updated_by)
  VALUES (p_tenant, p_provider, v_id, CASE WHEN v_secret <> '' THEN planning.put_secret(NULL, v_secret, 'scheduler:' || p_provider || ':app') END,
    CASE WHEN p_provider = 'zoom' THEN v_account END, auth.uid())
  ON CONFLICT (tenant_id, provider) DO UPDATE SET client_id = EXCLUDED.client_id,
    client_secret_id = CASE WHEN v_secret <> '' THEN planning.put_secret(scheduler.calendar_apps.client_secret_id, v_secret, 'scheduler:' || p_provider || ':app')
                            ELSE scheduler.calendar_apps.client_secret_id END,
    account_id = EXCLUDED.account_id, updated_by = auth.uid(), updated_at = now();
  RETURN scheduler.calendar_apps_json(p_tenant);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.calendar_app_save(uuid, text, text, text, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.calendar_app_save(uuid, text, text, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION scheduler.calendar_app_remove(p_tenant uuid, p_provider text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  DELETE FROM scheduler.calendar_apps WHERE tenant_id = p_tenant AND provider = p_provider;
  RETURN scheduler.calendar_apps_json(p_tenant);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.calendar_app_remove(uuid, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.calendar_app_remove(uuid, text) TO authenticated;

-- ------------------------------------------------------------------ connections (staff: their own; managers: all)
CREATE OR REPLACE FUNCTION scheduler.calendar_connections_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_manager boolean;
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  v_manager := scheduler.is_manager(p_tenant);
  RETURN jsonb_build_object(
    'can_manage', v_manager,
    'apps', (SELECT coalesce(jsonb_object_agg(k, v - 'client_id' || CASE WHEN v_manager THEN jsonb_build_object('client_id', v->'client_id') ELSE '{}'::jsonb END), '{}'::jsonb)
             FROM jsonb_each(scheduler.calendar_apps_json(p_tenant)) e(k, v)),
    'connections', coalesce((SELECT jsonb_agg(scheduler.calendar_connection_json(c) ORDER BY c.user_id = auth.uid() DESC, c.created_at)
      FROM scheduler.calendar_connections c WHERE c.tenant_id = p_tenant AND (v_manager OR c.user_id = auth.uid())), '[]'::jsonb));
END;
$$;
REVOKE ALL ON FUNCTION scheduler.calendar_connections_list(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.calendar_connections_list(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION scheduler.calendar_connection_set(p_tenant uuid, p_id uuid, p_read_busy boolean, p_write_events boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c scheduler.calendar_connections := scheduler.calendar_connection_mine(p_tenant, p_id);
BEGIN
  UPDATE scheduler.calendar_connections SET read_busy = coalesce(p_read_busy, read_busy), write_events = coalesce(p_write_events, write_events),
    checked_at = NULL, updated_at = now()
  WHERE id = c.id RETURNING * INTO c;
  IF NOT c.read_busy THEN
    DELETE FROM scheduler.busy_blocks WHERE connection_id = c.id;
    UPDATE scheduler.calendar_connections SET busy_count = 0 WHERE id = c.id RETURNING * INTO c;
  END IF;
  RETURN scheduler.calendar_connection_json(c);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.calendar_connection_set(uuid, uuid, boolean, boolean) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.calendar_connection_set(uuid, uuid, boolean, boolean) TO authenticated;

-- Forget the calendar: tokens (Vault) and its busy times go with it. Events already written stay in that calendar.
CREATE OR REPLACE FUNCTION scheduler.calendar_disconnect(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c scheduler.calendar_connections := scheduler.calendar_connection_mine(p_tenant, p_id);
BEGIN
  DELETE FROM scheduler.calendar_connections WHERE id = c.id;
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION scheduler.calendar_disconnect(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.calendar_disconnect(uuid, uuid) TO authenticated;

-- "Sync now": marks it due; /api/scheduler/calendar/sync then runs it straight away
CREATE OR REPLACE FUNCTION scheduler.calendar_sync_now(p_tenant uuid, p_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c scheduler.calendar_connections := scheduler.calendar_connection_mine(p_tenant, p_id);
BEGIN
  IF c.checked_at > now() - interval '20 seconds' THEN RAISE EXCEPTION 'It is syncing already. Try again in a moment.'; END IF;
  UPDATE scheduler.calendar_connections SET checked_at = NULL WHERE id = c.id;
  UPDATE scheduler.bookings SET ext_sync_attempts = 0
  WHERE tenant_id = p_tenant AND staff_id = c.user_id AND starts_at > now() AND ext_sync_attempts > 0;
  RETURN c.id;
END;
$$;
REVOKE ALL ON FUNCTION scheduler.calendar_sync_now(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.calendar_sync_now(uuid, uuid) TO authenticated;

-- ------------------------------------------------------------------ sign-in
CREATE OR REPLACE FUNCTION scheduler.cal_oauth_begin(p_tenant uuid, p_provider text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE a scheduler.calendar_apps; v_state text := encode(extensions.gen_random_bytes(24), 'hex');
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF p_provider NOT IN ('google', 'microsoft') THEN RAISE EXCEPTION 'Choose Google or Outlook'; END IF;
  SELECT * INTO a FROM scheduler.calendar_apps WHERE tenant_id = p_tenant AND provider = p_provider;
  IF NOT FOUND OR a.client_secret_id IS NULL THEN
    RAISE EXCEPTION 'An owner or admin needs to add the company''s % app first (Scheduler, Calendars)', CASE p_provider WHEN 'google' THEN 'Google' ELSE 'Microsoft' END;
  END IF;
  DELETE FROM scheduler.calendar_oauth_states WHERE created_at < now() - interval '1 hour';
  INSERT INTO scheduler.calendar_oauth_states (tenant_id, user_id, provider, state_hash)
  VALUES (p_tenant, auth.uid(), p_provider, encode(extensions.digest(v_state, 'sha256'), 'hex'));
  RETURN jsonb_build_object('state', v_state, 'client_id', a.client_id);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.cal_oauth_begin(uuid, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.cal_oauth_begin(uuid, text) TO authenticated;

-- Server key + the person who started the sign-in: the app's secret, to swap the code for tokens
CREATE OR REPLACE FUNCTION scheduler.cal_srv_oauth_app(p_key text, p_tenant uuid, p_provider text, p_state text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE a scheduler.calendar_apps;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  PERFORM scheduler.require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.calendar_oauth_states s WHERE s.state_hash = encode(extensions.digest(coalesce(p_state, ''), 'sha256'), 'hex')
                 AND s.tenant_id = p_tenant AND s.provider = p_provider AND s.user_id = auth.uid() AND s.created_at > now() - interval '15 minutes') THEN
    RAISE EXCEPTION 'That sign-in link has expired. Start connecting again.';
  END IF;
  SELECT * INTO a FROM scheduler.calendar_apps WHERE tenant_id = p_tenant AND provider = p_provider;
  IF NOT FOUND THEN RAISE EXCEPTION 'The app was removed. Ask an owner or admin to add it again.'; END IF;
  RETURN jsonb_build_object('client_id', a.client_id, 'client_secret', planning.read_secret(a.client_secret_id));
END;
$$;
REVOKE ALL ON FUNCTION scheduler.cal_srv_oauth_app(text, uuid, text, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.cal_srv_oauth_app(text, uuid, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION scheduler.cal_srv_oauth_complete(p_key text, p_tenant uuid, p_provider text, p_state text, p_email text, p_tokens jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c scheduler.calendar_connections; v_hash text := encode(extensions.digest(coalesce(p_state, ''), 'sha256'), 'hex');
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  PERFORM scheduler.require_staff(p_tenant);
  DELETE FROM scheduler.calendar_oauth_states s WHERE s.state_hash = v_hash AND s.tenant_id = p_tenant AND s.provider = p_provider
    AND s.user_id = auth.uid() AND s.created_at > now() - interval '15 minutes';
  IF NOT FOUND THEN RAISE EXCEPTION 'That sign-in link has expired. Start connecting again.'; END IF;
  IF jsonb_typeof(p_tokens) <> 'object' OR coalesce(p_tokens->>'refresh_token', '') = '' THEN
    RAISE EXCEPTION 'The calendar didn''t give lasting access. Remove the app''s access in your account settings and connect again.';
  END IF;
  SELECT * INTO c FROM scheduler.calendar_connections WHERE tenant_id = p_tenant AND user_id = auth.uid() AND provider = p_provider FOR UPDATE;
  IF FOUND THEN
    UPDATE scheduler.calendar_connections SET email = left(p_email, 254), token_secret_id = planning.put_secret(c.token_secret_id, p_tokens::text, 'scheduler:calendar:' || p_provider),
      status = 'active', last_error = NULL, checked_at = NULL, sync_cursor = NULL, updated_at = now()
    WHERE id = c.id RETURNING * INTO c;
  ELSE
    INSERT INTO scheduler.calendar_connections (tenant_id, user_id, provider, email, token_secret_id)
    VALUES (p_tenant, auth.uid(), p_provider, left(p_email, 254), planning.put_secret(NULL, p_tokens::text, 'scheduler:calendar:' || p_provider))
    RETURNING * INTO c;
  END IF;
  RETURN scheduler.calendar_connection_json(c);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.cal_srv_oauth_complete(text, uuid, text, text, text, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.cal_srv_oauth_complete(text, uuid, text, text, text, jsonb) TO authenticated;

-- ------------------------------------------------------------------ server-only sync
CREATE OR REPLACE FUNCTION scheduler.cal_srv_due(p_key text, p_limit integer, p_only uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE out jsonb;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  WITH due AS (
    SELECT c.id FROM scheduler.calendar_connections c
    WHERE c.status <> 'disconnected' AND (p_only IS NULL OR c.id = p_only)
      AND (c.checked_at IS NULL OR c.checked_at < now() - interval '10 minutes')
    ORDER BY c.checked_at NULLS FIRST LIMIT greatest(1, least(coalesce(p_limit, 20), 50)) FOR UPDATE SKIP LOCKED),
  upd AS (UPDATE scheduler.calendar_connections c SET checked_at = now() FROM due WHERE c.id = due.id RETURNING c.*)
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'tenant_id', u.tenant_id, 'user_id', u.user_id, 'provider', u.provider,
    'calendar_id', u.calendar_id, 'read_busy', u.read_busy, 'write_events', u.write_events, 'sync_cursor', u.sync_cursor,
    'time_zone', scheduler.tz(u.tenant_id))), '[]'::jsonb) INTO out FROM upd u;
  RETURN out;
END;
$$;
REVOKE ALL ON FUNCTION scheduler.cal_srv_due(text, integer, uuid) FROM public;
-- server key checked inside; the cron path calls it without a signed-in person
GRANT EXECUTE ON FUNCTION scheduler.cal_srv_due(text, integer, uuid) TO anon, authenticated;

CREATE OR REPLACE FUNCTION scheduler.cal_srv_tokens(p_key text, p_conn uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c scheduler.calendar_connections; a scheduler.calendar_apps;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  SELECT * INTO c FROM scheduler.calendar_connections WHERE id = p_conn;
  IF NOT FOUND THEN RAISE EXCEPTION 'Calendar not found'; END IF;
  SELECT * INTO a FROM scheduler.calendar_apps WHERE tenant_id = c.tenant_id AND provider = c.provider;
  RETURN jsonb_build_object('provider', c.provider, 'email', c.email, 'calendar_id', c.calendar_id,
    'tokens', coalesce(planning.read_secret(c.token_secret_id)::jsonb, '{}'::jsonb),
    'client_id', a.client_id, 'client_secret', CASE WHEN a.client_secret_id IS NOT NULL THEN planning.read_secret(a.client_secret_id) END);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.cal_srv_tokens(text, uuid) FROM public;
-- server key checked inside; the cron path calls it without a signed-in person
GRANT EXECUTE ON FUNCTION scheduler.cal_srv_tokens(text, uuid) TO anon, authenticated;

-- The company's Zoom Server-to-Server app, to create meeting links
CREATE OR REPLACE FUNCTION scheduler.cal_srv_zoom_app(p_key text, p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE a scheduler.calendar_apps;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  SELECT * INTO a FROM scheduler.calendar_apps WHERE tenant_id = p_tenant AND provider = 'zoom';
  IF NOT FOUND OR a.client_secret_id IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('client_id', a.client_id, 'client_secret', planning.read_secret(a.client_secret_id), 'account_id', a.account_id);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.cal_srv_zoom_app(text, uuid) FROM public;
-- server key checked inside; the cron path calls it without a signed-in person
GRANT EXECUTE ON FUNCTION scheduler.cal_srv_zoom_app(text, uuid) TO anon, authenticated;

-- After a token refresh
CREATE OR REPLACE FUNCTION scheduler.cal_srv_put_tokens(p_key text, p_conn uuid, p_tokens jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c scheduler.calendar_connections;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  IF jsonb_typeof(p_tokens) <> 'object' OR coalesce(p_tokens->>'access_token', '') = '' THEN RAISE EXCEPTION 'No token'; END IF;
  SELECT * INTO c FROM scheduler.calendar_connections WHERE id = p_conn FOR UPDATE;
  IF NOT FOUND THEN RETURN false; END IF;
  UPDATE scheduler.calendar_connections SET token_secret_id = planning.put_secret(c.token_secret_id, p_tokens::text, 'scheduler:calendar:' || c.provider), updated_at = now()
  WHERE id = c.id;
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION scheduler.cal_srv_put_tokens(text, uuid, jsonb) FROM public;
-- server key checked inside; the cron path calls it without a signed-in person
GRANT EXECUTE ON FUNCTION scheduler.cal_srv_put_tokens(text, uuid, jsonb) TO anon, authenticated;

-- Replace a connected calendar's busy times (same table as ICS feeds), or note the problem and keep the last good ones.
-- Blocks that are exactly one of this person's own synced bookings are skipped: they are our events coming back.
-- p_error starting with 'reconnect:' marks the connection as needing a new sign-in.
CREATE OR REPLACE FUNCTION scheduler.cal_srv_save_busy(p_key text, p_conn uuid, p_blocks jsonb, p_cursor text, p_error text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c scheduler.calendar_connections; n int := 0;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  SELECT * INTO c FROM scheduler.calendar_connections WHERE id = p_conn FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('saved', false); END IF;
  IF p_error IS NOT NULL THEN
    UPDATE scheduler.calendar_connections SET last_error = left(regexp_replace(p_error, '^reconnect:\s*', ''), 300),
      status = CASE WHEN p_error LIKE 'reconnect:%' THEN 'error' ELSE status END, updated_at = now()
    WHERE id = c.id;
    RETURN jsonb_build_object('saved', false);
  END IF;
  IF p_blocks IS NOT NULL THEN
    IF jsonb_typeof(p_blocks) <> 'array' OR jsonb_array_length(p_blocks) > 3000 THEN RAISE EXCEPTION 'Too many busy times'; END IF;
    DELETE FROM scheduler.busy_blocks WHERE connection_id = c.id;
    IF c.read_busy THEN
      INSERT INTO scheduler.busy_blocks (tenant_id, user_id, connection_id, starts_at, ends_at)
      SELECT c.tenant_id, c.user_id, c.id, greatest(b.s, now() - interval '1 day'), least(b.e, now() + interval '61 days')
      FROM (SELECT (x->>'start')::timestamptz AS s, (x->>'end')::timestamptz AS e FROM jsonb_array_elements(p_blocks) x) b
      WHERE b.e > b.s AND b.e > now() - interval '1 day' AND b.s < now() + interval '61 days'
        AND NOT EXISTS (SELECT 1 FROM scheduler.bookings k WHERE k.tenant_id = c.tenant_id AND k.staff_id = c.user_id AND k.status = 'booked'
                        AND k.external_event_ids ? c.provider AND k.starts_at = b.s AND k.ends_at = b.e);
      GET DIAGNOSTICS n = ROW_COUNT;
    END IF;
  END IF;
  UPDATE scheduler.calendar_connections SET busy_count = CASE WHEN p_blocks IS NOT NULL THEN n ELSE busy_count END,
    sync_cursor = coalesce(left(p_cursor, 2000), sync_cursor), last_sync_at = now(), last_error = NULL, status = 'active', updated_at = now()
  WHERE id = c.id;
  RETURN jsonb_build_object('saved', true, 'busy_count', n);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.cal_srv_save_busy(text, uuid, jsonb, text, text) FROM public;
-- server key checked inside; the cron path calls it without a signed-in person
GRANT EXECUTE ON FUNCTION scheduler.cal_srv_save_busy(text, uuid, jsonb, text, text) TO anon, authenticated;

-- Bookings whose calendar event or video link is missing or out of date.
-- A booking qualifies when its staff member has a calendar that writes events, or it is a video booking without a link.
CREATE OR REPLACE FUNCTION scheduler.booking_srv_pending_sync(p_key text, p_limit integer, p_booking uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN coalesce((SELECT jsonb_agg(j) FROM (
    SELECT jsonb_build_object('id', b.id, 'tenant_id', b.tenant_id, 'status', b.status, 'starts_at', b.starts_at, 'ends_at', b.ends_at,
      'service', sv.name, 'customer_name', b.customer_name, 'customer_email', b.customer_email, 'notes', b.notes,
      'location_type', b.location_type, 'location_detail', b.location_detail, 'staff_id', b.staff_id,
      'staff_name', coalesce(st.display_name, ''), 'org', tn.name, 'time_zone', scheduler.tz(b.tenant_id),
      'video_url', b.video_url, 'video_provider', vp.provider, 'custom_link', vs.custom_link,
      'external_event_ids', b.external_event_ids,
      'connection', CASE WHEN cn.id IS NOT NULL THEN jsonb_build_object('id', cn.id, 'provider', cn.provider, 'calendar_id', cn.calendar_id) END,
      'zoom_ready', EXISTS (SELECT 1 FROM scheduler.calendar_apps za WHERE za.tenant_id = b.tenant_id AND za.provider = 'zoom' AND za.client_secret_id IS NOT NULL)) AS j
    FROM scheduler.bookings b
    JOIN scheduler.services sv ON sv.id = b.service_id
    JOIN public.tenants tn ON tn.id = b.tenant_id
    LEFT JOIN scheduler.staff st ON st.tenant_id = b.tenant_id AND st.user_id = b.staff_id
    LEFT JOIN scheduler.video_settings vs ON vs.tenant_id = b.tenant_id
    CROSS JOIN LATERAL (SELECT CASE WHEN b.location_type = 'video' THEN scheduler.video_provider_for(b.service_id) END AS provider) vp
    LEFT JOIN LATERAL (
      SELECT c.* FROM scheduler.calendar_connections c
      WHERE c.tenant_id = b.tenant_id AND c.user_id = b.staff_id AND c.write_events AND c.status = 'active'
      ORDER BY (vp.provider = 'google_meet' AND c.provider = 'google') OR (vp.provider = 'teams' AND c.provider = 'microsoft') DESC, c.created_at
      LIMIT 1) cn ON true
    WHERE (p_booking IS NULL OR b.id = p_booking)
      AND b.ends_at > now() - interval '1 day'
      AND b.ext_sync_attempts < 5
      AND b.ext_sync_hash IS DISTINCT FROM scheduler.booking_sync_hash(b)
      AND NOT coalesce(demo.is_demo_tenant(b.tenant_id), false)
      AND (
        (b.status = 'booked' AND (cn.id IS NOT NULL OR (vp.provider IS NOT NULL AND b.video_url IS NULL)))
        OR (b.status = 'cancelled' AND b.external_event_ids <> '{}'::jsonb))
    ORDER BY b.starts_at
    LIMIT greatest(1, least(coalesce(p_limit, 25), 100))) q), '[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.booking_srv_pending_sync(text, integer, uuid) FROM public;
-- server key checked inside; the cron path calls it without a signed-in person
GRANT EXECUTE ON FUNCTION scheduler.booking_srv_pending_sync(text, integer, uuid) TO anon, authenticated;

-- Save what was created: the event id in that provider (NULL event id removes it) and the video link.
-- p_provider: google | microsoft | zoom | custom_link
CREATE OR REPLACE FUNCTION scheduler.booking_srv_set_external(p_key text, p_booking uuid, p_provider text, p_event_id text, p_video_url text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE b scheduler.bookings;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  IF p_provider NOT IN ('google', 'microsoft', 'zoom', 'custom_link') THEN RAISE EXCEPTION 'Unknown provider'; END IF;
  IF p_video_url IS NOT NULL AND p_video_url !~ '^https://[^\s]{4,995}$' THEN RAISE EXCEPTION 'The video link must be an https address'; END IF;
  UPDATE scheduler.bookings SET
    external_event_ids = CASE WHEN p_provider = 'custom_link' THEN external_event_ids
                              WHEN nullif(p_event_id, '') IS NULL THEN external_event_ids - p_provider
                              ELSE external_event_ids || jsonb_build_object(p_provider, left(p_event_id, 1000)) END,
    video_url = coalesce(p_video_url, video_url),
    video_provider = CASE WHEN p_video_url IS NULL THEN video_provider
                          ELSE CASE p_provider WHEN 'google' THEN 'google_meet' WHEN 'microsoft' THEN 'teams' ELSE p_provider END END
  WHERE id = p_booking RETURNING * INTO b;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  UPDATE scheduler.bookings SET ext_sync_hash = scheduler.booking_sync_hash(b), ext_sync_error = NULL, ext_sync_attempts = 0 WHERE id = b.id;
  RETURN jsonb_build_object('id', b.id, 'video_url', b.video_url, 'external_event_ids', b.external_event_ids);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.booking_srv_set_external(text, uuid, text, text, text) FROM public;
-- server key checked inside; the cron path calls it without a signed-in person
GRANT EXECUTE ON FUNCTION scheduler.booking_srv_set_external(text, uuid, text, text, text) TO anon, authenticated;

CREATE OR REPLACE FUNCTION scheduler.booking_srv_sync_failed(p_key text, p_booking uuid, p_error text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  UPDATE scheduler.bookings SET ext_sync_error = left(p_error, 300), ext_sync_attempts = least(ext_sync_attempts + 1, 100) WHERE id = p_booking;
END;
$$;
REVOKE ALL ON FUNCTION scheduler.booking_srv_sync_failed(text, uuid, text) FROM public;
-- server key checked inside; the cron path calls it without a signed-in person
GRANT EXECUTE ON FUNCTION scheduler.booking_srv_sync_failed(text, uuid, text) TO anon, authenticated;

-- Staff "Create video link" / retry on one booking: clears the retry count so the sync picks it up now
CREATE OR REPLACE FUNCTION scheduler.booking_video_request(p_tenant uuid, p_booking uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  UPDATE scheduler.bookings SET ext_sync_attempts = 0, ext_sync_hash = NULL
  WHERE id = p_booking AND tenant_id = p_tenant AND status = 'booked' RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'Booking not found'; END IF;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION scheduler.booking_video_request(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.booking_video_request(uuid, uuid) TO authenticated;

-- ------------------------------------------------------------------ video settings
CREATE OR REPLACE FUNCTION scheduler.video_settings_get(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v scheduler.video_settings;
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO v FROM scheduler.video_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('provider', coalesce(v.provider, 'google_meet'), 'custom_link', v.custom_link, 'saved', v.tenant_id IS NOT NULL,
    'can_manage', scheduler.is_manager(p_tenant),
    'services', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'location_type', s.location_type, 'video_provider', s.video_provider) ORDER BY s.name)
      FROM scheduler.services s WHERE s.tenant_id = p_tenant AND s.is_active), '[]'::jsonb));
END;
$$;
REVOKE ALL ON FUNCTION scheduler.video_settings_get(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.video_settings_get(uuid) TO authenticated;

-- p_data: { provider, custom_link, services: { "<service id>": "zoom" | ... | null } }
CREATE OR REPLACE FUNCTION scheduler.video_settings_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_provider text := coalesce(p_data->>'provider', 'google_meet'); v_link text := nullif(btrim(coalesce(p_data->>'custom_link', '')), '');
  r record;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF v_provider NOT IN ('zoom', 'google_meet', 'teams', 'custom_link') THEN RAISE EXCEPTION 'Choose Zoom, Google Meet, Teams or your own link'; END IF;
  IF v_link IS NOT NULL AND v_link !~ '^https://[^\s]{4,995}$' THEN RAISE EXCEPTION 'Your own meeting link must start with https://'; END IF;
  IF v_provider = 'custom_link' AND v_link IS NULL THEN RAISE EXCEPTION 'Paste your meeting room link'; END IF;
  INSERT INTO scheduler.video_settings (tenant_id, provider, custom_link, updated_by) VALUES (p_tenant, v_provider, v_link, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET provider = EXCLUDED.provider, custom_link = EXCLUDED.custom_link, updated_by = auth.uid(), updated_at = now();
  IF jsonb_typeof(p_data->'services') = 'object' THEN
    FOR r IN SELECT key, value FROM jsonb_each(p_data->'services') LOOP
      IF r.value <> 'null'::jsonb AND (r.value #>> '{}') NOT IN ('zoom', 'google_meet', 'teams', 'custom_link') THEN RAISE EXCEPTION 'Unknown video provider for a service'; END IF;
      UPDATE scheduler.services SET video_provider = CASE WHEN r.value = 'null'::jsonb THEN NULL ELSE r.value #>> '{}' END, updated_at = now()
      WHERE id = r.key::uuid AND tenant_id = p_tenant;
    END LOOP;
  END IF;
  RETURN scheduler.video_settings_get(p_tenant);
END;
$$;
REVOKE ALL ON FUNCTION scheduler.video_settings_save(uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION scheduler.video_settings_save(uuid, jsonb) TO authenticated;

-- ------------------------------------------------------------------ booking_json: same as before plus the video link
CREATE OR REPLACE FUNCTION scheduler.booking_json(p_booking uuid)
 RETURNS json
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT (json_build_object(
    'id', b.id, 'service_id', b.service_id, 'service_name', v.name, 'staff_id', b.staff_id,
    'staff_name', coalesce(st.display_name, 'Former team member'),
    'starts_at', b.starts_at, 'ends_at', b.ends_at,
    'local_date', to_char(b.starts_at AT TIME ZONE z.zone, 'YYYY-MM-DD'),
    'start_time', to_char(b.starts_at AT TIME ZONE z.zone, 'HH24:MI'),
    'end_time', to_char(b.ends_at AT TIME ZONE z.zone, 'HH24:MI'),
    'status', b.status, 'customer_name', b.customer_name, 'customer_email', b.customer_email,
    'customer_phone', b.customer_phone, 'notes', b.notes, 'location_type', b.location_type,
    'location_detail', b.location_detail, 'contact_id', b.contact_id, 'meeting_id', b.meeting_id,
    'room_url', CASE WHEN b.status = 'booked' THEN coalesce(m.room_url, b.video_url) END, 'source', b.source,
    'cancelled_at', b.cancelled_at, 'cancelled_by_visitor', b.cancelled_by_visitor, 'cancel_reason', b.cancel_reason,
    'created_at', b.created_at,
    'invoice_id', b.invoice_id, 'invoice_number', i.invoice_number, 'invoice_status', i.status,
    'invoice_note', b.invoice_note, 'campaign', b.campaign)::jsonb
  || jsonb_build_object(
    'capacity', v.capacity, 'session_key', b.session_key,
    'seats_taken', CASE WHEN b.session_key IS NOT NULL THEN scheduler.seats_taken(b.session_key, NULL) END,
    'answers', b.answers, 'attendance', b.attendance, 'attendance_at', b.attendance_at,
    'reminded_at', b.reminded_at, 'visitor_moves', b.visitor_moves, 'repeat_group', b.repeat_group,
    'has_started', b.starts_at <= now(),
    'video_url', CASE WHEN b.status = 'booked' THEN b.video_url END, 'video_provider', b.video_provider))::json
  FROM scheduler.bookings b
  JOIN scheduler.services v ON v.id = b.service_id
  CROSS JOIN LATERAL (SELECT scheduler.tz(b.tenant_id) AS zone) z
  LEFT JOIN scheduler.staff st ON st.tenant_id = b.tenant_id AND st.user_id = b.staff_id
  LEFT JOIN scheduler.meetings m ON m.id = b.meeting_id
  LEFT JOIN accounting.invoices i ON i.id = b.invoice_id
  WHERE b.id = p_booking;
$function$;

-- ------------------------------------------------------------------ reminders: same as before, video link in the email
CREATE OR REPLACE FUNCTION scheduler.queue_booking_reminders()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE appointments int := 0; recalls int := 0;
BEGIN
  IF NOT accounting.email_connected() THEN RETURN jsonb_build_object('appointments', 0, 'recalls', 0, 'connected', false); END IF;

  WITH due AS (
    SELECT b.id, b.tenant_id, b.customer_name, btrim(b.customer_email) AS email, b.starts_at, b.location_type, b.location_detail, b.video_url,
      sv.name AS service, st.display_name AS staff, tn.name AS org, scheduler.tz(b.tenant_id) AS zone
    FROM scheduler.bookings b
    JOIN scheduler.reminder_settings rs ON rs.tenant_id = b.tenant_id AND rs.appointment_enabled
    JOIN scheduler.services sv ON sv.id = b.service_id
    JOIN public.tenants tn ON tn.id = b.tenant_id
    LEFT JOIN scheduler.staff st ON st.tenant_id = b.tenant_id AND st.user_id = b.staff_id
    WHERE b.status = 'booked' AND b.reminded_at IS NULL
      AND b.starts_at > now() AND b.starts_at <= now() + make_interval(hours => rs.hours_before)
      AND b.customer_email ~* '^\s*[^@\s]+@[^@\s]+\.[^@\s]+\s*$'
      AND NOT coalesce(demo.is_demo_tenant(b.tenant_id), false)
      AND (SELECT count(*) FROM scheduler.reminder_emails g WHERE g.tenant_id = b.tenant_id AND g.created_at >= date_trunc('day', now())) < 500),
  ins AS (
    INSERT INTO scheduler.reminder_emails (tenant_id, booking_id, kind, to_address, subject, body)
    SELECT tenant_id, id, 'appointment', email,
      left(format('Reminder: %s on %s', service, to_char(starts_at AT TIME ZONE zone, 'Dy DD Mon "at" HH24:MI')), 200),
      format(E'Dear %s,\n\nThis is a reminder of your %s%s on %s (%s time).%s\n\nIf you need to change or cancel, please reply to this email.\n\n%s',
        customer_name, service, coalesce(' with ' || staff, ''), to_char(starts_at AT TIME ZONE zone, 'FMDay FMDD FMMonth YYYY "at" HH24:MI'), zone,
        CASE location_type WHEN 'phone' THEN E'\nIt is a phone call.'
          WHEN 'video' THEN coalesce(E'\nIt is a video call. Join here: ' || video_url, E'\nIt is a video call; the link is in your booking confirmation.')
          ELSE coalesce(E'\nWhere: ' || nullif(btrim(location_detail), ''), '') END,
        org)
    FROM due ON CONFLICT (booking_id, kind) DO NOTHING RETURNING booking_id)
  UPDATE scheduler.bookings SET reminded_at = now(), reminded_by = NULL WHERE id IN (SELECT booking_id FROM ins);
  GET DIAGNOSTICS appointments = ROW_COUNT;

  WITH due AS (
    SELECT b.id, b.tenant_id, b.customer_name, btrim(b.customer_email) AS email, sv.name AS service, sv.recall_months, tn.name AS org,
      CASE WHEN s.booking_enabled AND s.booking_key IS NOT NULL THEN accounting.app_url() || '/book/' || s.booking_key END AS link
    FROM scheduler.bookings b
    JOIN scheduler.reminder_settings rs ON rs.tenant_id = b.tenant_id AND rs.recall_enabled
    JOIN scheduler.services sv ON sv.id = b.service_id AND sv.recall_months IS NOT NULL
    JOIN public.tenants tn ON tn.id = b.tenant_id
    LEFT JOIN scheduler.settings s ON s.tenant_id = b.tenant_id
    WHERE b.status = 'booked' AND b.attendance = 'attended'
      AND b.starts_at + make_interval(months => sv.recall_months) <= now()
      AND b.starts_at + make_interval(months => sv.recall_months) > now() - interval '30 days'
      AND b.customer_email ~* '^\s*[^@\s]+@[^@\s]+\.[^@\s]+\s*$'
      AND NOT EXISTS (SELECT 1 FROM scheduler.bookings later WHERE later.tenant_id = b.tenant_id AND later.status = 'booked'
        AND later.starts_at > b.starts_at AND lower(btrim(later.customer_email)) = lower(btrim(b.customer_email)))
      AND NOT coalesce(demo.is_demo_tenant(b.tenant_id), false)
      AND (SELECT count(*) FROM scheduler.reminder_emails g WHERE g.tenant_id = b.tenant_id AND g.created_at >= date_trunc('day', now())) < 500),
  ins AS (
    INSERT INTO scheduler.reminder_emails (tenant_id, booking_id, kind, to_address, subject, body)
    SELECT tenant_id, id, 'recall', email, left(format('Time to book your next %s', service), 200),
      format(E'Dear %s,\n\nIt has been %s since your last %s, so it is time to book the next one.\n\n%s\n\n%s',
        customer_name, CASE WHEN recall_months = 1 THEN 'a month' ELSE recall_months || ' months' END, service,
        coalesce('Book a time that suits you here: ' || link, 'Reply to this email and we will find a time that suits you.'), org)
    FROM due ON CONFLICT (booking_id, kind) DO NOTHING RETURNING 1)
  SELECT count(*) INTO recalls FROM ins;

  RETURN jsonb_build_object('appointments', appointments, 'recalls', recalls, 'connected', true);
END;
$function$;

-- ------------------------------------------------------------------ wake the sync every 5 minutes
CREATE OR REPLACE FUNCTION scheduler.calendar_kick()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE k text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM scheduler.calendar_connections WHERE status <> 'disconnected')
     AND NOT EXISTS (SELECT 1 FROM scheduler.video_settings WHERE provider IN ('zoom', 'custom_link')) THEN
    RETURN false;
  END IF;
  k := einvoice.get_secret('einvoice_server_key');
  IF k IS NULL THEN RETURN false; END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/scheduler/calendar/sync',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION scheduler.calendar_kick() FROM public, anon, authenticated;

DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'cron') THEN
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'scheduler-calendar-sync';
    PERFORM cron.schedule('scheduler-calendar-sync', '*/5 * * * *', 'SELECT scheduler.calendar_kick()');
  END IF;
END $$;
