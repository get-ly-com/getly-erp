-- 8767: login end dates, blocked emails and sign-in emails. Builds on 8766 (apply that first).
--
-- 1. Login end date (access.member_expiry). When it passes, a sweep turns it into a person block (8766), which takes the
--    membership out, so every membership check refuses them. Within 5 minutes of the date. Never for owners. It still
--    applies after a promotion to admin: better an owner lets them back in than access that never ends.
-- 2. Blocked emails (access.blocked_emails): one address, or everyone at a domain (@example.com). They can't become a
--    member by invitation, company sign-on or any other path (trigger on tenant_members). People who are already
--    members are blocked as a person instead (8766).
-- 3. Emails and in-app notices (access.signin_alert_rules, owner-only, off by default): after repeated lockouts, and when
--    someone signs in from an address they haven't used before. Sent by triggers that can never stop a sign-in.
--    At most 20 of each kind an hour per company. They only see sign-ins made on our sign-in page.

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS access.member_expiry (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  ends_at timestamptz NOT NULL,
  set_by uuid, set_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);
CREATE INDEX IF NOT EXISTS member_expiry_ends ON access.member_expiry (ends_at);

CREATE TABLE IF NOT EXISTS access.blocked_emails (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  pattern text NOT NULL CHECK (pattern = lower(pattern) AND pattern ~ '^[^\s@]{0,200}@[^\s@]+\.[^\s@]+$' AND length(pattern) <= 320),
  reason text NOT NULL CHECK (length(reason) BETWEEN 3 AND 300),
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, pattern)
);

CREATE TABLE IF NOT EXISTS access.signin_alert_rules (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  after_lockouts int CHECK (after_lockouts BETWEEN 1 AND 10),   -- null = off
  new_address boolean NOT NULL DEFAULT false,
  known cidr[] NOT NULL DEFAULT '{}',                           -- never alert for these
  send_to uuid REFERENCES auth.users(id) ON DELETE SET NULL,    -- null = every owner
  updated_by uuid, updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS security.signin_alerts (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid, kind text NOT NULL, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS signin_alerts_tenant ON security.signin_alerts (tenant_id, created_at DESC);

ALTER TABLE access.member_expiry ENABLE ROW LEVEL SECURITY;
ALTER TABLE access.blocked_emails ENABLE ROW LEVEL SECURITY;
ALTER TABLE access.signin_alert_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.signin_alerts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON access.member_expiry, access.blocked_emails, access.signin_alert_rules, security.signin_alerts FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- 1. login end date
CREATE OR REPLACE FUNCTION public.signin_expiry_save(p_tenant uuid, p_user uuid, p_ends timestamptz)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role text := access.require_manager(p_tenant); v_target text := access.base_role(p_tenant, p_user);
BEGIN
  IF p_user = auth.uid() THEN RAISE EXCEPTION 'You can''t change your own end date'; END IF;
  IF v_target IS NULL THEN RAISE EXCEPTION 'That person is not in this company'; END IF;
  IF v_target = 'owner' THEN RAISE EXCEPTION 'Owners can''t have an end date'; END IF;
  IF v_target = 'admin' AND v_role <> 'owner' THEN RAISE EXCEPTION 'Only an owner can set an end date for an admin'; END IF;
  IF p_ends IS NULL THEN
    DELETE FROM access.member_expiry WHERE tenant_id = p_tenant AND user_id = p_user;
  ELSE
    IF p_ends <= now() THEN RAISE EXCEPTION 'The end date must be in the future'; END IF;
    IF p_ends > now() + interval '10 years' THEN RAISE EXCEPTION 'The end date can''t be more than 10 years away'; END IF;
    INSERT INTO access.member_expiry (tenant_id, user_id, ends_at, set_by) VALUES (p_tenant, p_user, p_ends, auth.uid())
    ON CONFLICT (tenant_id, user_id) DO UPDATE SET ends_at = excluded.ends_at, set_by = excluded.set_by, set_at = now();
  END IF;
  PERFORM access.log(p_tenant, 'login_end_date_saved', NULL, p_user, jsonb_build_object('ends_at', p_ends));
END $function$;

CREATE OR REPLACE FUNCTION access.expiry_end(p_tenant uuid, p_user uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role text; v_since timestamp; v_email text; v_open uuid;
BEGIN
  DELETE FROM access.member_expiry WHERE tenant_id = p_tenant AND user_id = p_user AND ends_at <= now();
  IF NOT FOUND THEN RETURN; END IF;
  SELECT role, created_at INTO v_role, v_since FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user FOR UPDATE;
  IF v_role = 'owner' THEN RETURN; END IF;
  IF v_role IS NULL THEN
    -- already blocked for a while: that block must not let them back in now
    UPDATE access.blocks SET ends_at = NULL WHERE tenant_id = p_tenant AND user_id = p_user AND removed_at IS NULL RETURNING id INTO v_open;
    IF v_open IS NULL THEN RETURN; END IF;   -- left the company
  ELSE
    -- someone on temporary access keeps their own role, not the borrowed one (as signin_block_add)
    v_role := coalesce((SELECT e.from_role FROM core.elevations e WHERE e.tenant_id = p_tenant AND e.user_id = p_user AND e.status = 'active' LIMIT 1), v_role);
    INSERT INTO access.blocks (tenant_id, kind, user_id, member_role, member_since, reason)
    VALUES (p_tenant, 'person', p_user, v_role, v_since, 'Login end date passed');
    DELETE FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user;
  END IF;
  PERFORM access.log(p_tenant, 'login_ended', NULL, p_user, '{}'::jsonb);
  SELECT email INTO v_email FROM auth.users WHERE id = p_user;
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, category)
  SELECT p_tenant, m.user_id, 'A login has ended', coalesce(v_email, 'Someone') || ' reached their login end date and can no longer open this company.',
         '/dashboard/security/signin-protection', 'security'
    FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin');
END $function$;

CREATE OR REPLACE FUNCTION access.expiry_sweep()
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE x record;
BEGIN
  -- people who left: a later invitation starts without the old date
  DELETE FROM access.member_expiry e
   WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = e.tenant_id AND m.user_id = e.user_id)
     AND NOT EXISTS (SELECT 1 FROM access.blocks b WHERE b.tenant_id = e.tenant_id AND b.user_id = e.user_id AND b.removed_at IS NULL);
  FOR x IN SELECT tenant_id, user_id FROM access.member_expiry WHERE ends_at <= now() ORDER BY ends_at LIMIT 200 FOR UPDATE SKIP LOCKED LOOP
    BEGIN
      PERFORM access.expiry_end(x.tenant_id, x.user_id);
    EXCEPTION WHEN others THEN RAISE WARNING 'login end date for % in % failed: %', x.user_id, x.tenant_id, sqlerrm;
    END;
  END LOOP;
END $function$;

-- ---------------------------------------------------------------- 2. blocked emails
CREATE OR REPLACE FUNCTION access.email_blocked(p_tenant uuid, p_email text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM access.blocked_emails WHERE tenant_id = p_tenant
                  AND pattern IN (lower(p_email), '@' || split_part(lower(p_email), '@', 2)));
$function$;

CREATE OR REPLACE FUNCTION access.blocked_email_guard()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF access.email_blocked(NEW.tenant_id, (SELECT u.email::text FROM auth.users u WHERE u.id = NEW.user_id)) THEN
    RAISE EXCEPTION 'This email is on the company''s blocked list. An owner or admin can remove it in Sign-in protection' USING errcode = '42501';
  END IF;
  RETURN NEW;
END $function$;
CREATE OR REPLACE TRIGGER blocked_email_guard BEFORE INSERT ON public.tenant_members FOR EACH ROW EXECUTE FUNCTION access.blocked_email_guard();

CREATE OR REPLACE FUNCTION public.signin_email_block_add(p_tenant uuid, p_pattern text, p_reason text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_pattern text := lower(btrim(coalesce(p_pattern, ''))); v_reason text := btrim(coalesce(p_reason, '')); v_id uuid;
BEGIN
  PERFORM access.require_manager(p_tenant);
  IF v_pattern !~ '^[^\s@]{0,200}@[^\s@]+\.[^\s@]+$' OR length(v_pattern) > 320 THEN RAISE EXCEPTION 'Use an email like name@example.com, or @example.com for everyone there'; END IF;
  IF length(v_reason) NOT BETWEEN 3 AND 300 THEN RAISE EXCEPTION 'Give a reason (3 to 300 characters)'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('signin_block:' || p_tenant, 0));
  IF EXISTS (SELECT 1 FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant
              AND v_pattern IN (lower(u.email), '@' || split_part(lower(u.email), '@', 2))) THEN
    RAISE EXCEPTION 'Someone in this company already uses that. Block them as a person instead';
  END IF;
  -- otherwise their block could never end on its date
  IF EXISTS (SELECT 1 FROM access.blocks b JOIN auth.users u ON u.id = b.user_id WHERE b.tenant_id = p_tenant AND b.removed_at IS NULL
              AND v_pattern IN (lower(u.email), '@' || split_part(lower(u.email), '@', 2))) THEN
    RAISE EXCEPTION 'Someone on the block list above already uses that. Their block keeps them out';
  END IF;
  IF (SELECT count(*) FROM access.blocked_emails WHERE tenant_id = p_tenant) >= 500 THEN RAISE EXCEPTION 'The blocked email list is full (500). Remove some first'; END IF;
  INSERT INTO access.blocked_emails (tenant_id, pattern, reason, created_by) VALUES (p_tenant, v_pattern, v_reason, auth.uid())
  ON CONFLICT (tenant_id, pattern) DO NOTHING RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'That is already blocked'; END IF;
  PERFORM access.log(p_tenant, 'signin_email_blocked', NULL, NULL, jsonb_build_object('email', v_pattern, 'reason', v_reason));
  RETURN v_id;
END $function$;

CREATE OR REPLACE FUNCTION public.signin_email_block_remove(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_pattern text;
BEGIN
  PERFORM access.require_manager(p_tenant);
  DELETE FROM access.blocked_emails WHERE id = p_id AND tenant_id = p_tenant RETURNING pattern INTO v_pattern;
  IF v_pattern IS NULL THEN RAISE EXCEPTION 'That is already gone'; END IF;
  PERFORM access.log(p_tenant, 'signin_email_unblocked', NULL, NULL, jsonb_build_object('email', v_pattern));
END $function$;

-- ---------------------------------------------------------------- 3. emails and notices
CREATE OR REPLACE FUNCTION public.signin_alerts_save(p_tenant uuid, p_after_lockouts int, p_new_address boolean, p_known text[], p_send_to uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_known cidr[] := '{}'; v text;
BEGIN
  IF access.require_manager(p_tenant) <> 'owner' THEN RAISE EXCEPTION 'Only an owner can change who is told'; END IF;
  IF p_after_lockouts IS NOT NULL AND p_after_lockouts NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'Lockouts before an email must be 1 to 10'; END IF;
  IF p_send_to IS NOT NULL AND coalesce(access.base_role(p_tenant, p_send_to), '') NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Emails can only go to an owner or admin'; END IF;
  IF coalesce(cardinality(p_known), 0) > 50 THEN RAISE EXCEPTION 'At most 50 known addresses'; END IF;
  FOREACH v IN ARRAY coalesce(p_known, '{}') LOOP
    CONTINUE WHEN btrim(coalesce(v, '')) = '';
    BEGIN v_known := v_known || network(btrim(v)::inet)::cidr;
    EXCEPTION WHEN others THEN RAISE EXCEPTION '% is not an address. Use one like 203.0.113.7 or a range like 203.0.113.0/24', left(btrim(v), 60); END;
  END LOOP;
  INSERT INTO access.signin_alert_rules (tenant_id, after_lockouts, new_address, known, send_to, updated_by)
  VALUES (p_tenant, p_after_lockouts, coalesce(p_new_address, false), v_known, p_send_to, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET after_lockouts = excluded.after_lockouts, new_address = excluded.new_address, known = excluded.known,
    send_to = excluded.send_to, updated_by = excluded.updated_by, updated_at = now();
  PERFORM access.log(p_tenant, 'signin_alerts_saved', NULL, p_send_to, jsonb_build_object('after_lockouts', p_after_lockouts, 'new_address', p_new_address, 'known', v_known::text[]));
END $function$;

-- Notice and email to the chosen person (every owner when none is chosen, or they are no longer an owner or admin)
CREATE OR REPLACE FUNCTION security.signin_tell(p_tenant uuid, p_user uuid, p_kind text, p_title text, p_body text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_to uuid[]; v_emails text[]; v_key text;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('signin_tell:' || p_tenant, 0));
  IF (SELECT count(*) FROM security.signin_alerts WHERE tenant_id = p_tenant AND kind = p_kind AND created_at > now() - interval '1 hour') >= 20 THEN RETURN; END IF;
  SELECT array_agg(m.user_id) INTO v_to FROM public.tenant_members m JOIN access.signin_alert_rules r ON r.tenant_id = m.tenant_id AND r.send_to = m.user_id
   WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin');
  IF v_to IS NULL THEN SELECT array_agg(user_id) INTO v_to FROM public.tenant_members WHERE tenant_id = p_tenant AND role = 'owner'; END IF;
  IF v_to IS NULL THEN RETURN; END IF;
  INSERT INTO security.signin_alerts (tenant_id, user_id, kind) VALUES (p_tenant, p_user, p_kind);
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, category)
  SELECT p_tenant, u, left(p_title, 200), left(p_body, 1000), '/dashboard/security/signin-protection', 'security' FROM unnest(v_to) u;

  SELECT decrypted_secret INTO v_key FROM vault.decrypted_secrets WHERE name = 'resend_api_key' LIMIT 1;
  IF coalesce(v_key, '') = '' THEN RETURN; END IF;
  SELECT array_agg(email::text) INTO v_emails FROM (SELECT email FROM auth.users WHERE id = ANY (v_to) AND email IS NOT NULL LIMIT 20) e;
  IF v_emails IS NULL THEN RETURN; END IF;
  PERFORM net.http_post(url := 'https://api.resend.com/emails',
    body := jsonb_build_object('from', '"ErpJoy Security" <support@erpjoy.com>', 'to', to_jsonb(v_emails), 'subject', left(p_title, 150),
      'text', p_body || E'\n\nSee it here: https://app.erpjoy.com/dashboard/security/signin-protection'),
    headers := jsonb_build_object('Authorization', 'Bearer ' || v_key, 'Content-Type', 'application/json'), timeout_milliseconds := 8000);
END $function$;

CREATE OR REPLACE FUNCTION security.signin_lock_alert()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r record; v_n int;
BEGIN
  -- lockouts from several addresses at once must be counted one after the other, or the limit is stepped over
  PERFORM pg_advisory_xact_lock(hashtextextended('signin_lock_alert:' || NEW.user_id, 0));
  SELECT count(*) INTO v_n FROM security.login_locks WHERE user_id = NEW.user_id AND started_at > now() - interval '24 hours';
  -- once when the limit is reached, and again for every longer lockout
  FOR r IN SELECT a.tenant_id, t.name FROM access.signin_alert_rules a JOIN public.tenant_members m ON m.tenant_id = a.tenant_id AND m.user_id = NEW.user_id
             JOIN public.tenants t ON t.id = a.tenant_id
            WHERE a.after_lockouts IS NOT NULL AND (v_n = a.after_lockouts OR (NEW.long_lock AND v_n > a.after_lockouts)) ORDER BY a.tenant_id LOOP
    PERFORM security.signin_tell(r.tenant_id, NEW.user_id, 'lockout', 'Locked out: ' || NEW.email,
      format('%s was locked out of %s after %s wrong passwords. Lockouts in the last 24 hours: %s. Address: %s. If this was not them, ask them to change their password and turn on two-step sign-in.',
        NEW.email, r.name, NEW.tries, v_n, coalesce(host(NEW.ip), 'unknown')));
  END LOOP;
  RETURN NULL;
EXCEPTION WHEN others THEN RAISE WARNING 'lockout alert failed: %', sqlerrm; RETURN NULL;
END $function$;
CREATE OR REPLACE TRIGGER signin_lock_alert AFTER INSERT ON security.login_locks FOR EACH ROW WHEN (NEW.user_id IS NOT NULL) EXECUTE FUNCTION security.signin_lock_alert();

-- IPv6 devices change the last half of their address all the time, so those compare by /64
CREATE OR REPLACE FUNCTION security.address_group(p_ip inet)
 RETURNS cidr LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$ SELECT network(set_masklen(p_ip, CASE family(p_ip) WHEN 4 THEN 32 ELSE 64 END))::cidr $function$;

CREATE OR REPLACE FUNCTION security.signin_address_alert()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r record; v_email text; v_place text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM access.signin_alert_rules a JOIN public.tenant_members m ON m.tenant_id = a.tenant_id
                  WHERE m.user_id = NEW.user_id AND a.new_address) THEN RETURN NULL; END IF;
  -- the first sign-in we ever see is the starting point, not news
  IF NOT EXISTS (SELECT 1 FROM security.login_events e WHERE e.user_id = NEW.user_id AND e.success AND e.id < NEW.id AND e.ip IS NOT NULL)
     OR EXISTS (SELECT 1 FROM security.login_events e WHERE e.user_id = NEW.user_id AND e.success AND e.id < NEW.id
                 AND security.address_group(e.ip) = security.address_group(NEW.ip)) THEN RETURN NULL; END IF;
  SELECT email INTO v_email FROM auth.users WHERE id = NEW.user_id;
  v_place := nullif(concat_ws(', ', NEW.city, NEW.country), '');
  FOR r IN SELECT a.tenant_id, t.name FROM access.signin_alert_rules a JOIN public.tenant_members m ON m.tenant_id = a.tenant_id AND m.user_id = NEW.user_id
             JOIN public.tenants t ON t.id = a.tenant_id
            WHERE a.new_address AND NOT EXISTS (SELECT 1 FROM unnest(a.known) k WHERE NEW.ip <<= k::inet) ORDER BY a.tenant_id LOOP
    PERFORM security.signin_tell(r.tenant_id, NEW.user_id, 'new_address', 'New sign-in address: ' || coalesce(v_email, 'someone'),
      format('%s, who works in %s, signed in from an address they have not used before: %s%s, at %s UTC. If this was not them, block them in Sign-in protection and ask them to change their password.',
        coalesce(v_email, 'Someone'), r.name, host(NEW.ip), coalesce(' (' || v_place || ')', ''), to_char(NEW.created_at AT TIME ZONE 'UTC', 'DD Mon YYYY HH24:MI')));
  END LOOP;
  RETURN NULL;
EXCEPTION WHEN others THEN RAISE WARNING 'new address alert failed: %', sqlerrm; RETURN NULL;
END $function$;
CREATE OR REPLACE TRIGGER signin_address_alert AFTER INSERT ON security.login_events FOR EACH ROW
  WHEN (NEW.success AND NEW.user_id IS NOT NULL AND NEW.ip IS NOT NULL) EXECUTE FUNCTION security.signin_address_alert();

-- ---------------------------------------------------------------- screen
CREATE OR REPLACE FUNCTION public.signin_protection_more(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE a access.signin_alert_rules;
BEGIN
  PERFORM access.require_manager(p_tenant);
  SELECT * INTO a FROM access.signin_alert_rules WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'single_session', coalesce((SELECT single_session FROM access.lockout_rules WHERE tenant_id = p_tenant), false),
    'alerts', jsonb_build_object('after_lockouts', a.after_lockouts, 'new_address', coalesce(a.new_address, false),
      'send_to', CASE WHEN access.base_role(p_tenant, a.send_to) IN ('owner', 'admin') THEN a.send_to END,
      'known', coalesce((SELECT jsonb_agg(CASE WHEN masklen(k) = CASE family(k) WHEN 4 THEN 32 ELSE 128 END THEN host(k) ELSE k::text END) FROM unnest(a.known) k), '[]'::jsonb)),
    'end_dates', coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', e.user_id, 'email', u.email, 'role', m.role, 'ends_at', e.ends_at) ORDER BY e.ends_at)
       FROM access.member_expiry e JOIN public.tenant_members m ON m.tenant_id = e.tenant_id AND m.user_id = e.user_id JOIN auth.users u ON u.id = e.user_id
       WHERE e.tenant_id = p_tenant), '[]'::jsonb),
    'emails', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'pattern', b.pattern, 'reason', b.reason, 'created_at', b.created_at, 'created_by', c.email) ORDER BY b.created_at DESC)
       FROM access.blocked_emails b LEFT JOIN auth.users c ON c.id = b.created_by WHERE b.tenant_id = p_tenant), '[]'::jsonb));
END $function$;

-- ---------------------------------------------------------------- housekeeping and rights
CREATE OR REPLACE FUNCTION security.signin_protection_purge()
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  DELETE FROM security.reset_requests WHERE created_at < now() - interval '2 days';
  DELETE FROM security.login_locks WHERE ends_at < now() - interval '90 days';
  DELETE FROM security.signin_alerts WHERE created_at < now() - interval '90 days';
$function$;

-- Same job as the block sweep, so there isn't one more 5-minute job. End dates first: an expired person whose block
-- ends in the same run must stay out.
SELECT cron.schedule('signin-blocks-sweep', '3,8,13,18,23,28,33,38,43,48,53,58 * * * *', 'select access.expiry_sweep(); select access.blocks_sweep()');

REVOKE ALL ON FUNCTION access.expiry_end(uuid, uuid), access.expiry_sweep(), access.email_blocked(uuid, text), access.blocked_email_guard(),
  security.signin_tell(uuid, uuid, text, text, text), security.signin_lock_alert(), security.address_group(inet), security.signin_address_alert(),
  security.signin_protection_purge() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.signin_expiry_save(uuid, uuid, timestamptz), public.signin_email_block_add(uuid, text, text),
  public.signin_email_block_remove(uuid, uuid), public.signin_alerts_save(uuid, int, boolean, text[], uuid), public.signin_protection_more(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.signin_expiry_save(uuid, uuid, timestamptz), public.signin_email_block_add(uuid, text, text),
  public.signin_email_block_remove(uuid, uuid), public.signin_alerts_save(uuid, int, boolean, text[], uuid), public.signin_protection_more(uuid) TO authenticated;
