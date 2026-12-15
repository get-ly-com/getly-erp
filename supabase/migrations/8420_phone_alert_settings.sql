-- 8420: phone alert settings (Mobile App gap: push notification settings)
-- Each person chooses, per kind of alert, whether it buzzes their phone, and sets quiet hours.
-- Security alerts always go through. Rules only, no AI. Every skip records the reason (the Why?).
--   * core.push_prefs: per user, per company, per category: phone on/off.
--   * core.push_quiet: per user, per company: quiet hours on/off, from hour, to hour, time zone.
--   * core.push_decide(tenant, user, category): allowed + plain-English reason.
--   * marketing.push_from_notification (replaced): asks core.push_decide before queuing.
--   * core.push_skips: a short log of alerts held back, so the page can show what was quietened.
-- RPCs: core.push_prefs_get, core.push_prefs_save, core.push_prefs_check.

CREATE TABLE IF NOT EXISTS core.push_prefs (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  category text NOT NULL,
  phone boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id, category)
);

CREATE TABLE IF NOT EXISTS core.push_quiet (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  quiet_on boolean NOT NULL DEFAULT false,
  from_hour int NOT NULL DEFAULT 22 CHECK (from_hour BETWEEN 0 AND 23),
  to_hour int NOT NULL DEFAULT 7 CHECK (to_hour BETWEEN 0 AND 23),
  time_zone text NOT NULL DEFAULT 'UTC',
  weekends_off boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);

CREATE TABLE IF NOT EXISTS core.push_skips (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  category text NOT NULL,
  title text,
  reason text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_push_skips_user ON core.push_skips (tenant_id, user_id, created_at DESC);

ALTER TABLE core.push_prefs ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.push_quiet ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.push_skips ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS own_rows ON core.push_prefs;
CREATE POLICY own_rows ON core.push_prefs FOR SELECT TO authenticated USING (
  user_id = (SELECT auth.uid())
  AND tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS own_rows ON core.push_quiet;
CREATE POLICY own_rows ON core.push_quiet FOR SELECT TO authenticated USING (
  user_id = (SELECT auth.uid())
  AND tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS own_rows ON core.push_skips;
CREATE POLICY own_rows ON core.push_skips FOR SELECT TO authenticated USING (
  user_id = (SELECT auth.uid())
  AND tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));

REVOKE ALL ON core.push_prefs, core.push_quiet, core.push_skips FROM anon, authenticated;
GRANT SELECT ON core.push_prefs, core.push_quiet, core.push_skips TO authenticated;

-- The rule. Order: security always goes; muted kind stays off; quiet hours (and weekends) hold it back.
CREATE OR REPLACE FUNCTION core.push_decide(p_tenant uuid, p_user uuid, p_category text, p_at timestamptz DEFAULT now())
RETURNS TABLE (allowed boolean, reason text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_cat text := coalesce(p_category, 'general');
  q core.push_quiet;
  v_local timestamp;
  v_hour int;
  v_in_quiet boolean := false;
BEGIN
  IF v_cat = 'security' THEN
    RETURN QUERY SELECT true, 'Security alerts always reach your phone.'::text; RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM core.push_prefs p WHERE p.tenant_id = p_tenant AND p.user_id = p_user
             AND p.category = v_cat AND NOT p.phone) THEN
    RETURN QUERY SELECT false, 'You turned phone alerts off for this kind of alert.'::text; RETURN;
  END IF;
  SELECT * INTO q FROM core.push_quiet WHERE tenant_id = p_tenant AND user_id = p_user;
  IF FOUND THEN
    BEGIN
      v_local := p_at AT TIME ZONE q.time_zone;
    EXCEPTION WHEN others THEN
      v_local := p_at AT TIME ZONE 'UTC';
    END;
    IF q.weekends_off AND extract(isodow FROM v_local) IN (6, 7) THEN
      RETURN QUERY SELECT false, 'It is the weekend and you asked for no phone alerts at weekends.'::text; RETURN;
    END IF;
    IF q.quiet_on AND q.from_hour <> q.to_hour THEN
      v_hour := extract(hour FROM v_local)::int;
      v_in_quiet := CASE WHEN q.from_hour < q.to_hour THEN v_hour >= q.from_hour AND v_hour < q.to_hour
                         ELSE v_hour >= q.from_hour OR v_hour < q.to_hour END;
      IF v_in_quiet THEN
        RETURN QUERY SELECT false, format('It is inside your quiet hours (%s:00 to %s:00). It is still in the app.', q.from_hour, q.to_hour); RETURN;
      END IF;
    END IF;
  END IF;
  RETURN QUERY SELECT true, 'Phone alerts are on for this kind of alert and it is outside your quiet hours.'::text;
END;
$$;

-- Replaces the 1011 version: same queuing, now asking push_decide first. Never blocks the notification.
CREATE OR REPLACE FUNCTION marketing.push_from_notification()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE d record;
BEGIN
  BEGIN
    IF NEW.user_id IS NOT NULL AND coalesce((SELECT push_enabled FROM marketing.settings WHERE tenant_id = NEW.tenant_id), false) THEN
      SELECT * INTO d FROM core.push_decide(NEW.tenant_id, NEW.user_id, NEW.category, now());
      IF NOT coalesce(d.allowed, true) THEN
        INSERT INTO core.push_skips (tenant_id, user_id, category, title, reason)
        VALUES (NEW.tenant_id, NEW.user_id, coalesce(NEW.category, 'general'), left(NEW.title, 200), d.reason);
        RETURN NEW;
      END IF;
      INSERT INTO marketing.push_queue (tenant_id, subscription_id, title, body, link)
      SELECT NEW.tenant_id, s.id, left(coalesce(NEW.title, 'ErpJoy'), 200), left(NEW.body, 500), left(NEW.link, 500)
      FROM marketing.push_subscriptions s WHERE s.tenant_id = NEW.tenant_id AND s.user_id = NEW.user_id;
      INSERT INTO marketing.push_queue (tenant_id, native_token_id, title, body, link)
      SELECT NEW.tenant_id, t.id, left(coalesce(NEW.title, 'ErpJoy'), 200), left(NEW.body, 500), left(NEW.link, 500)
      FROM marketing.native_push_tokens t WHERE t.tenant_id = NEW.tenant_id AND t.user_id = NEW.user_id;
    END IF;
  EXCEPTION WHEN others THEN
    RAISE WARNING 'Push for notification % was skipped: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION core.push_prefs_get(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE me uuid := auth.uid(); q core.push_quiet;
BEGIN
  PERFORM core.today_require_member(p_tenant);
  SELECT * INTO q FROM core.push_quiet WHERE tenant_id = p_tenant AND user_id = me;
  RETURN jsonb_build_object(
    'categories', (SELECT jsonb_agg(jsonb_build_object('key', c.key, 'label', c.label, 'hint', c.hint,
        'locked', c.key = 'security', 'phone', CASE WHEN c.key = 'security' THEN true ELSE coalesce(p.phone, true) END,
        'held_7_days', (SELECT count(*) FROM core.push_skips k WHERE k.tenant_id = p_tenant AND k.user_id = me
           AND k.category = c.key AND k.created_at > now() - interval '7 days')) ORDER BY c.sort)
      FROM core.notification_categories() c
      LEFT JOIN core.push_prefs p ON p.tenant_id = p_tenant AND p.user_id = me AND p.category = c.key),
    'quiet_on', coalesce(q.quiet_on, false),
    'from_hour', coalesce(q.from_hour, 22),
    'to_hour', coalesce(q.to_hour, 7),
    'time_zone', coalesce(q.time_zone, 'UTC'),
    'weekends_off', coalesce(q.weekends_off, false),
    'recent_held', coalesce((SELECT jsonb_agg(jsonb_build_object('title', k.title, 'category', k.category,
        'reason', k.reason, 'created_at', k.created_at) ORDER BY k.created_at DESC)
      FROM (SELECT * FROM core.push_skips k WHERE k.tenant_id = p_tenant AND k.user_id = me
            ORDER BY k.created_at DESC LIMIT 10) k), '[]'::jsonb)
  );
END;
$$;

CREATE OR REPLACE FUNCTION core.push_prefs_save(p_tenant uuid, p_categories jsonb, p_quiet_on boolean,
  p_from_hour int, p_to_hour int, p_time_zone text, p_weekends_off boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me uuid := auth.uid(); v_zone text := coalesce(nullif(trim(p_time_zone), ''), 'UTC');
BEGIN
  PERFORM core.today_require_member(p_tenant);
  IF p_from_hour NOT BETWEEN 0 AND 23 OR p_to_hour NOT BETWEEN 0 AND 23 THEN
    RAISE EXCEPTION 'Quiet hours must be between 0 and 23';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = v_zone) THEN
    RAISE EXCEPTION 'Unknown time zone: %', v_zone;
  END IF;
  IF jsonb_typeof(coalesce(p_categories, '[]'::jsonb)) <> 'array' THEN
    RAISE EXCEPTION 'Categories must be a list';
  END IF;
  INSERT INTO core.push_prefs (tenant_id, user_id, category, phone, updated_at)
  SELECT p_tenant, me, c.key, coalesce((e->>'phone')::boolean, true), now()
  FROM jsonb_array_elements(coalesce(p_categories, '[]'::jsonb)) e
  JOIN core.notification_categories() c ON c.key = e->>'key' AND c.key <> 'security'
  ON CONFLICT (tenant_id, user_id, category) DO UPDATE SET phone = EXCLUDED.phone, updated_at = now();
  INSERT INTO core.push_quiet (tenant_id, user_id, quiet_on, from_hour, to_hour, time_zone, weekends_off, updated_at)
  VALUES (p_tenant, me, coalesce(p_quiet_on, false), p_from_hour, p_to_hour, v_zone, coalesce(p_weekends_off, false), now())
  ON CONFLICT (tenant_id, user_id) DO UPDATE SET quiet_on = EXCLUDED.quiet_on, from_hour = EXCLUDED.from_hour,
    to_hour = EXCLUDED.to_hour, time_zone = EXCLUDED.time_zone, weekends_off = EXCLUDED.weekends_off, updated_at = now();
  RETURN core.push_prefs_get(p_tenant);
END;
$$;

-- "Would this reach my phone right now?" with the reason, for the Why? button.
CREATE OR REPLACE FUNCTION core.push_prefs_check(p_tenant uuid, p_category text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE d record;
BEGIN
  PERFORM core.today_require_member(p_tenant);
  SELECT * INTO d FROM core.push_decide(p_tenant, auth.uid(), p_category, now());
  RETURN jsonb_build_object('allowed', d.allowed, 'reason', d.reason);
END;
$$;

REVOKE ALL ON FUNCTION core.push_decide(uuid, uuid, text, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.push_prefs_get(uuid), core.push_prefs_save(uuid, jsonb, boolean, int, int, text, boolean),
  core.push_prefs_check(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.push_prefs_get(uuid), core.push_prefs_save(uuid, jsonb, boolean, int, int, text, boolean),
  core.push_prefs_check(uuid, text) TO authenticated;

NOTIFY pgrst, 'reload schema';
