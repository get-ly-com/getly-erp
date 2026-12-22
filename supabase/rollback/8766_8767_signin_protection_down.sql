-- Undo 8767 and 8766 together. Deploy an app version without the Sign-in protection screen first.
-- Function bodies are the live ones saved on 2026-12-22, just before 8766 was applied.
BEGIN;
SET LOCAL lock_timeout = '5s';
SELECT cron.unschedule(jobname) FROM cron.job WHERE jobname IN ('signin-blocks-sweep', 'signin-protection-purge');
DROP TRIGGER IF EXISTS signin_address_alert ON security.login_events;
DROP TRIGGER IF EXISTS signin_lock_alert ON security.login_locks;
DROP TRIGGER IF EXISTS blocked_email_guard ON public.tenant_members;
DROP TRIGGER IF EXISTS blocked_member_guard ON public.tenant_members;
-- Blocked people get their membership back. To keep someone out, remove them again afterwards.
INSERT INTO public.tenant_members (tenant_id, user_id, role, created_at)
SELECT tenant_id, user_id, member_role, member_since FROM access.blocks WHERE kind = 'person' AND removed_at IS NULL ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION access.deny_message(p_tenant uuid, p_key text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_why text := access.policy_block(p_tenant); v_feature text := core.feature_of(split_part(p_key, '.', 1));
  v_life text := access.lifecycle_block(p_tenant, p_key);
BEGIN
  IF v_life IS NOT NULL THEN RETURN access.lifecycle_message(p_tenant, v_life); END IF;
  IF p_key IS NOT NULL AND NOT core.feature_allowed(p_tenant, v_feature) THEN
    RETURN format('%s is not included in your company''s plan. Contact ErpJoy to add it',
                  coalesce((SELECT f.name FROM sysadmin.econ_features f WHERE f.key = v_feature), v_feature));
  END IF;
  IF v_why IS NULL AND access.is_finance_key(p_key) THEN v_why := access.country_block(p_tenant, true); END IF;
  RETURN CASE v_why
    WHEN 'ip' THEN 'Your company only allows sign-ins from approved network addresses. Connect from the office network or ask an owner (Settings, Network access)'
    WHEN 'sso' THEN 'Your company requires single sign-on. Sign out, then use "Continue with SSO" on the sign-in page'
    WHEN 'country' THEN 'Your company only allows this from approved countries. Ask an owner if you are travelling (Access, Country rules)'
    WHEN 'new_device' THEN 'This is a new device. Your company asks for a second code first: enter it at /mfa, or set up two-step sign-in on the Security page'
    WHEN 'hours' THEN 'Your company only allows work during set hours (see Access)'
    WHEN 'mfa' THEN 'Two-step sign-in is required: set it up or verify your code on the Security page'
    ELSE format('Your access does not include %s (see Access)', p_key)
  END;
END;
$function$
;

CREATE OR REPLACE FUNCTION access.ipsso_block(p_tenant uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_allow text[]; v_mode text; v_role text; v_ip inet; v_c text;
begin
  if integrations.sso_blocks(p_tenant) then return 'sso'; end if;
  v_c := access.country_block(p_tenant, false);
  if v_c is not null then return v_c; end if;
  select ip_allow, ip_mode into v_allow, v_mode from access.policy where tenant_id = p_tenant;
  if not found or coalesce(cardinality(v_allow), 0) = 0 then return null; end if;
  v_role := access.base_role(p_tenant, (select auth.uid()));
  if v_role is null or v_role = 'owner' then return null; end if;
  v_ip := access.request_ip();
  if v_ip is not null and not access.ip_in_list(v_ip, v_allow) then
    perform access.ip_note(p_tenant, v_ip, v_mode);
    if v_mode = 'enforce' then return 'ip'; end if;
  elsif v_ip is null and v_mode = 'enforce' and coalesce(current_setting('request.headers', true), '') not in ('', '{}') then
    return 'ip';
  end if;
  return null;
end;
$function$
;

CREATE OR REPLACE FUNCTION access.require_manager(p_tenant uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE r text := access.base_role(p_tenant, auth.uid());
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change access'; END IF;
  RETURN r;
END;
$function$
;

CREATE OR REPLACE FUNCTION access.require_network(p_tenant uuid)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_why text := access.policy_block(p_tenant);
begin
  if v_why in ('ip', 'sso', 'country') then raise exception '%', access.deny_message(p_tenant, null) using errcode = '42501'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION access.signin_ok(p_tenant uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_uid uuid := (select auth.uid()); k text; v text; ok boolean;
begin
  -- no signed-in person: the helpers already refuse on their own user_id = auth.uid() test
  if p_tenant is null or v_uid is null then return true; end if;
  -- keyed by company, person and two-step level, so a claim swap inside one transaction never reuses a stale answer
  k := 'erpjoy_signin.t' || replace(p_tenant::text, '-', '') || 'u' || replace(v_uid::text, '-', '')
       || coalesce((select auth.jwt()) ->> 'aal', 'aal1');
  v := current_setting(k, true);
  if v = '1' then return true; elsif v = '0' then return false; end if;
  ok := access.policy_block(p_tenant) is null
     or exists (select 1 from access.break_glass b
                 where b.tenant_id = p_tenant and b.user_id = v_uid and b.closed_at is null and b.ends_at > now());
  perform set_config(k, case when ok then '1' else '0' end, true);
  return ok;
end $function$
;

CREATE OR REPLACE FUNCTION public.guard_login_check(p_key text, p_email text, p_ip text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_ip inet; v_until timestamptz;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING errcode = '42501'; END IF;
  BEGIN v_ip := nullif(btrim(coalesce(p_ip, '')), '')::inet; EXCEPTION WHEN others THEN v_ip := NULL; END;
  v_until := security.login_lock_until(left(btrim(coalesce(p_email, '')), 320), v_ip);
  RETURN jsonb_build_object('locked', v_until IS NOT NULL AND v_until > now(),
    'minutes', CASE WHEN v_until > now() THEN ceil(extract(epoch FROM v_until - now()) / 60)::int END);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.guard_login_record(p_key text, p_email text, p_user uuid, p_success boolean, p_ip text, p_country text DEFAULT NULL::text, p_city text DEFAULT NULL::text, p_latitude double precision DEFAULT NULL::double precision, p_longitude double precision DEFAULT NULL::double precision, p_user_agent text DEFAULT NULL::text, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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
$function$
;

CREATE OR REPLACE FUNCTION security.login_lock_until(p_email text, p_ip inet)
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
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
$function$
;

DROP FUNCTION IF EXISTS public.signin_protection_more(uuid), public.signin_alerts_save(uuid, int, boolean, text[], uuid),
  public.signin_email_block_remove(uuid, uuid), public.signin_email_block_add(uuid, text, text), public.signin_expiry_save(uuid, uuid, timestamptz),
  public.signin_session_save(uuid, boolean), public.my_signin_state(uuid), public.signin_unlock(uuid, uuid), public.signin_block_remove(uuid, uuid),
  public.signin_block_add(uuid, text, text, uuid, text, timestamptz), public.signin_protection_save(uuid, int, int, int, int, int),
  public.signin_protection(uuid), public.guard_reset_check(text, text, text), access.block_hit(uuid), access.session_replaced(uuid),
  access.block_end(uuid, uuid), access.blocks_sweep(), access.blocked_member_guard(), access.expiry_end(uuid, uuid), access.expiry_sweep(),
  access.email_blocked(uuid, text), access.blocked_email_guard(), security.signin_tell(uuid, uuid, text, text, text), security.signin_lock_alert(),
  security.signin_address_alert(), security.address_group(inet), security.signin_protection_purge(), security.lockout_rule(text),
  security.login_lock_apply(text, inet, uuid);
DROP TABLE IF EXISTS access.member_expiry, access.blocked_emails, access.signin_alert_rules, security.signin_alerts, access.blocks,
  access.lockout_rules, security.login_locks, security.reset_requests;
COMMIT;
