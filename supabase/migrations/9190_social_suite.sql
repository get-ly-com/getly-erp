-- 9190 Social suite: more networks, follow-ups, automatic results, boosts, feeds, account groups.
--
-- 1. Bluesky, Mastodon, Telegram, Discord and Slack. They connect with a key or link the company makes
--    itself, so there is no developer app to get approved. The key is kept in Vault like other sign-ins.
-- 2. Follow-ups: extra texts sent as replies under a post once it is out (a thread, or a first comment).
-- 3. Results (likes, comments, shares, views) filled in by the sync, and boost rules: when a post
--    reaches a number, one extra comment goes under it.
-- 4. Feeds: new items on a blog or news feed become draft or scheduled posts.
-- 5. Account groups, and moving a post to another day from the calendar.
--
-- The app version that is live when this is applied only knows Meta, LinkedIn and X and treats anything
-- else as X. So the two claim functions now take the networks the caller can handle, and the default is
-- those three: an older app can never be handed another network's key.
--
-- Undo: supabase/rollback/9190_social_suite_down.sql

INSERT INTO sysadmin.function_backups (migration, fn, def)
SELECT '9190', f, pg_get_functiondef(f::regprocedure)
FROM unnest(ARRAY[
  'social.char_limit(text)', 'social.platform_name(text)', 'social.network_of(text)', 'social.save_account(uuid,uuid,jsonb)', 'social.best_times(uuid,text)',
  'social.post_fingerprint(uuid)', 'social.publish_kick()', 'planning.social_srv_due(text,integer)',
  'planning.social_srv_published(text,uuid,text,text)', 'planning.social_srv_sync_list(text,integer)']) f
WHERE NOT EXISTS (SELECT 1 FROM sysadmin.function_backups b WHERE b.migration = '9190' AND b.fn = f);

-- ---------------------------------------------------------------------------------- networks
ALTER TABLE social.accounts DROP CONSTRAINT IF EXISTS accounts_platform_check,
  ADD CONSTRAINT accounts_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest', 'bluesky', 'mastodon', 'telegram', 'discord', 'slack']));
ALTER TABLE social.post_targets DROP CONSTRAINT IF EXISTS post_targets_platform_check,
  ADD CONSTRAINT post_targets_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest', 'bluesky', 'mastodon', 'telegram', 'discord', 'slack']));
ALTER TABLE social.connections DROP CONSTRAINT IF EXISTS connections_platform_check,
  ADD CONSTRAINT connections_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest', 'bluesky', 'mastodon', 'telegram', 'discord', 'slack']));
ALTER TABLE social.connections DROP CONSTRAINT IF EXISTS connections_network_check,
  ADD CONSTRAINT connections_network_check CHECK (network = ANY (ARRAY['meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest', 'bluesky', 'mastodon', 'telegram', 'discord', 'slack']));

CREATE OR REPLACE FUNCTION social.char_limit(p_platform text)
RETURNS integer LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$
  SELECT CASE p_platform WHEN 'x' THEN 280 WHEN 'linkedin' THEN 3000 WHEN 'facebook' THEN 63206 WHEN 'instagram' THEN 2200
    WHEN 'tiktok' THEN 2200 WHEN 'youtube' THEN 5000 WHEN 'pinterest' THEN 500
    WHEN 'bluesky' THEN 300 WHEN 'mastodon' THEN 500 WHEN 'telegram' THEN 4096 WHEN 'discord' THEN 2000 WHEN 'slack' THEN 3000 END;
$$;

CREATE OR REPLACE FUNCTION social.platform_name(p_platform text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$
  SELECT CASE p_platform WHEN 'x' THEN 'X' WHEN 'linkedin' THEN 'LinkedIn' WHEN 'facebook' THEN 'Facebook'
    WHEN 'instagram' THEN 'Instagram' WHEN 'tiktok' THEN 'TikTok' WHEN 'youtube' THEN 'YouTube' WHEN 'pinterest' THEN 'Pinterest'
    WHEN 'bluesky' THEN 'Bluesky' WHEN 'mastodon' THEN 'Mastodon' WHEN 'telegram' THEN 'Telegram' WHEN 'discord' THEN 'Discord' WHEN 'slack' THEN 'Slack'
    ELSE p_platform END;
$$;

CREATE OR REPLACE FUNCTION social.network_of(p_platform text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT CASE p_platform WHEN 'facebook' THEN 'meta' WHEN 'instagram' THEN 'meta' WHEN 'linkedin' THEN 'linkedin' WHEN 'x' THEN 'x'
  WHEN 'tiktok' THEN 'tiktok' WHEN 'youtube' THEN 'google' WHEN 'pinterest' THEN 'pinterest'
  WHEN 'bluesky' THEN 'bluesky' WHEN 'mastodon' THEN 'mastodon' WHEN 'telegram' THEN 'telegram' WHEN 'discord' THEN 'discord' WHEN 'slack' THEN 'slack' END $$;

-- As before, for every platform we know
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
  IF p_platform IS NOT NULL AND social.network_of(p_platform) IS NULL THEN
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

-- The five that connect with a key or link instead of a sign-in page
CREATE OR REPLACE FUNCTION social.is_key_network(p_network text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT coalesce(p_network IN ('bluesky', 'mastodon', 'telegram', 'discord', 'slack'), false) $$;

CREATE OR REPLACE FUNCTION social.save_account(p_tenant uuid, p_account uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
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
    IF social.network_of(v_platform) IS NULL THEN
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
$$;

-- Asked by our server before it tries the key with the network
CREATE OR REPLACE FUNCTION social.key_connect_check(p_tenant uuid, p_network text)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM social.require_manager(p_tenant);
  PERFORM social.not_demo(p_tenant);
  IF NOT social.is_key_network(p_network) THEN RAISE EXCEPTION 'Choose Bluesky, Mastodon, Telegram, Discord or Slack'; END IF;
END;
$$;

-- Keeps one account with its key. Only our server may call it (p_key), after it has tried the key with the network:
-- a webhook is an address our server later calls, so it can't be taken from a browser.
-- p_replace: the account being reconnected. A Discord or Slack account may get a new webhook and keep its posts.
-- p_account: {external_id, handle, profile_url, tokens: {access_token, ...}, expires_at}
CREATE OR REPLACE FUNCTION social.key_connect(p_tenant uuid, p_network text, p_account jsonb, p_key text, p_replace uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_ext text := btrim(coalesce(p_account->>'external_id', ''));
  v_handle text := left(btrim(coalesce(nullif(p_account->>'handle', ''), v_ext)), 100);
  v_url text := nullif(btrim(coalesce(p_account->>'profile_url', '')), '');
  c social.connections;
  v_id uuid;
BEGIN
  PERFORM social.key_connect_check(p_tenant, p_network);
  PERFORM social.check_key(p_key);
  IF length(v_ext) NOT BETWEEN 1 AND 200 OR jsonb_typeof(p_account->'tokens') IS DISTINCT FROM 'object'
     OR coalesce(p_account->'tokens'->>'access_token', '') = '' OR length((p_account->'tokens')::text) > 8000 THEN
    RAISE EXCEPTION 'That account came back in a shape we didn''t expect';
  END IF;
  IF (p_network = 'discord' AND p_account->'tokens'->>'access_token' !~ '^https://discord\.com/api/webhooks/[0-9]{15,22}/[A-Za-z0-9_-]{50,100}$')
     OR (p_network = 'slack' AND p_account->'tokens'->>'access_token' !~ '^https://hooks\.slack\.com/services/T[A-Z0-9]{6,20}/B[A-Z0-9]{6,20}/[A-Za-z0-9]{16,40}$') THEN
    RAISE EXCEPTION 'That webhook link isn''t valid';
  END IF;
  IF v_url IS NOT NULL AND NOT social.is_web_link(v_url) THEN v_url := NULL; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('social.connect:' || p_tenant::text, 0));

  IF p_replace IS NOT NULL THEN
    SELECT * INTO c FROM social.connections WHERE tenant_id = p_tenant AND platform = p_network AND account_id = p_replace;
    IF NOT FOUND THEN RAISE EXCEPTION 'Account not found'; END IF;
    IF c.external_id <> v_ext THEN
      IF p_network NOT IN ('discord', 'slack') THEN RAISE EXCEPTION 'That key is for a different account. Connect it as a new one.'; END IF;
      IF EXISTS (SELECT 1 FROM social.connections WHERE tenant_id = p_tenant AND platform = p_network AND external_id = v_ext) THEN
        RAISE EXCEPTION 'That webhook is already on another account here';
      END IF;
      UPDATE social.connections SET external_id = v_ext WHERE account_id = p_replace;
    END IF;
  ELSE
    SELECT * INTO c FROM social.connections WHERE tenant_id = p_tenant AND platform = p_network AND external_id = v_ext;
  END IF;
  v_id := c.account_id;
  IF v_id IS NULL THEN
    SELECT a.id INTO v_id FROM social.accounts a WHERE a.tenant_id = p_tenant AND a.platform = p_network AND lower(a.handle) = lower(v_handle)
      AND NOT EXISTS (SELECT 1 FROM social.connections k WHERE k.account_id = a.id);
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO social.accounts (tenant_id, platform, handle, profile_url, created_by)
    VALUES (p_tenant, p_network, v_handle, v_url, auth.uid()) ON CONFLICT DO NOTHING RETURNING id INTO v_id;
    IF v_id IS NULL THEN -- the same name is already on another connection
      INSERT INTO social.accounts (tenant_id, platform, handle, profile_url, created_by)
      VALUES (p_tenant, p_network, left(v_handle, 90) || ' (' || right(v_ext, 6) || ')', v_url, auth.uid()) RETURNING id INTO v_id;
    END IF;
  ELSE
    UPDATE social.accounts SET is_active = true, profile_url = coalesce(profile_url, v_url) WHERE id = v_id;
  END IF;

  INSERT INTO social.connections (account_id, tenant_id, network, platform, external_id, token_secret_id, token_expires_at, status, last_error, connected_by, connected_at)
  VALUES (v_id, p_tenant, p_network, p_network, v_ext, planning.put_secret(c.token_secret_id, (p_account->'tokens')::text, 'social:' || p_network || ':tokens'),
    nullif(p_account->>'expires_at', '')::timestamptz, 'connected', NULL, auth.uid(), now())
  ON CONFLICT (account_id) DO UPDATE SET token_secret_id = EXCLUDED.token_secret_id, token_expires_at = EXCLUDED.token_expires_at,
    status = 'connected', last_error = NULL, connected_by = auth.uid(), connected_at = now();
  RETURN jsonb_build_object('account_id', v_id, 'platform', p_network, 'handle', (SELECT handle FROM social.accounts WHERE id = v_id));
END;
$$;

-- --------------------------------------------------------------------------- follow-ups, boosts
CREATE TABLE IF NOT EXISTS social.post_followups (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  post_id uuid NOT NULL REFERENCES social.posts(id) ON DELETE CASCADE,
  position smallint NOT NULL CHECK (position BETWEEN 1 AND 10),
  body text NOT NULL CHECK (char_length(btrim(body)) BETWEEN 1 AND 2000),
  delay_minutes int NOT NULL DEFAULT 0 CHECK (delay_minutes BETWEEN 0 AND 10080), -- after the one before it
  UNIQUE (post_id, position)
);
CREATE INDEX IF NOT EXISTS post_followups_tenant ON social.post_followups (tenant_id);

CREATE TABLE IF NOT EXISTS social.boost_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 100),
  account_id uuid REFERENCES social.accounts(id) ON DELETE CASCADE, -- null: every account
  metric text NOT NULL CHECK (metric IN ('likes', 'comments', 'shares')),
  at_least int NOT NULL CHECK (at_least BETWEEN 1 AND 1000000),
  body text NOT NULL CHECK (char_length(btrim(body)) BETWEEN 1 AND 2000),
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS boost_rules_tenant ON social.boost_rules (tenant_id);
CREATE INDEX IF NOT EXISTS boost_rules_account ON social.boost_rules (account_id);
CREATE INDEX IF NOT EXISTS boost_rules_created_by ON social.boost_rules (created_by);

-- One line per text to send under one posted target
CREATE TABLE IF NOT EXISTS social.followup_sends (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  target_id uuid NOT NULL REFERENCES social.post_targets(id) ON DELETE CASCADE,
  rule_id uuid REFERENCES social.boost_rules(id) ON DELETE SET NULL,
  position smallint NOT NULL, -- 1 to 10 for follow-ups; boosts are 100
  body text NOT NULL,
  delay_minutes int NOT NULL DEFAULT 0,
  due_at timestamptz,         -- null until the one before it is out
  status text NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting', 'sending', 'sent', 'failed', 'stopped')),
  attempts int NOT NULL DEFAULT 0,
  started_at timestamptz,
  sent_at timestamptz,
  external_id text CHECK (length(external_id) <= 300),
  error text CHECK (length(error) <= 500)
);
CREATE UNIQUE INDEX IF NOT EXISTS followup_sends_step ON social.followup_sends (target_id, position) WHERE position <= 10;
CREATE UNIQUE INDEX IF NOT EXISTS followup_sends_rule ON social.followup_sends (target_id, rule_id) WHERE rule_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS followup_sends_due ON social.followup_sends (due_at) WHERE status = 'waiting';
CREATE INDEX IF NOT EXISTS followup_sends_tenant ON social.followup_sends (tenant_id);
CREATE INDEX IF NOT EXISTS followup_sends_rule_fk ON social.followup_sends (rule_id);

ALTER TABLE social.post_followups ENABLE ROW LEVEL SECURITY;
ALTER TABLE social.boost_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE social.followup_sends ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON social.post_followups, social.boost_rules, social.followup_sends FROM PUBLIC, anon, authenticated;

-- Approval covers the follow-ups too
CREATE OR REPLACE FUNCTION social.post_fingerprint(p_post uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT md5(concat_ws('|', p.link_url, p.scheduled_at::text, p.image_path,
    (SELECT string_agg(t.account_id::text || ':' || t.body, '|' ORDER BY t.account_id) FROM social.post_targets t WHERE t.post_id = p.id),
    (SELECT string_agg(f.position || ':' || f.delay_minutes || ':' || f.body, '|' ORDER BY f.position) FROM social.post_followups f WHERE f.post_id = p.id)))
  FROM social.posts p WHERE p.id = p_post;
$$;

-- Networks where a reply or comment can go under our own post (Discord and Slack get a new message)
CREATE OR REPLACE FUNCTION social.takes_followups(p_platform text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT p_platform NOT IN ('tiktok', 'pinterest') $$;

-- p_items: [{"body": "...", "delay_minutes": 0}, ...] in order. Replaces what was there.
CREATE OR REPLACE FUNCTION social.save_followups(p_tenant uuid, p_post uuid, p_items jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_role text := social.require_editor(p_tenant);
  p social.posts;
  x jsonb; i int := 0; v_body text; v_delay int; v_before text; v_reset boolean := false; r record;
BEGIN
  SELECT * INTO p FROM social.posts WHERE id = p_post AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Post not found'; END IF;
  IF p.status = 'posted' OR EXISTS (SELECT 1 FROM social.post_targets WHERE post_id = p_post AND (posted_at IS NOT NULL OR publish_status = 'publishing')) THEN
    RAISE EXCEPTION 'This post is already going out, so its follow-ups can''t change';
  END IF;
  IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) > 10 THEN RAISE EXCEPTION 'A post can have up to 10 follow-ups'; END IF;
  v_before := social.post_fingerprint(p_post);
  DELETE FROM social.post_followups WHERE post_id = p_post;
  FOR x IN SELECT value FROM jsonb_array_elements(p_items) LOOP
    i := i + 1;
    v_body := btrim(coalesce(x->>'body', ''));
    IF v_body = '' THEN RAISE EXCEPTION 'Follow-up % is empty', i; END IF;
    IF coalesce(x->>'delay_minutes', '0') !~ '^[0-9]{1,5}$' OR coalesce(x->>'delay_minutes', '0')::int > 10080 THEN
      RAISE EXCEPTION 'A follow-up can wait up to 7 days';
    END IF;
    v_delay := coalesce(x->>'delay_minutes', '0')::int;
    FOR r IN SELECT DISTINCT platform FROM social.post_targets WHERE post_id = p_post AND social.takes_followups(platform) LOOP
      IF char_length(v_body) > social.char_limit(r.platform) THEN
        RAISE EXCEPTION 'Follow-up % is % characters. % allows %.', i, char_length(v_body), social.platform_name(r.platform), social.char_limit(r.platform);
      END IF;
    END LOOP;
    INSERT INTO social.post_followups (tenant_id, post_id, position, body, delay_minutes) VALUES (p_tenant, p_post, i, v_body, v_delay);
  END LOOP;
  IF social.needs_approval(p_tenant) AND v_role NOT IN ('owner', 'admin') AND p.status IN ('approved', 'scheduled')
     AND v_before IS DISTINCT FROM social.post_fingerprint(p_post) THEN
    UPDATE social.posts SET status = 'draft', approved_by = NULL, approved_at = NULL, updated_at = now() WHERE id = p_post;
    v_reset := true;
  END IF;
  RETURN jsonb_build_object('saved', i, 'approval_reset', v_reset);
END;
$$;

CREATE OR REPLACE FUNCTION social.followups_of(p_tenant uuid, p_post uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT social.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('body', f.body, 'delay_minutes', f.delay_minutes) ORDER BY f.position)
      FROM social.post_followups f WHERE f.post_id = p_post AND f.tenant_id = p_tenant), '[]'::jsonb),
    'sends', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'target_id', s.target_id, 'platform', t.platform, 'handle', a.handle,
        'position', s.position, 'boost', s.position > 10, 'body', s.body, 'status', s.status, 'due_at', s.due_at, 'sent_at', s.sent_at, 'error', s.error) ORDER BY a.handle, s.position)
      FROM social.followup_sends s JOIN social.post_targets t ON t.id = s.target_id JOIN social.accounts a ON a.id = t.account_id
      WHERE t.post_id = p_post AND s.tenant_id = p_tenant), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION social.retry_followup(p_tenant uuid, p_send uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM social.require_editor(p_tenant);
  UPDATE social.followup_sends SET status = 'waiting', attempts = 0, error = NULL, due_at = now()
   WHERE id = p_send AND tenant_id = p_tenant AND status = 'failed';
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- Someone looked on the network and it did go out: carry on with the next one
CREATE OR REPLACE FUNCTION social.followup_went_out(p_tenant uuid, p_send uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s social.followup_sends;
BEGIN
  PERFORM social.require_editor(p_tenant);
  UPDATE social.followup_sends SET status = 'sent', sent_at = now(), error = NULL
   WHERE id = p_send AND tenant_id = p_tenant AND status = 'failed' RETURNING * INTO s;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM social.next_followup(s.target_id, s.position);
END;
$$;

-- The one after this may go once its own wait is over
CREATE OR REPLACE FUNCTION social.next_followup(p_target uuid, p_position integer)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $$
  UPDATE social.followup_sends SET due_at = now() + make_interval(mins => delay_minutes)
   WHERE target_id = p_target AND p_position < 10 AND position = p_position + 1 AND status = 'waiting' AND due_at IS NULL;
$$;

-- Stops one that hasn't gone out. The ones after it in a thread stop too, because they go under it.
CREATE OR REPLACE FUNCTION social.stop_followup(p_tenant uuid, p_send uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s social.followup_sends;
BEGIN
  PERFORM social.require_editor(p_tenant);
  SELECT * INTO s FROM social.followup_sends WHERE id = p_send AND tenant_id = p_tenant AND status IN ('waiting', 'failed') FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'It has already gone out'; END IF;
  UPDATE social.followup_sends SET status = 'stopped', due_at = NULL
   WHERE id = s.id OR (s.position <= 10 AND target_id = s.target_id AND position BETWEEN s.position + 1 AND 10 AND status = 'waiting');
END;
$$;

-- How automatic posting went for each account on a post
CREATE OR REPLACE FUNCTION social.publish_state(p_tenant uuid, p_post uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT social.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('target_id', t.id, 'status', t.publish_status, 'error', t.publish_error,
      'gave_up', t.publish_status = 'failed' AND t.publish_attempts >= 3))
    FROM social.post_targets t WHERE t.post_id = p_post AND t.tenant_id = p_tenant AND t.publish_status IS NOT NULL), '[]'::jsonb);
END;
$$;

-- Copies and repeats of a post keep its follow-ups
CREATE OR REPLACE FUNCTION social.copy_followups()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  INSERT INTO social.post_followups (tenant_id, post_id, position, body, delay_minutes)
  SELECT NEW.tenant_id, NEW.id, f.position, f.body, f.delay_minutes FROM social.post_followups f
   WHERE f.post_id = NEW.copied_from AND f.tenant_id = NEW.tenant_id;
  RETURN NULL;
END;
$$;
DROP TRIGGER IF EXISTS copy_followups ON social.posts;
CREATE TRIGGER copy_followups AFTER INSERT ON social.posts FOR EACH ROW WHEN (NEW.copied_from IS NOT NULL) EXECUTE FUNCTION social.copy_followups();

-- ---------------------------------------------------------------------- server key: publishing
DROP FUNCTION IF EXISTS planning.social_srv_due(text, integer);
CREATE OR REPLACE FUNCTION planning.social_srv_due(p_key text, p_limit integer DEFAULT 20, p_networks text[] DEFAULT ARRAY['meta', 'linkedin', 'x'])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r RECORD; out JSONB := '[]'::jsonb; app JSONB;
BEGIN
  PERFORM social.check_key(p_key);
  -- Anything stuck "publishing" for 15 minutes may or may not have gone out: never retry blindly
  UPDATE social.post_targets SET publish_status = 'failed', publish_attempts = 3,
    publish_error = 'We lost track of this one while it was posting. Check the network before trying again.'
   WHERE publish_status = 'publishing' AND publish_started_at < now() - interval '15 minutes';
  FOR r IN
    SELECT t.id AS target, t.tenant_id, t.account_id, t.platform, coalesce(nullif(t.body, ''), p.title) AS body, p.link_url, p.image_path,
           p.title, c.network, c.external_id, c.token_expires_at
      FROM social.post_targets t
      JOIN social.posts p ON p.id = t.post_id
      JOIN social.accounts a ON a.id = t.account_id AND a.is_active
      JOIN social.connections c ON c.account_id = t.account_id AND c.status = 'connected' AND c.network = ANY (p_networks)
     WHERE p.status = 'scheduled' AND p.scheduled_at <= now() AND t.posted_at IS NULL
       AND t.publish_status IS DISTINCT FROM 'publishing' AND t.publish_status IS DISTINCT FROM 'published'
       AND t.publish_attempts < 3 AND (t.publish_next_at IS NULL OR t.publish_next_at <= now())
       AND NOT coalesce(demo.is_demo_tenant(t.tenant_id), false)
     ORDER BY t.publish_attempts, p.scheduled_at -- so one slow account can't hold the others up
     LIMIT least(greatest(coalesce(p_limit, 20), 1), 50)
     FOR UPDATE OF t SKIP LOCKED
  LOOP
    UPDATE social.post_targets SET publish_status = 'publishing', publish_started_at = now() WHERE id = r.target;
    app := social.app_for(r.tenant_id, r.network);
    out := out || jsonb_build_object('target', r.target, 'tenant', r.tenant_id, 'account', r.account_id, 'network', r.network,
      'platform', r.platform, 'external_id', r.external_id, 'tokens', social.tokens_of(r.account_id), 'expires_at', r.token_expires_at,
      'client_id', app->>'client_id', 'client_secret', app->>'client_secret',
      'body', r.body, 'link_url', r.link_url, 'image_url', social.public_image_url(r.image_path), 'title', r.title);
  END LOOP;
  RETURN out;
END;
$$;

CREATE OR REPLACE FUNCTION planning.social_srv_published(p_key text, p_target uuid, p_external_id text, p_url text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE t social.post_targets;
BEGIN
  PERFORM social.check_key(p_key);
  UPDATE social.post_targets SET publish_status = 'published', publish_error = NULL, external_post_id = left(p_external_id, 300),
    posted_at = now()::timestamp, post_url = CASE WHEN social.is_web_link(p_url) THEN p_url END
   WHERE id = p_target AND publish_status = 'publishing' RETURNING * INTO t;
  IF t.id IS NULL THEN RETURN; END IF;
  IF social.takes_followups(t.platform) THEN
    INSERT INTO social.followup_sends (tenant_id, target_id, position, body, delay_minutes, due_at)
    SELECT t.tenant_id, t.id, f.position, f.body, f.delay_minutes,
           CASE WHEN f.position = 1 THEN now() + make_interval(mins => f.delay_minutes) END
      FROM social.post_followups f WHERE f.post_id = t.post_id
    ON CONFLICT DO NOTHING;
  END IF;
  PERFORM social.refresh_posted(t.post_id);
END;
$$;

-- The next text to send under each posted target. parent_id is the one before it, root_id the post itself.
CREATE OR REPLACE FUNCTION planning.social_srv_followups_due(p_key text, p_limit integer DEFAULT 20)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r RECORD; out JSONB := '[]'::jsonb; app JSONB;
BEGIN
  PERFORM social.check_key(p_key);
  UPDATE social.followup_sends SET status = 'failed', attempts = 3,
    error = 'We lost track of this one while it was being sent. Check the network before trying again.'
   WHERE status = 'sending' AND started_at < now() - interval '15 minutes';
  FOR r IN
    SELECT s.id AS send, s.tenant_id, s.body, s.position, t.id AS target, t.account_id, t.platform, t.external_post_id AS root_id,
           CASE WHEN s.position > 10 THEN t.external_post_id ELSE coalesce((SELECT b.external_id FROM social.followup_sends b
             WHERE b.target_id = s.target_id AND b.position < s.position AND b.status = 'sent' AND b.external_id IS NOT NULL ORDER BY b.position DESC LIMIT 1), t.external_post_id) END AS parent_id,
           c.network, c.external_id, c.token_expires_at
      FROM social.followup_sends s
      JOIN social.post_targets t ON t.id = s.target_id AND t.external_post_id IS NOT NULL AND t.posted_at IS NOT NULL
      JOIN social.accounts a ON a.id = t.account_id AND a.is_active
      JOIN social.connections c ON c.account_id = t.account_id AND c.status = 'connected'
     WHERE s.status = 'waiting' AND s.due_at <= now() AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false)
     ORDER BY s.attempts, s.due_at
     LIMIT least(greatest(coalesce(p_limit, 20), 1), 50)
     FOR UPDATE OF s SKIP LOCKED
  LOOP
    UPDATE social.followup_sends SET status = 'sending', started_at = now() WHERE id = r.send;
    app := social.app_for(r.tenant_id, r.network);
    out := out || jsonb_build_object('send', r.send, 'tenant', r.tenant_id, 'account', r.account_id, 'network', r.network, 'platform', r.platform,
      'external_id', r.external_id, 'tokens', social.tokens_of(r.account_id), 'expires_at', r.token_expires_at,
      'client_id', app->>'client_id', 'client_secret', app->>'client_secret', 'body', r.body, 'root_id', r.root_id, 'parent_id', r.parent_id);
  END LOOP;
  RETURN out;
END;
$$;

CREATE OR REPLACE FUNCTION planning.social_srv_followup_done(p_key text, p_send uuid, p_ok boolean, p_external_id text, p_error text, p_retry boolean DEFAULT false, p_reconnect boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s social.followup_sends;
BEGIN
  PERFORM social.check_key(p_key);
  SELECT * INTO s FROM social.followup_sends WHERE id = p_send AND status = 'sending' FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;
  IF p_ok THEN
    UPDATE social.followup_sends SET status = 'sent', sent_at = now(), external_id = left(p_external_id, 300), error = NULL WHERE id = s.id;
    PERFORM social.next_followup(s.target_id, s.position);
  ELSIF p_reconnect THEN -- waits for the account to be connected again
    UPDATE social.connections SET status = 'reconnect', last_error = left(p_error, 500)
     WHERE account_id = (SELECT account_id FROM social.post_targets WHERE id = s.target_id) AND status = 'connected';
    UPDATE social.followup_sends SET status = 'waiting', error = left(p_error, 500), due_at = now() WHERE id = s.id;
  ELSIF p_retry AND s.attempts < 2 THEN
    UPDATE social.followup_sends SET status = 'waiting', attempts = s.attempts + 1, error = left(p_error, 500),
      due_at = now() + make_interval(mins => 5 * (s.attempts + 1)) WHERE id = s.id;
  ELSE
    UPDATE social.followup_sends SET status = 'failed', attempts = 3, error = left(coalesce(p_error, 'The network said no'), 500) WHERE id = s.id;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION social.publish_kick()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM social.post_targets t JOIN social.posts p ON p.id = t.post_id
      JOIN social.connections c ON c.account_id = t.account_id AND c.status = 'connected'
     WHERE p.status = 'scheduled' AND p.scheduled_at <= now() AND t.posted_at IS NULL
       AND t.publish_status IS DISTINCT FROM 'publishing' AND t.publish_status IS DISTINCT FROM 'published'
       AND t.publish_attempts < 3 AND (t.publish_next_at IS NULL OR t.publish_next_at <= now())
       AND NOT coalesce(demo.is_demo_tenant(t.tenant_id), false))
    AND NOT EXISTS (
    SELECT 1 FROM social.followup_sends s JOIN social.post_targets t ON t.id = s.target_id AND t.posted_at IS NOT NULL
      JOIN social.connections c ON c.account_id = t.account_id AND c.status = 'connected'
     WHERE s.status = 'waiting' AND s.due_at <= now() AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false)) THEN
    RETURN false;
  END IF;
  RETURN social.wake('/api/social/publish');
END;
$$;

-- ----------------------------------------------------------------- server key: comments, results
DROP FUNCTION IF EXISTS planning.social_srv_sync_list(text, integer);
CREATE OR REPLACE FUNCTION planning.social_srv_sync_list(p_key text, p_limit integer DEFAULT 25, p_networks text[] DEFAULT ARRAY['meta', 'linkedin', 'x'])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r RECORD; out JSONB := '[]'::jsonb; app JSONB;
BEGIN
  PERFORM social.check_key(p_key);
  FOR r IN
    SELECT c.* FROM social.connections c JOIN social.accounts a ON a.id = c.account_id AND a.is_active
     WHERE c.status = 'connected' AND c.network = ANY (p_networks) AND (c.last_sync_at IS NULL OR c.last_sync_at < now() - interval '10 minutes')
       AND NOT coalesce(demo.is_demo_tenant(c.tenant_id), false)
     ORDER BY c.last_sync_at NULLS FIRST
     LIMIT least(greatest(coalesce(p_limit, 25), 1), 100)
     FOR UPDATE OF c SKIP LOCKED
  LOOP
    UPDATE social.connections SET last_sync_at = now() WHERE account_id = r.account_id;
    app := social.app_for(r.tenant_id, r.network);
    out := out || jsonb_build_object('account', r.account_id, 'tenant', r.tenant_id, 'network', r.network, 'platform', r.platform,
      'external_id', r.external_id, 'tokens', social.tokens_of(r.account_id), 'expires_at', r.token_expires_at,
      'client_id', app->>'client_id', 'client_secret', app->>'client_secret', 'since', r.last_sync_ok_at,
      'posts', coalesce((SELECT jsonb_agg(jsonb_build_object('post_id', t.post_id, 'external_post_id', t.external_post_id, 'url', t.post_url))
        FROM (SELECT * FROM social.post_targets WHERE account_id = r.account_id AND external_post_id IS NOT NULL
               AND posted_at > now() - interval '30 days' ORDER BY posted_at DESC LIMIT 25) t), '[]'::jsonb));
  END LOOP;
  RETURN out;
END;
$$;

-- p_items: [{external_post_id, likes, comments, shares, views}]. A number the network doesn't give stays as it was.
CREATE OR REPLACE FUNCTION planning.social_srv_stats(p_key text, p_account uuid, p_items jsonb)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE x jsonb; t social.post_targets; n int := 0;
BEGIN
  PERFORM social.check_key(p_key);
  FOR x IN SELECT value FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_items) = 'array' THEN p_items ELSE '[]'::jsonb END) LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM unnest(ARRAY['likes', 'comments', 'shares', 'views']) k WHERE x->>k IS NOT NULL AND x->>k !~ '^[0-9]{1,9}$');
    CONTINUE WHEN coalesce(x->>'likes', x->>'comments', x->>'shares', x->>'views') IS NULL;
    UPDATE social.post_targets SET likes = coalesce((x->>'likes')::int, likes), comments = coalesce((x->>'comments')::int, comments),
      shares = coalesce((x->>'shares')::int, shares), views = coalesce((x->>'views')::int, views), stats_at = now()
     WHERE account_id = p_account AND external_post_id = x->>'external_post_id' AND posted_at IS NOT NULL RETURNING * INTO t;
    CONTINUE WHEN NOT FOUND;
    n := n + 1;
    -- A post that reached a rule's number gets that rule's text once
    IF social.takes_followups(t.platform) THEN
      INSERT INTO social.followup_sends (tenant_id, target_id, rule_id, position, body, due_at)
      SELECT t.tenant_id, t.id, b.id, 100, b.body, now() FROM social.boost_rules b
       WHERE b.tenant_id = t.tenant_id AND b.is_active AND (b.account_id IS NULL OR b.account_id = t.account_id)
         AND t.posted_at >= (b.created_at AT TIME ZONE 'UTC') -- never old posts from before the rule
         AND char_length(b.body) <= social.char_limit(t.platform)
         AND coalesce(CASE b.metric WHEN 'likes' THEN t.likes WHEN 'comments' THEN t.comments ELSE t.shares END, 0) >= b.at_least
      ON CONFLICT DO NOTHING;
    END IF;
  END LOOP;
  RETURN n;
END;
$$;

-- -------------------------------------------------------------------- groups, feeds, calendar move
CREATE TABLE IF NOT EXISTS social.account_groups (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 60),
  account_ids uuid[] NOT NULL CHECK (cardinality(account_ids) BETWEEN 1 AND 10)
);
CREATE UNIQUE INDEX IF NOT EXISTS account_groups_name ON social.account_groups (tenant_id, lower(name));

CREATE TABLE IF NOT EXISTS social.feeds (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 100),
  url text NOT NULL CHECK (length(url) <= 500 AND url ~* '^https://'),
  account_ids uuid[] NOT NULL CHECK (cardinality(account_ids) BETWEEN 1 AND 10),
  template text NOT NULL DEFAULT '{title}' CHECK (char_length(btrim(template)) BETWEEN 1 AND 500),
  mode text NOT NULL DEFAULT 'draft' CHECK (mode IN ('draft', 'schedule')),
  is_active boolean NOT NULL DEFAULT true,
  started boolean NOT NULL DEFAULT false, -- the first look only notes what is already there
  last_checked_at timestamptz,
  last_error text CHECK (length(last_error) <= 300),
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, url)
);
CREATE INDEX IF NOT EXISTS feeds_created_by ON social.feeds (created_by);
CREATE TABLE IF NOT EXISTS social.feed_items (
  feed_id uuid NOT NULL REFERENCES social.feeds(id) ON DELETE CASCADE,
  guid_hash text NOT NULL,
  post_id uuid REFERENCES social.posts(id) ON DELETE SET NULL,
  seen_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (feed_id, guid_hash)
);
CREATE INDEX IF NOT EXISTS feed_items_post ON social.feed_items (post_id);
ALTER TABLE social.account_groups ENABLE ROW LEVEL SECURITY;
ALTER TABLE social.feeds ENABLE ROW LEVEL SECURITY;
ALTER TABLE social.feed_items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON social.account_groups, social.feeds, social.feed_items FROM PUBLIC, anon, authenticated;

-- The company's accounts out of a list of ids, each once; refuses any that aren't its own
CREATE OR REPLACE FUNCTION social.own_accounts(p_tenant uuid, p_ids jsonb)
RETURNS uuid[] LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v uuid[]; n int;
BEGIN
  IF jsonb_typeof(p_ids) IS DISTINCT FROM 'array' OR jsonb_array_length(p_ids) NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'Choose 1 to 10 accounts'; END IF;
  SELECT count(DISTINCT value) INTO n FROM jsonb_array_elements_text(p_ids);
  SELECT array_agg(a.id ORDER BY a.id) INTO v FROM social.accounts a
   WHERE a.tenant_id = p_tenant AND a.id::text IN (SELECT value FROM jsonb_array_elements_text(p_ids));
  IF coalesce(cardinality(v), 0) <> n THEN RAISE EXCEPTION 'Account not found'; END IF;
  RETURN v;
END;
$$;

CREATE OR REPLACE FUNCTION social.automation(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_role text := social.role_in(p_tenant);
BEGIN
  IF v_role IS NULL OR NOT social.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object('can_edit', v_role <> 'viewer', 'can_manage', v_role IN ('owner', 'admin'),
    'groups', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'account_ids', g.account_ids) ORDER BY lower(g.name))
      FROM social.account_groups g WHERE g.tenant_id = p_tenant), '[]'::jsonb),
    'rules', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'account_id', b.account_id, 'metric', b.metric, 'at_least', b.at_least,
        'body', b.body, 'is_active', b.is_active, 'sent', (SELECT count(*) FROM social.followup_sends s WHERE s.rule_id = b.id AND s.status = 'sent')) ORDER BY b.created_at)
      FROM social.boost_rules b WHERE b.tenant_id = p_tenant), '[]'::jsonb),
    'feeds', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'name', f.name, 'url', f.url, 'account_ids', f.account_ids, 'template', f.template, 'mode', f.mode,
        'is_active', f.is_active, 'last_checked_at', f.last_checked_at, 'last_error', f.last_error,
        'made', (SELECT count(*) FROM social.feed_items i WHERE i.feed_id = f.id AND i.post_id IS NOT NULL)) ORDER BY f.created_at)
      FROM social.feeds f WHERE f.tenant_id = p_tenant), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION social.save_group(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_name text := btrim(coalesce(p_data->>'name', '')); v uuid[]; v_id uuid;
BEGIN
  PERFORM social.require_editor(p_tenant);
  IF char_length(v_name) NOT BETWEEN 1 AND 60 THEN RAISE EXCEPTION 'Give the group a name, up to 60 characters'; END IF;
  v := social.own_accounts(p_tenant, p_data->'account_ids');
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM social.account_groups WHERE tenant_id = p_tenant) >= 50 THEN RAISE EXCEPTION 'You can have up to 50 groups'; END IF;
    INSERT INTO social.account_groups (tenant_id, name, account_ids) VALUES (p_tenant, v_name, v) RETURNING id INTO v_id;
  ELSE
    UPDATE social.account_groups SET name = v_name, account_ids = v WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'A group already has that name';
END;
$$;

-- Boosts and feeds put words out without anyone looking again, so only owners and admins set them up
CREATE OR REPLACE FUNCTION social.save_rule(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_name text := btrim(coalesce(p_data->>'name', '')); v_body text := btrim(coalesce(p_data->>'body', ''));
  v_account uuid := social.uuid_or_null(p_data->>'account_id'); v_id uuid; v_platform text;
BEGIN
  PERFORM social.require_manager(p_tenant);
  IF char_length(v_name) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Give the rule a name, up to 100 characters'; END IF;
  IF char_length(v_body) NOT BETWEEN 1 AND 2000 THEN RAISE EXCEPTION 'Write the comment to add, up to 2000 characters'; END IF;
  IF coalesce(p_data->>'metric', '') NOT IN ('likes', 'comments', 'shares') THEN RAISE EXCEPTION 'Choose likes, comments or shares'; END IF;
  IF coalesce(p_data->>'at_least', '') !~ '^[1-9][0-9]{0,5}$' THEN RAISE EXCEPTION 'Enter a number from 1 to 999,999'; END IF;
  IF v_account IS NOT NULL THEN
    SELECT platform INTO v_platform FROM social.accounts WHERE id = v_account AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Account not found'; END IF;
    IF char_length(v_body) > social.char_limit(v_platform) THEN RAISE EXCEPTION '% allows % characters', social.platform_name(v_platform), social.char_limit(v_platform); END IF;
  END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM social.boost_rules WHERE tenant_id = p_tenant) >= 20 THEN RAISE EXCEPTION 'You can have up to 20 rules'; END IF;
    INSERT INTO social.boost_rules (tenant_id, name, account_id, metric, at_least, body, is_active, created_by)
    VALUES (p_tenant, v_name, v_account, p_data->>'metric', (p_data->>'at_least')::int, v_body, coalesce((p_data->>'is_active')::boolean, true), auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE social.boost_rules SET name = v_name, account_id = v_account, metric = p_data->>'metric', at_least = (p_data->>'at_least')::int, body = v_body,
      is_active = coalesce((p_data->>'is_active')::boolean, is_active) WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    -- Switched off: comments still waiting from it don't go out
    DELETE FROM social.followup_sends s USING social.boost_rules b WHERE b.id = v_id AND NOT b.is_active AND s.rule_id = b.id AND s.status = 'waiting';
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION social.save_feed(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_name text := btrim(coalesce(p_data->>'name', '')); v_url text := btrim(coalesce(p_data->>'url', ''));
  v_template text := btrim(coalesce(nullif(btrim(p_data->>'template'), ''), '{title}')); v_mode text := coalesce(p_data->>'mode', 'draft'); v uuid[]; v_id uuid;
BEGIN
  PERFORM social.require_manager(p_tenant);
  PERFORM social.not_demo(p_tenant);
  IF char_length(v_name) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Give the feed a name, up to 100 characters'; END IF;
  IF NOT social.is_web_link(v_url) OR v_url !~* '^https://' THEN RAISE EXCEPTION 'Enter the feed address starting with https://'; END IF;
  IF char_length(v_template) > 500 THEN RAISE EXCEPTION 'The text can be up to 500 characters'; END IF;
  IF v_mode NOT IN ('draft', 'schedule') THEN RAISE EXCEPTION 'Choose drafts or schedule'; END IF;
  v := social.own_accounts(p_tenant, p_data->'account_ids');
  IF EXISTS (SELECT 1 FROM social.accounts WHERE id = ANY (v) AND platform IN ('instagram', 'pinterest', 'tiktok', 'youtube')) THEN
    RAISE EXCEPTION 'Instagram, Pinterest, TikTok and YouTube need a picture or video, so a feed can''t post there';
  END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM social.feeds WHERE tenant_id = p_tenant) >= 10 THEN RAISE EXCEPTION 'You can have up to 10 feeds'; END IF;
    INSERT INTO social.feeds (tenant_id, name, url, account_ids, template, mode, is_active, created_by)
    VALUES (p_tenant, v_name, v_url, v, v_template, v_mode, coalesce((p_data->>'is_active')::boolean, true), auth.uid()) RETURNING id INTO v_id;
  ELSE
    -- A new address, or a feed switched back on, starts again by noting what is there, so old items don't pour out
    UPDATE social.feeds SET name = v_name, account_ids = v, template = v_template, mode = v_mode,
      started = started AND url = v_url AND (is_active OR NOT coalesce((p_data->>'is_active')::boolean, is_active)),
      url = v_url, is_active = coalesce((p_data->>'is_active')::boolean, is_active), last_error = NULL,
      last_checked_at = CASE WHEN url = v_url THEN last_checked_at END
     WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'That feed is already listed';
END;
$$;

CREATE OR REPLACE FUNCTION social.delete_automation(p_tenant uuid, p_kind text, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF p_kind = 'group' THEN
    PERFORM social.require_editor(p_tenant);
    DELETE FROM social.account_groups WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'rule' THEN
    PERFORM social.require_manager(p_tenant);
    DELETE FROM social.followup_sends WHERE rule_id = p_id AND tenant_id = p_tenant AND status = 'waiting';
    DELETE FROM social.boost_rules WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'feed' THEN
    PERFORM social.require_manager(p_tenant);
    DELETE FROM social.feeds WHERE id = p_id AND tenant_id = p_tenant;
  ELSE RAISE EXCEPTION 'Not found'; END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- The first weekly time still free, for work the server does itself (queue_next_slot asks who is signed in)
CREATE OR REPLACE FUNCTION social.next_free_time(p_tenant uuid)
RETURNS timestamptz LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  WITH z AS (SELECT coalesce((SELECT s.timezone FROM social.settings s WHERE s.tenant_id = p_tenant AND s.timezone IN (SELECT name FROM pg_catalog.pg_timezone_names)), 'UTC') AS tz),
  slots AS (SELECT (d.day + q.at_time) AT TIME ZONE z.tz AS at FROM z
    CROSS JOIN LATERAL generate_series((now() AT TIME ZONE z.tz)::date, (now() AT TIME ZONE z.tz)::date + 55, interval '1 day') AS d(day)
    JOIN social.queue_slots q ON q.tenant_id = p_tenant AND q.weekday = extract(dow FROM d.day)::int)
  SELECT min(at) FROM slots WHERE at > now() AND NOT EXISTS (
    SELECT 1 FROM social.posts p WHERE p.tenant_id = p_tenant AND p.scheduled_at >= slots.at AND p.scheduled_at < slots.at + interval '1 minute');
$$;

CREATE OR REPLACE FUNCTION planning.social_srv_feeds_due(p_key text, p_limit integer DEFAULT 10)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r record; out jsonb := '[]'::jsonb;
BEGIN
  PERFORM social.check_key(p_key);
  FOR r IN SELECT f.id, f.url FROM social.feeds f
     WHERE f.is_active AND (f.last_checked_at IS NULL OR f.last_checked_at < now() - interval '25 minutes') AND NOT coalesce(demo.is_demo_tenant(f.tenant_id), false)
     ORDER BY f.last_checked_at NULLS FIRST LIMIT least(greatest(coalesce(p_limit, 10), 1), 50) FOR UPDATE SKIP LOCKED LOOP
    UPDATE social.feeds SET last_checked_at = now() WHERE id = r.id;
    out := out || jsonb_build_object('feed', r.id, 'url', r.url);
  END LOOP;
  RETURN out;
END;
$$;

-- p_items: [{guid, title, link}], newest first. Makes up to 3 posts a check, oldest first; the rest wait for the next one.
CREATE OR REPLACE FUNCTION planning.social_srv_feed_items(p_key text, p_feed uuid, p_items jsonb, p_error text DEFAULT NULL, p_url text DEFAULT NULL)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  f social.feeds; r record; v_hash text; v_title text; v_link text; v_post uuid; v_when timestamptz; v_ready boolean; n int := 0; v_first boolean;
BEGIN
  PERFORM social.check_key(p_key);
  SELECT * INTO f FROM social.feeds WHERE id = p_feed AND is_active FOR UPDATE;
  IF NOT FOUND OR (p_url IS NOT NULL AND f.url <> p_url) THEN RETURN 0; END IF; -- the address changed while the old one was being read
  IF p_error IS NOT NULL THEN UPDATE social.feeds SET last_error = left(p_error, 300) WHERE id = f.id; RETURN 0; END IF;
  v_first := NOT f.started;
  UPDATE social.feeds SET last_error = NULL, started = true WHERE id = f.id;
  FOR r IN SELECT value AS item FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_items) = 'array' THEN p_items ELSE '[]'::jsonb END) WITH ORDINALITY o(value, ord) WHERE ord <= 100 ORDER BY ord DESC LOOP
    v_title := left(btrim(regexp_replace(coalesce(r.item->>'title', ''), '\s+', ' ', 'g')), 200);
    v_link := btrim(coalesce(r.item->>'link', ''));
    CONTINUE WHEN v_title = '' OR NOT social.is_web_link(v_link);
    v_hash := encode(extensions.digest(coalesce(nullif(r.item->>'guid', ''), v_link), 'sha256'), 'hex');
    CONTINUE WHEN EXISTS (SELECT 1 FROM social.feed_items WHERE feed_id = f.id AND guid_hash = v_hash);
    IF v_first THEN
      INSERT INTO social.feed_items (feed_id, guid_hash) VALUES (f.id, v_hash) ON CONFLICT DO NOTHING;
      CONTINUE;
    END IF;
    EXIT WHEN n >= 3 OR (SELECT count(*) FROM social.posts WHERE tenant_id = f.tenant_id) >= 5000;
    v_ready := f.mode = 'schedule' AND EXISTS (SELECT 1 FROM social.accounts WHERE id = ANY (f.account_ids) AND tenant_id = f.tenant_id AND is_active);
    v_when := CASE WHEN v_ready THEN coalesce(social.next_free_time(f.tenant_id), now() + make_interval(mins => 15 * (n + 1))) END;
    INSERT INTO social.posts (tenant_id, title, campaign, link_url, scheduled_at, status, notes, created_by, submitted_by, submitted_at, approved_by, approved_at)
    VALUES (f.tenant_id, v_title, NULL, v_link, v_when, CASE WHEN v_ready THEN 'scheduled' ELSE 'draft' END, 'Made from the feed “' || f.name || '”', f.created_by,
      CASE WHEN v_ready THEN f.created_by END, CASE WHEN v_ready THEN now() END,
      CASE WHEN v_ready AND social.needs_approval(f.tenant_id) THEN f.created_by END, CASE WHEN v_ready AND social.needs_approval(f.tenant_id) THEN now() END)
    RETURNING id INTO v_post;
    -- The link is added when it is posted, so room is kept for it on networks with short posts
    INSERT INTO social.post_targets (tenant_id, post_id, account_id, platform, body)
    SELECT f.tenant_id, v_post, a.id, a.platform,
      left(replace(f.template, '{title}', v_title), greatest(social.char_limit(a.platform) - CASE WHEN a.platform IN ('x', 'mastodon') THEN 25 ELSE char_length(v_link) + 2 END, 40))
      FROM social.accounts a WHERE a.id = ANY (f.account_ids) AND a.tenant_id = f.tenant_id AND a.is_active;
    INSERT INTO social.feed_items (feed_id, guid_hash, post_id) VALUES (f.id, v_hash, v_post);
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;

CREATE OR REPLACE FUNCTION social.feed_kick()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM social.feeds WHERE is_active AND (last_checked_at IS NULL OR last_checked_at < now() - interval '25 minutes')
      AND NOT coalesce(demo.is_demo_tenant(tenant_id), false)) THEN RETURN false; END IF;
  RETURN social.wake('/api/social/feeds');
END;
$$;

-- Drag a post to another day. Changing the time of an approved post follows the same approval rule as editing it.
CREATE OR REPLACE FUNCTION social.move_post(p_tenant uuid, p_post uuid, p_at timestamptz)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_role text := social.require_editor(p_tenant); p social.posts; v_reset boolean;
BEGIN
  SELECT * INTO p FROM social.posts WHERE id = p_post AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Post not found'; END IF;
  IF p.status = 'posted' OR EXISTS (SELECT 1 FROM social.post_targets WHERE post_id = p_post AND (posted_at IS NOT NULL OR publish_status = 'publishing')) THEN
    RAISE EXCEPTION 'This post is already going out, so it can''t move';
  END IF;
  IF EXISTS (SELECT 1 FROM social.post_targets WHERE post_id = p_post AND publish_status = 'failed' AND publish_attempts >= 3) THEN
    RAISE EXCEPTION 'Posting to one of its accounts failed. Open the post and choose Try again or Mark as posted first.';
  END IF;
  IF p_at IS NULL OR p_at > now() + interval '5 years' THEN RAISE EXCEPTION 'Choose a date within the next 5 years'; END IF;
  IF p_at < now() THEN RAISE EXCEPTION 'That time has already passed'; END IF;
  v_reset := social.needs_approval(p_tenant) AND v_role NOT IN ('owner', 'admin') AND p.status IN ('approved', 'scheduled') AND p.scheduled_at IS DISTINCT FROM p_at;
  UPDATE social.posts SET scheduled_at = p_at, updated_at = now(),
    status = CASE WHEN v_reset THEN 'draft' WHEN status = 'approved' THEN 'scheduled' ELSE status END,
    approved_by = CASE WHEN v_reset THEN NULL ELSE approved_by END, approved_at = CASE WHEN v_reset THEN NULL ELSE approved_at END
   WHERE id = p_post RETURNING * INTO p;
  RETURN jsonb_build_object('status', p.status, 'scheduled_at', p.scheduled_at, 'approval_reset', v_reset);
END;
$$;

-- ------------------------------------------------------------------------------- job and grants
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'social-feeds') THEN PERFORM cron.unschedule('social-feeds'); END IF;
  PERFORM cron.schedule('social-feeds', '9,39 * * * *', 'SELECT social.feed_kick()');
END $$;

REVOKE ALL ON FUNCTION social.is_key_network(text), social.takes_followups(text), social.key_connect_check(uuid, text), social.key_connect(uuid, text, jsonb, text, uuid),
  social.save_followups(uuid, uuid, jsonb), social.followups_of(uuid, uuid), social.retry_followup(uuid, uuid), social.followup_went_out(uuid, uuid), social.stop_followup(uuid, uuid),
  social.next_followup(uuid, integer), social.publish_state(uuid, uuid), social.copy_followups(),
  social.own_accounts(uuid, jsonb), social.automation(uuid), social.save_group(uuid, uuid, jsonb), social.save_rule(uuid, uuid, jsonb),
  social.save_feed(uuid, uuid, jsonb), social.delete_automation(uuid, text, uuid), social.next_free_time(uuid), social.feed_kick(),
  social.move_post(uuid, uuid, timestamptz),
  planning.social_srv_due(text, integer, text[]), planning.social_srv_sync_list(text, integer, text[]), planning.social_srv_followups_due(text, integer),
  planning.social_srv_followup_done(text, uuid, boolean, text, text, boolean, boolean), planning.social_srv_stats(text, uuid, jsonb),
  planning.social_srv_feeds_due(text, integer), planning.social_srv_feed_items(text, uuid, jsonb, text, text)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION social.key_connect_check(uuid, text), social.key_connect(uuid, text, jsonb, text, uuid), social.save_followups(uuid, uuid, jsonb),
  social.followups_of(uuid, uuid), social.retry_followup(uuid, uuid), social.followup_went_out(uuid, uuid), social.stop_followup(uuid, uuid),
  social.publish_state(uuid, uuid), social.automation(uuid), social.save_group(uuid, uuid, jsonb), social.save_rule(uuid, uuid, jsonb),
  social.save_feed(uuid, uuid, jsonb), social.delete_automation(uuid, text, uuid), social.move_post(uuid, uuid, timestamptz)
TO authenticated;

-- Called by our server with the public key; each one checks the server key first
GRANT EXECUTE ON FUNCTION planning.social_srv_due(text, integer, text[]), planning.social_srv_sync_list(text, integer, text[]),
  planning.social_srv_followups_due(text, integer), planning.social_srv_followup_done(text, uuid, boolean, text, text, boolean, boolean),
  planning.social_srv_stats(text, uuid, jsonb), planning.social_srv_feeds_due(text, integer), planning.social_srv_feed_items(text, uuid, jsonb, text, text)
TO anon, authenticated;

-- The free plan's module locks (9180) list a module's calls by name, so the new ones are added
DO $$
BEGIN
  IF to_regclass('sysadmin.module_calls') IS NULL THEN RETURN; END IF;
  INSERT INTO sysadmin.module_calls (schema_name, name, kind, modules)
  SELECT 'social', n, 'f', ARRAY['social'] FROM unnest(ARRAY['key_connect', 'key_connect_check', 'save_followups', 'followups_of', 'retry_followup',
    'followup_went_out', 'stop_followup', 'publish_state', 'automation', 'save_group', 'save_feed', 'save_rule', 'delete_automation', 'move_post', 'next_free_time']) n
  UNION ALL
  SELECT 'social', n, 't', ARRAY['social'] FROM unnest(ARRAY['post_followups', 'boost_rules', 'followup_sends', 'account_groups', 'feeds', 'feed_items']) n
  ON CONFLICT (schema_name, name, kind) DO NOTHING;
END;
$$;

NOTIFY pgrst, 'reload schema';
