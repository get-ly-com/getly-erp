-- 4697: daily email key check that sends nothing.
-- Why: the Resend key went dead around 2026-11-26 and nothing noticed until real emails failed.
-- At 06:40 UTC platform.email_key_probe() asks Resend to list domains with the vault key
-- (resend_api_key). This sends no email. At 06:50 platform.email_delivery_watch() (4694, extended
-- here) reads the answer. A rejected or missing key counts as a failure, so the email-delivery
-- alarm fires even on a day when no email was attempted. A send-only (restricted) key passes.

CREATE TABLE IF NOT EXISTS platform.email_key_probes (
  id bigserial PRIMARY KEY,
  request_id bigint,
  missing boolean NOT NULL DEFAULT false,
  probed_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE platform.email_key_probes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON platform.email_key_probes FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION platform.email_key_probe()
 RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE k text; v_req bigint;
BEGIN
  SELECT decrypted_secret INTO k FROM vault.decrypted_secrets WHERE name = 'resend_api_key' LIMIT 1;
  IF coalesce(k, '') = '' THEN
    INSERT INTO platform.email_key_probes (missing) VALUES (true);
    RETURN false;
  END IF;
  v_req := net.http_get(url := 'https://api.resend.com/domains',
    headers := jsonb_build_object('Authorization', 'Bearer ' || k), timeout_milliseconds := 10000);
  INSERT INTO platform.email_key_probes (request_id) VALUES (v_req);
  DELETE FROM platform.email_key_probes WHERE probed_at < now() - interval '30 days';
  RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION platform.email_key_probe() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION platform.email_delivery_watch()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_ok INT := 0; v_failed INT := 0; v_errors jsonb := '{}'::jsonb; r RECORD; p RECORD; v_key text;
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
      v_key := r.src || ': email service answered ' || r.code
        || CASE r.code WHEN '401' THEN ' (email key invalid: replace resend_api_key)' ELSE '' END;
      v_errors := v_errors || jsonb_build_object(v_key, coalesce((v_errors ->> v_key)::int, 0) + r.n);
    END IF;
  END LOOP;

  -- The no-send key check from 06:40 (4697)
  SELECT k.missing, h.status_code, h.content, h.timed_out INTO p
    FROM platform.email_key_probes k LEFT JOIN net._http_response h ON h.id = k.request_id
    WHERE k.probed_at > now() - interval '3 hours' ORDER BY k.probed_at DESC LIMIT 1;
  IF FOUND THEN
    IF p.missing THEN
      v_failed := v_failed + 1;
      v_errors := v_errors || jsonb_build_object('Email key check: resend_api_key is missing from Vault', 1);
    ELSIF p.status_code IN (401, 403) AND coalesce(p.content, '') !~ 'restricted_api_key' THEN
      v_failed := v_failed + 1;
      v_errors := v_errors || jsonb_build_object('Email key check: Resend rejected resend_api_key, so no email can go out', 1);
    END IF;
  END IF;

  PERFORM platform.note_job_run('email-delivery', v_ok, v_failed, v_errors);
  RETURN v_failed;
END;
$function$;

REVOKE ALL ON FUNCTION platform.email_delivery_watch() FROM PUBLIC, anon, authenticated;

SELECT cron.schedule('email-key-probe', '40 6 * * *', 'SELECT platform.email_key_probe()');
