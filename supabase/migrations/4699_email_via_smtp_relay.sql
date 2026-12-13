-- 4699: send the app's email over Gmail SMTP instead of the Resend API.
-- The database cannot speak SMTP (pg_net is HTTP only), so the senders now post the same Resend-shaped
-- messages to the app's own relay (frontend/pages/api/mail/*, lib/mailRelay.ts), which sends them over SMTP.
-- Only the base URL changes: https://api.resend.com -> https://app.erpjoy.com/api/mail
--   /emails      single send     (same JSON in, { id } out)
--   /domains     key check       (with the relay key: verifies the SMTP login)
-- The bearer token still comes from Vault resend_api_key, which must hold MAIL_RELAY_KEY (set on go-live).
-- marketing.send_queue stays on Resend on purpose: bulk campaigns from a Gmail account would hit Gmail's
-- daily limit and risk the account. Undo: run the same block with the two URLs swapped.
DO $$
DECLARE
  fn text;
  def text;
  n int := 0;
  targets text[] := ARRAY[
    'accounting.ps_send_permit_emails', 'accounting.send_receipt_emails', 'accounting.send_reminders',
    'chat.email_send_queue', 'core.notification_email_tick', 'docs.sign_verify_send', 'grc.account_deletion_email',
    'guard.alert', 'planning.morning_srv_send', 'planning.report_srv_send', 'platform.email_key_probe',
    'platform.status_tick', 'scheduler.send_booking_reminders'];
BEGIN
  FOREACH fn IN ARRAY targets LOOP
    SELECT pg_get_functiondef(p.oid) INTO def
      FROM pg_proc p JOIN pg_namespace s ON s.oid = p.pronamespace
     WHERE s.nspname = split_part(fn, '.', 1) AND p.proname = split_part(fn, '.', 2) AND p.prokind = 'f';
    IF def IS NULL THEN RAISE EXCEPTION '4699: % not found', fn; END IF;
    IF (length(def) - length(replace(def, 'https://api.resend.com/', ''))) / length('https://api.resend.com/') <> 1 THEN
      RAISE EXCEPTION '4699: % does not call Resend exactly once', fn;
    END IF;
    EXECUTE replace(def, 'https://api.resend.com/', 'https://app.erpjoy.com/api/mail/');
    n := n + 1;
  END LOOP;
  RAISE NOTICE '4699: % senders now use the SMTP relay', n;
END $$;
