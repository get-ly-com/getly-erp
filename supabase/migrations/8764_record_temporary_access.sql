-- 8764: RECORD ONLY. Puts the temporary-access (core.elevations) code into the repo.
--
-- Found 2026-12-22: the tables and functions below were live in the database but had no migration file, so a
-- rebuilt database would not have them. Copied from the live database as it is today; nothing changes.
-- Safe to run again: tables use IF NOT EXISTS, functions CREATE OR REPLACE with the same bodies.
-- Passkey tables are here too (has_step_up reads them); the passkey functions are in 8766.
--
-- How it works: a viewer or accountant asks for accountant or admin rights for 15 min to 8 h with a reason;
-- another owner or admin approves (or turns it down with a note); the person switches it on, which changes
-- public.tenant_members.role; core.elevation_tick (cron core-elevation-expiry, every 5 min since 8763) puts the
-- role back when the time runs out. Every step goes to access.events. Screen: /dashboard/security/temporary-access.

CREATE TABLE IF NOT EXISTS core.identity_policy (
  tenant_id uuid NOT NULL,
  step_up_roles text[] DEFAULT '{}'::text[] NOT NULL,
  elevation_enabled boolean DEFAULT true NOT NULL,
  elevation_step_up boolean DEFAULT false NOT NULL,
  updated_by uuid,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT identity_policy_pkey PRIMARY KEY (tenant_id),
  CONSTRAINT identity_policy_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE,
  CONSTRAINT identity_policy_step_up_roles_check CHECK ((step_up_roles <@ ARRAY['owner'::text, 'admin'::text, 'accountant'::text, 'viewer'::text]))
);
ALTER TABLE core.identity_policy ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS core.elevations (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  tenant_id uuid NOT NULL,
  user_id uuid NOT NULL,
  from_role text NOT NULL,
  to_role text NOT NULL,
  reason text NOT NULL,
  minutes integer NOT NULL,
  status text DEFAULT 'pending'::text NOT NULL,
  requested_at timestamp with time zone DEFAULT now() NOT NULL,
  decided_by uuid,
  decided_at timestamp with time zone,
  decision_note text,
  activated_at timestamp with time zone,
  ends_at timestamp with time zone,
  ended_at timestamp with time zone,
  ended_by uuid,
  end_reason text,
  CONSTRAINT elevations_pkey PRIMARY KEY (id),
  CONSTRAINT elevations_decided_by_fkey FOREIGN KEY (decided_by) REFERENCES auth.users(id) ON DELETE SET NULL,
  CONSTRAINT elevations_ended_by_fkey FOREIGN KEY (ended_by) REFERENCES auth.users(id) ON DELETE SET NULL,
  CONSTRAINT elevations_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE,
  CONSTRAINT elevations_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE,
  CONSTRAINT elevations_check CHECK ((from_role <> to_role)),
  CONSTRAINT elevations_check1 CHECK ((NOT ((from_role = 'accountant'::text) AND (to_role = 'accountant'::text)))),
  CONSTRAINT elevations_decision_note_check CHECK ((length(decision_note) <= 500)),
  CONSTRAINT elevations_end_reason_check CHECK ((end_reason = ANY (ARRAY['expired'::text, 'revoked'::text, 'ended_by_user'::text, 'role_changed'::text, 'left_company'::text]))),
  CONSTRAINT elevations_from_role_check CHECK ((from_role = ANY (ARRAY['accountant'::text, 'viewer'::text]))),
  CONSTRAINT elevations_minutes_check CHECK (((minutes >= 15) AND (minutes <= 480))),
  CONSTRAINT elevations_reason_check CHECK (((length(btrim(reason)) >= 10) AND (length(btrim(reason)) <= 500))),
  CONSTRAINT elevations_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'active'::text, 'ended'::text, 'rejected'::text, 'cancelled'::text, 'lapsed'::text]))),
  CONSTRAINT elevations_to_role_check CHECK ((to_role = ANY (ARRAY['admin'::text, 'accountant'::text])))
);
ALTER TABLE core.elevations ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS elevations_active_ends ON core.elevations USING btree (ends_at) WHERE (status = 'active'::text);
CREATE INDEX IF NOT EXISTS elevations_tenant_idx ON core.elevations USING btree (tenant_id, requested_at DESC);

CREATE TABLE IF NOT EXISTS core.passkeys (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  user_id uuid NOT NULL,
  credential_id text NOT NULL,
  public_key text NOT NULL,
  alg integer NOT NULL,
  sign_count bigint DEFAULT 0 NOT NULL,
  transports text[] DEFAULT '{}'::text[] NOT NULL,
  backed_up boolean DEFAULT false NOT NULL,
  name text NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  last_used_at timestamp with time zone,
  CONSTRAINT passkeys_alg_check CHECK ((alg = ANY (ARRAY['-7'::integer, '-257'::integer]))),
  CONSTRAINT passkeys_credential_id_check CHECK (((credential_id ~ '^[A-Za-z0-9_-]+$'::text) AND ((length(credential_id) >= 22) AND (length(credential_id) <= 1400)))),
  CONSTRAINT passkeys_credential_id_key UNIQUE (credential_id),
  CONSTRAINT passkeys_name_check CHECK (((length(btrim(name)) >= 1) AND (length(btrim(name)) <= 60))),
  CONSTRAINT passkeys_pkey PRIMARY KEY (id),
  CONSTRAINT passkeys_public_key_check CHECK (((public_key ~ '^[A-Za-z0-9+/]+=*$'::text) AND ((length(public_key) >= 40) AND (length(public_key) <= 2000)))),
  CONSTRAINT passkeys_sign_count_check CHECK ((sign_count >= 0)),
  CONSTRAINT passkeys_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE
);
ALTER TABLE core.passkeys ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS passkeys_user_idx ON core.passkeys USING btree (user_id);

CREATE TABLE IF NOT EXISTS core.passkey_challenges (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  tenant_id uuid NOT NULL,
  user_id uuid NOT NULL,
  kind text NOT NULL,
  challenge text NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  expires_at timestamp with time zone DEFAULT (now() + '00:05:00'::interval) NOT NULL,
  used_at timestamp with time zone,
  CONSTRAINT passkey_challenges_challenge_check CHECK ((challenge ~ '^[A-Za-z0-9_-]{43}$'::text)),
  CONSTRAINT passkey_challenges_kind_check CHECK ((kind = ANY (ARRAY['register'::text, 'auth'::text]))),
  CONSTRAINT passkey_challenges_pkey PRIMARY KEY (id),
  CONSTRAINT passkey_challenges_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE,
  CONSTRAINT passkey_challenges_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE
);
ALTER TABLE core.passkey_challenges ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS passkey_challenges_user_idx ON core.passkey_challenges USING btree (user_id, created_at);

CREATE TABLE IF NOT EXISTS core.passkey_step_ups (
  tenant_id uuid NOT NULL,
  user_id uuid NOT NULL,
  passkey_id uuid,
  verified_at timestamp with time zone DEFAULT now() NOT NULL,
  expires_at timestamp with time zone NOT NULL,
  CONSTRAINT passkey_step_ups_pkey PRIMARY KEY (tenant_id, user_id),
  CONSTRAINT passkey_step_ups_passkey_id_fkey FOREIGN KEY (passkey_id) REFERENCES core.passkeys(id) ON DELETE SET NULL,
  CONSTRAINT passkey_step_ups_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE,
  CONSTRAINT passkey_step_ups_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE
);
ALTER TABLE core.passkey_step_ups ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION core.has_step_up(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT auth.uid() IS NOT NULL AND access.base_role(p_tenant, auth.uid()) IS NOT NULL AND EXISTS (
    SELECT 1 FROM core.passkey_step_ups s
    WHERE s.tenant_id = p_tenant AND s.user_id = auth.uid() AND s.expires_at > now());
$function$;

CREATE OR REPLACE FUNCTION core.elevation_rank(p_role text)
 RETURNS integer LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE p_role WHEN 'viewer' THEN 1 WHEN 'accountant' THEN 2 WHEN 'admin' THEN 3 WHEN 'owner' THEN 4 END;
$function$;

CREATE OR REPLACE FUNCTION core.elevation_active_for(p_tenant uuid, p_user uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM core.elevations WHERE tenant_id = p_tenant AND user_id = p_user AND status = 'active');
$function$;

CREATE OR REPLACE FUNCTION core.elevation_log(e core.elevations, p_kind text, p_extra jsonb DEFAULT '{}'::jsonb)
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  INSERT INTO access.events (tenant_id, user_id, kind, perm_key, target_user, detail)
  VALUES (e.tenant_id, auth.uid(), p_kind, 'security.elevation', e.user_id,
    jsonb_build_object('elevation', e.id, 'from', e.from_role, 'to', e.to_role, 'minutes', e.minutes) || coalesce(p_extra, '{}'::jsonb));
$function$;

CREATE OR REPLACE FUNCTION core.elevation_json(e core.elevations)
 RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT json_build_object('id', e.id, 'user_id', e.user_id,
    'who', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = e.user_id),
    'from_role', e.from_role, 'to_role', e.to_role, 'reason', e.reason, 'minutes', e.minutes, 'status', e.status,
    'requested_at', e.requested_at, 'decided_at', e.decided_at, 'decision_note', e.decision_note,
    'decided_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = e.decided_by),
    'activated_at', e.activated_at, 'ends_at', e.ends_at, 'ended_at', e.ended_at, 'end_reason', e.end_reason,
    'ended_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = e.ended_by),
    'mine', e.user_id = auth.uid());
$function$;

CREATE OR REPLACE FUNCTION core.elevation_close(p_id uuid, p_reason text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE e core.elevations; v_now_role text; v_reason text := p_reason;
BEGIN
  SELECT * INTO e FROM core.elevations WHERE id = p_id AND status = 'active' FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;
  SELECT role INTO v_now_role FROM public.tenant_members WHERE tenant_id = e.tenant_id AND user_id = e.user_id FOR UPDATE;
  IF v_now_role IS NULL THEN
    v_reason := 'left_company';
  ELSIF v_now_role = e.to_role THEN
    UPDATE public.tenant_members SET role = e.from_role WHERE tenant_id = e.tenant_id AND user_id = e.user_id AND role = e.to_role;
  ELSE
    v_reason := 'role_changed';
  END IF;
  UPDATE core.elevations SET status = 'ended', ended_at = now(), ended_by = auth.uid(), end_reason = v_reason
  WHERE id = e.id RETURNING * INTO e;
  PERFORM core.elevation_log(e, 'elevation_ended', jsonb_build_object('reason', v_reason, 'role_now', coalesce(
    CASE WHEN v_reason IN ('expired', 'revoked', 'ended_by_user') THEN e.from_role ELSE v_now_role END, 'none')));
END;
$function$;

CREATE OR REPLACE FUNCTION core.elevation_sweep(p_tenant uuid)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r record; v_n integer := 0;
BEGIN
  FOR r IN SELECT id FROM core.elevations
           WHERE status = 'active' AND ends_at <= now() AND (p_tenant IS NULL OR tenant_id = p_tenant)
           ORDER BY ends_at LIMIT 500 LOOP
    PERFORM core.elevation_close(r.id, 'expired');
    v_n := v_n + 1;
  END LOOP;
  UPDATE core.elevations SET status = 'lapsed', ended_at = now(), end_reason = NULL
  WHERE status = 'approved' AND decided_at < now() - interval '24 hours' AND (p_tenant IS NULL OR tenant_id = p_tenant);
  UPDATE core.elevations SET status = 'lapsed', ended_at = now()
  WHERE status = 'pending' AND requested_at < now() - interval '7 days' AND (p_tenant IS NULL OR tenant_id = p_tenant);
  RETURN v_n;
END;
$function$;

CREATE OR REPLACE FUNCTION core.elevation_tick()
 RETURNS integer LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT core.elevation_sweep(NULL);
$function$;

CREATE OR REPLACE FUNCTION core.elevation_request(p_tenant uuid, p_to_role text, p_minutes integer, p_reason text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_role text := access.base_role(p_tenant, auth.uid());
  e core.elevations;
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  PERFORM core.elevation_sweep(p_tenant);
  IF NOT coalesce((SELECT elevation_enabled FROM core.identity_policy WHERE tenant_id = p_tenant), true) THEN
    RAISE EXCEPTION 'Your company has switched off temporary access requests';
  END IF;
  IF p_to_role NOT IN ('admin', 'accountant') THEN RAISE EXCEPTION 'You can ask for accountant or admin access only'; END IF;
  IF v_role NOT IN ('viewer', 'accountant') THEN RAISE EXCEPTION 'Your role (%) already has this access or more', v_role; END IF;
  IF core.elevation_rank(p_to_role) <= core.elevation_rank(v_role) THEN RAISE EXCEPTION 'Ask for a role higher than your own (%)', v_role; END IF;
  IF p_minutes IS NULL OR p_minutes NOT BETWEEN 15 AND 480 THEN RAISE EXCEPTION 'Choose between 15 minutes and 8 hours'; END IF;
  IF length(btrim(coalesce(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN RAISE EXCEPTION 'Say why you need it (10 to 500 characters)'; END IF;
  IF EXISTS (SELECT 1 FROM core.elevations WHERE tenant_id = p_tenant AND user_id = auth.uid() AND status IN ('pending', 'approved', 'active')) THEN
    RAISE EXCEPTION 'You already have an open request. Finish or cancel it first.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id <> auth.uid() AND m.role IN ('owner', 'admin')
                 AND NOT core.elevation_active_for(p_tenant, m.user_id)) THEN
    RAISE EXCEPTION 'There is no other owner or admin to approve this';
  END IF;
  INSERT INTO core.elevations (tenant_id, user_id, from_role, to_role, reason, minutes)
  VALUES (p_tenant, auth.uid(), v_role, p_to_role, btrim(p_reason), p_minutes)
  RETURNING * INTO e;
  PERFORM core.elevation_log(e, 'elevation_requested', jsonb_build_object('reason', e.reason));
  RETURN e.id;
END;
$function$;

CREATE OR REPLACE FUNCTION core.elevation_decide(p_tenant uuid, p_id uuid, p_approve boolean, p_note text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_role text := access.base_role(p_tenant, auth.uid());
  e core.elevations;
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  IF v_role NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can approve temporary access'; END IF;
  IF core.elevation_active_for(p_tenant, auth.uid()) THEN RAISE EXCEPTION 'You are on temporary access yourself, so you can''t approve others'; END IF;
  IF length(coalesce(p_note, '')) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  SELECT * INTO e FROM core.elevations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That request was not found'; END IF;
  IF e.user_id = auth.uid() THEN RAISE EXCEPTION 'You can''t approve your own request'; END IF;
  IF e.status <> 'pending' THEN RAISE EXCEPTION 'That request is no longer waiting'; END IF;
  IF p_approve AND coalesce((SELECT elevation_step_up FROM core.identity_policy WHERE tenant_id = p_tenant), false)
     AND NOT core.has_step_up(p_tenant) THEN
    RAISE EXCEPTION 'Your company asks for a passkey check before approving. Confirm with your passkey, then approve.';
  END IF;
  IF NOT p_approve AND length(btrim(coalesce(p_note, ''))) = 0 THEN RAISE EXCEPTION 'Say why you are turning it down'; END IF;
  UPDATE core.elevations SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, decided_by = auth.uid(), decided_at = now(),
    decision_note = nullif(btrim(coalesce(p_note, '')), ''), ended_at = CASE WHEN p_approve THEN NULL ELSE now() END
  WHERE id = e.id RETURNING * INTO e;
  PERFORM core.elevation_log(e, CASE WHEN p_approve THEN 'elevation_approved' ELSE 'elevation_rejected' END,
    jsonb_build_object('note', e.decision_note));
END;
$function$;

CREATE OR REPLACE FUNCTION core.elevation_activate(p_tenant uuid, p_id uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_role text := access.base_role(p_tenant, auth.uid());
  e core.elevations;
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  PERFORM core.elevation_sweep(p_tenant);
  SELECT * INTO e FROM core.elevations WHERE id = p_id AND tenant_id = p_tenant AND user_id = auth.uid() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That request was not found'; END IF;
  IF e.status <> 'approved' THEN RAISE EXCEPTION 'Only an approved request can be switched on'; END IF;
  IF coalesce((SELECT elevation_step_up FROM core.identity_policy WHERE tenant_id = p_tenant), false) AND NOT core.has_step_up(p_tenant) THEN
    RAISE EXCEPTION 'Your company asks for a passkey check first. Confirm with your passkey, then switch it on.';
  END IF;
  -- The role must still be the one the request was made from
  UPDATE public.tenant_members SET role = e.to_role WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role = e.from_role;
  IF NOT FOUND THEN
    UPDATE core.elevations SET status = 'lapsed', ended_at = now(), end_reason = 'role_changed' WHERE id = e.id;
    RAISE EXCEPTION 'Your role changed since you asked, so this approval no longer applies. Ask again if you still need it.';
  END IF;
  UPDATE core.elevations SET status = 'active', activated_at = now(), ends_at = now() + make_interval(mins => e.minutes)
  WHERE id = e.id RETURNING * INTO e;
  PERFORM core.elevation_log(e, 'elevation_activated', jsonb_build_object('ends_at', e.ends_at));
  RETURN json_build_object('role', e.to_role, 'ends_at', e.ends_at);
END;
$function$;

CREATE OR REPLACE FUNCTION core.elevation_end(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_role text := access.base_role(p_tenant, auth.uid());
  e core.elevations;
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  SELECT * INTO e FROM core.elevations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That request was not found'; END IF;
  IF e.user_id <> auth.uid() AND (v_role NOT IN ('owner', 'admin') OR core.elevation_active_for(p_tenant, auth.uid())) THEN
    RAISE EXCEPTION 'Only the person, an owner or an admin can end this';
  END IF;
  IF e.status = 'active' THEN
    PERFORM core.elevation_close(e.id, CASE WHEN e.user_id = auth.uid() THEN 'ended_by_user' ELSE 'revoked' END);
  ELSIF e.status IN ('pending', 'approved') THEN
    UPDATE core.elevations SET status = 'cancelled', ended_at = now(), ended_by = auth.uid(),
      end_reason = CASE WHEN e.user_id = auth.uid() THEN NULL ELSE 'revoked' END
    WHERE id = e.id RETURNING * INTO e;
    PERFORM core.elevation_log(e, 'elevation_cancelled', '{}'::jsonb);
  ELSE
    RAISE EXCEPTION 'That request is already closed';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION core.elevation_list(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_role text := access.base_role(p_tenant, auth.uid());
  v_approver boolean;
  pol core.identity_policy;
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  PERFORM core.elevation_sweep(p_tenant);  -- revert on read
  v_role := access.base_role(p_tenant, auth.uid());
  v_approver := v_role IN ('owner', 'admin') AND NOT core.elevation_active_for(p_tenant, auth.uid());
  SELECT * INTO pol FROM core.identity_policy WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'role', v_role,
    'can_approve', v_approver,
    'can_manage', v_role IN ('owner', 'admin'),
    'enabled', coalesce(pol.elevation_enabled, true),
    'needs_step_up', coalesce(pol.elevation_step_up, false),
    'has_step_up', core.has_step_up(p_tenant),
    'mine', (SELECT coalesce(json_agg(core.elevation_json(e) ORDER BY e.requested_at DESC), '[]'::json)
             FROM (SELECT * FROM core.elevations WHERE tenant_id = p_tenant AND user_id = auth.uid() ORDER BY requested_at DESC LIMIT 50) e),
    'pending', CASE WHEN v_role IN ('owner', 'admin') THEN (SELECT coalesce(json_agg(core.elevation_json(e) ORDER BY e.requested_at), '[]'::json)
             FROM core.elevations e WHERE e.tenant_id = p_tenant AND e.status = 'pending') ELSE '[]'::json END,
    'active', CASE WHEN v_role IN ('owner', 'admin') THEN (SELECT coalesce(json_agg(core.elevation_json(e) ORDER BY e.ends_at), '[]'::json)
             FROM core.elevations e WHERE e.tenant_id = p_tenant AND e.status IN ('active', 'approved')) ELSE '[]'::json END,
    'history', CASE WHEN v_role IN ('owner', 'admin') THEN (SELECT coalesce(json_agg(core.elevation_json(e) ORDER BY e.requested_at DESC), '[]'::json)
             FROM (SELECT * FROM core.elevations WHERE tenant_id = p_tenant AND status IN ('ended', 'rejected', 'cancelled', 'lapsed')
                   ORDER BY requested_at DESC LIMIT 100) e) ELSE '[]'::json END);
END;
$function$;

-- Who may call what (as live): the screen's five functions and has_step_up; the rest are internal.
REVOKE ALL ON FUNCTION core.elevation_close(uuid, text), core.elevation_sweep(uuid), core.elevation_tick(),
  core.elevation_active_for(uuid, uuid), core.elevation_log(core.elevations, text, jsonb), core.elevation_json(core.elevations)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION core.elevation_request(uuid, text, integer, text), core.elevation_decide(uuid, uuid, boolean, text),
  core.elevation_activate(uuid, uuid), core.elevation_end(uuid, uuid), core.elevation_list(uuid), core.has_step_up(uuid) TO authenticated;
