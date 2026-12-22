-- 4203: TikTok, YouTube and Pinterest for the social planner, bulk CSV scheduling, and a log of network checks.
--
-- Additive. Nothing is removed and no existing row changes.
--   * Widens the platform / network CHECK constraints (accounts, post_targets, connections, network_apps,
--     oauth_states, listen_monitors) to add the platforms tiktok, youtube, pinterest and the networks
--     tiktok, google (YouTube signs in with Google), pinterest.
--   * Replaces, keeping signature and behaviour, the functions with a hard-coded list of networks:
--     social.char_limit (tiktok 2200, youtube 5000, pinterest 500), social.platform_name, social.network_of
--     (tiktok -> tiktok, youtube -> google, pinterest -> pinterest), social.save_account, social.best_times,
--     social.listen_save, social.save_network_app, social.oauth_begin, social.connect_status, and
--     social.submit_post (YouTube needs a link to the video file; TikTok needs a video link or an image;
--     Pinterest needs an image). The old definitions are saved in sysadmin.function_backups (migration '4203').
--   * social.import_posts(p_tenant, p_rows): up to 200 rows from a CSV, each saved through the existing
--     social.save_post and, when it has a date, sent on through social.submit_post. Errors are per row.
--   * social.adapter_checks + social.adapter_checks_list / social.record_adapter_check: an honest log of
--     when each network adapter was tried ('sandbox' = recorded sample responses, 'live' = a real call).
--
-- Undo: supabase/rollback/4203_social_networks_down.sql

-- ---------------------------------------------------------------- keep the old definitions for the undo
INSERT INTO sysadmin.function_backups (migration, fn, def)
SELECT '4203', f, pg_get_functiondef(f::regprocedure)
FROM unnest(ARRAY['social.char_limit(text)', 'social.platform_name(text)', 'social.network_of(text)',
  'social.save_account(uuid,uuid,jsonb)', 'social.best_times(uuid,text)', 'social.listen_save(uuid,uuid,jsonb)',
  'social.save_network_app(uuid,text,text,text)', 'social.oauth_begin(uuid,text)', 'social.connect_status(uuid)',
  'social.submit_post(uuid,uuid)']) f;

-- ---------------------------------------------------------------- constraints
ALTER TABLE social.accounts DROP CONSTRAINT IF EXISTS accounts_platform_check,
  ADD CONSTRAINT accounts_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest']));
ALTER TABLE social.post_targets DROP CONSTRAINT IF EXISTS post_targets_platform_check,
  ADD CONSTRAINT post_targets_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest']));
ALTER TABLE social.connections DROP CONSTRAINT IF EXISTS connections_platform_check,
  ADD CONSTRAINT connections_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest']));
ALTER TABLE social.connections DROP CONSTRAINT IF EXISTS connections_network_check,
  ADD CONSTRAINT connections_network_check CHECK (network = ANY (ARRAY['meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest']));
ALTER TABLE social.network_apps DROP CONSTRAINT IF EXISTS network_apps_network_check,
  ADD CONSTRAINT network_apps_network_check CHECK (network = ANY (ARRAY['meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest']));
ALTER TABLE social.oauth_states DROP CONSTRAINT IF EXISTS oauth_states_network_check,
  ADD CONSTRAINT oauth_states_network_check CHECK (network = ANY (ARRAY['meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest']));
ALTER TABLE social.listen_monitors DROP CONSTRAINT IF EXISTS listen_monitors_platforms_check,
  ADD CONSTRAINT listen_monitors_platforms_check CHECK (platforms <@ ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest']);

-- ---------------------------------------------------------------- small lookups
CREATE OR REPLACE FUNCTION social.char_limit(p_platform text)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  SELECT CASE p_platform WHEN 'x' THEN 280 WHEN 'linkedin' THEN 3000 WHEN 'facebook' THEN 63206 WHEN 'instagram' THEN 2200
    WHEN 'tiktok' THEN 2200 WHEN 'youtube' THEN 5000 WHEN 'pinterest' THEN 500 END;
$function$;

CREATE OR REPLACE FUNCTION social.platform_name(p_platform text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  SELECT CASE p_platform WHEN 'x' THEN 'X' WHEN 'linkedin' THEN 'LinkedIn' WHEN 'facebook' THEN 'Facebook'
    WHEN 'instagram' THEN 'Instagram' WHEN 'tiktok' THEN 'TikTok' WHEN 'youtube' THEN 'YouTube' WHEN 'pinterest' THEN 'Pinterest'
    ELSE p_platform END;
$function$;

CREATE OR REPLACE FUNCTION social.network_of(p_platform text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$ SELECT CASE p_platform WHEN 'facebook' THEN 'meta' WHEN 'instagram' THEN 'meta' WHEN 'linkedin' THEN 'linkedin' WHEN 'x' THEN 'x'
  WHEN 'tiktok' THEN 'tiktok' WHEN 'youtube' THEN 'google' WHEN 'pinterest' THEN 'pinterest' END $function$;

-- ---------------------------------------------------------------- accounts
CREATE OR REPLACE FUNCTION social.save_account(p_tenant uuid, p_account uuid, p_data jsonb)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_platform TEXT := p_data->>'platform';
  v_handle TEXT := btrim(coalesce(p_data->>'handle', ''));
  v_url TEXT := nullif(btrim(coalesce(p_data->>'profile_url', '')), '');
  saved social.accounts;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('social.save_account', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM social.require_editor(p_tenant);
  IF length(v_handle) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Enter the account name or handle, up to 100 characters';
  END IF;
  IF v_url IS NOT NULL AND NOT social.is_web_link(v_url) THEN
    RAISE EXCEPTION 'Enter the profile link starting with https://';
  END IF;
  IF p_account IS NULL THEN
    IF v_platform IS NULL OR v_platform NOT IN ('x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest') THEN
      RAISE EXCEPTION 'Choose a platform';
    END IF;
    INSERT INTO social.accounts (tenant_id, platform, handle, profile_url, created_by)
    VALUES (p_tenant, v_platform, v_handle, v_url, auth.uid())
    RETURNING * INTO saved;
  ELSE
    UPDATE social.accounts SET handle = v_handle, profile_url = v_url,
      is_active = coalesce((p_data->>'is_active')::boolean, is_active)
      WHERE id = p_account AND tenant_id = p_tenant
      RETURNING * INTO saved;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Account not found';
    END IF;
  END IF;
  RETURN row_to_json(saved);
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'That account is already listed';
END;
$function$;

CREATE OR REPLACE FUNCTION social.best_times(p_tenant uuid, p_platform text)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tz TEXT := coalesce((SELECT timezone FROM social.settings WHERE tenant_id = p_tenant), 'UTC');
BEGIN
  IF social.role_in(p_tenant) IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF p_platform IS NOT NULL AND p_platform NOT IN ('x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest') THEN
    RAISE EXCEPTION 'Choose a platform';
  END IF;
  RETURN (
    WITH done AS (
      SELECT t.platform, t.stats_at IS NOT NULL AS has_stats,
        coalesce(t.likes, 0) + coalesce(t.comments, 0) + coalesce(t.shares, 0) + coalesce(t.clicks, 0) AS interactions,
        t.views,
        coalesce(p.scheduled_at, t.posted_at AT TIME ZONE 'UTC') AT TIME ZONE tz AS local_at
      FROM social.post_targets t JOIN social.posts p ON p.id = t.post_id
      WHERE t.tenant_id = p_tenant AND t.posted_at IS NOT NULL AND t.posted_at > (now() AT TIME ZONE 'UTC') - interval '365 days'
        AND (p_platform IS NULL OR t.platform = p_platform)
    ), slots AS (
      SELECT extract(isodow FROM local_at)::int AS weekday, (extract(hour FROM local_at)::int / 3) * 3 AS hour,
        count(*) AS posts, count(*) FILTER (WHERE has_stats) AS with_stats,
        round(avg(interactions) FILTER (WHERE has_stats), 1) AS average
      FROM done GROUP BY 1, 2
    )
    SELECT json_build_object(
      'timezone', tz,
      'posted', (SELECT count(*) FROM done),
      'with_stats', (SELECT count(*) FROM done WHERE has_stats),
      'enough', (SELECT count(*) FROM done WHERE has_stats) >= 5,
      'best', coalesce((SELECT json_agg(row_to_json(b)) FROM (
        SELECT weekday, hour, posts, with_stats, average FROM slots WHERE with_stats > 0
        ORDER BY average DESC, with_stats DESC, weekday, hour LIMIT 3) b), '[]'::json),
      'slots', coalesce((SELECT json_agg(row_to_json(s) ORDER BY s.weekday, s.hour) FROM slots s), '[]'::json),
      'by_weekday', (SELECT json_agg(json_build_object('weekday', d,
          'posts', (SELECT count(*) FROM done WHERE extract(isodow FROM local_at) = d),
          'average', (SELECT round(avg(interactions), 1) FROM done WHERE has_stats AND extract(isodow FROM local_at) = d))
        ORDER BY d) FROM generate_series(1, 7) d),
      'by_platform', coalesce((SELECT json_agg(row_to_json(x) ORDER BY x.platform) FROM (
        SELECT platform, count(*) AS posts, count(*) FILTER (WHERE has_stats) AS with_stats,
          round(avg(interactions) FILTER (WHERE has_stats), 1) AS average,
          sum(interactions) FILTER (WHERE has_stats) AS interactions, sum(views) AS views
        FROM done GROUP BY platform) x), '[]'::json)
    )
  );
END;
$function$;

CREATE OR REPLACE FUNCTION social.listen_save(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_name text := btrim(coalesce(p_data->>'name', ''));
  v_kind text := coalesce(nullif(p_data->>'kind', ''), 'brand');
  v_terms text[];
  v_exclude text[];
  v_platforms text[];
  v_kinds text[];
  v_alert text := coalesce(nullif(p_data->>'alert', ''), 'all');
  v_notify uuid[];
  v_active boolean := coalesce((p_data->>'is_active')::boolean, true);
  old social.listen_monitors;
  m social.listen_monitors;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('social.listen_save', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM social.require_editor(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT * INTO old FROM social.listen_monitors WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Monitor not found'; END IF;
  ELSIF (SELECT count(*) FROM social.listen_monitors WHERE tenant_id = p_tenant) >= 25 THEN
    RAISE EXCEPTION 'You have 25 monitors. Delete one to add another.';
  END IF;
  IF length(v_name) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Give the monitor a name (up to 80 characters)'; END IF;
  IF v_kind NOT IN ('brand', 'keyword', 'competitor') THEN RAISE EXCEPTION 'Choose brand, keyword or competitor'; END IF;
  SELECT coalesce(array_agg(DISTINCT t), '{}') INTO v_terms
    FROM (SELECT btrim(x) t FROM jsonb_array_elements_text(coalesce(p_data->'terms', '[]'::jsonb)) x) y WHERE t <> '';
  SELECT coalesce(array_agg(DISTINCT t), '{}') INTO v_exclude
    FROM (SELECT btrim(x) t FROM jsonb_array_elements_text(coalesce(p_data->'exclude', '[]'::jsonb)) x) y WHERE t <> '';
  IF cardinality(v_terms) = 0 THEN RAISE EXCEPTION 'Add at least one word or phrase to listen for'; END IF;
  IF cardinality(v_terms) > 20 OR cardinality(v_exclude) > 20 THEN RAISE EXCEPTION 'Use up to 20 words to listen for and 20 to leave out'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_terms || v_exclude) t WHERE length(t) NOT BETWEEN 2 AND 60) THEN
    RAISE EXCEPTION 'Each word or phrase should be 2 to 60 characters';
  END IF;
  SELECT coalesce(array_agg(DISTINCT x), '{}') INTO v_platforms FROM jsonb_array_elements_text(coalesce(p_data->'platforms', '[]'::jsonb)) x;
  IF NOT v_platforms <@ ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest'] THEN RAISE EXCEPTION 'Choose networks from the list'; END IF;
  SELECT coalesce(array_agg(DISTINCT x), '{}') INTO v_kinds FROM jsonb_array_elements_text(coalesce(p_data->'kinds', '[]'::jsonb)) x;
  IF NOT v_kinds <@ ARRAY['comment', 'mention', 'message', 'review'] THEN RAISE EXCEPTION 'Choose message types from the list'; END IF;
  IF v_alert NOT IN ('all', 'negative', 'off') THEN RAISE EXCEPTION 'Choose when to alert'; END IF;
  SELECT coalesce(array_agg(DISTINCT u), '{}') INTO v_notify
    FROM (SELECT social.uuid_or_null(x) u FROM jsonb_array_elements_text(coalesce(p_data->'notify', '[]'::jsonb)) x) y WHERE u IS NOT NULL;
  IF EXISTS (SELECT 1 FROM unnest(v_notify) u WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members tm WHERE tm.tenant_id = p_tenant AND tm.user_id = u)) THEN
    RAISE EXCEPTION 'Choose people from your team to alert';
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO social.listen_monitors (tenant_id, name, kind, terms, exclude, platforms, kinds, alert, notify, is_active, created_by)
    VALUES (p_tenant, v_name, v_kind, v_terms, v_exclude, v_platforms, v_kinds, v_alert, v_notify, v_active, auth.uid())
    RETURNING * INTO m;
  ELSE
    UPDATE social.listen_monitors SET name = v_name, kind = v_kind, terms = v_terms, exclude = v_exclude, platforms = v_platforms,
      kinds = v_kinds, alert = v_alert, notify = v_notify, is_active = v_active, updated_at = now(),
      last_scanned_at = CASE WHEN old.terms IS DISTINCT FROM v_terms OR old.exclude IS DISTINCT FROM v_exclude
        OR old.platforms IS DISTINCT FROM v_platforms OR old.kinds IS DISTINCT FROM v_kinds THEN NULL ELSE old.last_scanned_at END
    WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO m;
    IF m.last_scanned_at IS NULL THEN
      DELETE FROM social.listen_matches WHERE monitor_id = m.id AND tenant_id = p_tenant AND status = 'new';
    END IF;
  END IF;
  IF m.is_active THEN PERFORM social.listen_scan_monitor(m.id); END IF;
  SELECT * INTO m FROM social.listen_monitors WHERE id = m.id;
  RETURN social.listen_row(m)::json;
END;
$function$;

-- ---------------------------------------------------------------- connecting
CREATE OR REPLACE FUNCTION social.save_network_app(p_tenant uuid, p_network text, p_client_id text, p_client_secret text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE a social.network_apps; v_id TEXT := btrim(coalesce(p_client_id, '')); v_secret TEXT := btrim(coalesce(p_client_secret, ''));
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('social.save_network_app', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM social.require_manager(p_tenant);
  PERFORM social.not_demo(p_tenant);
  IF p_network IS NULL OR p_network NOT IN ('meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest') THEN
    RAISE EXCEPTION 'Choose Meta, LinkedIn, X, TikTok, YouTube (Google) or Pinterest';
  END IF;
  IF length(v_id) NOT BETWEEN 1 AND 200 OR v_id !~ '^[A-Za-z0-9._~-]+$' THEN RAISE EXCEPTION 'Paste the app''s client ID (App ID on Meta, Client key on TikTok)'; END IF;
  IF length(v_secret) > 500 THEN RAISE EXCEPTION 'That secret looks too long'; END IF;
  SELECT * INTO a FROM social.network_apps WHERE tenant_id = p_tenant AND network = p_network FOR UPDATE;
  IF NOT FOUND AND v_secret = '' THEN RAISE EXCEPTION 'Paste the app''s client secret too'; END IF;
  INSERT INTO social.network_apps (tenant_id, network, client_id, client_secret_id, updated_by)
  VALUES (p_tenant, p_network, v_id,
    CASE WHEN v_secret <> '' THEN planning.put_secret(NULL, v_secret, 'social:' || p_network || ':app') END, auth.uid())
  ON CONFLICT (tenant_id, network) DO UPDATE SET client_id = EXCLUDED.client_id,
    client_secret_id = CASE WHEN v_secret <> '' THEN planning.put_secret(social.network_apps.client_secret_id, v_secret, 'social:' || p_network || ':app')
                            ELSE social.network_apps.client_secret_id END,
    updated_by = auth.uid(), updated_at = now();
  RETURN social.connect_status(p_tenant);
END;
$function$;

CREATE OR REPLACE FUNCTION social.oauth_begin(p_tenant uuid, p_network text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  app JSONB;
  v_state TEXT := encode(extensions.gen_random_bytes(24), 'hex');
  v_verifier TEXT;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('social.oauth_begin', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM social.require_manager(p_tenant);
  PERFORM social.not_demo(p_tenant);
  IF p_network IS NULL OR p_network NOT IN ('meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest') THEN
    RAISE EXCEPTION 'Choose Meta, LinkedIn, X, TikTok, YouTube (Google) or Pinterest';
  END IF;
  app := social.app_for(p_tenant, p_network);
  IF app IS NULL THEN RAISE EXCEPTION 'Add your % app''s client ID and secret first',
    CASE p_network WHEN 'meta' THEN 'Meta' WHEN 'linkedin' THEN 'LinkedIn' WHEN 'tiktok' THEN 'TikTok'
      WHEN 'google' THEN 'Google (YouTube)' WHEN 'pinterest' THEN 'Pinterest' ELSE 'X' END; END IF;
  IF p_network = 'x' THEN
    v_verifier := rtrim(translate(encode(extensions.gen_random_bytes(48), 'base64'), '+/', '-_'), '=');
  END IF;
  DELETE FROM social.oauth_states WHERE created_at < now() - interval '1 hour';
  INSERT INTO social.oauth_states (tenant_id, network, state_hash, verifier, created_by)
  VALUES (p_tenant, p_network, encode(extensions.digest(v_state, 'sha256'), 'hex'), v_verifier, auth.uid());
  RETURN jsonb_build_object('state', v_state, 'client_id', app->>'client_id',
    'code_challenge', CASE WHEN v_verifier IS NOT NULL
      THEN rtrim(translate(encode(extensions.digest(v_verifier, 'sha256'), 'base64'), '+/', '-_'), '=') END);
END;
$function$;

CREATE OR REPLACE FUNCTION social.connect_status(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role TEXT := social.role_in(p_tenant);
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'can_manage', v_role IN ('owner', 'admin'),
    'demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'server_ready', EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'einvoice_server_key'),
    'networks', (SELECT jsonb_agg(jsonb_build_object(
        'network', n,
        'company_app', (SELECT jsonb_build_object('client_id', a.client_id, 'has_secret', a.client_secret_id IS NOT NULL, 'updated_at', a.updated_at)
                          FROM social.network_apps a WHERE a.tenant_id = p_tenant AND a.network = n),
        'getly_app', EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'social_' || n || '_client_id')
                 AND EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'social_' || n || '_client_secret')))
      FROM unnest(ARRAY['meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest']) n),
    'connections', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'account_id', c.account_id, 'platform', c.platform, 'network', c.network, 'handle', a.handle, 'status', c.status,
        'last_error', c.last_error, 'token_expires_at', c.token_expires_at, 'connected_at', c.connected_at,
        'last_sync_at', c.last_sync_ok_at) ORDER BY c.platform, a.handle)
      FROM social.connections c JOIN social.accounts a ON a.id = c.account_id WHERE c.tenant_id = p_tenant), '[]'::jsonb),
    'failed_posts', coalesce((SELECT jsonb_agg(jsonb_build_object('target', t.id, 'post_id', t.post_id, 'title', p.title, 'platform', t.platform,
        'error', t.publish_error, 'attempts', t.publish_attempts) ORDER BY p.scheduled_at DESC)
      FROM social.post_targets t JOIN social.posts p ON p.id = t.post_id
      WHERE t.tenant_id = p_tenant AND t.publish_status = 'failed' AND t.posted_at IS NULL), '[]'::jsonb));
END;
$function$;

-- ---------------------------------------------------------------- submitting: what each new network needs
CREATE OR REPLACE FUNCTION social.submit_post(p_tenant uuid, p_post uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_role TEXT := social.require_editor(p_tenant);
  manager BOOLEAN := v_role IN ('owner', 'admin');
  approval BOOLEAN := social.needs_approval(p_tenant);
  post social.posts;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('social.submit_post', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  SELECT * INTO post FROM social.posts WHERE id = p_post AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Post not found';
  END IF;
  IF post.status NOT IN ('draft', 'needs_approval') THEN
    RAISE EXCEPTION 'This post has already been approved or scheduled';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM social.post_targets WHERE post_id = p_post) THEN
    RAISE EXCEPTION 'Choose at least one account to post to';
  END IF;
  IF post.image_path IS NULL AND EXISTS (SELECT 1 FROM social.post_targets WHERE post_id = p_post AND btrim(body) = '') THEN
    RAISE EXCEPTION 'Write the text for each account, or add an image';
  END IF;
  IF EXISTS (SELECT 1 FROM social.post_targets WHERE post_id = p_post AND platform = 'instagram') AND post.image_path IS NULL THEN
    RAISE EXCEPTION 'Instagram posts need an image';
  END IF;
  IF EXISTS (SELECT 1 FROM social.post_targets WHERE post_id = p_post AND platform = 'pinterest') AND post.image_path IS NULL THEN
    RAISE EXCEPTION 'Pinterest pins need an image';
  END IF;
  IF EXISTS (SELECT 1 FROM social.post_targets WHERE post_id = p_post AND platform = 'youtube') AND post.link_url IS NULL THEN
    RAISE EXCEPTION 'YouTube needs a video. Put the public link to the video file in the post''s link.';
  END IF;
  IF EXISTS (SELECT 1 FROM social.post_targets WHERE post_id = p_post AND platform = 'tiktok') AND post.link_url IS NULL AND post.image_path IS NULL THEN
    RAISE EXCEPTION 'TikTok needs a video or an image. Put the public link to the video file in the post''s link, or add an image.';
  END IF;

  IF approval AND NOT manager THEN
    IF post.status = 'needs_approval' THEN
      RAISE EXCEPTION 'This post is already waiting for approval';
    END IF;
    UPDATE social.posts SET status = 'needs_approval', submitted_by = auth.uid(), submitted_at = now(),
      review_note = NULL, updated_at = now()
      WHERE id = p_post RETURNING * INTO post;
    PERFORM social.notify(p_tenant, ARRAY(SELECT user_id FROM public.tenant_members
        WHERE tenant_id = p_tenant AND role IN ('owner', 'admin')),
      'Post waiting for approval: ' || post.title,
      CASE WHEN post.scheduled_at IS NULL THEN 'No date yet' ELSE 'Planned for ' || to_char(post.scheduled_at AT TIME ZONE
        coalesce((SELECT timezone FROM social.settings WHERE tenant_id = p_tenant), 'UTC'), 'FMDD Mon YYYY, HH24:MI') END,
      p_post, 'social:' || p_post || ':submitted:' || extract(epoch FROM post.submitted_at)::bigint);
  ELSE
    UPDATE social.posts SET status = CASE WHEN scheduled_at IS NULL THEN 'approved' ELSE 'scheduled' END,
      submitted_by = auth.uid(), submitted_at = now(),
      approved_by = CASE WHEN approval THEN auth.uid() END, approved_at = CASE WHEN approval THEN now() END,
      updated_at = now()
      WHERE id = p_post RETURNING * INTO post;
  END IF;
  RETURN row_to_json(post);
END;
$function$;

-- ---------------------------------------------------------------- bulk CSV scheduling
-- p_rows: [{ title, text, accounts: "x, @cafenour, linkedin", scheduled_at, link_url, campaign, tags: "a, b", submit }]
-- Each account word matches an active account by handle (with or without @) or, by platform name, every
-- active account on that platform. Each row is saved with social.save_post (same checks as the planner);
-- a row with a date is then sent on with social.submit_post (scheduled, or waiting for approval). When
-- that step fails the post stays as a draft and the row says why. A failing row never stops the others.
CREATE OR REPLACE FUNCTION social.import_posts(p_tenant uuid, p_rows jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  r JSONB;
  i INT := 0;
  v_title TEXT;
  v_text TEXT;
  v_words TEXT[];
  v_word TEXT;
  v_ids UUID[];
  v_found UUID[];
  v_targets JSONB;
  v_saved JSON;
  v_post UUID;
  v_status TEXT;
  v_note TEXT;
  v_submit BOOLEAN;
  out JSONB := '[]'::jsonb;
  n_saved INT := 0; n_sent INT := 0; n_failed INT := 0;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('social.import_posts', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM social.require_editor(p_tenant);
  IF jsonb_typeof(p_rows) IS DISTINCT FROM 'array' OR jsonb_array_length(p_rows) = 0 THEN
    RAISE EXCEPTION 'There are no rows to import';
  END IF;
  IF jsonb_array_length(p_rows) > 200 THEN
    RAISE EXCEPTION 'Import up to 200 posts at a time';
  END IF;
  IF (SELECT count(*) FROM social.posts WHERE tenant_id = p_tenant) + jsonb_array_length(p_rows) > 5000 THEN
    RAISE EXCEPTION 'Your company can have 5000 posts. Delete old ones to make room.';
  END IF;

  FOR r IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    i := i + 1;
    v_post := NULL; v_status := NULL; v_note := NULL;
    BEGIN
      IF jsonb_typeof(r) <> 'object' THEN RAISE EXCEPTION 'This row is empty'; END IF;
      v_text := coalesce(r->>'text', '');
      v_title := left(btrim(coalesce(nullif(btrim(r->>'title'), ''), split_part(btrim(v_text), E'\n', 1))), 200);
      IF v_title = '' THEN RAISE EXCEPTION 'Give the post a title or some text'; END IF;
      IF length(v_text) > 63206 THEN RAISE EXCEPTION 'The text is too long'; END IF;

      SELECT coalesce(array_agg(DISTINCT lower(btrim(w))), '{}') INTO v_words
        FROM regexp_split_to_table(coalesce(r->>'accounts', ''), '[,;|]') w WHERE btrim(w) <> '';
      IF cardinality(v_words) = 0 THEN RAISE EXCEPTION 'Say which accounts to post to'; END IF;
      v_ids := '{}';
      FOREACH v_word IN ARRAY v_words LOOP
        SELECT coalesce(array_agg(a.id), '{}') INTO v_found FROM social.accounts a
          WHERE a.tenant_id = p_tenant AND a.is_active
            AND (lower(a.handle) = v_word OR lower(ltrim(a.handle, '@')) = ltrim(v_word, '@')
                 OR a.platform = v_word OR lower(social.platform_name(a.platform)) = v_word);
        IF cardinality(v_found) = 0 THEN RAISE EXCEPTION 'No active account matches "%"', left(v_word, 60); END IF;
        v_ids := v_ids || v_found;
      END LOOP;
      SELECT coalesce(jsonb_agg(jsonb_build_object('account_id', x, 'body', v_text)), '[]'::jsonb) INTO v_targets
        FROM (SELECT DISTINCT unnest(v_ids) x) d;

      v_saved := social.save_post(p_tenant, NULL, jsonb_build_object(
        'title', v_title, 'campaign', r->>'campaign', 'link_url', r->>'link_url', 'scheduled_at', r->>'scheduled_at',
        'notes', r->>'notes',
        'tags', coalesce((SELECT jsonb_agg(btrim(t)) FROM regexp_split_to_table(coalesce(r->>'tags', ''), '[,;|]') t WHERE btrim(t) <> ''), '[]'::jsonb),
        'targets', v_targets));
      v_post := (v_saved->'post'->>'id')::uuid;
      v_status := 'draft';
      n_saved := n_saved + 1;
    EXCEPTION WHEN OTHERS THEN
      n_failed := n_failed + 1;
      out := out || jsonb_build_object('row', i, 'ok', false,
        'error', CASE WHEN SQLSTATE = 'P0001' THEN SQLERRM ELSE 'This row couldn''t be saved. Check its date, link and accounts.' END);
      CONTINUE;
    END;

    v_submit := CASE WHEN lower(btrim(coalesce(r->>'submit', ''))) IN ('true', 'yes', 'y', '1') THEN true
                     WHEN lower(btrim(coalesce(r->>'submit', ''))) IN ('false', 'no', 'n', '0') THEN false
                     ELSE nullif(btrim(coalesce(r->>'scheduled_at', '')), '') IS NOT NULL END;
    IF v_submit THEN
      BEGIN
        v_status := (social.submit_post(p_tenant, v_post))->>'status';
        n_sent := n_sent + 1;
      EXCEPTION WHEN raise_exception THEN
        v_status := 'draft';
        v_note := 'Saved as a draft: ' || SQLERRM;
      END;
    END IF;
    out := out || jsonb_build_object('row', i, 'ok', true, 'post_id', v_post, 'status', v_status, 'note', v_note);
  END LOOP;
  RETURN jsonb_build_object('saved', n_saved, 'sent', n_sent, 'failed', n_failed, 'rows', out);
END;
$function$;
REVOKE ALL ON FUNCTION social.import_posts(uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION social.import_posts(uuid, jsonb) TO authenticated;

-- ---------------------------------------------------------------- adapter check log
CREATE TABLE IF NOT EXISTS social.adapter_checks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  network text NOT NULL CHECK (network = ANY (ARRAY['meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest'])),
  mode text NOT NULL CHECK (mode IN ('sandbox', 'live')),
  ok boolean NOT NULL,
  items integer NOT NULL DEFAULT 0 CHECK (items BETWEEN 0 AND 100000),
  error text CHECK (length(error) <= 500),
  checked_at timestamptz NOT NULL DEFAULT now(),
  checked_by uuid
);
CREATE INDEX IF NOT EXISTS adapter_checks_tenant_idx ON social.adapter_checks (tenant_id, network, checked_at DESC);
ALTER TABLE social.adapter_checks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE social.adapter_checks FROM public, anon, authenticated;

-- The last 50 checks, newest first, and the latest per network
CREATE OR REPLACE FUNCTION social.adapter_checks_list(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT social.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'latest', coalesce((SELECT jsonb_object_agg(network, jsonb_build_object('mode', mode, 'ok', ok, 'items', items, 'error', error, 'checked_at', checked_at))
      FROM (SELECT DISTINCT ON (network) * FROM social.adapter_checks WHERE tenant_id = p_tenant ORDER BY network, checked_at DESC) l), '{}'::jsonb),
    'checks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'network', network, 'mode', mode, 'ok', ok, 'items', items,
        'error', error, 'checked_at', checked_at) ORDER BY checked_at DESC)
      FROM (SELECT * FROM social.adapter_checks WHERE tenant_id = p_tenant ORDER BY checked_at DESC LIMIT 50) c), '[]'::jsonb));
END;
$function$;
REVOKE ALL ON FUNCTION social.adapter_checks_list(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION social.adapter_checks_list(uuid) TO authenticated;

-- Owners and admins record a check. 'live' is only for a real call to the network that returned data.
CREATE OR REPLACE FUNCTION social.record_adapter_check(p_tenant uuid, p_network text, p_mode text, p_ok boolean, p_items integer, p_error text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM social.require_manager(p_tenant);
  IF p_network IS NULL OR p_network NOT IN ('meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest') THEN RAISE EXCEPTION 'Choose a network'; END IF;
  IF p_mode IS NULL OR p_mode NOT IN ('sandbox', 'live') THEN RAISE EXCEPTION 'Say whether this was a sandbox or a live check'; END IF;
  IF p_mode = 'live' AND (NOT coalesce(p_ok, false) OR coalesce(p_items, 0) < 1) THEN
    RAISE EXCEPTION 'A live check only counts when the network really returned something';
  END IF;
  DELETE FROM social.adapter_checks WHERE tenant_id = p_tenant AND checked_at < now() - interval '180 days';
  INSERT INTO social.adapter_checks (tenant_id, network, mode, ok, items, error, checked_by)
  VALUES (p_tenant, p_network, p_mode, coalesce(p_ok, false), least(greatest(coalesce(p_items, 0), 0), 100000),
    left(nullif(btrim(coalesce(p_error, '')), ''), 500), auth.uid());
  RETURN social.adapter_checks_list(p_tenant);
END;
$function$;
REVOKE ALL ON FUNCTION social.record_adapter_check(uuid, text, text, boolean, integer, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION social.record_adapter_check(uuid, text, text, boolean, integer, text) TO authenticated;
