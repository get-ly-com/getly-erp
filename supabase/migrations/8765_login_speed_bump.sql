-- 8765: sign-in speed bump + repeated-failure alert, and the fix for sign-in recording.
--
-- 1. Fix: /api/security/login-event called grc.threat_login_record with the public key. Signed-out visitors have no
--    USAGE on schema grc, so every call failed and security.login_events stayed empty since 8600 (found 2026-12-22).
--    The route now calls public.guard_login_record (the guard key is already scoped to public.guard_).
-- 2. Speed bump: 10 wrong passwords for one email from one address within 15 minutes stop our login page for that
--    email from that address until 15 minutes after the last failure. Per address, so a stranger elsewhere can't
--    lock a real user out. This is NOT a real lockout: the browser can reach Supabase sign-in directly with the
--    public key. A real one needs the password-verification hook (Supabase Teams or Enterprise plan).
-- 3. Alert: 10 wrong passwords for one account within 15 minutes, from any addresses, raise a high 'failed_logins'
--    Threat watch alert in each company the person belongs to (at most one an hour per person per company).

CREATE INDEX IF NOT EXISTS login_events_email_time ON security.login_events (lower(email), created_at DESC);

CREATE OR REPLACE FUNCTION security.login_lock_until(p_email text, p_ip inet)
 RETURNS timestamptz LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  WITH last_ok AS (
    SELECT max(id) last_id FROM security.login_events
    WHERE lower(email) = lower(p_email) AND ip IS NOT DISTINCT FROM p_ip AND success
  ), fails AS (
    SELECT e.created_at FROM security.login_events e, last_ok
    WHERE lower(e.email) = lower(p_email) AND e.ip IS NOT DISTINCT FROM p_ip AND NOT e.success
      AND e.created_at > now() - interval '15 minutes' AND e.id > coalesce(last_ok.last_id, 0)
  )
  SELECT CASE WHEN count(*) >= 10 THEN max(created_at) + interval '15 minutes' END FROM fails;
$function$;

CREATE OR REPLACE FUNCTION public.guard_login_check(p_key text, p_email text, p_ip text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_ip inet; v_until timestamptz;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING errcode = '42501'; END IF;
  BEGIN v_ip := nullif(btrim(coalesce(p_ip, '')), '')::inet; EXCEPTION WHEN others THEN v_ip := NULL; END;
  v_until := security.login_lock_until(left(btrim(coalesce(p_email, '')), 320), v_ip);
  RETURN jsonb_build_object('locked', v_until IS NOT NULL AND v_until > now(),
    'minutes', CASE WHEN v_until > now() THEN ceil(extract(epoch FROM v_until - now()) / 60)::int END);
END;
$function$;

CREATE OR REPLACE FUNCTION public.guard_login_record(p_key text, p_email text, p_user uuid, p_success boolean, p_ip text,
  p_country text DEFAULT NULL, p_city text DEFAULT NULL, p_latitude double precision DEFAULT NULL,
  p_longitude double precision DEFAULT NULL, p_user_agent text DEFAULT NULL, p_reason text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_user uuid; v_email text; v_n int; v_ips int;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING errcode = '42501'; END IF;
  PERFORM grc.threat_login_record(p_key, p_email, p_user, p_success, p_ip, p_country, p_city, p_latitude, p_longitude, p_user_agent, p_reason);
  IF p_success THEN RETURN jsonb_build_object('recorded', true); END IF;

  v_email := lower(btrim(coalesce(p_email, '')));
  SELECT u.id INTO v_user FROM auth.users u WHERE lower(u.email) = v_email LIMIT 1;
  IF v_user IS NULL THEN RETURN jsonb_build_object('recorded', true); END IF;
  SELECT count(*), count(DISTINCT ip) INTO v_n, v_ips FROM security.login_events
  WHERE lower(email) = v_email AND NOT success AND created_at > now() - interval '15 minutes';
  IF v_n >= 10 THEN
    INSERT INTO security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
    SELECT m.tenant_id, 'failed_logins', 'high', v_user, v_email, 'Many wrong passwords',
      v_n || ' wrong passwords in 15 minutes from ' || v_ips || CASE WHEN v_ips = 1 THEN ' address' ELSE ' addresses' END,
      'Someone may be guessing this person''s password. Check with them, and make two-step sign-in required for their role in Access.',
      jsonb_build_object('failures', v_n, 'addresses', v_ips),
      'failed_logins:' || v_user || ':' || to_char(date_trunc('hour', now()), 'YYYY-MM-DD"T"HH24'), now()
    FROM public.tenant_members m WHERE m.user_id = v_user
    ON CONFLICT (tenant_id, fingerprint) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('recorded', true);
END;
$function$;

REVOKE ALL ON FUNCTION security.login_lock_until(text, inet) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.guard_login_check(text, text, text), public.guard_login_record(text, text, uuid, boolean, text, text, text, double precision, double precision, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.guard_login_check(text, text, text), public.guard_login_record(text, text, uuid, boolean, text, text, text, double precision, double precision, text, text) TO anon, authenticated;
