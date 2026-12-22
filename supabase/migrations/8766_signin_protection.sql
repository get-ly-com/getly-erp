-- 8766: sign-in protection: lockout settings, block list, password reset limits, and who is locked out now.
-- Builds on 8765 (apply that first; this replaces its login_lock_until, guard_login_check and guard_login_record).
--
-- 1. Lockout settings per company (access.lockout_rules). A person in several companies gets the strictest rule of
--    them all. Locks are now rows (security.login_locks) so they can be longer after repeats, listed and released.
--    A lock is still per email AND address, so a stranger elsewhere can't lock a real user out, and it still only
--    covers our login page: Supabase sign-in can be reached directly with the public key.
-- 2. Block list (access.blocks). Owners are never blocked, and other companies are not touched.
--    People: the membership row is taken out and kept in the block, then put back when the block ends. Hundreds of
--    functions (and our servers) check membership themselves, so this is the one switch that stops all of them.
--    Side effect: their shares of end-to-end encrypted keys are dropped (trigger e2ee_drop_member_shares) and must be
--    given again after they come back.
--    Addresses: checked where the allowed-address rule is checked (access.gate, access.signin_ok), with the same gap:
--    calls that pass through our own servers carry the server's address, and functions that check membership
--    themselves don't ask. Only an owner can change these, as with country rules.
-- 3. Password reset limits, asked by our reset page before Supabase sends the email. Same limit as 1.
-- 4. One sign-in at a time (access.lockout_rules.single_session, owner-only, off by default). The newest sign-in wins:
--    older ones are refused where the address rule is checked, and are ended for good the next time the newest one
--    opens the app (public.my_signin_state), because functions that check membership themselves don't ask the gate.
--    Ending a sign-in is for the whole account, so it also ends on that device for the person's other companies.
--    Connected apps (OAuth) don't count as a sign-in. A sign-in only replaces one with the same or a lower two-step
--    level, so someone with just the password can't push out the person who also gave their code.

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS access.lockout_rules (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  max_tries int NOT NULL DEFAULT 10 CHECK (max_tries BETWEEN 3 AND 20),
  lock_minutes int NOT NULL DEFAULT 15 CHECK (lock_minutes BETWEEN 5 AND 1440),
  max_lockouts int NOT NULL DEFAULT 3 CHECK (max_lockouts BETWEEN 1 AND 10),
  long_lock_minutes int NOT NULL DEFAULT 1440 CHECK (long_lock_minutes BETWEEN 15 AND 10080),
  reset_max int NOT NULL DEFAULT 5 CHECK (reset_max BETWEEN 2 AND 20),
  single_session boolean NOT NULL DEFAULT false,
  updated_by uuid, updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (long_lock_minutes >= lock_minutes)
);

CREATE TABLE IF NOT EXISTS access.blocks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('address', 'person')),
  address cidr,
  user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  member_role text CHECK (member_role IN ('admin', 'accountant', 'viewer')),   -- given back when the block ends
  member_since timestamp,
  reason text NOT NULL CHECK (length(reason) BETWEEN 3 AND 300),
  ends_at timestamptz,
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now(),
  removed_by uuid, removed_at timestamptz,
  CHECK ((kind = 'address') = (address IS NOT NULL) AND (kind = 'person') = (user_id IS NOT NULL) AND (kind = 'person') = (member_role IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS blocks_open ON access.blocks (tenant_id) WHERE removed_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS blocks_person_open ON access.blocks (tenant_id, user_id) WHERE user_id IS NOT NULL AND removed_at IS NULL;

CREATE TABLE IF NOT EXISTS security.login_locks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email text NOT NULL, ip inet, user_id uuid,
  tries int NOT NULL, long_lock boolean NOT NULL DEFAULT false,
  started_at timestamptz NOT NULL DEFAULT now(), ends_at timestamptz NOT NULL,
  released_at timestamptz, released_by uuid
);
CREATE INDEX IF NOT EXISTS login_locks_email ON security.login_locks (email, started_at DESC);
CREATE INDEX IF NOT EXISTS login_locks_user ON security.login_locks (user_id, started_at DESC) WHERE user_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS security.reset_requests (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  email text NOT NULL, ip inet, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS reset_requests_email ON security.reset_requests (email, created_at DESC);
CREATE INDEX IF NOT EXISTS reset_requests_ip ON security.reset_requests (ip, created_at DESC);

-- Only the functions below read or write these tables.
ALTER TABLE access.lockout_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE access.blocks ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.login_locks ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.reset_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON access.lockout_rules, access.blocks, security.login_locks, security.reset_requests FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- 1. lockout
-- The strictest rule of every company this email belongs to; a company with no saved rule counts as the defaults,
-- and so does an email we don't know.
CREATE OR REPLACE FUNCTION security.lockout_rule(p_email text)
 RETURNS TABLE (max_tries int, lock_minutes int, max_lockouts int, long_lock_minutes int, reset_max int)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(min(coalesce(r.max_tries, 10)), 10), coalesce(max(coalesce(r.lock_minutes, 15)), 15),
         coalesce(min(coalesce(r.max_lockouts, 3)), 3), coalesce(max(coalesce(r.long_lock_minutes, 1440)), 1440),
         coalesce(min(coalesce(r.reset_max, 5)), 5)
  FROM auth.users u
  JOIN public.tenant_members m ON m.user_id = u.id
  LEFT JOIN access.lockout_rules r ON r.tenant_id = m.tenant_id
  WHERE lower(u.email) = lower(p_email);
$function$;

CREATE OR REPLACE FUNCTION security.login_lock_until(p_email text, p_ip inet)
 RETURNS timestamptz LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT max(ends_at) FROM security.login_locks
  WHERE email = lower(p_email) AND ip IS NOT DISTINCT FROM p_ip AND released_at IS NULL AND ends_at > now();
$function$;

-- After a wrong password: start a lock when this email and address reach the limit. Wrong passwords count for
-- 15 minutes, and start again from zero after a good sign-in, a finished lock or a release.
CREATE OR REPLACE FUNCTION security.login_lock_apply(p_email text, p_ip inet, p_user uuid)
 RETURNS security.login_locks LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r record; v_ok bigint; v_since timestamptz; v_ok_at timestamptz; v_n int; v_prior int; v_long boolean; v_lock security.login_locks;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('login_lock:' || p_email || ':' || coalesce(host(p_ip), ''), 0));
  IF security.login_lock_until(p_email, p_ip) IS NOT NULL THEN RETURN NULL; END IF;
  SELECT * INTO r FROM security.lockout_rule(p_email);
  SELECT e.id, e.created_at INTO v_ok, v_ok_at FROM security.login_events e
   WHERE lower(e.email) = p_email AND e.ip IS NOT DISTINCT FROM p_ip AND e.success ORDER BY e.id DESC LIMIT 1;
  SELECT max(least(l.ends_at, coalesce(l.released_at, l.ends_at))) INTO v_since FROM security.login_locks l
   WHERE l.email = p_email AND l.ip IS NOT DISTINCT FROM p_ip;
  SELECT count(*) INTO v_n FROM security.login_events e
   WHERE lower(e.email) = p_email AND e.ip IS NOT DISTINCT FROM p_ip AND NOT e.success AND e.id > coalesce(v_ok, 0)
     AND e.created_at > greatest(now() - interval '15 minutes', coalesce(v_since, '-infinity'));
  IF v_n < r.max_tries THEN RETURN NULL; END IF;
  SELECT count(*) INTO v_prior FROM security.login_locks l
   WHERE l.email = p_email AND l.ip IS NOT DISTINCT FROM p_ip AND l.released_at IS NULL
     -- a day, plus the time the locks themselves took, so long lockouts still add up
     AND l.started_at > greatest(now() - interval '24 hours' - make_interval(mins => r.max_lockouts * r.lock_minutes), coalesce(v_ok_at, '-infinity'));
  v_long := v_prior >= r.max_lockouts;
  INSERT INTO security.login_locks (email, ip, user_id, tries, long_lock, ends_at)
  VALUES (p_email, p_ip, p_user, v_n, v_long,
          now() + make_interval(mins => CASE WHEN v_long THEN r.long_lock_minutes ELSE r.lock_minutes END))
  RETURNING * INTO v_lock;
  RETURN v_lock;
END;
$function$;

CREATE OR REPLACE FUNCTION public.guard_login_check(p_key text, p_email text, p_ip text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_ip inet; v_until timestamptz;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING errcode = '42501'; END IF;
  BEGIN v_ip := nullif(btrim(coalesce(p_ip, '')), '')::inet; EXCEPTION WHEN others THEN v_ip := NULL; END;
  v_until := security.login_lock_until(left(btrim(coalesce(p_email, '')), 320), v_ip);
  RETURN jsonb_build_object('locked', v_until IS NOT NULL,
    'minutes', CASE WHEN v_until IS NOT NULL THEN ceil(extract(epoch FROM v_until - now()) / 60)::int END);
END;
$function$;

CREATE OR REPLACE FUNCTION public.guard_login_record(p_key text, p_email text, p_user uuid, p_success boolean, p_ip text,
  p_country text DEFAULT NULL, p_city text DEFAULT NULL, p_latitude double precision DEFAULT NULL,
  p_longitude double precision DEFAULT NULL, p_user_agent text DEFAULT NULL, p_reason text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_user uuid; v_email text; v_n int; v_ips int; v_ip inet; v_lock security.login_locks;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING errcode = '42501'; END IF;
  PERFORM grc.threat_login_record(p_key, p_email, p_user, p_success, p_ip, p_country, p_city, p_latitude, p_longitude, p_user_agent, p_reason);
  IF p_success THEN RETURN jsonb_build_object('recorded', true); END IF;

  v_email := lower(btrim(left(coalesce(p_email, ''), 320)));
  IF v_email = '' THEN RETURN jsonb_build_object('recorded', true); END IF;
  BEGIN v_ip := nullif(btrim(coalesce(p_ip, '')), '')::inet; EXCEPTION WHEN others THEN v_ip := NULL; END;
  SELECT u.id INTO v_user FROM auth.users u WHERE lower(u.email) = v_email LIMIT 1;
  v_lock := security.login_lock_apply(v_email, v_ip, v_user);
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
  -- Slow guessing never reaches 10 in 15 minutes, but it does reach the longer lockout
  IF v_lock.long_lock THEN
    INSERT INTO security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
    SELECT m.tenant_id, 'failed_logins', 'high', v_user, v_email, 'Locked out again and again',
      'Repeated lockouts from ' || coalesce(host(v_ip), 'an unknown address'),
      'Someone keeps trying this person''s password from the same place. Check with them, and block the address in Sign-in protection if it is not theirs.',
      jsonb_build_object('address', host(v_ip), 'until', v_lock.ends_at),
      'failed_logins:lock:' || v_lock.id, now()
    FROM public.tenant_members m WHERE m.user_id = v_user
    ON CONFLICT (tenant_id, fingerprint) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('recorded', true);
END;
$function$;

-- ---------------------------------------------------------------- 3. password reset limits
-- Per hour: reset_max for one email from one address; 3 times that for one email from anywhere, so an inbox can't be
-- flooded; 5 times the default for one address across all emails (an office shares one address).
CREATE OR REPLACE FUNCTION public.guard_reset_check(p_key text, p_email text, p_ip text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_ip inet; v_email text := lower(btrim(left(coalesce(p_email, ''), 320))); v_max int; v_pair int; v_email_n int; v_ip_n int;
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING errcode = '42501'; END IF;
  IF v_email = '' THEN RETURN jsonb_build_object('allowed', false); END IF;
  BEGIN v_ip := nullif(btrim(coalesce(p_ip, '')), '')::inet; EXCEPTION WHEN others THEN v_ip := NULL; END;
  PERFORM pg_advisory_xact_lock(hashtextextended('reset_email:' || v_email, 0));
  SELECT reset_max INTO v_max FROM security.lockout_rule(v_email);
  SELECT count(*) FILTER (WHERE ip IS NOT DISTINCT FROM v_ip), count(*) INTO v_pair, v_email_n
    FROM security.reset_requests WHERE email = v_email AND created_at > now() - interval '1 hour';
  SELECT count(*) INTO v_ip_n FROM security.reset_requests WHERE ip = v_ip AND created_at > now() - interval '1 hour';
  IF v_pair >= v_max OR v_email_n >= v_max * 3 OR v_ip_n >= 25 THEN RETURN jsonb_build_object('allowed', false); END IF;
  INSERT INTO security.reset_requests (email, ip) VALUES (v_email, v_ip);
  RETURN jsonb_build_object('allowed', true);
END;
$function$;

-- ---------------------------------------------------------------- 2. block list
-- True when this company allows one sign-in at a time and the caller's is not the person's newest.
-- A caller without a session id (server paths) and connected apps are never refused.
CREATE OR REPLACE FUNCTION access.session_replaced(p_tenant uuid)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_uid uuid := (SELECT auth.uid()); v_sid text; me auth.sessions;
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (SELECT 1 FROM access.lockout_rules WHERE tenant_id = p_tenant AND single_session) THEN RETURN false; END IF;
  v_sid := (SELECT auth.jwt()) ->> 'session_id';
  IF coalesce(v_sid, '') = '' THEN RETURN false; END IF;
  SELECT * INTO me FROM auth.sessions WHERE user_id = v_uid AND id::text = v_sid;
  IF NOT FOUND THEN RETURN true; END IF;   -- already ended, but its token still has some minutes left
  IF me.oauth_client_id IS NOT NULL THEN RETURN false; END IF;
  RETURN EXISTS (SELECT 1 FROM auth.sessions s
   WHERE s.user_id = v_uid AND s.oauth_client_id IS NULL AND (s.not_after IS NULL OR s.not_after > now())
     AND (s.created_at, s.id) > (me.created_at, me.id) AND coalesce(s.aal, 'aal1') >= coalesce(me.aal, 'aal1'));
END $function$;

-- 'session' when the person has since signed in somewhere else, 'blocked_ip' when their address is blocked by this
-- company, else null
CREATE OR REPLACE FUNCTION access.block_hit(p_tenant uuid)
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_uid uuid := (SELECT auth.uid()); v_role text; v_ip inet;
BEGIN
  IF access.session_replaced(p_tenant) THEN RETURN 'session'; END IF;
  IF v_uid IS NULL OR NOT EXISTS (SELECT 1 FROM access.blocks WHERE tenant_id = p_tenant AND removed_at IS NULL AND kind = 'address') THEN RETURN NULL; END IF;
  v_role := access.base_role(p_tenant, v_uid);
  IF v_role IS NULL OR v_role = 'owner' THEN RETURN NULL; END IF;
  v_ip := access.request_ip();
  IF v_ip IS NOT NULL AND EXISTS (SELECT 1 FROM access.blocks b WHERE b.tenant_id = p_tenant AND b.removed_at IS NULL AND b.kind = 'address'
       AND (b.ends_at IS NULL OR b.ends_at > now()) AND v_ip <<= b.address::inet) THEN RETURN 'blocked_ip'; END IF;
  RETURN NULL;
END $function$;

-- An invitation or company sign-on must not bring a blocked person back early
CREATE OR REPLACE FUNCTION access.blocked_member_guard()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF EXISTS (SELECT 1 FROM access.blocks WHERE tenant_id = NEW.tenant_id AND user_id = NEW.user_id AND removed_at IS NULL) THEN
    RAISE EXCEPTION 'Your access to this company is blocked. Ask an owner or admin' USING errcode = '42501';
  END IF;
  RETURN NEW;
END $function$;
CREATE OR REPLACE TRIGGER blocked_member_guard BEFORE INSERT ON public.tenant_members FOR EACH ROW EXECUTE FUNCTION access.blocked_member_guard();

-- Close a block; a person gets their membership back
CREATE OR REPLACE FUNCTION access.block_end(p_id uuid, p_by uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE b access.blocks;
BEGIN
  UPDATE access.blocks SET removed_at = now(), removed_by = p_by WHERE id = p_id AND removed_at IS NULL RETURNING * INTO b;
  IF b.id IS NULL OR b.kind <> 'person' THEN RETURN; END IF;
  INSERT INTO public.tenant_members (tenant_id, user_id, role, created_at) VALUES (b.tenant_id, b.user_id, b.member_role, b.member_since)
  ON CONFLICT (tenant_id, user_id) DO NOTHING;
END $function$;

-- Every 5 minutes: blocks whose end has passed. One failure must not hold up the others.
CREATE OR REPLACE FUNCTION access.blocks_sweep()
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE b record;
BEGIN
  FOR b IN SELECT id, tenant_id, user_id, kind, address FROM access.blocks WHERE removed_at IS NULL AND ends_at <= now() ORDER BY ends_at LIMIT 200 FOR UPDATE SKIP LOCKED LOOP
    BEGIN
      PERFORM access.block_end(b.id, NULL);
      PERFORM access.log(b.tenant_id, 'signin_block_ended', NULL, b.user_id, jsonb_build_object('kind', b.kind, 'address', b.address::text));
    EXCEPTION WHEN others THEN RAISE WARNING 'block % could not end: %', b.id, sqlerrm;
    END;
  END LOOP;
END $function$;

-- Live definition plus the block list first
CREATE OR REPLACE FUNCTION access.ipsso_block(p_tenant uuid)
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
declare v_allow text[]; v_mode text; v_role text; v_ip inet; v_c text;
begin
  v_c := access.block_hit(p_tenant);   -- 8766
  if v_c is not null then return v_c; end if;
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
$function$;

-- Live definition; an open break-glass session doesn't get past a blocked address or a replaced sign-in
CREATE OR REPLACE FUNCTION access.signin_ok(p_tenant uuid)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
declare v_uid uuid := (select auth.uid()); k text; v text; ok boolean; v_why text;
begin
  -- no signed-in person: the helpers already refuse on their own user_id = auth.uid() test
  if p_tenant is null or v_uid is null then return true; end if;
  -- keyed by company, person and two-step level, so a claim swap inside one transaction never reuses a stale answer
  k := 'erpjoy_signin.t' || replace(p_tenant::text, '-', '') || 'u' || replace(v_uid::text, '-', '')
       || coalesce((select auth.jwt()) ->> 'aal', 'aal1');
  v := current_setting(k, true);
  if v = '1' then return true; elsif v = '0' then return false; end if;
  v_why := access.policy_block(p_tenant);
  ok := v_why is null
     or (v_why NOT IN ('blocked_ip', 'session')
         and exists (select 1 from access.break_glass b
                 where b.tenant_id = p_tenant and b.user_id = v_uid and b.closed_at is null and b.ends_at > now()));
  perform set_config(k, case when ok then '1' else '0' end, true);
  return ok;
end $function$;

-- Live definition plus the block message
CREATE OR REPLACE FUNCTION access.deny_message(p_tenant uuid, p_key text)
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_why text := access.policy_block(p_tenant); v_feature text := core.feature_of(split_part(p_key, '.', 1));
  v_life text := access.lifecycle_block(p_tenant, p_key);
BEGIN
  IF v_why = 'blocked_ip' THEN RETURN 'This network address is blocked by your company. Ask an owner'; END IF;   -- 8766
  IF v_why = 'session' THEN RETURN 'This sign-in is blocked because you signed in somewhere else. Sign in again to use this device'; END IF;   -- 8766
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
$function$;

CREATE OR REPLACE FUNCTION access.require_network(p_tenant uuid)
 RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
declare v_why text := access.policy_block(p_tenant);
begin
  if v_why in ('ip', 'sso', 'country', 'blocked_ip', 'session') then
    raise exception '%', access.deny_message(p_tenant, null) using errcode = '42501';
  end if;
end $function$;

-- Every Access change goes through here, so an admin on a blocked address can't change the rules
CREATE OR REPLACE FUNCTION access.require_manager(p_tenant uuid)
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r text := access.base_role(p_tenant, auth.uid());
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change access'; END IF;
  IF access.block_hit(p_tenant) IS NOT NULL THEN   -- 8766
    RAISE EXCEPTION '%', access.deny_message(p_tenant, NULL) USING errcode = '42501';
  END IF;
  RETURN r;
END;
$function$;

-- ---------------------------------------------------------------- screen
CREATE OR REPLACE FUNCTION public.signin_protection(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role text := access.require_manager(p_tenant); r access.lockout_rules;
BEGIN
  SELECT * INTO r FROM access.lockout_rules WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'my_role', v_role, 'my_id', auth.uid(), 'my_ip', host(access.request_ip()),
    'rules', jsonb_build_object('max_tries', coalesce(r.max_tries, 10), 'lock_minutes', coalesce(r.lock_minutes, 15),
      'max_lockouts', coalesce(r.max_lockouts, 3), 'long_lock_minutes', coalesce(r.long_lock_minutes, 1440), 'reset_max', coalesce(r.reset_max, 5)),
    'members', coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', u.email, 'role', m.role) ORDER BY u.email)
       FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant), '[]'::jsonb),
    'blocks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'kind', b.kind,
          'address', CASE WHEN b.address IS NULL THEN NULL WHEN masklen(b.address) = CASE family(b.address) WHEN 4 THEN 32 ELSE 128 END THEN host(b.address) ELSE b.address::text END,
          'email', u.email, 'reason', b.reason, 'ends_at', b.ends_at, 'created_at', b.created_at, 'created_by', c.email,
          'can_remove', v_role = 'owner' OR (b.kind = 'person' AND b.member_role <> 'admin')) ORDER BY b.created_at DESC)
       FROM access.blocks b LEFT JOIN auth.users u ON u.id = b.user_id LEFT JOIN auth.users c ON c.id = b.created_by
       WHERE b.tenant_id = p_tenant AND b.removed_at IS NULL AND (b.kind = 'person' OR b.ends_at IS NULL OR b.ends_at > now())), '[]'::jsonb),
    'locks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'email', l.email, 'address', host(l.ip), 'tries', l.tries,
          'long_lock', l.long_lock, 'started_at', l.started_at, 'ends_at', l.ends_at, 'released_at', l.released_at,
          'released_by', rb.email, 'active', l.released_at IS NULL AND l.ends_at > now()) ORDER BY l.started_at DESC)
       FROM (SELECT x.* FROM security.login_locks x JOIN public.tenant_members m ON m.user_id = x.user_id AND m.tenant_id = p_tenant
             WHERE x.started_at > now() - interval '7 days' OR x.ends_at > now() ORDER BY x.started_at DESC LIMIT 100) l
       LEFT JOIN auth.users rb ON rb.id = l.released_by), '[]'::jsonb));
END $function$;

CREATE OR REPLACE FUNCTION public.signin_protection_save(p_tenant uuid, p_max_tries int, p_lock_minutes int, p_max_lockouts int, p_long_lock_minutes int, p_reset_max int)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM access.require_manager(p_tenant);
  IF p_max_tries IS NULL OR p_max_tries NOT BETWEEN 3 AND 20 THEN RAISE EXCEPTION 'Wrong passwords allowed must be 3 to 20'; END IF;
  IF p_lock_minutes IS NULL OR p_lock_minutes NOT BETWEEN 5 AND 1440 THEN RAISE EXCEPTION 'The lockout must be 5 minutes to 24 hours'; END IF;
  IF p_max_lockouts IS NULL OR p_max_lockouts NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'Lockouts before a longer one must be 1 to 10'; END IF;
  IF p_long_lock_minutes IS NULL OR p_long_lock_minutes NOT BETWEEN 15 AND 10080 THEN RAISE EXCEPTION 'The longer lockout must be 15 minutes to 7 days'; END IF;
  IF p_long_lock_minutes < p_lock_minutes THEN RAISE EXCEPTION 'The longer lockout can''t be shorter than the normal one'; END IF;
  IF p_reset_max IS NULL OR p_reset_max NOT BETWEEN 2 AND 20 THEN RAISE EXCEPTION 'Password resets an hour must be 2 to 20'; END IF;
  INSERT INTO access.lockout_rules (tenant_id, max_tries, lock_minutes, max_lockouts, long_lock_minutes, reset_max, updated_by)
  VALUES (p_tenant, p_max_tries, p_lock_minutes, p_max_lockouts, p_long_lock_minutes, p_reset_max, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET max_tries = excluded.max_tries, lock_minutes = excluded.lock_minutes, max_lockouts = excluded.max_lockouts,
    long_lock_minutes = excluded.long_lock_minutes, reset_max = excluded.reset_max, updated_by = excluded.updated_by, updated_at = now();
  PERFORM access.log(p_tenant, 'lockout_rules_saved', NULL, NULL, jsonb_build_object('max_tries', p_max_tries, 'lock_minutes', p_lock_minutes,
    'max_lockouts', p_max_lockouts, 'long_lock_minutes', p_long_lock_minutes, 'reset_max', p_reset_max));
END $function$;

CREATE OR REPLACE FUNCTION public.signin_block_add(p_tenant uuid, p_kind text, p_address text, p_user uuid, p_reason text, p_ends timestamptz DEFAULT NULL)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role text := access.require_manager(p_tenant); v_target text; v_since timestamp; v_net cidr; v_me inet := access.request_ip(); v_id uuid; v_reason text := btrim(coalesce(p_reason, ''));
BEGIN
  IF length(v_reason) NOT BETWEEN 3 AND 300 THEN RAISE EXCEPTION 'Give a reason (3 to 300 characters)'; END IF;
  IF p_ends IS NOT NULL AND p_ends <= now() THEN RAISE EXCEPTION 'The end date must be in the future'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('signin_block:' || p_tenant, 0));
  IF (SELECT count(*) FROM access.blocks WHERE tenant_id = p_tenant AND removed_at IS NULL AND (ends_at IS NULL OR ends_at > now())) >= 500 THEN
    RAISE EXCEPTION 'The block list is full (500). Remove some first';
  END IF;
  IF p_kind = 'person' THEN
    IF p_user = auth.uid() THEN RAISE EXCEPTION 'You can''t block yourself'; END IF;
    SELECT role, created_at INTO v_target, v_since FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user FOR UPDATE;
    IF v_target IS NULL THEN RAISE EXCEPTION 'That person is not in this company'; END IF;
    IF v_target = 'owner' THEN RAISE EXCEPTION 'Owners can''t be blocked'; END IF;
    IF v_target = 'admin' AND v_role <> 'owner' THEN RAISE EXCEPTION 'Only an owner can block an admin'; END IF;
    -- someone on temporary access comes back with their own role, not the borrowed one
    v_target := coalesce((SELECT e.from_role FROM core.elevations e WHERE e.tenant_id = p_tenant AND e.user_id = p_user AND e.status = 'active' LIMIT 1), v_target);
  ELSIF p_kind = 'address' THEN
    IF v_role <> 'owner' THEN RAISE EXCEPTION 'Only an owner can block an address'; END IF;
    BEGIN v_net := network(btrim(coalesce(p_address, ''))::inet);
    EXCEPTION WHEN others THEN RAISE EXCEPTION 'Use an address like 203.0.113.7 or a range like 203.0.113.0/24'; END;
    IF masklen(v_net) < (CASE family(v_net) WHEN 4 THEN 16 ELSE 32 END) THEN RAISE EXCEPTION 'That range is too wide. The widest is /16 (or /32 for IPv6)'; END IF;
    IF v_me IS NOT NULL AND v_me <<= v_net::inet THEN RAISE EXCEPTION 'That includes your own address %', host(v_me); END IF;
  ELSE RAISE EXCEPTION 'Block an address or a person'; END IF;
  IF EXISTS (SELECT 1 FROM access.blocks WHERE tenant_id = p_tenant AND removed_at IS NULL AND (ends_at IS NULL OR ends_at > now())
              AND ((p_kind = 'person' AND user_id = p_user) OR (p_kind = 'address' AND address = v_net))) THEN
    RAISE EXCEPTION 'That is already blocked. Remove the old block to change it';
  END IF;
  INSERT INTO access.blocks (tenant_id, kind, address, user_id, member_role, member_since, reason, ends_at, created_by)
  VALUES (p_tenant, p_kind, v_net, CASE WHEN p_kind = 'person' THEN p_user END, v_target, v_since, v_reason, p_ends, auth.uid()) RETURNING id INTO v_id;
  IF p_kind = 'person' THEN DELETE FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user; END IF;
  PERFORM access.log(p_tenant, 'signin_block_added', NULL, CASE WHEN p_kind = 'person' THEN p_user END,
    jsonb_build_object('kind', p_kind, 'address', v_net::text, 'reason', v_reason, 'ends_at', p_ends));
  RETURN v_id;
END $function$;

CREATE OR REPLACE FUNCTION public.signin_block_remove(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role text := access.require_manager(p_tenant); b access.blocks;
BEGIN
  SELECT * INTO b FROM access.blocks WHERE id = p_id AND tenant_id = p_tenant AND removed_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That block is already gone'; END IF;
  IF v_role <> 'owner' AND (b.kind = 'address' OR b.member_role = 'admin') THEN RAISE EXCEPTION 'Only an owner can remove this block'; END IF;
  PERFORM access.block_end(p_id, auth.uid());
  PERFORM access.log(p_tenant, 'signin_block_removed', NULL, b.user_id, jsonb_build_object('kind', b.kind, 'address', b.address::text, 'reason', b.reason));
END $function$;

CREATE OR REPLACE FUNCTION public.signin_unlock(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE l security.login_locks;
BEGIN
  PERFORM access.require_manager(p_tenant);
  SELECT x.* INTO l FROM security.login_locks x WHERE x.id = p_id AND x.released_at IS NULL AND x.ends_at > now()
     AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = x.user_id) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That lockout has already ended'; END IF;
  UPDATE security.login_locks SET released_at = now(), released_by = auth.uid() WHERE id = p_id;
  PERFORM access.log(p_tenant, 'signin_unlocked', NULL, l.user_id, jsonb_build_object('address', host(l.ip), 'was_until', l.ends_at));
END $function$;

-- ---------------------------------------------------------------- 4. one sign-in at a time
CREATE OR REPLACE FUNCTION public.signin_session_save(p_tenant uuid, p_single boolean)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF access.require_manager(p_tenant) <> 'owner' THEN RAISE EXCEPTION 'Only an owner can change this'; END IF;
  IF p_single IS NULL THEN RAISE EXCEPTION 'Choose on or off'; END IF;
  INSERT INTO access.lockout_rules (tenant_id, single_session, updated_by) VALUES (p_tenant, p_single, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET single_session = excluded.single_session, updated_by = excluded.updated_by, updated_at = now();
  PERFORM access.log(p_tenant, 'single_session_saved', NULL, NULL, jsonb_build_object('on', p_single));
END $function$;

-- Asked when the app opens. 'replaced' = this sign-in is over. For the newest sign-in, ends the older ones.
CREATE OR REPLACE FUNCTION public.my_signin_state(p_tenant uuid)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_uid uuid := auth.uid(); v_sid text := auth.jwt() ->> 'session_id'; me auth.sessions; v_n int;
BEGIN
  IF v_uid IS NULL OR access.base_role(p_tenant, v_uid) IS NULL THEN RETURN 'ok'; END IF;
  IF access.session_replaced(p_tenant) THEN RETURN 'replaced'; END IF;
  IF NOT EXISTS (SELECT 1 FROM access.lockout_rules WHERE tenant_id = p_tenant AND single_session) THEN RETURN 'ok'; END IF;
  SELECT * INTO me FROM auth.sessions WHERE user_id = v_uid AND id::text = v_sid AND oauth_client_id IS NULL;
  IF NOT FOUND THEN RETURN 'ok'; END IF;
  -- only older ones: a sign-in made while this runs must survive
  DELETE FROM auth.sessions WHERE user_id = v_uid AND oauth_client_id IS NULL AND (created_at, id) < (me.created_at, me.id)
     AND coalesce(aal, 'aal1') <= coalesce(me.aal, 'aal1');
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n > 0 THEN PERFORM access.log(p_tenant, 'older_signins_ended', NULL, v_uid, jsonb_build_object('count', v_n)); END IF;
  RETURN 'ok';
END $function$;

-- ---------------------------------------------------------------- housekeeping and rights
CREATE OR REPLACE FUNCTION security.signin_protection_purge()
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  DELETE FROM security.reset_requests WHERE created_at < now() - interval '2 days';
  DELETE FROM security.login_locks WHERE ends_at < now() - interval '90 days';
$function$;
SELECT cron.schedule('signin-protection-purge', '41 3 * * *', 'select security.signin_protection_purge()')
 WHERE NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'signin-protection-purge');

-- offset minutes, not */5, so it doesn't start with every other 5-minute job
SELECT cron.schedule('signin-blocks-sweep', '3,8,13,18,23,28,33,38,43,48,53,58 * * * *', 'select access.blocks_sweep()')
 WHERE NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'signin-blocks-sweep');

REVOKE ALL ON FUNCTION security.lockout_rule(text), security.login_lock_until(text, inet), security.login_lock_apply(text, inet, uuid),
  security.signin_protection_purge(), access.block_hit(uuid), access.session_replaced(uuid), access.block_end(uuid, uuid),
  access.blocks_sweep(), access.blocked_member_guard() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.guard_reset_check(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.guard_reset_check(text, text, text) TO anon, authenticated;
REVOKE ALL ON FUNCTION public.signin_protection(uuid), public.signin_protection_save(uuid, int, int, int, int, int),
  public.signin_block_add(uuid, text, text, uuid, text, timestamptz), public.signin_block_remove(uuid, uuid), public.signin_unlock(uuid, uuid),
  public.signin_session_save(uuid, boolean), public.my_signin_state(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.signin_protection(uuid), public.signin_protection_save(uuid, int, int, int, int, int),
  public.signin_block_add(uuid, text, text, uuid, text, timestamptz), public.signin_block_remove(uuid, uuid), public.signin_unlock(uuid, uuid),
  public.signin_session_save(uuid, boolean), public.my_signin_state(uuid) TO authenticated;
