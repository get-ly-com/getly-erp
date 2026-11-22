-- 922f: SCIM 2.0 provisioning (Google Workspace, Microsoft Entra ID, Okta) - Setup > User provisioning
--
-- An owner or admin makes a provisioning token on /saas/setup/provisioning and pastes it, with the endpoint
-- https://<host>/api/scim/v2, into their identity provider. Only a SHA-256 hash of the token is stored; the token
-- itself is shown once. The identity provider then creates, updates and deactivates users through the API route
-- frontend/pages/api/scim/v2/[[...path]].ts, which calls public.scim_call with the token.
--
-- What provisioning does, and does not do:
--   * Creating an active user calls the existing public.invite_member (role from the token, accountant or viewer;
--     never admin). The person gets a normal company invite and joins by signing in to Get-ly with that email.
--     If they are already a member, the SCIM record is just linked to them.
--   * Deactivating (active=false) or deleting a user calls the existing public.remove_member, and revokes any
--     pending invite with public.revoke_invite. Owners and admins can't be removed this way (those functions refuse).
--   * It never creates a Get-ly login, an auth user or any account anywhere else. Groups are not supported.
--   The invite and remove functions run as the owner or admin who made the token (their claims are set for the
--   call only), so their checks and the Access layer apply exactly as they do in the app. If that person is no
--   longer an owner or admin, the token stops working.
--
-- Tables: core.scim_tokens, core.scim_users (one per provisioned identity), core.scim_events (call log).
-- Delete path: core.scim_token_revoke (tokens), core.scim_unlink (drops a SCIM record, keeps the member).

CREATE TABLE core.scim_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 80),
  token_hash TEXT NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  token_hint TEXT NOT NULL CHECK (length(token_hint) = 4),
  default_role TEXT NOT NULL DEFAULT 'viewer' CHECK (default_role IN ('accountant', 'viewer')),
  created_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_used_at TIMESTAMPTZ,
  revoked_at TIMESTAMPTZ,
  revoked_by UUID REFERENCES auth.users(id) ON DELETE SET NULL
);
CREATE INDEX scim_tokens_tenant ON core.scim_tokens (tenant_id);
CREATE INDEX scim_tokens_created_by ON core.scim_tokens (created_by);
CREATE INDEX scim_tokens_revoked_by ON core.scim_tokens (revoked_by);

CREATE TABLE core.scim_users (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  token_id UUID REFERENCES core.scim_tokens(id) ON DELETE SET NULL,
  external_id TEXT CHECK (length(external_id) <= 200),
  user_name TEXT NOT NULL CHECK (user_name ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND length(user_name) <= 254),
  given_name TEXT CHECK (length(given_name) <= 100),
  family_name TEXT CHECK (length(family_name) <= 100),
  display_name TEXT CHECK (length(display_name) <= 200),
  active BOOLEAN NOT NULL DEFAULT true,
  role TEXT NOT NULL DEFAULT 'viewer' CHECK (role IN ('accountant', 'viewer')),
  invite_id UUID REFERENCES public.tenant_invites(id) ON DELETE SET NULL,
  user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  last_error TEXT CHECK (length(last_error) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, user_name)
);
CREATE UNIQUE INDEX scim_users_external ON core.scim_users (tenant_id, external_id) WHERE external_id IS NOT NULL;
CREATE INDEX scim_users_token ON core.scim_users (token_id);
CREATE INDEX scim_users_invite ON core.scim_users (invite_id);
CREATE INDEX scim_users_user ON core.scim_users (user_id);

CREATE TABLE core.scim_events (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  token_id UUID REFERENCES core.scim_tokens(id) ON DELETE SET NULL,
  op TEXT NOT NULL,
  user_name TEXT,
  status INT NOT NULL,
  detail TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX scim_events_tenant ON core.scim_events (tenant_id, created_at DESC);
CREATE INDEX scim_events_token ON core.scim_events (token_id);

ALTER TABLE core.scim_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.scim_users ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.scim_events ENABLE ROW LEVEL SECURITY;
-- Owners and admins only; reads go through core.scim_admin. token_hash is never returned by an RPC.
CREATE POLICY admins_only ON core.scim_tokens FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.tenant_members m
  WHERE m.tenant_id = scim_tokens.tenant_id AND m.user_id = (SELECT auth.uid()) AND m.role IN ('owner', 'admin')));
CREATE POLICY admins_only ON core.scim_users FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.tenant_members m
  WHERE m.tenant_id = scim_users.tenant_id AND m.user_id = (SELECT auth.uid()) AND m.role IN ('owner', 'admin')));
CREATE POLICY admins_only ON core.scim_events FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.tenant_members m
  WHERE m.tenant_id = scim_events.tenant_id AND m.user_id = (SELECT auth.uid()) AND m.role IN ('owner', 'admin')));
REVOKE ALL ON core.scim_tokens, core.scim_users, core.scim_events FROM PUBLIC, anon, authenticated;
GRANT SELECT (id, tenant_id, name, token_hint, default_role, created_by, created_at, last_used_at, revoked_at, revoked_by) ON core.scim_tokens TO authenticated;
GRANT SELECT ON core.scim_users, core.scim_events TO authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON core.scim_users FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

CREATE FUNCTION core.scim_require_admin(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, true, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'Only owners and admins can manage user provisioning');
END $$;

-- ============================================================ admin page
CREATE FUNCTION core.scim_admin(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM core.scim_require_admin(p_tenant);
  RETURN json_build_object(
    'tokens', (SELECT coalesce(json_agg(json_build_object('id', t.id, 'name', t.name, 'hint', t.token_hint, 'default_role', t.default_role,
        'created_by', grc.person_name(t.created_by), 'created_at', t.created_at, 'last_used_at', t.last_used_at, 'revoked_at', t.revoked_at,
        'owner_ok', EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = t.tenant_id AND m.user_id = t.created_by AND m.role IN ('owner', 'admin')),
        'users', (SELECT count(*) FROM core.scim_users u WHERE u.token_id = t.id))
        ORDER BY (t.revoked_at IS NULL) DESC, t.created_at DESC), '[]'::json)
      FROM core.scim_tokens t WHERE t.tenant_id = p_tenant),
    'users', (SELECT coalesce(json_agg(json_build_object('id', u.id, 'user_name', u.user_name, 'external_id', u.external_id,
        'name', coalesce(nullif(u.display_name, ''), nullif(btrim(coalesce(u.given_name, '') || ' ' || coalesce(u.family_name, '')), ''), u.user_name),
        'active', u.active, 'role', u.role, 'last_error', u.last_error, 'updated_at', u.updated_at,
        'state', CASE WHEN m.user_id IS NOT NULL THEN 'member'
                      WHEN i.id IS NOT NULL AND i.expires_at > now() THEN 'invited'
                      WHEN i.id IS NOT NULL THEN 'invite_expired'
                      WHEN u.active THEN 'not_joined' ELSE 'removed' END,
        'member_role', m.role)
        ORDER BY u.active DESC, u.user_name), '[]'::json)
      FROM core.scim_users u
      LEFT JOIN LATERAL (SELECT tm.user_id, tm.role FROM public.tenant_members tm JOIN auth.users au ON au.id = tm.user_id
                         WHERE tm.tenant_id = u.tenant_id AND lower(au.email) = u.user_name LIMIT 1) m ON true
      LEFT JOIN LATERAL (SELECT ti.id, ti.expires_at FROM public.tenant_invites ti WHERE ti.tenant_id = u.tenant_id AND ti.email = u.user_name
                         AND ti.accepted_at IS NULL ORDER BY ti.created_at DESC LIMIT 1) i ON true
      WHERE u.tenant_id = p_tenant),
    'events', (SELECT coalesce(json_agg(json_build_object('id', e.id, 'op', e.op, 'user_name', e.user_name, 'status', e.status, 'detail', e.detail,
        'created_at', e.created_at, 'token', t.name) ORDER BY e.id DESC), '[]'::json)
      FROM (SELECT * FROM core.scim_events WHERE tenant_id = p_tenant ORDER BY id DESC LIMIT 100) e LEFT JOIN core.scim_tokens t ON t.id = e.token_id)
  );
END $$;

CREATE FUNCTION core.scim_token_create(p_tenant UUID, p_name TEXT, p_role TEXT DEFAULT 'viewer')
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_token TEXT := 'gly_scim_' || encode(extensions.gen_random_bytes(32), 'hex'); v_id UUID; v_name TEXT := btrim(coalesce(p_name, ''));
BEGIN
  PERFORM core.scim_require_admin(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only an owner or admin can make a token, because invites and removals run as them';
  END IF;
  IF length(v_name) = 0 OR length(v_name) > 80 THEN RAISE EXCEPTION 'Name the token, for example Microsoft Entra'; END IF;
  IF coalesce(p_role, 'viewer') NOT IN ('accountant', 'viewer') THEN RAISE EXCEPTION 'New people can join as accountant or viewer'; END IF;
  IF (SELECT count(*) FROM core.scim_tokens WHERE tenant_id = p_tenant AND revoked_at IS NULL) >= 5 THEN RAISE EXCEPTION 'Revoke an old token first (up to 5 at a time)'; END IF;
  INSERT INTO core.scim_tokens (tenant_id, name, token_hash, token_hint, default_role, created_by)
    VALUES (p_tenant, v_name, encode(extensions.digest(v_token, 'sha256'), 'hex'), right(v_token, 4), coalesce(p_role, 'viewer'), auth.uid())
    RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id, 'token', v_token);
END $$;

CREATE FUNCTION core.scim_token_revoke(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM core.scim_require_admin(p_tenant);
  UPDATE core.scim_tokens SET revoked_at = now(), revoked_by = auth.uid() WHERE id = p_id AND tenant_id = p_tenant AND revoked_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Token not found'; END IF;
END $$;

CREATE FUNCTION core.scim_unlink(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM core.scim_require_admin(p_tenant);
  DELETE FROM core.scim_users WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- ============================================================ SCIM helpers
CREATE FUNCTION core.scim_error(p_status INT, p_detail TEXT, p_type TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT jsonb_build_object('status', p_status, 'body', jsonb_strip_nulls(jsonb_build_object(
    'schemas', jsonb_build_array('urn:ietf:params:scim:api:messages:2.0:Error'), 'status', p_status::text, 'detail', p_detail, 'scimType', p_type)));
$$;

CREATE FUNCTION core.scim_user_json(u core.scim_users, p_base TEXT)
RETURNS JSONB LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object(
    'schemas', jsonb_build_array('urn:ietf:params:scim:schemas:core:2.0:User'),
    'id', u.id, 'externalId', u.external_id, 'userName', u.user_name,
    'name', CASE WHEN u.given_name IS NOT NULL OR u.family_name IS NOT NULL THEN jsonb_strip_nulls(jsonb_build_object('givenName', u.given_name, 'familyName', u.family_name)) END,
    'displayName', u.display_name, 'active', u.active,
    'emails', jsonb_build_array(jsonb_build_object('value', u.user_name, 'type', 'work', 'primary', true)),
    'meta', jsonb_build_object('resourceType', 'User', 'created', to_char(u.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
      'lastModified', to_char(u.updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
      'version', 'W/"' || (extract(epoch FROM u.updated_at) * 1000)::bigint || '"',
      'location', CASE WHEN p_base IS NOT NULL THEN p_base || '/Users/' || u.id END)));
$$;

-- SCIM booleans arrive as true, "true" or "True"
CREATE FUNCTION core.scim_bool(p JSONB, p_default BOOLEAN)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p IS NULL OR jsonb_typeof(p) = 'null' THEN p_default
              WHEN jsonb_typeof(p) = 'boolean' THEN (p)::text::boolean
              WHEN lower(p #>> '{}') IN ('true', '1') THEN true
              WHEN lower(p #>> '{}') IN ('false', '0') THEN false
              ELSE p_default END;
$$;

-- Read the user fields from a SCIM User body into a flat object
CREATE FUNCTION core.scim_fields(p JSONB)
RETURNS JSONB LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'userName', lower(btrim(coalesce(
      CASE WHEN coalesce(p->>'userName', '') ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN p->>'userName' END,
      (SELECT e->>'value' FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p->'emails') = 'array' THEN p->'emails' ELSE '[]'::jsonb END) e
        ORDER BY (e->>'primary')::text = 'true' DESC, (e->>'type') = 'work' DESC LIMIT 1),
      p->>'userName', ''))),
    'externalId', nullif(btrim(coalesce(p->>'externalId', '')), ''),
    'givenName', nullif(btrim(coalesce(p #>> '{name,givenName}', '')), ''),
    'familyName', nullif(btrim(coalesce(p #>> '{name,familyName}', '')), ''),
    'displayName', nullif(btrim(coalesce(p->>'displayName', '')), ''),
    'active', p->'active');
$$;

-- Make the company membership match the SCIM record. Runs as the token owner (claims already set).
CREATE FUNCTION core.scim_sync(p_id UUID)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE u core.scim_users; v_member UUID; v_member_role TEXT; v_invite UUID; r RECORD;
BEGIN
  SELECT * INTO u FROM core.scim_users WHERE id = p_id;
  SELECT tm.user_id, tm.role INTO v_member, v_member_role FROM public.tenant_members tm JOIN auth.users au ON au.id = tm.user_id
    WHERE tm.tenant_id = u.tenant_id AND lower(au.email) = u.user_name LIMIT 1;
  IF u.active THEN
    IF v_member IS NOT NULL THEN
      UPDATE core.scim_users SET user_id = v_member, last_error = NULL WHERE id = p_id;
      RETURN 'member';
    END IF;
    SELECT id INTO v_invite FROM public.tenant_invites WHERE tenant_id = u.tenant_id AND email = u.user_name AND accepted_at IS NULL AND expires_at > now()
      ORDER BY created_at DESC LIMIT 1;
    IF v_invite IS NULL THEN
      v_invite := public.invite_member(u.tenant_id, u.user_name, u.role);
    END IF;
    UPDATE core.scim_users SET invite_id = v_invite, last_error = NULL WHERE id = p_id;
    RETURN 'invited';
  END IF;
  -- Deactivated: take them out of the company and cancel any pending invite
  IF v_member IS NOT NULL THEN
    PERFORM public.remove_member(u.tenant_id, v_member);
  END IF;
  FOR r IN SELECT id FROM public.tenant_invites WHERE tenant_id = u.tenant_id AND email = u.user_name AND accepted_at IS NULL LOOP
    PERFORM public.revoke_invite(u.tenant_id, r.id);
  END LOOP;
  UPDATE core.scim_users SET invite_id = NULL, last_error = NULL WHERE id = p_id;
  RETURN 'removed';
END $$;

-- ============================================================ the SCIM endpoint (called by the API route with the bearer token)
-- p_op: list | get | create | replace | patch | delete. Returns {status, body}.
CREATE FUNCTION public.scim_call(p_token TEXT, p_op TEXT, p_id TEXT DEFAULT NULL, p_data JSONB DEFAULT '{}'::jsonb)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t core.scim_tokens;
  u core.scim_users;
  v_base TEXT := nullif(p_data->>'_base', '');
  v_body JSONB := coalesce(p_data->'body', '{}'::jsonb);
  v_old_sub TEXT := current_setting('request.jwt.claim.sub', true);
  v_old_claims TEXT := current_setting('request.jwt.claims', true);
  v_result JSONB;
  v_f JSONB; v_new JSONB; v_op JSONB; v_path TEXT; v_value JSONB; v_kind TEXT;
  v_filter TEXT; v_attr TEXT; v_val TEXT; v_start INT; v_count INT; v_total INT;
  v_uid UUID;
  v_user_name TEXT;
  v_was_active BOOLEAN;
BEGIN
  IF p_token IS NULL OR p_token !~ '^gly_scim_[0-9a-f]{64}$' THEN RETURN core.scim_error(401, 'Use the provisioning token from Get-ly as the bearer token'); END IF;
  SELECT * INTO t FROM core.scim_tokens WHERE token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') AND revoked_at IS NULL;
  IF NOT FOUND THEN RETURN core.scim_error(401, 'This token isn''t valid or has been revoked'); END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = t.tenant_id AND user_id = t.created_by AND role IN ('owner', 'admin')) THEN
    RETURN core.scim_error(401, 'The person who made this token is no longer an owner or admin. Make a new token in Get-ly.');
  END IF;
  UPDATE core.scim_tokens SET last_used_at = now() WHERE id = t.id AND (last_used_at IS NULL OR last_used_at < now() - interval '1 minute');

  IF p_id IS NOT NULL AND p_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN core.scim_error(404, 'User not found');
  END IF;
  IF p_id IS NOT NULL THEN
    SELECT * INTO u FROM core.scim_users WHERE id = p_id::uuid AND tenant_id = t.tenant_id;
    IF NOT FOUND THEN RETURN core.scim_error(404, 'User not found'); END IF;
  END IF;

  -- Act as the token owner for the invite and remove functions
  PERFORM set_config('request.jwt.claim.sub', t.created_by::text, true);
  PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', t.created_by, 'role', 'authenticated')::text, true);

  BEGIN
    IF p_op = 'list' THEN
      v_filter := nullif(btrim(coalesce(p_data->>'filter', '')), '');
      IF v_filter IS NOT NULL THEN
        v_attr := lower(substring(v_filter FROM '(?i)^\s*(userName|externalId|emails\.value|emails\[type eq "work"\]\.value|id)\s+eq\s+"'));
        v_val := substring(v_filter FROM '(?i)\s+eq\s+"((?:[^"\\]|\\.)*)"\s*$');
        IF v_attr IS NULL OR v_val IS NULL THEN
          v_result := core.scim_error(400, 'Only filters like userName eq "a@b.com" or externalId eq "x" are supported', 'invalidFilter');
        END IF;
        v_val := replace(v_val, '\"', '"');
      END IF;
      IF v_result IS NULL THEN
        v_start := greatest(coalesce(nullif(p_data->>'startIndex', '')::int, 1), 1);
        v_count := least(greatest(coalesce(nullif(p_data->>'count', '')::int, 100), 0), 200);
        SELECT count(*) INTO v_total FROM core.scim_users s WHERE s.tenant_id = t.tenant_id
          AND (v_attr IS NULL
            OR (v_attr IN ('username', 'emails.value', 'emails[type eq "work"].value') AND s.user_name = lower(v_val))
            OR (v_attr = 'externalid' AND s.external_id = v_val)
            OR (v_attr = 'id' AND s.id::text = lower(v_val)));
        v_result := jsonb_build_object('status', 200, 'body', jsonb_build_object(
          'schemas', jsonb_build_array('urn:ietf:params:scim:api:messages:2.0:ListResponse'),
          'totalResults', v_total, 'startIndex', v_start, 'itemsPerPage', least(v_count, greatest(v_total - v_start + 1, 0)),
          'Resources', coalesce((SELECT jsonb_agg(core.scim_user_json(x.su, v_base) ORDER BY (x.su).user_name)
            FROM (SELECT s AS su FROM core.scim_users s WHERE s.tenant_id = t.tenant_id
                    AND (v_attr IS NULL
                      OR (v_attr IN ('username', 'emails.value', 'emails[type eq "work"].value') AND s.user_name = lower(v_val))
                      OR (v_attr = 'externalid' AND s.external_id = v_val)
                      OR (v_attr = 'id' AND s.id::text = lower(v_val)))
                  ORDER BY s.user_name OFFSET v_start - 1 LIMIT v_count) x), '[]'::jsonb)));
      END IF;

    ELSIF p_op = 'get' THEN
      v_result := jsonb_build_object('status', 200, 'body', core.scim_user_json(u, v_base));

    ELSIF p_op = 'create' THEN
      v_f := core.scim_fields(v_body);
      v_user_name := v_f->>'userName';
      IF v_user_name !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(v_user_name) > 254 THEN
        v_result := core.scim_error(400, 'userName (or the primary email) must be an email address', 'invalidValue');
      ELSIF EXISTS (SELECT 1 FROM core.scim_users WHERE tenant_id = t.tenant_id AND user_name = v_user_name) THEN
        v_result := core.scim_error(409, 'A user with this userName is already provisioned', 'uniqueness');
      ELSIF v_f->>'externalId' IS NOT NULL AND EXISTS (SELECT 1 FROM core.scim_users WHERE tenant_id = t.tenant_id AND external_id = v_f->>'externalId') THEN
        v_result := core.scim_error(409, 'A user with this externalId is already provisioned', 'uniqueness');
      ELSE
        INSERT INTO core.scim_users (tenant_id, token_id, external_id, user_name, given_name, family_name, display_name, active, role)
          VALUES (t.tenant_id, t.id, left(v_f->>'externalId', 200), v_user_name, left(v_f->>'givenName', 100), left(v_f->>'familyName', 100),
                  left(v_f->>'displayName', 200), core.scim_bool(v_f->'active', true), t.default_role)
          RETURNING * INTO u;
        PERFORM core.scim_sync(u.id);
        SELECT * INTO u FROM core.scim_users WHERE id = u.id;
        v_result := jsonb_build_object('status', 201, 'body', core.scim_user_json(u, v_base));
      END IF;

    ELSIF p_op IN ('replace', 'patch') THEN
      -- Start from the current record as SCIM, apply the change, then save the result
      v_new := core.scim_user_json(u, NULL) - 'meta' - 'schemas' - 'id';
      IF p_op = 'replace' THEN
        v_new := v_body;
      ELSE
        IF jsonb_typeof(v_body->'Operations') <> 'array' THEN
          RAISE EXCEPTION USING MESSAGE = 'scim400:Send PATCH Operations as an array';
        END IF;
        FOR v_op IN SELECT * FROM jsonb_array_elements(v_body->'Operations') LOOP
          v_kind := lower(coalesce(v_op->>'op', ''));
          v_path := nullif(btrim(coalesce(v_op->>'path', '')), '');
          v_value := v_op->'value';
          IF v_kind NOT IN ('add', 'replace', 'remove') THEN RAISE EXCEPTION USING MESSAGE = 'scim400:Unknown PATCH op'; END IF;
          IF v_path IS NULL THEN
            IF jsonb_typeof(v_value) <> 'object' THEN RAISE EXCEPTION USING MESSAGE = 'scim400:A PATCH without a path needs an object value'; END IF;
            -- Entra sends name.givenName style keys at the top level
            v_new := v_new || (v_value - 'name.givenName' - 'name.familyName');
            IF v_value ? 'name.givenName' THEN v_new := jsonb_set(v_new, '{name}', coalesce(v_new->'name', '{}'::jsonb) || jsonb_build_object('givenName', v_value->'name.givenName')); END IF;
            IF v_value ? 'name.familyName' THEN v_new := jsonb_set(v_new, '{name}', coalesce(v_new->'name', '{}'::jsonb) || jsonb_build_object('familyName', v_value->'name.familyName')); END IF;
          ELSE
            v_path := lower(v_path);
            IF v_path = 'active' THEN v_new := v_new || jsonb_build_object('active', CASE WHEN v_kind = 'remove' THEN 'false'::jsonb ELSE v_value END);
            ELSIF v_path = 'username' THEN v_new := v_new || jsonb_build_object('userName', v_value);
            ELSIF v_path = 'externalid' THEN v_new := v_new || jsonb_build_object('externalId', CASE WHEN v_kind = 'remove' THEN 'null'::jsonb ELSE v_value END);
            ELSIF v_path = 'displayname' THEN v_new := v_new || jsonb_build_object('displayName', CASE WHEN v_kind = 'remove' THEN 'null'::jsonb ELSE v_value END);
            ELSIF v_path = 'name.givenname' THEN v_new := jsonb_set(v_new, '{name}', coalesce(v_new->'name', '{}'::jsonb) || jsonb_build_object('givenName', CASE WHEN v_kind = 'remove' THEN 'null'::jsonb ELSE v_value END));
            ELSIF v_path = 'name.familyname' THEN v_new := jsonb_set(v_new, '{name}', coalesce(v_new->'name', '{}'::jsonb) || jsonb_build_object('familyName', CASE WHEN v_kind = 'remove' THEN 'null'::jsonb ELSE v_value END));
            ELSIF v_path = 'name' AND jsonb_typeof(v_value) = 'object' THEN v_new := v_new || jsonb_build_object('name', coalesce(v_new->'name', '{}'::jsonb) || v_value);
            ELSIF v_path ~ '^emails' THEN
              IF jsonb_typeof(v_value) = 'array' THEN v_new := v_new || jsonb_build_object('emails', v_value);
              ELSIF jsonb_typeof(v_value) = 'string' THEN v_new := v_new || jsonb_build_object('emails', jsonb_build_array(jsonb_build_object('value', v_value, 'primary', true)));
              END IF;
            ELSE
              NULL; -- Other attributes (title, phone numbers, addresses, groups) aren't kept; accept and ignore them
            END IF;
          END IF;
        END LOOP;
      END IF;

      v_f := core.scim_fields(v_new);
      -- A PATCH that only changes active keeps the stored userName
      IF p_op = 'patch' AND NOT (v_new ? 'userName') THEN v_f := jsonb_set(v_f, '{userName}', to_jsonb(u.user_name)); END IF;
      v_user_name := v_f->>'userName';
      IF v_user_name !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(v_user_name) > 254 THEN
        RAISE EXCEPTION USING MESSAGE = 'scim400:userName (or the primary email) must be an email address';
      END IF;
      IF v_user_name <> u.user_name THEN
        IF EXISTS (SELECT 1 FROM core.scim_users WHERE tenant_id = t.tenant_id AND user_name = v_user_name AND id <> u.id) THEN
          RAISE EXCEPTION USING MESSAGE = 'scim409:A user with this userName is already provisioned';
        END IF;
        IF EXISTS (SELECT 1 FROM public.tenant_members tm JOIN auth.users au ON au.id = tm.user_id WHERE tm.tenant_id = t.tenant_id AND lower(au.email) = u.user_name) THEN
          RAISE EXCEPTION USING MESSAGE = 'scim400:This person has already joined with ' || u.user_name || '. Change their email in Get-ly, then update it here.';
        END IF;
        -- Not joined yet: cancel the old invite before inviting the new address
        FOR v_op IN SELECT to_jsonb(ti.id) FROM public.tenant_invites ti WHERE ti.tenant_id = t.tenant_id AND ti.email = u.user_name AND ti.accepted_at IS NULL LOOP
          PERFORM public.revoke_invite(t.tenant_id, (v_op #>> '{}')::uuid);
        END LOOP;
      END IF;
      IF v_f->>'externalId' IS NOT NULL AND EXISTS (SELECT 1 FROM core.scim_users WHERE tenant_id = t.tenant_id AND external_id = v_f->>'externalId' AND id <> u.id) THEN
        RAISE EXCEPTION USING MESSAGE = 'scim409:A user with this externalId is already provisioned';
      END IF;
      v_was_active := u.active;
      UPDATE core.scim_users SET user_name = v_user_name, external_id = left(v_f->>'externalId', 200),
        given_name = left(v_f->>'givenName', 100), family_name = left(v_f->>'familyName', 100), display_name = left(v_f->>'displayName', 200),
        active = core.scim_bool(v_f->'active', CASE WHEN p_op = 'replace' THEN true ELSE u.active END), updated_at = now()
      WHERE id = u.id RETURNING * INTO u;
      IF u.active IS DISTINCT FROM v_was_active OR u.active THEN
        PERFORM core.scim_sync(u.id);
      END IF;
      SELECT * INTO u FROM core.scim_users WHERE id = u.id;
      v_result := jsonb_build_object('status', 200, 'body', core.scim_user_json(u, v_base));

    ELSIF p_op = 'delete' THEN
      UPDATE core.scim_users SET active = false, updated_at = now() WHERE id = u.id;
      PERFORM core.scim_sync(u.id);
      DELETE FROM core.scim_users WHERE id = u.id AND tenant_id = t.tenant_id;
      v_result := jsonb_build_object('status', 204, 'body', NULL);

    ELSE
      v_result := core.scim_error(404, 'Not found');
    END IF;
  EXCEPTION WHEN others THEN
    -- Everything in this block is undone. Errors from invite and remove come back as a plain message.
    v_result := CASE
      WHEN SQLERRM LIKE 'scim409:%' THEN core.scim_error(409, substr(SQLERRM, 9), 'uniqueness')
      WHEN SQLERRM LIKE 'scim400:%' THEN core.scim_error(400, substr(SQLERRM, 9), 'invalidValue')
      WHEN SQLSTATE IN ('P0001', '42501') THEN core.scim_error(400, SQLERRM)
      WHEN SQLSTATE IN ('22P02', '22007', '22008', '22023') THEN core.scim_error(400, 'One of the values isn''t valid', 'invalidValue')
      ELSE core.scim_error(500, 'Something went wrong. Try again.') END;
    IF u.id IS NOT NULL THEN
      UPDATE core.scim_users SET last_error = left(v_result #>> '{body,detail}', 500) WHERE id = u.id;
    END IF;
  END;

  PERFORM set_config('request.jwt.claim.sub', coalesce(v_old_sub, ''), true);
  PERFORM set_config('request.jwt.claims', coalesce(v_old_claims, ''), true);

  INSERT INTO core.scim_events (tenant_id, token_id, op, user_name, status, detail)
  VALUES (t.tenant_id, t.id, p_op, coalesce(v_user_name, u.user_name), (v_result->>'status')::int,
          CASE WHEN (v_result->>'status')::int >= 400 THEN left(v_result #>> '{body,detail}', 500) END);
  DELETE FROM core.scim_events WHERE tenant_id = t.tenant_id AND created_at < now() - interval '90 days';
  RETURN v_result;
END $$;

REVOKE EXECUTE ON FUNCTION core.scim_require_admin(UUID), core.scim_admin(UUID), core.scim_token_create(UUID, TEXT, TEXT), core.scim_token_revoke(UUID, UUID),
  core.scim_unlink(UUID, UUID), core.scim_error(INT, TEXT, TEXT), core.scim_user_json(core.scim_users, TEXT), core.scim_bool(JSONB, BOOLEAN),
  core.scim_fields(JSONB), core.scim_sync(UUID), public.scim_call(TEXT, TEXT, TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.scim_admin(UUID), core.scim_token_create(UUID, TEXT, TEXT), core.scim_token_revoke(UUID, UUID), core.scim_unlink(UUID, UUID) TO authenticated;
-- The endpoint is called with the anon key from the API route; the bearer token is the only key
GRANT EXECUTE ON FUNCTION public.scim_call(TEXT, TEXT, TEXT, JSONB) TO anon;

NOTIFY pgrst, 'reload schema';
