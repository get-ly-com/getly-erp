-- 1011: Phone app notifications (native push)
-- Web Push does not run inside the Get-ly phone app's web view, so the app hands the server the phone's own
-- push token instead (Firebase token on Android, Apple token on iOS; frontend/lib/native.ts enableNativePush()).
-- Tokens live in marketing.native_push_tokens. Every notification that already queues a Web Push
-- (push_from_notification, push_test) now also queues one per phone token, in the same marketing.push_queue,
-- and /api/push/dispatch sends those through Firebase Cloud Messaging (Android) or Apple Push (iOS).
-- Until the Firebase / Apple keys are added in Vercel, dispatch answers "not set up" for phone items and they
-- stop after 3 tries, exactly like a failed Web Push. Same company switch, demo block and 10-device cap as Web Push.

CREATE TABLE marketing.native_push_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  platform TEXT NOT NULL CHECK (platform IN ('android', 'ios')),
  token TEXT NOT NULL UNIQUE CHECK (length(token) BETWEEN 20 AND 4096),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_ok_at TIMESTAMPTZ
);
CREATE INDEX native_push_tokens_user ON marketing.native_push_tokens (tenant_id, user_id);
CREATE INDEX native_push_tokens_user_only ON marketing.native_push_tokens (user_id);
ALTER TABLE marketing.native_push_tokens ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.native_push_tokens FROM PUBLIC, anon, authenticated;

ALTER TABLE marketing.push_queue ALTER COLUMN subscription_id DROP NOT NULL;
ALTER TABLE marketing.push_queue ADD COLUMN native_token_id UUID REFERENCES marketing.native_push_tokens(id) ON DELETE CASCADE;
ALTER TABLE marketing.push_queue ADD CONSTRAINT push_queue_one_target CHECK ((subscription_id IS NULL) <> (native_token_id IS NULL));
CREATE INDEX push_queue_native_token ON marketing.push_queue (native_token_id) WHERE native_token_id IS NOT NULL;

-- Save this phone's token (signed in, inside the app)
CREATE FUNCTION marketing.native_push_register(p_tenant UUID, p_platform TEXT, p_token TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN RAISE EXCEPTION 'Notifications are turned off in the demo account'; END IF;
  IF NOT coalesce((SELECT push_enabled FROM marketing.settings WHERE tenant_id = p_tenant), false) THEN
    RAISE EXCEPTION 'Notifications are switched off for this company. An owner or admin can turn them on.';
  END IF;
  IF p_platform NOT IN ('android', 'ios') THEN RAISE EXCEPTION 'Unknown phone type'; END IF;
  IF coalesce(p_token, '') !~ '^[A-Za-z0-9_:.-]{20,4096}$' THEN RAISE EXCEPTION 'This phone gave a notification address we can''t use'; END IF;
  IF (SELECT count(*) FROM marketing.native_push_tokens WHERE user_id = auth.uid() AND token <> p_token)
     + (SELECT count(*) FROM marketing.push_subscriptions WHERE user_id = auth.uid()) >= 10 THEN
    RAISE EXCEPTION 'Notifications are on for 10 devices. Turn them off on one first.';
  END IF;
  INSERT INTO marketing.native_push_tokens (tenant_id, user_id, platform, token)
  VALUES (p_tenant, auth.uid(), p_platform, p_token)
  ON CONFLICT (token) DO UPDATE SET tenant_id = excluded.tenant_id, user_id = excluded.user_id, platform = excluded.platform, last_seen_at = now();
END;
$$;

CREATE FUNCTION marketing.native_push_unregister(p_token TEXT)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$ DELETE FROM marketing.native_push_tokens WHERE token = p_token AND user_id = auth.uid() $$;

-- Queue phone pushes next to Web Push for every in-app notification
CREATE OR REPLACE FUNCTION marketing.push_from_notification()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  BEGIN
    IF NEW.user_id IS NOT NULL AND coalesce((SELECT push_enabled FROM marketing.settings WHERE tenant_id = NEW.tenant_id), false) THEN
      INSERT INTO marketing.push_queue (tenant_id, subscription_id, title, body, link)
      SELECT NEW.tenant_id, s.id, left(coalesce(NEW.title, 'Get-ly'), 200), left(NEW.body, 500), left(NEW.link, 500)
      FROM marketing.push_subscriptions s WHERE s.tenant_id = NEW.tenant_id AND s.user_id = NEW.user_id;
      INSERT INTO marketing.push_queue (tenant_id, native_token_id, title, body, link)
      SELECT NEW.tenant_id, t.id, left(coalesce(NEW.title, 'Get-ly'), 200), left(NEW.body, 500), left(NEW.link, 500)
      FROM marketing.native_push_tokens t WHERE t.tenant_id = NEW.tenant_id AND t.user_id = NEW.user_id;
    END IF;
  EXCEPTION WHEN others THEN
    RAISE WARNING 'Push for notification % was skipped: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION marketing.push_test(p_tenant UUID)
RETURNS INTEGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  n INT;
  m INT;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT marketing.push_ready() THEN RAISE EXCEPTION 'Push isn''t set up for this workspace yet'; END IF;
  INSERT INTO marketing.push_queue (tenant_id, subscription_id, title, body, link)
  SELECT p_tenant, s.id, 'Notifications are working', 'You''ll get approvals and alerts here.', '/saas/today'
  FROM marketing.push_subscriptions s WHERE s.tenant_id = p_tenant AND s.user_id = auth.uid();
  GET DIAGNOSTICS n = ROW_COUNT;
  INSERT INTO marketing.push_queue (tenant_id, native_token_id, title, body, link)
  SELECT p_tenant, t.id, 'Notifications are working', 'You''ll get approvals and alerts here.', '/saas/today'
  FROM marketing.native_push_tokens t WHERE t.tenant_id = p_tenant AND t.user_id = auth.uid();
  GET DIAGNOSTICS m = ROW_COUNT;
  IF n + m = 0 THEN RAISE EXCEPTION 'Turn notifications on for this device first'; END IF;
  RETURN n + m;
END;
$function$;

-- Devices list on the Mobile app page includes phones; a phone's "endpoint" is app:<token> so the page can mark "this device"
CREATE OR REPLACE FUNCTION marketing.push_status(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'company_enabled', coalesce((SELECT push_enabled FROM marketing.settings WHERE tenant_id = p_tenant), false),
    'platform_ready', marketing.push_ready(),
    'public_key', marketing.push_public_key(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'role', marketing.role_in(p_tenant),
    'devices', coalesce((SELECT json_agg(d ORDER BY d.created_at DESC) FROM (
        SELECT s.endpoint, s.user_agent, s.created_at, s.last_ok_at FROM marketing.push_subscriptions s WHERE s.tenant_id = p_tenant AND s.user_id = auth.uid()
        UNION ALL
        SELECT 'app:' || t.token, 'Get-ly app on ' || CASE t.platform WHEN 'ios' THEN 'iPhone or iPad' ELSE 'Android' END, t.created_at, t.last_ok_at
        FROM marketing.native_push_tokens t WHERE t.tenant_id = p_tenant AND t.user_id = auth.uid()) d), '[]'::json),
    'offline_synced', (SELECT count(*) FROM marketing.offline_ops WHERE tenant_id = p_tenant AND user_id = auth.uid() AND created_at > now() - interval '30 days'));
END;
$function$;

-- Claim hands out both kinds; phone items carry platform + token instead of a browser endpoint
CREATE OR REPLACE FUNCTION marketing.push_claim(p_secret TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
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
  SELECT json_agg(CASE WHEN c.native_token_id IS NOT NULL
      THEN json_build_object('id', c.id, 'kind', 'native', 'platform', t.platform, 'token', t.token,
        'payload', json_build_object('title', c.title, 'body', c.body, 'link', c.link, 'tag', 'getly-' || c.id))
      ELSE json_build_object('id', c.id, 'kind', 'web', 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth,
        'payload', json_build_object('title', c.title, 'body', c.body, 'link', c.link, 'tag', 'getly-' || c.id)) END)
  INTO items FROM claimed c
  LEFT JOIN marketing.push_subscriptions s ON s.id = c.subscription_id
  LEFT JOIN marketing.native_push_tokens t ON t.id = c.native_token_id
  WHERE s.id IS NOT NULL OR t.id IS NOT NULL;
  RETURN json_build_object(
    'public_key', marketing.push_public_key(),
    'private_jwk', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'vapid_private_key' LIMIT 1),
    'subject', 'mailto:' || coalesce((SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1), 'support@get-ly.com'),
    'items', coalesce(items, '[]'::json));
END;
$function$;

-- Finish: "gone" (or 404/410) removes the dead subscription or phone token
CREATE OR REPLACE FUNCTION marketing.push_finish(p_secret TEXT, p_results JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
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
      UPDATE marketing.native_push_tokens SET last_ok_at = now() WHERE id = q.native_token_id;
      sent := sent + 1;
    ELSIF coalesce((r->>'gone')::boolean, false) OR (q.subscription_id IS NOT NULL AND (r->>'status') IN ('404', '410')) THEN
      DELETE FROM marketing.push_subscriptions WHERE id = q.subscription_id;
      DELETE FROM marketing.native_push_tokens WHERE id = q.native_token_id;
      gone := gone + 1;
    ELSE
      UPDATE marketing.push_queue SET status = CASE WHEN q.attempts >= 3 THEN 'failed' ELSE 'queued' END,
        error = left(coalesce(r->>'error', 'The push service answered ' || coalesce(r->>'status', 'nothing')), 300) WHERE id = q.id;
    END IF;
  END LOOP;
  RETURN json_build_object('sent', sent, 'gone', gone);
END;
$function$;

REVOKE ALL ON FUNCTION marketing.native_push_register(UUID, TEXT, TEXT), marketing.native_push_unregister(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.native_push_register(UUID, TEXT, TEXT), marketing.native_push_unregister(TEXT) TO authenticated;
