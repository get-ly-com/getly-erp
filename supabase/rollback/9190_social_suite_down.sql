-- Undo 9190. Put the previous app version back first. Run as one transaction. It removes follow-ups, boosts, feeds and groups, and fails (changing nothing)
-- while any account still uses Bluesky, Mastodon, Telegram, Discord or Slack: remove those accounts first.
DO $$
BEGIN
  IF (SELECT count(*) FROM sysadmin.function_backups WHERE migration = '9190') <> 10 THEN
    RAISE EXCEPTION '9190 rollback: expected 10 saved definitions';
  END IF;
  IF EXISTS (SELECT 1 FROM social.accounts WHERE platform IN ('bluesky', 'mastodon', 'telegram', 'discord', 'slack')) THEN
    RAISE EXCEPTION '9190 rollback: remove the Bluesky, Mastodon, Telegram, Discord and Slack accounts first';
  END IF;
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'social-feeds') THEN PERFORM cron.unschedule('social-feeds'); END IF;
END $$;

DROP TRIGGER IF EXISTS copy_followups ON social.posts;
DROP FUNCTION IF EXISTS social.copy_followups(), social.move_post(uuid, uuid, timestamptz), social.feed_kick(), social.next_free_time(uuid),
  social.delete_automation(uuid, text, uuid), social.save_feed(uuid, uuid, jsonb), social.save_rule(uuid, uuid, jsonb), social.save_group(uuid, uuid, jsonb),
  social.automation(uuid), social.own_accounts(uuid, jsonb), social.retry_followup(uuid, uuid), social.followup_went_out(uuid, uuid), social.stop_followup(uuid, uuid), social.next_followup(uuid, integer), social.publish_state(uuid, uuid), social.followups_of(uuid, uuid),
  social.save_followups(uuid, uuid, jsonb), social.key_connect(uuid, text, jsonb, text, uuid), social.key_connect_check(uuid, text), social.is_key_network(text),
  planning.social_srv_due(text, integer, text[]), planning.social_srv_sync_list(text, integer, text[]), planning.social_srv_followups_due(text, integer),
  planning.social_srv_followup_done(text, uuid, boolean, text, text, boolean, boolean), planning.social_srv_stats(text, uuid, jsonb),
  planning.social_srv_feeds_due(text, integer), planning.social_srv_feed_items(text, uuid, jsonb, text, text);

DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT def FROM sysadmin.function_backups WHERE migration = '9190' LOOP EXECUTE r.def; END LOOP;
END $$;
REVOKE ALL ON FUNCTION planning.social_srv_due(text, integer), planning.social_srv_sync_list(text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION planning.social_srv_due(text, integer), planning.social_srv_sync_list(text, integer) TO anon, authenticated;

DROP FUNCTION IF EXISTS social.takes_followups(text);
DROP TABLE IF EXISTS social.followup_sends, social.boost_rules, social.post_followups, social.feed_items, social.feeds, social.account_groups;

ALTER TABLE social.accounts DROP CONSTRAINT IF EXISTS accounts_platform_check,
  ADD CONSTRAINT accounts_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest']));
ALTER TABLE social.post_targets DROP CONSTRAINT IF EXISTS post_targets_platform_check,
  ADD CONSTRAINT post_targets_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest']));
ALTER TABLE social.connections DROP CONSTRAINT IF EXISTS connections_platform_check,
  ADD CONSTRAINT connections_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram', 'tiktok', 'youtube', 'pinterest']));
ALTER TABLE social.connections DROP CONSTRAINT IF EXISTS connections_network_check,
  ADD CONSTRAINT connections_network_check CHECK (network = ANY (ARRAY['meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest']));

DO $$
BEGIN
  IF to_regclass('sysadmin.module_calls') IS NULL THEN RETURN; END IF;
  DELETE FROM sysadmin.module_calls m WHERE m.schema_name = 'social'
    AND CASE m.kind WHEN 't' THEN to_regclass('social.' || quote_ident(m.name)) IS NULL
      ELSE NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'social'::regnamespace AND p.proname = m.name) END;
END;
$$;
DELETE FROM sysadmin.function_backups WHERE migration = '9190';
NOTIFY pgrst, 'reload schema';
