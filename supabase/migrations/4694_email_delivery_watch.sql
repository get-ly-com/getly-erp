-- 4694: daily email delivery watch.
-- Why: from about 2026-11-26 every email the app sent failed with "API key is invalid"
-- (22 customer payment reminders, 38 notifications, 3 marketing sends) and nothing raised an
-- alarm, because the email senders only mark rows 'failed'. This check runs at 06:50 UTC,
-- counts sent vs failed rows from the last 24 hours in every outgoing email table, and calls
-- platform.note_job_run('email-delivery', ...). That sends a bell alert (not an email) to the
-- platform admins when more than 10% failed, at most once a day.

CREATE OR REPLACE FUNCTION platform.email_delivery_watch()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_ok INT := 0; v_failed INT := 0; v_errors jsonb := '{}'::jsonb; r RECORD;
BEGIN
  FOR r IN
    WITH rows AS (
      SELECT 'Notifications' src, status, error err FROM core.notification_emails WHERE created_at > now() - interval '24 hours'
      UNION ALL SELECT 'Payment reminders', status, error FROM accounting.reminder_log WHERE created_at > now() - interval '24 hours'
      UNION ALL SELECT 'Receipts', status, error FROM accounting.receipt_emails WHERE created_at > now() - interval '24 hours'
      UNION ALL SELECT 'Permit reminders', status, error FROM accounting.ps_permit_emails WHERE created_at > now() - interval '24 hours'
      UNION ALL SELECT 'Booking reminders', status, error FROM scheduler.reminder_emails WHERE created_at > now() - interval '24 hours'
      UNION ALL SELECT 'CRM emails', status, error FROM crm.emails WHERE created_at > now() - interval '24 hours'
      UNION ALL SELECT 'Marketing emails', status, last_error FROM marketing.sends WHERE channel = 'email' AND created_at > now() - interval '24 hours'
    )
    SELECT src, status, coalesce(substring(err from 'answered (\d+)'), 'other') code, count(*)::int n
    FROM rows WHERE status IN ('sent', 'failed') GROUP BY 1, 2, 3
  LOOP
    IF r.status = 'sent' THEN
      v_ok := v_ok + r.n;
    ELSE
      v_failed := v_failed + r.n;
      v_errors := v_errors || jsonb_build_object(
        r.src || ': email service answered ' || r.code
          || CASE r.code WHEN '401' THEN ' (email key invalid: replace resend_api_key)' ELSE '' END,
        coalesce((v_errors ->> (r.src || ': email service answered ' || r.code
          || CASE r.code WHEN '401' THEN ' (email key invalid: replace resend_api_key)' ELSE '' END))::int, 0) + r.n);
    END IF;
  END LOOP;
  PERFORM platform.note_job_run('email-delivery', v_ok, v_failed, v_errors);
  RETURN v_failed;
END;
$function$;

REVOKE ALL ON FUNCTION platform.email_delivery_watch() FROM PUBLIC, anon, authenticated;

SELECT cron.schedule('email-delivery-watch', '50 6 * * *', 'SELECT platform.email_delivery_watch()');
