-- Rollback for 4203: remove TikTok, YouTube and Pinterest, bulk import and the network check log.
-- Run as one transaction. Fails (and changes nothing) if any account, post target, connection, app,
-- sign-in or listening monitor already uses a new network: remove those first.
DO $$
BEGIN
  IF (SELECT count(*) FROM sysadmin.function_backups WHERE migration = '4203') <> 10 THEN
    RAISE EXCEPTION '4203 rollback: expected 10 saved definitions';
  END IF;
END $$;

DROP FUNCTION IF EXISTS social.import_posts(uuid, jsonb);
DROP FUNCTION IF EXISTS social.record_adapter_check(uuid, text, text, boolean, integer, text);
DROP FUNCTION IF EXISTS social.adapter_checks_list(uuid);
DROP TABLE IF EXISTS social.adapter_checks;

DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT def FROM sysadmin.function_backups WHERE migration = '4203' LOOP
    EXECUTE r.def;
  END LOOP;
END $$;

DELETE FROM social.oauth_states WHERE network IN ('tiktok', 'google', 'pinterest');

ALTER TABLE social.accounts DROP CONSTRAINT IF EXISTS accounts_platform_check,
  ADD CONSTRAINT accounts_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram']));
ALTER TABLE social.post_targets DROP CONSTRAINT IF EXISTS post_targets_platform_check,
  ADD CONSTRAINT post_targets_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram']));
ALTER TABLE social.connections DROP CONSTRAINT IF EXISTS connections_platform_check,
  ADD CONSTRAINT connections_platform_check CHECK (platform = ANY (ARRAY['x', 'linkedin', 'facebook', 'instagram']));
ALTER TABLE social.connections DROP CONSTRAINT IF EXISTS connections_network_check,
  ADD CONSTRAINT connections_network_check CHECK (network = ANY (ARRAY['meta', 'linkedin', 'x']));
ALTER TABLE social.network_apps DROP CONSTRAINT IF EXISTS network_apps_network_check,
  ADD CONSTRAINT network_apps_network_check CHECK (network = ANY (ARRAY['meta', 'linkedin', 'x']));
ALTER TABLE social.oauth_states DROP CONSTRAINT IF EXISTS oauth_states_network_check,
  ADD CONSTRAINT oauth_states_network_check CHECK (network = ANY (ARRAY['meta', 'linkedin', 'x']));
ALTER TABLE social.listen_monitors DROP CONSTRAINT IF EXISTS listen_monitors_platforms_check,
  ADD CONSTRAINT listen_monitors_platforms_check CHECK (platforms <@ ARRAY['x', 'linkedin', 'facebook', 'instagram']);

DELETE FROM sysadmin.function_backups WHERE migration = '4203';
