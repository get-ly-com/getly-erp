-- Rollback 8420: restore the 1011 push trigger body, drop phone alert settings.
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

DROP FUNCTION IF EXISTS core.push_prefs_check(uuid, text);
DROP FUNCTION IF EXISTS core.push_prefs_save(uuid, jsonb, boolean, int, int, text, boolean);
DROP FUNCTION IF EXISTS core.push_prefs_get(uuid);
DROP FUNCTION IF EXISTS core.push_decide(uuid, uuid, text, timestamptz);
DROP TABLE IF EXISTS core.push_skips;
DROP TABLE IF EXISTS core.push_quiet;
DROP TABLE IF EXISTS core.push_prefs;
NOTIFY pgrst, 'reload schema';
