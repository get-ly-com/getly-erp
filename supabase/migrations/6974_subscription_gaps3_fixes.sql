-- 6974: fixes found clicking through 6972/6973 on production
--  1. billing.portal_options was STABLE but reads billing.settings_for, which inserts a default row:
--     the API runs STABLE functions read-only, so the Settings card failed (HTTP 405)
--  2. The test clock said "charged to the saved card" for subscriptions with autopay on but no card saved
BEGIN;
ALTER FUNCTION billing.portal_options(uuid) VOLATILE;

DO $patch$
DECLARE
  def TEXT := pg_get_functiondef('billing.test_clock(uuid,uuid,integer)'::regprocedure);
  old TEXT := 'CASE WHEN sub.autopay AND amount > 0 THEN';
BEGIN
  IF strpos(def, 'has_card') > 0 THEN RETURN; END IF;
  IF strpos(def, old) = 0 THEN RAISE EXCEPTION 'billing.test_clock changed: card wording not found'; END IF;
  def := replace(def, old, 'CASE WHEN sub.autopay AND amount > 0 AND EXISTS (SELECT 1 FROM billing.saved_cards has_card WHERE has_card.subscription_id = sub.id AND has_card.revoked_at IS NULL) THEN');
  EXECUTE def;
END
$patch$;
COMMIT;
