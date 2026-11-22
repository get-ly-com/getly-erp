-- Migration 892: in-app product help for Get-ly users, and the public status page.
--
-- Part 1. Product help. Short markdown articles about using Get-ly itself (not a company's own help centre, which is
-- chat.help_articles). Each article has a category and, optionally, the app page it belongs to (page_path). The help
-- drawer in the app shell asks public.help_for_page with the current page and shows matching articles first, then
-- search (public.help_search), then "Contact support". Any signed-in user can read published articles. Platform admins
-- edit them on /saas/platform (Help articles tab) through the platform_help_* functions, which need a two-factor sign-in
-- like every other platform admin action and are written to sysadmin.audit.
--
-- The support link comes from platform.help_settings: an explicit link set by a platform admin wins; otherwise the
-- Get-ly company's own live chat (/chat/<key>) when that chat is switched on; otherwise none, and the drawer points to
-- the Assistant instead. The Get-ly company is the tenant named 'GETLY AI' (where Getly sells Getly), looked up once here.
--
-- Part 2. Status page (/status, public). Only measured data, in line with /trust which makes no uptime claim:
--   - platform.status_tick() runs every 5 minutes (pg_cron job 'status-health-check'). It sends one HTTP check per
--     component with pg_net, and on the next run reads the answers from net._http_response and records up or down.
--       app       GET  <app>/api/health          up when the app answers below 500 within 10 s
--       api       GET  <app>/api/v1/customers    up when the API gateway answers below 500 (401 without a key is fine)
--       database  from the app's health report   up when the app could query the database; if the app gave no
--                                                report, the check runs inside the database itself
--       email     GET  https://api.resend.com/domains   up when the email provider answers below 500 (no key sent)
--       payments  GET  https://api.stripe.com/v1/charges up when the card payment provider answers below 500 (no key)
--     A check with no answer after 3 minutes is recorded as down. Results older than 120 days are removed.
--   - Days with no checks show as "no data", never as up. Uptime is only ever up checks / all checks.
--   - Incidents are posted by platform admins (platform_status_incident_save), each with a timeline of updates.
-- public.status_public() is callable without signing in and returns only component names, check results and incidents.
--
-- Every DELETE and UPDATE has a WHERE clause (the live API runs pg_safeupdate).

-- ------------------------------------------------------------------ Tables: help
CREATE TABLE IF NOT EXISTS platform.help_articles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(slug) <= 80),
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 3 AND 140),
  category text NOT NULL DEFAULT 'Getting started' CHECK (length(btrim(category)) BETWEEN 2 AND 60),
  page_path text CHECK (page_path IS NULL OR (page_path ~ '^/[A-Za-z0-9/_\[\]-]*$' AND length(page_path) <= 200)),
  body text NOT NULL DEFAULT '' CHECK (length(body) <= 20000),
  sort int NOT NULL DEFAULT 100,
  published boolean NOT NULL DEFAULT true,
  search tsvector GENERATED ALWAYS AS (
    setweight(to_tsvector('english'::regconfig, coalesce(title, '')), 'A') ||
    setweight(to_tsvector('english'::regconfig, coalesce(category, '')), 'B') ||
    setweight(to_tsvector('english'::regconfig, coalesce(body, '')), 'C')
  ) STORED,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid
);
CREATE INDEX IF NOT EXISTS help_articles_search_idx ON platform.help_articles USING gin (search);
CREATE INDEX IF NOT EXISTS help_articles_path_idx ON platform.help_articles (page_path) WHERE published;

CREATE TABLE IF NOT EXISTS platform.help_settings (
  id int PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  support_url text CHECK (support_url IS NULL OR support_url ~ '^(/|https://|mailto:)'),
  support_label text CHECK (support_label IS NULL OR length(support_label) <= 60),
  support_tenant uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid
);
INSERT INTO platform.help_settings (id, support_tenant)
VALUES (1, (SELECT id FROM public.tenants WHERE name = 'GETLY AI' ORDER BY created_at LIMIT 1))
ON CONFLICT (id) DO NOTHING;

-- ------------------------------------------------------------------ Tables: status
CREATE TABLE IF NOT EXISTS platform.status_components (
  key text PRIMARY KEY CHECK (key ~ '^[a-z_]+$'),
  name text NOT NULL,
  what_we_check text NOT NULL,
  sort int NOT NULL DEFAULT 100
);
INSERT INTO platform.status_components (key, name, what_we_check, sort) VALUES
  ('app', 'App', 'Every 5 minutes we load the app''s health page and check it answers within 10 seconds.', 10),
  ('api', 'API', 'Every 5 minutes we call the developer API without a key and check the gateway answers.', 20),
  ('database', 'Database', 'Every 5 minutes the app runs a small query against the database.', 30),
  ('email', 'Email sending', 'Every 5 minutes we check that our email provider answers. This does not prove a given email was delivered.', 40),
  ('payments', 'Card payments', 'Every 5 minutes we check that our card payment provider answers.', 50)
ON CONFLICT (key) DO NOTHING;

CREATE TABLE IF NOT EXISTS platform.status_checks (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  component text NOT NULL REFERENCES platform.status_components(key) ON DELETE CASCADE,
  checked_at timestamptz NOT NULL DEFAULT now(),
  state text NOT NULL DEFAULT 'pending' CHECK (state IN ('pending', 'up', 'down')),
  latency_ms int,
  detail text,
  request_id bigint
);
CREATE INDEX IF NOT EXISTS status_checks_component_idx ON platform.status_checks (component, checked_at DESC);
CREATE INDEX IF NOT EXISTS status_checks_pending_idx ON platform.status_checks (id) WHERE state = 'pending';
CREATE INDEX IF NOT EXISTS status_checks_at_idx ON platform.status_checks (checked_at);

CREATE TABLE IF NOT EXISTS platform.status_incidents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 3 AND 160),
  impact text NOT NULL DEFAULT 'minor' CHECK (impact IN ('minor', 'major', 'critical', 'maintenance')),
  status text NOT NULL DEFAULT 'investigating' CHECK (status IN ('investigating', 'identified', 'monitoring', 'resolved')),
  components text[] NOT NULL DEFAULT '{}',
  started_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS status_incidents_open_idx ON platform.status_incidents (started_at DESC) WHERE status <> 'resolved';

CREATE TABLE IF NOT EXISTS platform.status_incident_updates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  incident_id uuid NOT NULL REFERENCES platform.status_incidents(id) ON DELETE CASCADE,
  status text NOT NULL CHECK (status IN ('investigating', 'identified', 'monitoring', 'resolved')),
  body text NOT NULL CHECK (length(btrim(body)) BETWEEN 2 AND 4000),
  created_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid
);
CREATE INDEX IF NOT EXISTS status_incident_updates_incident_idx ON platform.status_incident_updates (incident_id, created_at DESC);

-- Only the functions below touch these tables
ALTER TABLE platform.help_articles ENABLE ROW LEVEL SECURITY;
ALTER TABLE platform.help_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE platform.status_components ENABLE ROW LEVEL SECURITY;
ALTER TABLE platform.status_checks ENABLE ROW LEVEL SECURITY;
ALTER TABLE platform.status_incidents ENABLE ROW LEVEL SECURITY;
ALTER TABLE platform.status_incident_updates ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON platform.help_articles, platform.help_settings, platform.status_components, platform.status_checks,
  platform.status_incidents, platform.status_incident_updates FROM PUBLIC, anon, authenticated;

-- ------------------------------------------------------------------ Help: read (any signed-in user)
CREATE OR REPLACE FUNCTION platform.help_support()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE
    WHEN s.support_url IS NOT NULL THEN jsonb_build_object('url', s.support_url, 'label', coalesce(s.support_label, 'Contact support'), 'kind', 'link')
    WHEN c.enabled THEN jsonb_build_object('url', '/chat/' || c.public_key, 'label', coalesce(s.support_label, 'Chat with support'), 'kind', 'chat')
    ELSE NULL END
  FROM platform.help_settings s
  LEFT JOIN chat.settings c ON c.tenant_id = s.support_tenant
  WHERE s.id = 1;
$$;

CREATE OR REPLACE FUNCTION platform.help_card(p_slug text, p_title text, p_category text, p_page_path text, p_body text)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT jsonb_build_object('slug', p_slug, 'title', p_title, 'category', p_category, 'page_path', p_page_path,
    'snippet', left(btrim(regexp_replace(regexp_replace(regexp_replace(coalesce(p_body, ''), '\[([^\]]*)\]\([^)]*\)', '\1', 'g'), '[#*`>_]+', '', 'g'), '\s+', ' ', 'g')), 160));
$$;

CREATE OR REPLACE FUNCTION public.help_for_page(p_path text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_path text := left(coalesce(btrim(p_path), ''), 200);
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'page', coalesce((
      SELECT jsonb_agg(platform.help_card(a.slug, a.title, a.category, a.page_path, a.body) ORDER BY length(a.page_path) DESC, a.sort, a.title)
      FROM (SELECT * FROM platform.help_articles h
            WHERE h.published AND h.page_path IS NOT NULL
              AND (v_path = h.page_path OR left(v_path, length(h.page_path) + 1) = h.page_path || '/')
            ORDER BY length(h.page_path) DESC, h.sort, h.title LIMIT 6) a), '[]'::jsonb),
    'categories', coalesce((
      SELECT jsonb_agg(jsonb_build_object('category', g.category, 'articles', g.articles) ORDER BY g.first_sort, g.category)
      FROM (SELECT h.category, min(h.sort) AS first_sort,
                   jsonb_agg(jsonb_build_object('slug', h.slug, 'title', h.title) ORDER BY h.sort, h.title) AS articles
            FROM platform.help_articles h WHERE h.published GROUP BY h.category) g), '[]'::jsonb),
    'support', platform.help_support()
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.help_search(p_query text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  q text := left(btrim(coalesce(p_query, '')), 100);
  tsq tsquery;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(q) < 2 THEN RETURN '[]'::jsonb; END IF;
  tsq := websearch_to_tsquery('english'::regconfig, q);
  RETURN coalesce((
    SELECT jsonb_agg(platform.help_card(r.slug, r.title, r.category, r.page_path, r.body) ORDER BY r.rank DESC, r.sort, r.title)
    FROM (SELECT h.*, ts_rank(h.search, tsq) + CASE WHEN position(lower(q) IN lower(h.title)) > 0 THEN 1 ELSE 0 END AS rank
          FROM platform.help_articles h
          WHERE h.published AND (h.search @@ tsq OR position(lower(q) IN lower(h.title)) > 0 OR position(lower(q) IN lower(h.body)) > 0)
          ORDER BY rank DESC, h.sort LIMIT 15) r), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION public.help_article(p_slug text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE a platform.help_articles;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO a FROM platform.help_articles WHERE slug = lower(btrim(p_slug)) AND published;
  IF a.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN platform.help_card(a.slug, a.title, a.category, a.page_path, a.body) || jsonb_build_object('body', a.body, 'updated_at', a.updated_at,
    'related', coalesce((SELECT jsonb_agg(jsonb_build_object('slug', h.slug, 'title', h.title) ORDER BY h.sort, h.title)
                         FROM (SELECT * FROM platform.help_articles x WHERE x.published AND x.category = a.category AND x.id <> a.id
                               ORDER BY x.sort, x.title LIMIT 5) h), '[]'::jsonb));
END;
$$;

-- ------------------------------------------------------------------ Help: edit (platform admins)
CREATE OR REPLACE FUNCTION public.platform_help_list()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN jsonb_build_object(
    'articles', coalesce((SELECT jsonb_agg(jsonb_build_object('id', h.id, 'slug', h.slug, 'title', h.title, 'category', h.category,
        'page_path', h.page_path, 'body', h.body, 'sort', h.sort, 'published', h.published, 'updated_at', h.updated_at)
        ORDER BY h.category, h.sort, h.title) FROM platform.help_articles h), '[]'::jsonb),
    'settings', (SELECT jsonb_build_object('support_url', s.support_url, 'support_label', s.support_label,
        'chat_on', coalesce(c.enabled, false), 'chat_company', t.name)
      FROM platform.help_settings s
      LEFT JOIN chat.settings c ON c.tenant_id = s.support_tenant
      LEFT JOIN public.tenants t ON t.id = s.support_tenant
      WHERE s.id = 1),
    'support', platform.help_support());
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_help_save(p_id uuid, p_slug text, p_title text, p_category text, p_page_path text,
  p_body text, p_sort int DEFAULT 100, p_published boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  me uuid := sysadmin.require_admin();
  v_slug text := lower(btrim(coalesce(p_slug, '')));
  v_path text := nullif(btrim(coalesce(p_page_path, '')), '');
  v_id uuid;
BEGIN
  IF v_slug = '' THEN
    v_slug := trim(BOTH '-' FROM regexp_replace(lower(coalesce(p_title, '')), '[^a-z0-9]+', '-', 'g'));
  END IF;
  IF v_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' OR length(v_slug) > 80 THEN
    RAISE EXCEPTION 'Use lower-case letters, numbers and dashes for the address' USING ERRCODE = 'P0001';
  END IF;
  IF length(btrim(coalesce(p_title, ''))) < 3 THEN RAISE EXCEPTION 'Give the article a title' USING ERRCODE = 'P0001'; END IF;
  IF length(btrim(coalesce(p_category, ''))) < 2 THEN RAISE EXCEPTION 'Choose a category' USING ERRCODE = 'P0001'; END IF;
  IF v_path IS NOT NULL AND v_path !~ '^/[A-Za-z0-9/_\[\]-]*$' THEN
    RAISE EXCEPTION 'The page should be an app path like /saas/accounting' USING ERRCODE = 'P0001';
  END IF;
  v_path := CASE WHEN v_path IS NOT NULL AND length(v_path) > 1 THEN rtrim(v_path, '/') ELSE v_path END;
  IF length(coalesce(p_body, '')) > 20000 THEN RAISE EXCEPTION 'The article is too long' USING ERRCODE = 'P0001'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO platform.help_articles (slug, title, category, page_path, body, sort, published, updated_by)
    VALUES (v_slug, btrim(p_title), btrim(p_category), v_path, coalesce(p_body, ''), coalesce(p_sort, 100), coalesce(p_published, true), me)
    RETURNING id INTO v_id;
  ELSE
    UPDATE platform.help_articles SET slug = v_slug, title = btrim(p_title), category = btrim(p_category), page_path = v_path,
      body = coalesce(p_body, ''), sort = coalesce(p_sort, 100), published = coalesce(p_published, true),
      updated_at = now(), updated_by = me
    WHERE id = p_id RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  PERFORM sysadmin.log('help_article_saved', NULL, NULL, jsonb_build_object('slug', v_slug, 'title', btrim(p_title)));
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_help_delete(p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_slug text;
BEGIN
  PERFORM sysadmin.require_admin();
  DELETE FROM platform.help_articles WHERE id = p_id RETURNING slug INTO v_slug;
  IF v_slug IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM sysadmin.log('help_article_deleted', NULL, NULL, jsonb_build_object('slug', v_slug));
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_help_settings_save(p_support_url text, p_support_label text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  me uuid := sysadmin.require_admin();
  v_url text := nullif(btrim(coalesce(p_support_url, '')), '');
  v_label text := nullif(btrim(coalesce(p_support_label, '')), '');
BEGIN
  IF v_url IS NOT NULL AND v_url !~ '^(/|https://|mailto:)' THEN
    RAISE EXCEPTION 'The support link should start with /, https:// or mailto:' USING ERRCODE = 'P0001';
  END IF;
  IF length(coalesce(v_label, '')) > 60 THEN RAISE EXCEPTION 'Keep the label under 60 characters' USING ERRCODE = 'P0001'; END IF;
  UPDATE platform.help_settings SET support_url = v_url, support_label = v_label, updated_at = now(), updated_by = me WHERE id = 1;
  PERFORM sysadmin.log('help_support_link_saved', NULL, NULL, jsonb_build_object('url', v_url));
  RETURN platform.help_support();
END;
$$;

-- ------------------------------------------------------------------ Status: health checks
-- Called by the app's /api/health route with the public key: proves the app can reach and query the database.
CREATE OR REPLACE FUNCTION public.status_ping()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('ok', true, 'at', now());
$$;

CREATE OR REPLACE FUNCTION platform.status_tick()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r record;
  v_json jsonb;
  v_ms int;
  v_up boolean;
  v_detail text;
  v_app text := accounting.app_url();
  v_read int := 0;
  v_sent int := 0;
BEGIN
  -- 1. Read the answers to the checks sent last time
  FOR r IN
    SELECT c.id, c.component, c.checked_at, h.status_code, h.content, h.timed_out, h.error_msg, h.created
    FROM platform.status_checks c
    LEFT JOIN net._http_response h ON h.id = c.request_id
    WHERE c.state = 'pending'
    ORDER BY c.id
  LOOP
    IF r.status_code IS NULL AND NOT coalesce(r.timed_out, false) AND r.error_msg IS NULL THEN
      IF r.checked_at < now() - interval '3 minutes' THEN
        UPDATE platform.status_checks SET state = 'down', detail = 'No answer' WHERE id = r.id;
        IF r.component = 'app' THEN
          INSERT INTO platform.status_checks (component, checked_at, state, detail)
          VALUES ('database', r.checked_at, 'up', 'The app did not answer, so this was checked inside the database');
        END IF;
        v_read := v_read + 1;
      END IF;
      CONTINUE;
    END IF;

    v_ms := CASE WHEN r.created IS NOT NULL THEN greatest(0, round(extract(epoch FROM (r.created - r.checked_at)) * 1000))::int END;
    v_up := r.status_code IS NOT NULL AND r.status_code BETWEEN 100 AND 499 AND NOT coalesce(r.timed_out, false);
    v_detail := CASE
      WHEN coalesce(r.timed_out, false) THEN 'Timed out'
      WHEN r.status_code IS NULL THEN left(coalesce(r.error_msg, 'No answer'), 200)
      ELSE 'Answered ' || r.status_code END;
    UPDATE platform.status_checks SET state = CASE WHEN v_up THEN 'up' ELSE 'down' END, latency_ms = v_ms, detail = v_detail
    WHERE id = r.id;
    v_read := v_read + 1;

    IF r.component = 'app' THEN
      v_json := NULL;
      IF v_up THEN
        BEGIN
          v_json := r.content::jsonb;
        EXCEPTION WHEN OTHERS THEN
          v_json := NULL;
        END;
      END IF;
      IF v_json IS NOT NULL AND jsonb_typeof(v_json) = 'object' AND v_json ? 'database' THEN
        INSERT INTO platform.status_checks (component, checked_at, state, latency_ms, detail)
        VALUES ('database', r.checked_at, CASE WHEN v_json->>'database' = 'up' THEN 'up' ELSE 'down' END,
          CASE WHEN (v_json->>'database_ms') ~ '^\d{1,6}$' THEN (v_json->>'database_ms')::int END,
          CASE WHEN v_json->>'database' = 'up' THEN 'Checked from the app' ELSE 'The app could not query the database' END);
      ELSE
        INSERT INTO platform.status_checks (component, checked_at, state, detail)
        VALUES ('database', r.checked_at, 'up', 'Checked inside the database (the app sent no health report)');
      END IF;
    END IF;
  END LOOP;

  -- 2. Send this round's checks (answers are read on the next run)
  INSERT INTO platform.status_checks (component, request_id)
  VALUES ('app', net.http_get(url := v_app || '/api/health', params := '{}'::jsonb,
            headers := '{"User-Agent": "Get-ly status check"}'::jsonb, timeout_milliseconds := 10000)),
         ('api', net.http_get(url := v_app || '/api/v1/customers', params := '{}'::jsonb,
            headers := '{"User-Agent": "Get-ly status check"}'::jsonb, timeout_milliseconds := 10000)),
         ('email', net.http_get(url := 'https://api.resend.com/domains', params := '{}'::jsonb,
            headers := '{"User-Agent": "Get-ly status check"}'::jsonb, timeout_milliseconds := 10000)),
         ('payments', net.http_get(url := 'https://api.stripe.com/v1/charges', params := '{}'::jsonb,
            headers := '{"User-Agent": "Get-ly status check"}'::jsonb, timeout_milliseconds := 10000));
  v_sent := 4;

  -- 3. Keep 120 days
  DELETE FROM platform.status_checks WHERE checked_at < now() - interval '120 days';

  RETURN jsonb_build_object('read', v_read, 'sent', v_sent);
END;
$$;

-- ------------------------------------------------------------------ Status: public read
CREATE OR REPLACE FUNCTION platform.status_incident_json(i platform.status_incidents)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', i.id, 'title', i.title, 'impact', i.impact, 'status', i.status, 'components', to_jsonb(i.components),
    'started_at', i.started_at, 'resolved_at', i.resolved_at, 'updated_at', i.updated_at,
    'updates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', u.id, 'status', u.status, 'body', u.body, 'at', u.created_at)
                                   ORDER BY u.created_at DESC)
                         FROM platform.status_incident_updates u WHERE u.incident_id = i.id), '[]'::jsonb));
$$;

CREATE OR REPLACE FUNCTION public.status_public()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH bounds AS (
    SELECT (now() AT TIME ZONE 'utc')::date AS today, (now() AT TIME ZONE 'utc')::date - 89 AS first_day
  ),
  days AS (
    SELECT generate_series(b.first_day, b.today, interval '1 day')::date AS d FROM bounds b
  ),
  agg AS (
    SELECT c.component, (c.checked_at AT TIME ZONE 'utc')::date AS d, count(*) AS total,
           count(*) FILTER (WHERE c.state = 'up') AS up
    FROM platform.status_checks c, bounds b
    WHERE c.state <> 'pending' AND c.checked_at >= (b.first_day::timestamp AT TIME ZONE 'utc')
    GROUP BY 1, 2
  ),
  latest AS (
    SELECT DISTINCT ON (c.component) c.component, c.state, c.checked_at, c.latency_ms, c.detail
    FROM platform.status_checks c WHERE c.state <> 'pending'
    ORDER BY c.component, c.checked_at DESC, c.id DESC
  )
  SELECT jsonb_build_object(
    'generated_at', now(),
    'measured_since', (SELECT min(checked_at) FROM platform.status_checks WHERE state <> 'pending'),
    'components', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'key', sc.key, 'name', sc.name, 'what_we_check', sc.what_we_check,
        'state', CASE WHEN l.checked_at IS NULL OR l.checked_at < now() - interval '15 minutes' THEN 'unknown' ELSE l.state END,
        'last_checked_at', l.checked_at, 'last_latency_ms', l.latency_ms, 'last_detail', l.detail,
        'checks', (SELECT coalesce(sum(a.total), 0) FROM agg a WHERE a.component = sc.key),
        'up_checks', (SELECT coalesce(sum(a.up), 0) FROM agg a WHERE a.component = sc.key),
        'days', (SELECT jsonb_agg(jsonb_build_array(dd.d, coalesce(a.up, 0), coalesce(a.total, 0)) ORDER BY dd.d)
                 FROM days dd LEFT JOIN agg a ON a.component = sc.key AND a.d = dd.d)
      ) ORDER BY sc.sort)
      FROM platform.status_components sc LEFT JOIN latest l ON l.component = sc.key), '[]'::jsonb),
    'open_incidents', coalesce((SELECT jsonb_agg(platform.status_incident_json(i) ORDER BY i.started_at DESC)
                                FROM platform.status_incidents i WHERE i.status <> 'resolved'), '[]'::jsonb),
    'recent_incidents', coalesce((SELECT jsonb_agg(platform.status_incident_json(i) ORDER BY i.started_at DESC)
                                  FROM platform.status_incidents i
                                  WHERE i.id IN (SELECT x.id FROM platform.status_incidents x
                                                 WHERE x.status = 'resolved' AND x.resolved_at > now() - interval '90 days'
                                                 ORDER BY x.started_at DESC LIMIT 20)), '[]'::jsonb)
  );
$$;

-- ------------------------------------------------------------------ Status: incidents (platform admins)
CREATE OR REPLACE FUNCTION public.platform_status_admin()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN jsonb_build_object(
    'components', coalesce((SELECT jsonb_agg(jsonb_build_object('key', c.key, 'name', c.name) ORDER BY c.sort) FROM platform.status_components c), '[]'::jsonb),
    'incidents', coalesce((SELECT jsonb_agg(platform.status_incident_json(i) ORDER BY i.status = 'resolved', i.started_at DESC)
                           FROM platform.status_incidents i
                           WHERE i.id IN (SELECT x.id FROM platform.status_incidents x ORDER BY x.started_at DESC LIMIT 100)), '[]'::jsonb),
    'last_check', (SELECT max(checked_at) FROM platform.status_checks WHERE state <> 'pending'),
    'cron', EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'status-health-check' AND active));
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_status_incident_save(p_id uuid, p_title text, p_impact text, p_components text[],
  p_status text, p_message text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  me uuid := sysadmin.require_admin();
  v_id uuid;
  v_msg text := nullif(btrim(coalesce(p_message, '')), '');
  v_components text[] := coalesce(p_components, '{}');
  v_old text;
BEGIN
  IF length(btrim(coalesce(p_title, ''))) < 3 THEN RAISE EXCEPTION 'Give the incident a short title' USING ERRCODE = 'P0001'; END IF;
  IF coalesce(p_impact, '') NOT IN ('minor', 'major', 'critical', 'maintenance') THEN RAISE EXCEPTION 'Choose the impact' USING ERRCODE = 'P0001'; END IF;
  IF coalesce(p_status, '') NOT IN ('investigating', 'identified', 'monitoring', 'resolved') THEN RAISE EXCEPTION 'Choose a status' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_components) k WHERE k NOT IN (SELECT key FROM platform.status_components)) THEN
    RAISE EXCEPTION 'Unknown component' USING ERRCODE = 'P0001';
  END IF;
  IF length(coalesce(v_msg, '')) > 4000 THEN RAISE EXCEPTION 'The update is too long' USING ERRCODE = 'P0001'; END IF;

  IF p_id IS NULL THEN
    IF v_msg IS NULL THEN RAISE EXCEPTION 'Write the first update so people know what is happening' USING ERRCODE = 'P0001'; END IF;
    INSERT INTO platform.status_incidents (title, impact, status, components, resolved_at, created_by)
    VALUES (btrim(p_title), p_impact, p_status, v_components, CASE WHEN p_status = 'resolved' THEN now() END, me)
    RETURNING id INTO v_id;
  ELSE
    SELECT status INTO v_old FROM platform.status_incidents WHERE id = p_id;
    IF v_old IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    IF v_old <> p_status AND v_msg IS NULL THEN
      RAISE EXCEPTION 'Add an update that says why the status changed' USING ERRCODE = 'P0001';
    END IF;
    UPDATE platform.status_incidents SET title = btrim(p_title), impact = p_impact, status = p_status, components = v_components,
      resolved_at = CASE WHEN p_status = 'resolved' THEN coalesce(resolved_at, now()) END, updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
  END IF;
  IF v_msg IS NOT NULL THEN
    INSERT INTO platform.status_incident_updates (incident_id, status, body, created_by) VALUES (v_id, p_status, v_msg, me);
  END IF;
  PERFORM sysadmin.log('status_incident_saved', NULL, NULL, jsonb_build_object('title', btrim(p_title), 'status', p_status));
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_status_update_delete(p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_incident uuid;
BEGIN
  PERFORM sysadmin.require_admin();
  SELECT incident_id INTO v_incident FROM platform.status_incident_updates WHERE id = p_id;
  IF v_incident IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF (SELECT count(*) FROM platform.status_incident_updates WHERE incident_id = v_incident) <= 1 THEN
    RAISE EXCEPTION 'An incident keeps at least one update. Delete the incident instead.' USING ERRCODE = 'P0001';
  END IF;
  DELETE FROM platform.status_incident_updates WHERE id = p_id;
  PERFORM sysadmin.log('status_update_deleted', NULL, NULL, jsonb_build_object('incident', v_incident));
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_status_incident_delete(p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_title text;
BEGIN
  PERFORM sysadmin.require_admin();
  SELECT title INTO v_title FROM platform.status_incidents WHERE id = p_id;
  IF v_title IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  DELETE FROM platform.status_incident_updates WHERE incident_id = p_id;
  DELETE FROM platform.status_incidents WHERE id = p_id;
  PERFORM sysadmin.log('status_incident_deleted', NULL, NULL, jsonb_build_object('title', v_title));
END;
$$;

-- ------------------------------------------------------------------ Grants
REVOKE ALL ON FUNCTION platform.help_support(), platform.help_card(text, text, text, text, text), platform.status_tick(),
  platform.status_incident_json(platform.status_incidents) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.help_for_page(text), public.help_search(text), public.help_article(text),
  public.platform_help_list(), public.platform_help_save(uuid, text, text, text, text, text, int, boolean),
  public.platform_help_delete(uuid), public.platform_help_settings_save(text, text),
  public.platform_status_admin(), public.platform_status_incident_save(uuid, text, text, text[], text, text),
  public.platform_status_update_delete(uuid), public.platform_status_incident_delete(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.help_for_page(text), public.help_search(text), public.help_article(text),
  public.platform_help_list(), public.platform_help_save(uuid, text, text, text, text, text, int, boolean),
  public.platform_help_delete(uuid), public.platform_help_settings_save(text, text),
  public.platform_status_admin(), public.platform_status_incident_save(uuid, text, text, text[], text, text),
  public.platform_status_update_delete(uuid), public.platform_status_incident_delete(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.status_public(), public.status_ping() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.status_public(), public.status_ping() TO anon, authenticated;

-- ------------------------------------------------------------------ Cron
SELECT cron.unschedule('status-health-check') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'status-health-check');
SELECT cron.schedule('status-health-check', '*/5 * * * *', 'SELECT platform.status_tick()');

-- ------------------------------------------------------------------ Starter help articles
INSERT INTO platform.help_articles (slug, category, sort, page_path, title, body) VALUES
('welcome-to-get-ly', 'Getting started', 10, '/saas/today', 'Welcome to Get-ly', $md$
Get-ly runs your books, sales, stock and people in one place. Everything you add in one app shows up where it is needed in the others, so you type it once.

## Where to start
- **Today** shows what needs you across every app, most urgent first: approvals, overdue invoices, leave requests and more.
- The menu on the left lists the apps your role can use. Owners and admins decide who sees what.
- Press **Ctrl K** (or **⌘ K** on a Mac) to search or jump to any page.

## First steps that pay off
1. [Set up your company](/saas/setup): name, country, currency and tax details.
2. [Invite your team](/saas/team).
3. [Move your data in](/saas/import) from your old system or a spreadsheet.

Open this help panel any time from **Help** in the menu, or press **?** for keyboard shortcuts.
$md$),
('set-up-your-company', 'Getting started', 20, '/saas/setup', 'Set up your company', $md$
The setup page walks you through the details Get-ly needs to get your numbers right.

## What to fill in
- **Company profile**: your legal name, address and tax number. These appear on invoices and other documents.
- **Country pack**: loads your country's tax rates, currency, date format and fiscal year. Pick your country and check the details it loads.
- **Industry pack**: adds screens and records that fit your kind of business. You can add more later.

## Tips
- You can change any of this later.
- If you run more than one company, each one is set up on its own and you switch between them from the company menu at the top of the sidebar.
$md$),
('invite-your-team', 'Getting started', 30, '/saas/team', 'Invite your team', $md$
Add the people who will use Get-ly from [Team and settings](/saas/team).

## How inviting works
1. Enter the person's email address and choose a role.
2. Save the invite. **No email is sent**: tell the person to sign up at Get-ly with that exact address.
3. When they sign up, they join your company with the role you chose.

## Roles in short
- **Owner** and **Admin** can change settings and manage people.
- **Member** can do day-to-day work in the apps their access allows.
- **Viewer** can look but not change anything.

For finer control, such as letting someone approve bills but not pay them, use [Access](/saas/access).
$md$),
('move-your-data-in', 'Getting started', 40, '/saas/import', 'Move your data in from another system', $md$
You can bring your customers, suppliers, items, accounts and opening balances from QuickBooks, Xero, Sage, Tally, Odoo or a spreadsheet. Nothing changes in your old system.

## How it works
1. Export the lists from your old system as CSV or Excel files.
2. Open [Import](/saas/import) and add one list at a time.
3. Match the columns in your file to the fields in Get-ly. Get-ly suggests matches for common column names.
4. Check the preview, then import.

## Tips
- Start with customers and suppliers, then items, then opening balances.
- Pick a cut-over date, such as the start of a month, and enter opening balances as at that date.
- Import a small file first to check the columns match, then the rest.
$md$),
('search-and-shortcuts', 'Getting started', 50, NULL, 'Find anything with search and shortcuts', $md$
You rarely need to click through menus.

## Search
Press **Ctrl K** (or **⌘ K** on a Mac), or click the search box at the top. Type a page name, a customer, an invoice number or an action such as "new invoice".

## Shortcuts
- **?** shows all keyboard shortcuts.
- **/** opens search.
- **g** then a letter jumps to an app, for example **g a** for Accounting.
- **n** then a letter starts something new, for example **n i** for a new invoice.
- **Esc** closes a window or menu.

Shortcuts do nothing while you are typing in a box.
$md$),
('send-your-first-invoice', 'Accounting', 10, '/saas/accounting', 'Create and send an invoice', $md$
Invoices live in [Accounting](/saas/accounting).

## Create an invoice
1. Click **New invoice** and choose the customer. You can add a new customer from the same form.
2. Add a line for each product or service, with its tax rate.
3. Save. The invoice starts as a draft, so you can still change it.

## Send it and get paid
- Open the invoice and click **Mark sent** once you have sent it to the customer. From then on it counts towards what you are owed.
- When the money arrives, click **Record payment**. Part payments are fine; the balance is tracked.
- Overdue invoices show up on **Today** and in follow-ups, so nothing slips.
$md$),
('record-supplier-bills', 'Accounting', 20, '/saas/accounting/bills', 'Record bills from suppliers', $md$
Bills are what you owe your suppliers. Keep them in [Bills](/saas/accounting/bills) so you always know what is due.

## Add a bill
1. Click **New bill** and choose the supplier (add one under Vendors if needed).
2. Enter the bill number, dates and a line for each cost. Choose the expense account for each line.
3. Save it as a draft.

## Approve and pay
- Click **Approve bill** when it has been checked. Approved bills appear in what you owe.
- Click **Pay bill** when you pay it, and choose the bank account the money left from.
- If your company uses bill approvals, the bill waits in the approver's queue first.
$md$),
('bank-feeds-and-reconciling', 'Accounting', 30, '/saas/accounting/bank-feeds', 'Bring in bank lines and reconcile', $md$
Reconciling means checking that your books match your bank statement.

## Bring in bank lines
Open [Bank feeds](/saas/accounting/bank-feeds). Connect your bank where a connection is available, or upload a statement file. Each line from the bank appears for review.

## Match and post
- Get-ly suggests a match for each line, such as an invoice payment or a bill.
- Rules can post the routine lines for you, for example monthly bank fees. Create a rule once and it applies from then on.
- Review the rest one by one.

## Reconcile
In [Banking](/saas/accounting/banking), enter the closing balance from your statement and clear items until the difference is zero.
$md$),
('read-your-reports', 'Accounting', 40, '/saas/accounting/reports', 'Read your financial reports', $md$
[Reports](/saas/accounting/reports) show how the business is doing, built from everything posted in your books.

## The main reports
- **Profit and loss**: income minus costs for a period.
- **Balance sheet**: what you own and owe on a date.
- **Cash flow**: where cash came from and went.
- **Aged receivables** and **aged payables**: who owes you and whom you owe, by how overdue.
- **Tax summary**: tax collected and paid for a period.

## Tips
- Click a line to see the entries behind it.
- If a report shows "Out of balance", run the [books health check](/saas/health) or ask your accountant.
$md$),
('track-deals-in-the-pipeline', 'CRM', 10, '/saas/crm', 'Track deals in the pipeline', $md$
The [Pipeline](/saas/crm/pipeline) shows every deal by stage, so you can see what is close to closing.

## Add a deal
1. Click **New deal**.
2. Choose the company or contact, the value and the expected close date.
3. Save. It appears in the first stage.

## Move it along
- Drag the deal to the next stage as it progresses.
- Log calls, emails and tasks on the deal so anyone can pick it up.
- When it is won or lost, mark it so. A lost reason helps you spot patterns later.

CRM **Today** lists the tasks that are due and overdue, so follow-ups do not get missed.
$md$),
('send-a-quote', 'CRM', 20, '/saas/crm/quotes', 'Send a quote', $md$
Quotes let a customer agree the price before you invoice.

## Create a quote
1. In [Quotes](/saas/crm/quotes), click **New quote**.
2. Choose the customer, add lines and set how long the quote is valid.
3. Save and send it.

## When the customer agrees
Open the quote and create the invoice from it. The lines are copied across, so there is nothing to retype.
$md$),
('add-items-and-track-stock', 'Inventory', 10, '/saas/inventory', 'Add items and track stock', $md$
[Inventory](/saas/inventory) keeps count of what you have and where it is.

## Add an item
1. Click **New item**.
2. Give it a name, a code (SKU), a unit, a cost and a selling price.
3. Choose whether stock is tracked. Services and non-stock items are not counted.

## How stock changes
- Receiving a purchase order adds stock.
- Selling on an invoice, an order or the shop register takes stock away.
- Transfers move stock between places, and counts correct it.

Set a reorder level on an item, and the Reorder page lists what has fallen below it.
$md$),
('order-from-suppliers', 'Inventory', 20, '/saas/accounting/purchase-orders', 'Order from suppliers with purchase orders', $md$
A purchase order (PO) is what you send a supplier to order goods.

## Raise a PO
1. In [Purchase orders](/saas/accounting/purchase-orders), click **New purchase order**.
2. Choose the supplier and add the items, quantities and prices.
3. Click **Send for approval** if your company approves spending, or send it to the supplier.

## When the goods arrive
- Receive the PO to add the stock.
- When the supplier's bill comes in, match it to the PO so you only pay for what was ordered and received.
$md$),
('add-your-people', 'HR', 10, '/saas/hr', 'Add your people', $md$
[People](/saas/hr) is your staff list, and the start for leave, attendance and payroll.

## Add an employee
1. Click **New employee**.
2. Enter their name, job title, start date and manager.
3. Add pay details if you will run payroll in Get-ly.

## Let staff help themselves
Invite an employee to Get-ly with the same email address and they can request leave, submit expenses and see their own payslips. They only see their own records.
$md$),
('leave-requests', 'HR', 20, '/saas/hr/leave', 'Request and approve leave', $md$
[Leave](/saas/hr/leave) handles time off from request to approval.

## Request leave
Click **Request leave**, choose the type and the dates, and add a note if needed. It then waits for approval.

## Approve or decline
Managers see waiting requests on the Leave page and on **Today**. Click **Approve** or **Decline**. A short note helps when declining.

## Balances
Each person's balance updates as leave is approved. Leave types are set up by HR in HR settings.
$md$),
('run-payroll', 'HR', 30, '/saas/hr/payroll', 'Run payroll', $md$
[Payroll](/saas/hr/payroll) works the same way every month: work out pay, approve it, then mark it paid.

## Steps
1. Click **New pay run** and choose the period.
2. Check each person's pay. Approved overtime and staff loan repayments are added for you.
3. Approve the run when it is right. Payslips are created.
4. Mark it paid once the money has gone out.

## Before your first run
Check each employee's pay details and your country's payroll rules. If you are unsure about a deduction, ask your payroll adviser before approving.
$md$),
('sell-with-the-register', 'Shop', 10, '/saas/shop', 'Sell in person with the register', $md$
The [Register](/saas/shop/register) is a till for your shop counter.

## Make a sale
1. Scan a barcode or search for the item.
2. Take the payment in cash, by card or split between them. If no card reader is connected, take the card on your own terminal and record it here.
3. Print the receipt.

## Good to know
- The register keeps selling when the internet drops, and catches up when it is back.
- Stock goes down with every sale, and takings post to your books.
- Open and close a shift to count the cash drawer at the end of the day.
$md$),
('projects-and-time', 'Projects', 10, '/saas/projects', 'Plan projects and track time', $md$
[Projects](/saas/projects) lets you plan work, track hours and bill for them.

## Set up a project
1. Create the project and choose the customer.
2. Add tasks and assign them to people.

## Track time
- Staff log hours on the timesheet against a project and task.
- Managers approve timesheets.
- Approved, billable hours can be turned into an invoice, so no time is forgotten.
$md$),
('two-step-sign-in', 'Account and security', 10, '/saas/security', 'Turn on two-step sign-in', $md$
Two-step sign-in keeps your account safe even if your password leaks. It takes about a minute.

## Set it up
1. Install an authenticator app on your phone, such as Google Authenticator, Microsoft Authenticator or 1Password.
2. Open [Security](/saas/security) and follow the steps to scan the code.
3. Enter the 6-digit code the app shows.

From then on, after your password you enter the current code from the app. Owners and admins can require two-step sign-in for some roles; if yours is one of them, you are asked to set it up before you continue.
$md$),
('who-can-see-and-do-what', 'Account and security', 20, '/saas/access', 'Decide who can see and do what', $md$
Owners and admins control access on the [Access](/saas/access) page.

## The basics
- Each person has a role. The role decides which apps they see and what they can do in them.
- You can go finer than apps, down to single actions such as "approve bills" or "delete invoices".
- Every refusal is logged, so you can see when someone tried something their access does not include.

## Check someone's access
Use **Why can (or can't) someone do this?** on the Access page: pick a person and an action, and it explains the answer.
$md$),
('ask-the-assistant', 'Assistant', 10, '/saas/assistant', 'Ask the Assistant', $md$
The [Assistant](/saas/assistant) answers questions about your numbers in plain words.

## Things to ask
- "Who owes us the most?"
- "How did sales this month compare with last month?"
- "What needs my approval?"

## Good to know
- It only reads what your access allows.
- When it suggests a change, such as sending a reminder, a person approves it before anything happens.
- Check important numbers against the report before acting on them.
$md$),
('is-get-ly-up', 'Help and support', 10, NULL, 'Check if Get-ly is working', $md$
If something seems slow or broken, check the [status page](/status) first. It shows the results of our automatic checks on the app, the API, the database, email sending and card payments, every 5 minutes, and any incident we are working on.

## If the status page looks fine
- Reload the page. Many problems clear after a reload.
- Try another browser or a private window to rule out a browser extension.
- Contact support from this help panel and say what you were doing, the page address and any error message.
$md$)
ON CONFLICT (slug) DO NOTHING;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
