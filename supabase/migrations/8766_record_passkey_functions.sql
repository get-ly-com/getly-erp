-- 8766: RECORD ONLY. The passkey functions, live in the database with no migration file (found 2026-12-22).
-- Copied from live as they are; nothing changes. Tables are in 8764. Live state: 0 passkeys, no screen and no
-- server code calls passkey_srv_* yet (they verify nothing themselves; a server must check the WebAuthn
-- signature, then call them with the service role).

CREATE OR REPLACE FUNCTION core.passkey_new_challenge()
 RETURNS text LANGUAGE sql SET search_path TO ''
AS $function$
  SELECT translate(rtrim(encode(extensions.gen_random_bytes(32), 'base64'), '='), '+/', '-_');
$function$;

CREATE OR REPLACE FUNCTION core.passkey_log(p_tenant uuid, p_user uuid, p_kind text, p_detail jsonb)
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  INSERT INTO access.events (tenant_id, user_id, kind, perm_key, target_user, detail)
  VALUES (p_tenant, p_user, p_kind, 'security.passkeys', p_user, coalesce(p_detail, '{}'::jsonb));
$function$;

CREATE OR REPLACE FUNCTION core.passkey_step_up_required(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce((SELECT access.base_role(p_tenant, auth.uid()) = ANY (p.step_up_roles)
                   FROM core.identity_policy p WHERE p.tenant_id = p_tenant), false);
$function$;

CREATE OR REPLACE FUNCTION core.passkey_register_begin(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_role text := access.base_role(p_tenant, auth.uid());
  v_id uuid;
  v_challenge text := core.passkey_new_challenge();
  v_email text;
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  IF (SELECT count(*) FROM core.passkeys WHERE user_id = auth.uid()) >= 10 THEN
    RAISE EXCEPTION 'You already have 10 passkeys. Remove one you no longer use first.';
  END IF;
  -- Someone with a two-step code must have verified it in this session
  IF EXISTS (SELECT 1 FROM auth.mfa_factors f WHERE f.user_id = auth.uid() AND f.status = 'verified')
     AND coalesce(auth.jwt()->>'aal', 'aal1') <> 'aal2' THEN
    RAISE EXCEPTION 'Enter your two-step sign-in code on the Security page first, then add the passkey.';
  END IF;
  -- Someone who already has a passkey must confirm with it before adding another
  IF EXISTS (SELECT 1 FROM core.passkeys WHERE user_id = auth.uid()) AND NOT core.has_step_up(p_tenant) THEN
    RAISE EXCEPTION 'Confirm with one of your existing passkeys first, then add the new one.';
  END IF;
  DELETE FROM core.passkey_challenges WHERE user_id = auth.uid() AND (expires_at < now() - interval '1 day' OR used_at < now() - interval '1 day');
  IF (SELECT count(*) FROM core.passkey_challenges WHERE user_id = auth.uid() AND created_at > now() - interval '10 minutes') >= 20 THEN
    RAISE EXCEPTION 'Too many tries in a few minutes. Wait a little and try again.';
  END IF;
  INSERT INTO core.passkey_challenges (tenant_id, user_id, kind, challenge) VALUES (p_tenant, auth.uid(), 'register', v_challenge)
  RETURNING id INTO v_id;
  SELECT u.email INTO v_email FROM auth.users u WHERE u.id = auth.uid();
  RETURN json_build_object(
    'challenge_id', v_id,
    'challenge', v_challenge,
    'user_id', translate(rtrim(encode(uuid_send(auth.uid()), 'base64'), '='), '+/', '-_'),
    'user_name', coalesce(v_email, auth.uid()::text),
    'exclude', (SELECT coalesce(json_agg(json_build_object('id', p.credential_id, 'transports', p.transports)), '[]'::json)
                FROM core.passkeys p WHERE p.user_id = auth.uid()));
END;
$function$;

CREATE OR REPLACE FUNCTION core.passkey_auth_begin(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_role text := access.base_role(p_tenant, auth.uid());
  v_id uuid;
  v_challenge text := core.passkey_new_challenge();
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  IF NOT EXISTS (SELECT 1 FROM core.passkeys WHERE user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You have no passkey yet. Add one first.';
  END IF;
  IF (SELECT count(*) FROM core.passkey_challenges WHERE user_id = auth.uid() AND created_at > now() - interval '10 minutes') >= 20 THEN
    RAISE EXCEPTION 'Too many tries in a few minutes. Wait a little and try again.';
  END IF;
  INSERT INTO core.passkey_challenges (tenant_id, user_id, kind, challenge) VALUES (p_tenant, auth.uid(), 'auth', v_challenge)
  RETURNING id INTO v_id;
  RETURN json_build_object('challenge_id', v_id, 'challenge', v_challenge,
    'allow', (SELECT json_agg(json_build_object('id', p.credential_id, 'transports', p.transports)) FROM core.passkeys p WHERE p.user_id = auth.uid()));
END;
$function$;

CREATE OR REPLACE FUNCTION core.passkey_list(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role text := access.base_role(p_tenant, auth.uid());
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  RETURN json_build_object(
    'role', v_role,
    'required', core.passkey_step_up_required(p_tenant),
    'step_up_until', (SELECT s.expires_at FROM core.passkey_step_ups s WHERE s.tenant_id = p_tenant AND s.user_id = auth.uid() AND s.expires_at > now()),
    'can_manage', v_role IN ('owner', 'admin'),
    'passkeys', (SELECT coalesce(json_agg(json_build_object('id', p.id, 'name', p.name, 'created_at', p.created_at,
        'last_used_at', p.last_used_at, 'transports', p.transports, 'backed_up', p.backed_up) ORDER BY p.created_at), '[]'::json)
      FROM core.passkeys p WHERE p.user_id = auth.uid()));
END;
$function$;

CREATE OR REPLACE FUNCTION core.passkey_rename(p_tenant uuid, p_id uuid, p_name text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role text := access.base_role(p_tenant, auth.uid());
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  IF length(btrim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 60 THEN RAISE EXCEPTION 'Give the passkey a name of up to 60 characters'; END IF;
  UPDATE core.passkeys SET name = btrim(p_name) WHERE id = p_id AND user_id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'That passkey was not found'; END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION core.passkey_remove(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role text := access.base_role(p_tenant, auth.uid()); v_name text;
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  IF NOT core.has_step_up(p_tenant) THEN
    RAISE EXCEPTION 'Confirm with a passkey first (any of yours), then remove it.';
  END IF;
  DELETE FROM core.passkeys WHERE id = p_id AND user_id = auth.uid() RETURNING name INTO v_name;
  IF NOT FOUND THEN RAISE EXCEPTION 'That passkey was not found'; END IF;
  PERFORM access.log(p_tenant, 'passkey_removed', 'security.passkeys', auth.uid(), jsonb_build_object('name', v_name));
END;
$function$;

CREATE OR REPLACE FUNCTION core.passkey_policy_get(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role text := access.base_role(p_tenant, auth.uid()); pol core.identity_policy;
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  IF v_role NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can see the passkey policy'; END IF;
  SELECT * INTO pol FROM core.identity_policy WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'step_up_roles', coalesce(pol.step_up_roles, '{}'),
    'elevation_enabled', coalesce(pol.elevation_enabled, true),
    'elevation_step_up', coalesce(pol.elevation_step_up, false),
    'updated_at', pol.updated_at,
    'members', (SELECT coalesce(json_agg(json_build_object('user_id', m.user_id, 'email', u.email, 'role', m.role,
        'passkeys', (SELECT count(*) FROM core.passkeys p WHERE p.user_id = m.user_id),
        'last_used_at', (SELECT max(p.last_used_at) FROM core.passkeys p WHERE p.user_id = m.user_id)) ORDER BY m.role, u.email), '[]'::json)
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant));
END;
$function$;

CREATE OR REPLACE FUNCTION core.passkey_policy_set(p_tenant uuid, p_roles text[], p_elevation_enabled boolean, p_elevation_step_up boolean)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_role text := access.base_role(p_tenant, auth.uid());
  v_roles text[] := ARRAY(SELECT DISTINCT r FROM unnest(coalesce(p_roles, '{}')) r ORDER BY r);
  v_old core.identity_policy;
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  IF v_role NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change the passkey policy'; END IF;
  IF NOT (v_roles <@ ARRAY['owner', 'admin', 'accountant', 'viewer']) THEN RAISE EXCEPTION 'Unknown role in the list'; END IF;
  -- Whoever the current policy covers must confirm with a passkey to change it
  PERFORM core.require_step_up(p_tenant);
  -- Turning it on for your own role needs your own passkey first, so you can't lock yourself out
  IF v_role = ANY (v_roles) AND NOT EXISTS (SELECT 1 FROM core.passkeys WHERE user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Add a passkey for yourself before requiring one for your own role (%).', v_role;
  END IF;
  SELECT * INTO v_old FROM core.identity_policy WHERE tenant_id = p_tenant;
  INSERT INTO core.identity_policy (tenant_id, step_up_roles, elevation_enabled, elevation_step_up, updated_by, updated_at)
  VALUES (p_tenant, v_roles, coalesce(p_elevation_enabled, true), coalesce(p_elevation_step_up, false), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET step_up_roles = EXCLUDED.step_up_roles, elevation_enabled = EXCLUDED.elevation_enabled,
    elevation_step_up = EXCLUDED.elevation_step_up, updated_by = EXCLUDED.updated_by, updated_at = now();
  PERFORM access.log(p_tenant, 'passkey_policy_changed', 'security.passkeys', NULL, jsonb_build_object(
    'from', jsonb_build_object('roles', coalesce(v_old.step_up_roles, '{}'), 'elevation_enabled', coalesce(v_old.elevation_enabled, true),
                               'elevation_step_up', coalesce(v_old.elevation_step_up, false)),
    'to', jsonb_build_object('roles', v_roles, 'elevation_enabled', coalesce(p_elevation_enabled, true),
                             'elevation_step_up', coalesce(p_elevation_step_up, false))));
END;
$function$;

CREATE OR REPLACE FUNCTION core.passkey_reset_member(p_tenant uuid, p_user uuid)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role text := access.base_role(p_tenant, auth.uid()); v_count integer;
BEGIN
  IF auth.uid() IS NULL OR v_role IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  IF v_role <> 'owner' THEN RAISE EXCEPTION 'Only an owner can clear someone''s passkeys'; END IF;
  IF p_user = auth.uid() THEN RAISE EXCEPTION 'Remove your own passkeys from your passkey list instead'; END IF;
  IF access.base_role(p_tenant, p_user) IS NULL THEN RAISE EXCEPTION 'That person is not in this company'; END IF;
  PERFORM core.require_step_up(p_tenant);
  DELETE FROM core.passkeys WHERE user_id = p_user;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  DELETE FROM core.passkey_step_ups WHERE user_id = p_user;
  PERFORM access.log(p_tenant, 'passkeys_reset', 'security.passkeys', p_user, jsonb_build_object('removed', v_count));
  RETURN v_count;
END;
$function$;

CREATE OR REPLACE FUNCTION core.passkey_srv_load(p_challenge uuid, p_user uuid, p_credential_id text)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE c core.passkey_challenges; k core.passkeys;
BEGIN
  SELECT * INTO c FROM core.passkey_challenges WHERE id = p_challenge AND user_id = p_user;
  IF NOT FOUND OR c.used_at IS NOT NULL OR c.expires_at < now() THEN
    RAISE EXCEPTION 'This passkey request has run out. Try again.';
  END IF;
  IF access.base_role(c.tenant_id, p_user) IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  IF c.kind = 'auth' THEN
    SELECT * INTO k FROM core.passkeys WHERE credential_id = p_credential_id AND user_id = p_user;
    IF NOT FOUND THEN RAISE EXCEPTION 'That passkey is not registered to you'; END IF;
  END IF;
  RETURN json_build_object('kind', c.kind, 'challenge', c.challenge, 'tenant_id', c.tenant_id,
    'passkey', CASE WHEN k.id IS NOT NULL THEN json_build_object('id', k.id, 'public_key', k.public_key, 'alg', k.alg, 'sign_count', k.sign_count) END);
END;
$function$;

CREATE OR REPLACE FUNCTION core.passkey_srv_register(p_challenge uuid, p_user uuid, p_credential_id text, p_public_key text, p_alg integer, p_sign_count bigint, p_transports text[], p_name text, p_backed_up boolean)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE c core.passkey_challenges; v_id uuid;
BEGIN
  UPDATE core.passkey_challenges SET used_at = now()
  WHERE id = p_challenge AND user_id = p_user AND kind = 'register' AND used_at IS NULL AND expires_at >= now()
  RETURNING * INTO c;
  IF NOT FOUND THEN RAISE EXCEPTION 'This passkey request has run out. Try again.'; END IF;
  IF access.base_role(c.tenant_id, p_user) IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  IF (SELECT count(*) FROM core.passkeys WHERE user_id = p_user) >= 10 THEN RAISE EXCEPTION 'You already have 10 passkeys'; END IF;
  IF EXISTS (SELECT 1 FROM core.passkeys WHERE credential_id = p_credential_id) THEN
    RAISE EXCEPTION 'This passkey is already registered';
  END IF;
  INSERT INTO core.passkeys (user_id, credential_id, public_key, alg, sign_count, transports, backed_up, name)
  VALUES (p_user, p_credential_id, p_public_key, p_alg, greatest(coalesce(p_sign_count, 0), 0),
    ARRAY(SELECT DISTINCT t FROM unnest(coalesce(p_transports, '{}')) t WHERE t IN ('usb', 'nfc', 'ble', 'internal', 'hybrid', 'smart-card') LIMIT 6),
    coalesce(p_backed_up, false), left(coalesce(nullif(btrim(p_name), ''), 'Passkey'), 60))
  RETURNING id INTO v_id;
  PERFORM core.passkey_log(c.tenant_id, p_user, 'passkey_added', jsonb_build_object('name', left(coalesce(nullif(btrim(p_name), ''), 'Passkey'), 60), 'alg', p_alg));
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION core.passkey_srv_auth_finish(p_challenge uuid, p_user uuid, p_passkey uuid, p_sign_count bigint)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE c core.passkey_challenges; k core.passkeys; v_until timestamptz := now() + interval '10 minutes';
BEGIN
  UPDATE core.passkey_challenges SET used_at = now()
  WHERE id = p_challenge AND user_id = p_user AND kind = 'auth' AND used_at IS NULL AND expires_at >= now()
  RETURNING * INTO c;
  IF NOT FOUND THEN RAISE EXCEPTION 'This passkey request has run out. Try again.'; END IF;
  IF access.base_role(c.tenant_id, p_user) IS NULL THEN RAISE EXCEPTION 'Not a member of this company'; END IF;
  SELECT * INTO k FROM core.passkeys WHERE id = p_passkey AND user_id = p_user FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That passkey is not registered to you'; END IF;
  -- Checked again here, under the row lock, so two answers racing can't both pass
  IF NOT ((k.sign_count = 0 AND coalesce(p_sign_count, 0) = 0) OR p_sign_count > k.sign_count) THEN
    PERFORM core.passkey_log(c.tenant_id, p_user, 'passkey_counter_warning', jsonb_build_object('name', k.name, 'stored', k.sign_count, 'got', p_sign_count));
    RAISE EXCEPTION 'This passkey may have been copied (its counter went backwards). Remove it and add it again.';
  END IF;
  UPDATE core.passkeys SET sign_count = greatest(coalesce(p_sign_count, 0), 0), last_used_at = now() WHERE id = k.id;
  INSERT INTO core.passkey_step_ups (tenant_id, user_id, passkey_id, verified_at, expires_at)
  VALUES (c.tenant_id, p_user, k.id, now(), v_until)
  ON CONFLICT (tenant_id, user_id) DO UPDATE SET passkey_id = EXCLUDED.passkey_id, verified_at = now(), expires_at = EXCLUDED.expires_at;
  PERFORM core.passkey_log(c.tenant_id, p_user, 'passkey_step_up', jsonb_build_object('name', k.name, 'until', v_until));
  RETURN json_build_object('until', v_until, 'tenant_id', c.tenant_id);
END;
$function$;

-- Who may call what (as live): server-only functions stay with the service role.
REVOKE ALL ON FUNCTION core.passkey_log(uuid, uuid, text, jsonb), core.passkey_new_challenge(),
  core.passkey_srv_load(uuid, uuid, text), core.passkey_srv_register(uuid, uuid, text, text, integer, bigint, text[], text, boolean),
  core.passkey_srv_auth_finish(uuid, uuid, uuid, bigint) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION core.passkey_auth_begin(uuid), core.passkey_list(uuid), core.passkey_policy_get(uuid),
  core.passkey_policy_set(uuid, text[], boolean, boolean), core.passkey_register_begin(uuid), core.passkey_remove(uuid, uuid),
  core.passkey_rename(uuid, uuid, text), core.passkey_reset_member(uuid, uuid), core.passkey_step_up_required(uuid) TO authenticated;
