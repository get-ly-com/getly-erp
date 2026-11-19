-- Access Brain: one permission engine for every module (all 5 phases of the permission plan).
--
-- Additive only. public.tenant_members.role (owner / admin / accountant / viewer) keeps working everywhere
-- and becomes the BASE TIER of each member. On top of it this adds:
--   P1 Core    : permission catalogue (module.action keys), custom roles with inheritance, member roles,
--                access.can() resolver, append-only access event log.
--   P2 Depth   : scopes (own/team/branch/company/group), record conditions (jsonb), field rules
--                (hide / mask / read-only), per-user overrides, view-as (effective permissions of anyone).
--   P3 Control : segregation-of-duties rules on permission keys, just-in-time access requests,
--                delegation while away, break-glass, security policy (MFA per tier, hours, IP list).
--   P4 Brain   : explain(why can X do Y), role draft from a job title, least-privilege advisor
--                (unused grants, toxic combos, too many owners, after-hours and bulk-export anomalies).
--   P5 Scale   : industry role templates (one-click install), access review campaigns with sign-off.
-- Tables live in schema "access" (not exposed). The app calls public.access_* functions.
-- Rule order: deny beats allow; break-glass beats everything except the tenant kill switch.

CREATE SCHEMA IF NOT EXISTS access;
REVOKE ALL ON SCHEMA access FROM PUBLIC, anon, authenticated;

-- ------------------------------------------------------------------ catalogue
CREATE TABLE access.permissions (
  key text PRIMARY KEY CHECK (key ~ '^[a-z_]+\.[a-z_]+$'),
  module text NOT NULL,
  action text NOT NULL,
  label text NOT NULL,
  sensitive boolean NOT NULL DEFAULT false
);

INSERT INTO access.permissions (key, module, action, label, sensitive)
SELECT m.module || '.' || a.action, m.module, a.action,
       initcap(replace(a.action, '_', ' ')) || ' in ' || m.label,
       a.action IN ('delete', 'export', 'approve', 'manage') OR m.module IN ('payroll', 'access', 'banking')
FROM (VALUES
  ('accounting', 'Accounting'), ('finance', 'Finance'), ('banking', 'Banking'), ('spend', 'Spend'),
  ('revenue', 'Revenue'), ('subscriptions', 'Subscriptions'), ('crm', 'CRM'), ('marketing', 'Marketing'),
  ('social', 'Social'), ('shop', 'Shop'), ('commerce', 'Point of sale'), ('inventory', 'Inventory'),
  ('manufacturing', 'Manufacturing'), ('projects', 'Projects'), ('field', 'Field service'),
  ('hr', 'HR'), ('payroll', 'Payroll'), ('compensation', 'Compensation'), ('workforce', 'Workforce'),
  ('scheduler', 'Scheduler'), ('travel', 'Travel'), ('docs', 'Documents'), ('chat', 'Chat'),
  ('discuss', 'Team chat'), ('video', 'Video'), ('analytics', 'Analytics'), ('brain', 'Brain'),
  ('governance', 'Governance'), ('partners', 'Partners'), ('integrations', 'Integrations'),
  ('iot', 'IoT'), ('api', 'API'), ('einvoice', 'E-invoicing'), ('team', 'Team'), ('access', 'Access control')
) AS m(module, label)
CROSS JOIN (VALUES ('view'), ('create'), ('edit'), ('delete'), ('approve'), ('export'), ('manage')) AS a(action);

-- ------------------------------------------------------------------ roles
CREATE TABLE access.roles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid REFERENCES public.tenants(id) ON DELETE CASCADE, -- null = template
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 2 AND 60),
  description text,
  tier text NOT NULL DEFAULT 'staff' CHECK (tier IN ('super_admin', 'admin', 'manager', 'staff', 'external', 'agent')),
  inherits_from uuid REFERENCES access.roles(id) ON DELETE SET NULL,
  industry text,                 -- templates only
  mfa_required boolean NOT NULL DEFAULT false,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX roles_tenant_name ON access.roles (coalesce(tenant_id, '00000000-0000-0000-0000-000000000000'::uuid), lower(name), coalesce(industry, ''));

CREATE TABLE access.role_permissions (
  role_id uuid NOT NULL REFERENCES access.roles(id) ON DELETE CASCADE,
  perm_key text NOT NULL,        -- exact key, 'module.*' or '*'
  effect text NOT NULL DEFAULT 'allow' CHECK (effect IN ('allow', 'deny')),
  scope text NOT NULL DEFAULT 'company' CHECK (scope IN ('own', 'team', 'branch', 'company', 'group')),
  conditions jsonb NOT NULL DEFAULT '{}'::jsonb,  -- e.g. {"max_amount":50000,"status":["draft"]}
  PRIMARY KEY (role_id, perm_key)
);

CREATE TABLE access.field_rules (
  role_id uuid NOT NULL REFERENCES access.roles(id) ON DELETE CASCADE,
  module text NOT NULL,
  field text NOT NULL,
  mode text NOT NULL CHECK (mode IN ('hide', 'mask', 'read')),
  PRIMARY KEY (role_id, module, field)
);

CREATE TABLE access.member_roles (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  role_id uuid NOT NULL REFERENCES access.roles(id) ON DELETE CASCADE,
  valid_until timestamptz,
  granted_by uuid,
  granted_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id, role_id)
);
CREATE INDEX member_roles_user ON access.member_roles (user_id);

CREATE TABLE access.overrides (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  perm_key text NOT NULL,
  effect text NOT NULL CHECK (effect IN ('allow', 'deny')),
  scope text NOT NULL DEFAULT 'company' CHECK (scope IN ('own', 'team', 'branch', 'company', 'group')),
  reason text,
  expires_at timestamptz,
  set_by uuid,
  set_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id, perm_key)
);

-- ------------------------------------------------------------------ control
CREATE TABLE access.sod_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  key_a text NOT NULL,
  key_b text NOT NULL,
  name text NOT NULL,
  severity text NOT NULL DEFAULT 'high' CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  mode text NOT NULL DEFAULT 'report' CHECK (mode IN ('report', 'block')),
  UNIQUE (tenant_id, key_a, key_b)
);

CREATE TABLE access.requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  perm_key text NOT NULL,
  hours integer NOT NULL CHECK (hours BETWEEN 1 AND 72),
  reason text NOT NULL CHECK (length(trim(reason)) >= 5),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'cancelled')),
  decided_by uuid,
  decided_at timestamptz,
  expires_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX requests_tenant ON access.requests (tenant_id, status, created_at DESC);

CREATE TABLE access.delegations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  from_user uuid NOT NULL,
  to_user uuid NOT NULL CHECK (to_user <> from_user),
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz NOT NULL,
  reason text,
  revoked boolean NOT NULL DEFAULT false,
  CHECK (ends_at > starts_at)
);

CREATE TABLE access.break_glass (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  reason text NOT NULL CHECK (length(trim(reason)) >= 10),
  started_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz NOT NULL,
  closed_at timestamptz
);

CREATE TABLE access.policy (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  mfa_tiers text[] NOT NULL DEFAULT ARRAY['super_admin', 'admin'],
  work_hours_from smallint CHECK (work_hours_from BETWEEN 0 AND 23),
  work_hours_to smallint CHECK (work_hours_to BETWEEN 0 AND 24),
  timezone text NOT NULL DEFAULT 'UTC',
  ip_allow text[] NOT NULL DEFAULT '{}',
  session_minutes integer NOT NULL DEFAULT 720 CHECK (session_minutes BETWEEN 15 AND 43200),
  export_alert_per_hour integer NOT NULL DEFAULT 20,
  frozen boolean NOT NULL DEFAULT false,   -- kill switch: only owners keep access
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ------------------------------------------------------------------ audit, usage, reviews
CREATE TABLE access.events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid,
  kind text NOT NULL,
  perm_key text,
  target_user uuid,
  detail jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX events_tenant ON access.events (tenant_id, created_at DESC);

CREATE FUNCTION access.events_append_only() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  RAISE EXCEPTION 'The access log cannot be changed';
END;
$$;
CREATE TRIGGER events_no_change BEFORE UPDATE OR DELETE ON access.events
  FOR EACH ROW WHEN (pg_trigger_depth() = 0) EXECUTE FUNCTION access.events_append_only();

CREATE TABLE access.usage (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  perm_key text NOT NULL,
  uses bigint NOT NULL DEFAULT 0,
  last_used timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id, perm_key)
);

CREATE TABLE access.reviews (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  closed_at timestamptz
);
CREATE TABLE access.review_lines (
  review_id uuid NOT NULL REFERENCES access.reviews(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  snapshot jsonb NOT NULL,
  decision text CHECK (decision IN ('keep', 'revoke')),
  decided_by uuid,
  decided_at timestamptz,
  PRIMARY KEY (review_id, user_id)
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['permissions','roles','role_permissions','field_rules','member_roles','overrides','sod_rules',
    'requests','delegations','break_glass','policy','events','usage','reviews','review_lines'] LOOP
    EXECUTE format('ALTER TABLE access.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON access.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- ------------------------------------------------------------------ helpers
CREATE FUNCTION access.base_role(p_tenant uuid, p_user uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user;
$$;

CREATE FUNCTION access.require_manager(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := access.base_role(p_tenant, auth.uid());
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change access'; END IF;
  RETURN r;
END;
$$;

CREATE FUNCTION access.log(p_tenant uuid, p_kind text, p_key text DEFAULT NULL, p_target uuid DEFAULT NULL, p_detail jsonb DEFAULT '{}')
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO access.events (tenant_id, user_id, kind, perm_key, target_user, detail)
  VALUES (p_tenant, auth.uid(), p_kind, p_key, p_target, coalesce(p_detail, '{}'::jsonb));
$$;

-- does a granted pattern ('*', 'crm.*', 'crm.view') cover a key?
CREATE FUNCTION access.matches(p_pattern text, p_key text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT p_pattern = '*' OR p_pattern = p_key
      OR (right(p_pattern, 2) = '.*' AND split_part(p_key, '.', 1) = left(p_pattern, length(p_pattern) - 2));
$$;

-- base tier grants: what the old four roles already meant
CREATE FUNCTION access.base_grants(p_role text) RETURNS TABLE (perm_key text, effect text)
LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT * FROM (VALUES ('*', 'allow')) v(k, e) WHERE p_role = 'owner'
  UNION ALL SELECT * FROM (VALUES ('*', 'allow'), ('access.manage', 'deny')) v(k, e) WHERE p_role = 'admin'
  UNION ALL SELECT p.key, 'allow' FROM access.permissions p
    WHERE p_role = 'accountant' AND p.action IN ('view', 'create', 'edit', 'export') AND p.module NOT IN ('team', 'access')
  UNION ALL SELECT p.key, 'allow' FROM access.permissions p
    WHERE p_role = 'viewer' AND p.action = 'view' AND p.module NOT IN ('access', 'payroll');
$$;

-- every grant that applies to a user right now, with where it came from
CREATE FUNCTION access.grants(p_tenant uuid, p_user uuid)
RETURNS TABLE (perm_key text, effect text, scope text, conditions jsonb, source text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH RECURSIVE base AS (
    SELECT access.base_role(p_tenant, p_user) AS r
  ),
  holders AS (            -- the user, plus anyone who delegated to them right now
    SELECT p_user AS uid, 'own'::text AS via
    UNION ALL
    SELECT d.from_user, 'delegated' FROM access.delegations d
    WHERE d.tenant_id = p_tenant AND d.to_user = p_user AND NOT d.revoked AND now() BETWEEN d.starts_at AND d.ends_at
  ),
  chain AS (              -- assigned roles and the roles they inherit from (max 5 levels)
    SELECT mr.role_id, h.via, 1 AS depth FROM access.member_roles mr JOIN holders h ON h.uid = mr.user_id
    WHERE mr.tenant_id = p_tenant AND (mr.valid_until IS NULL OR mr.valid_until > now())
    UNION ALL
    SELECT r.inherits_from, c.via, c.depth + 1 FROM chain c JOIN access.roles r ON r.id = c.role_id
    WHERE r.inherits_from IS NOT NULL AND c.depth < 5
  )
  SELECT g.perm_key, g.effect, 'company', '{}'::jsonb, 'base role: ' || b.r FROM base b, access.base_grants(b.r) g
  UNION ALL
  SELECT g.perm_key, g.effect, 'company', '{}'::jsonb, 'delegated base role: ' || access.base_role(p_tenant, h.uid)
    FROM holders h, access.base_grants(access.base_role(p_tenant, h.uid)) g WHERE h.via = 'delegated'
  UNION ALL
  SELECT rp.perm_key, rp.effect, rp.scope, rp.conditions,
         CASE WHEN c.via = 'delegated' THEN 'delegated role: ' ELSE 'role: ' END || r.name
    FROM chain c JOIN access.roles r ON r.id = c.role_id JOIN access.role_permissions rp ON rp.role_id = r.id
  UNION ALL
  SELECT o.perm_key, o.effect, o.scope, '{}'::jsonb, 'override: ' || coalesce(o.reason, 'set by admin')
    FROM access.overrides o WHERE o.tenant_id = p_tenant AND o.user_id = p_user AND (o.expires_at IS NULL OR o.expires_at > now())
  UNION ALL
  SELECT q.perm_key, 'allow', 'company', '{}'::jsonb, 'just-in-time until ' || to_char(q.expires_at, 'YYYY-MM-DD HH24:MI')
    FROM access.requests q WHERE q.tenant_id = p_tenant AND q.user_id = p_user AND q.status = 'approved' AND q.expires_at > now()
  UNION ALL
  SELECT '*', 'allow', 'company', '{}'::jsonb, 'break-glass: ' || bg.reason
    FROM access.break_glass bg WHERE bg.tenant_id = p_tenant AND bg.user_id = p_user AND bg.closed_at IS NULL AND bg.ends_at > now();
$$;

-- the decision. Not a member -> false. Frozen tenant -> owners only. Break-glass -> true. Any deny -> false.
CREATE FUNCTION access.decide(p_tenant uuid, p_user uuid, p_key text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_role text := access.base_role(p_tenant, p_user);
  v_frozen boolean;
  v_rules jsonb;
  v_allow boolean;
  v_deny boolean;
  v_glass boolean;
BEGIN
  IF v_role IS NULL THEN RETURN jsonb_build_object('allowed', false, 'why', 'Not a member of this company', 'rules', '[]'::jsonb); END IF;
  SELECT frozen INTO v_frozen FROM access.policy WHERE tenant_id = p_tenant;
  IF coalesce(v_frozen, false) AND v_role <> 'owner' THEN
    RETURN jsonb_build_object('allowed', false, 'why', 'Access is frozen for this company; only owners can work', 'rules', '[]'::jsonb);
  END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('pattern', g.perm_key, 'effect', g.effect, 'scope', g.scope,
           'conditions', g.conditions, 'source', g.source)), '[]'::jsonb),
         bool_or(g.effect = 'allow'), bool_or(g.effect = 'deny'), bool_or(g.source LIKE 'break-glass%')
    INTO v_rules, v_allow, v_deny, v_glass
    FROM access.grants(p_tenant, p_user) g WHERE access.matches(g.perm_key, p_key);
  IF coalesce(v_glass, false) THEN RETURN jsonb_build_object('allowed', true, 'why', 'Break-glass session is open', 'rules', v_rules); END IF;
  IF coalesce(v_deny, false) THEN RETURN jsonb_build_object('allowed', false, 'why', 'A deny rule applies (deny beats allow)', 'rules', v_rules); END IF;
  IF coalesce(v_allow, false) THEN RETURN jsonb_build_object('allowed', true, 'why', 'Allowed by the rules listed', 'rules', v_rules); END IF;
  RETURN jsonb_build_object('allowed', false, 'why', 'No rule gives this permission', 'rules', v_rules);
END;
$$;

-- effective permission list for every catalogue key
CREATE FUNCTION access.effective(p_tenant uuid, p_user uuid)
RETURNS TABLE (perm_key text, allowed boolean, scope text, sources text[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH g AS (SELECT * FROM access.grants(p_tenant, p_user)),
  f AS (SELECT frozen FROM access.policy WHERE tenant_id = p_tenant)
  SELECT p.key,
    CASE WHEN access.base_role(p_tenant, p_user) IS NULL THEN false
         WHEN coalesce((SELECT frozen FROM f), false) AND access.base_role(p_tenant, p_user) <> 'owner' THEN false
         WHEN bool_or(g.source LIKE 'break-glass%') THEN true
         WHEN bool_or(g.effect = 'deny') THEN false
         ELSE coalesce(bool_or(g.effect = 'allow'), false) END,
    (array_agg(g.scope ORDER BY array_position(ARRAY['group','company','branch','team','own'], g.scope)) FILTER (WHERE g.effect = 'allow'))[1],
    array_remove(array_agg(DISTINCT g.source), NULL)
  FROM access.permissions p LEFT JOIN g ON access.matches(g.perm_key, p.key)
  GROUP BY p.key;
$$;

-- ------------------------------------------------------------------ public API (called from the app)
CREATE FUNCTION public.access_can(p_tenant uuid, p_key text) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v boolean := (access.decide(p_tenant, auth.uid(), p_key) ->> 'allowed')::boolean;
BEGIN
  IF v THEN
    INSERT INTO access.usage (tenant_id, user_id, perm_key) VALUES (p_tenant, auth.uid(), p_key)
    ON CONFLICT (tenant_id, user_id, perm_key) DO UPDATE SET uses = access.usage.uses + 1, last_used = now();
    IF split_part(p_key, '.', 2) = 'export' THEN PERFORM access.log(p_tenant, 'export', p_key); END IF;
  ELSIF access.base_role(p_tenant, auth.uid()) IS NOT NULL THEN
    PERFORM access.log(p_tenant, 'denied', p_key);
  END IF;
  RETURN v;
END;
$$;

-- for module functions: raise instead of returning false
CREATE FUNCTION public.access_require(p_tenant uuid, p_key text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.access_can(p_tenant, p_key) THEN
    RAISE EXCEPTION 'Your access does not include %', p_key USING ERRCODE = '42501';
  END IF;
END;
$$;

-- what the signed-in user can do (for menus and buttons) plus their field rules
CREATE FUNCTION public.access_me(p_tenant uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'role', access.base_role(p_tenant, auth.uid()),
    'allowed', (SELECT coalesce(jsonb_agg(e.perm_key), '[]'::jsonb) FROM access.effective(p_tenant, auth.uid()) e WHERE e.allowed),
    'fields', (SELECT coalesce(jsonb_agg(DISTINCT jsonb_build_object('module', fr.module, 'field', fr.field, 'mode', fr.mode)), '[]'::jsonb)
               FROM access.member_roles mr JOIN access.field_rules fr ON fr.role_id = mr.role_id
               WHERE mr.tenant_id = p_tenant AND mr.user_id = auth.uid() AND (mr.valid_until IS NULL OR mr.valid_until > now())))
  WHERE access.base_role(p_tenant, auth.uid()) IS NOT NULL;
$$;

-- P4 explain: why can (or can't) this person do this?
CREATE FUNCTION public.access_explain(p_tenant uuid, p_user uuid, p_key text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_user <> auth.uid() THEN PERFORM access.require_manager(p_tenant); END IF;
  RETURN access.decide(p_tenant, p_user, p_key);
END;
$$;

-- P2 view-as: everything one member can do
CREATE FUNCTION public.access_view_as(p_tenant uuid, p_user uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_user <> auth.uid() THEN PERFORM access.require_manager(p_tenant); END IF;
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('key', e.perm_key, 'allowed', e.allowed, 'scope', e.scope, 'sources', e.sources)
           ORDER BY e.perm_key), '[]'::jsonb) FROM access.effective(p_tenant, p_user) e);
END;
$$;

-- one call that feeds the whole Access page
CREATE FUNCTION public.access_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := access.base_role(p_tenant, auth.uid());
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'my_role', v_role,
    'can_manage', v_role IN ('owner', 'admin'),
    'catalogue', (SELECT jsonb_agg(jsonb_build_object('key', key, 'module', module, 'action', action, 'label', label, 'sensitive', sensitive) ORDER BY module, action) FROM access.permissions),
    'roles', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'description', r.description, 'tier', r.tier,
        'inherits_from', r.inherits_from, 'mfa_required', r.mfa_required,
        'grants', (SELECT coalesce(jsonb_agg(jsonb_build_object('key', rp.perm_key, 'effect', rp.effect, 'scope', rp.scope, 'conditions', rp.conditions)), '[]'::jsonb) FROM access.role_permissions rp WHERE rp.role_id = r.id),
        'fields', (SELECT coalesce(jsonb_agg(jsonb_build_object('module', f.module, 'field', f.field, 'mode', f.mode)), '[]'::jsonb) FROM access.field_rules f WHERE f.role_id = r.id),
        'members', (SELECT count(*) FROM access.member_roles mr WHERE mr.role_id = r.id)) ORDER BY r.name), '[]'::jsonb)
      FROM access.roles r WHERE r.tenant_id = p_tenant),
    'templates', (SELECT coalesce(jsonb_agg(DISTINCT industry), '[]'::jsonb) FROM access.roles WHERE tenant_id IS NULL),
    'members', (SELECT coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', u.email, 'base_role', m.role,
        'roles', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', mr.role_id, 'name', r.name, 'valid_until', mr.valid_until)), '[]'::jsonb)
                  FROM access.member_roles mr JOIN access.roles r ON r.id = mr.role_id WHERE mr.tenant_id = p_tenant AND mr.user_id = m.user_id),
        'overrides', (SELECT coalesce(jsonb_agg(jsonb_build_object('key', o.perm_key, 'effect', o.effect, 'expires_at', o.expires_at, 'reason', o.reason)), '[]'::jsonb)
                  FROM access.overrides o WHERE o.tenant_id = p_tenant AND o.user_id = m.user_id),
        'last_used', (SELECT max(last_used) FROM access.usage us WHERE us.tenant_id = p_tenant AND us.user_id = m.user_id)) ORDER BY u.email), '[]'::jsonb)
      FROM public.tenant_members m LEFT JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant),
    'policy', (SELECT to_jsonb(p) - 'tenant_id' FROM access.policy p WHERE p.tenant_id = p_tenant),
    'sod', (SELECT coalesce(jsonb_agg(to_jsonb(s) - 'tenant_id'), '[]'::jsonb) FROM access.sod_rules s WHERE s.tenant_id = p_tenant),
    'requests', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'email', u.email, 'user_id', q.user_id, 'key', q.perm_key, 'hours', q.hours,
        'reason', q.reason, 'status', q.status, 'expires_at', q.expires_at, 'created_at', q.created_at) ORDER BY q.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM access.requests WHERE tenant_id = p_tenant AND (v_role IN ('owner','admin') OR user_id = auth.uid()) ORDER BY created_at DESC LIMIT 50) q
      LEFT JOIN auth.users u ON u.id = q.user_id),
    'delegations', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'from', uf.email, 'to', ut.email, 'starts_at', d.starts_at, 'ends_at', d.ends_at, 'reason', d.reason)), '[]'::jsonb)
      FROM access.delegations d LEFT JOIN auth.users uf ON uf.id = d.from_user LEFT JOIN auth.users ut ON ut.id = d.to_user
      WHERE d.tenant_id = p_tenant AND NOT d.revoked AND d.ends_at > now()),
    'break_glass', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'email', u.email, 'reason', b.reason, 'ends_at', b.ends_at)), '[]'::jsonb)
      FROM access.break_glass b LEFT JOIN auth.users u ON u.id = b.user_id WHERE b.tenant_id = p_tenant AND b.closed_at IS NULL AND b.ends_at > now()),
    'reviews', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', rv.id, 'name', rv.name, 'status', rv.status, 'created_at', rv.created_at,
        'lines', (SELECT coalesce(jsonb_agg(jsonb_build_object('user_id', l.user_id, 'email', u.email, 'snapshot', l.snapshot, 'decision', l.decision)), '[]'::jsonb)
                  FROM access.review_lines l LEFT JOIN auth.users u ON u.id = l.user_id WHERE l.review_id = rv.id)) ORDER BY rv.created_at DESC), '[]'::jsonb)
      FROM access.reviews rv WHERE rv.tenant_id = p_tenant AND v_role IN ('owner', 'admin')),
    'events', (SELECT coalesce(jsonb_agg(jsonb_build_object('kind', e.kind, 'key', e.perm_key, 'email', u.email, 'target', ut.email, 'detail', e.detail, 'at', e.created_at) ORDER BY e.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM access.events WHERE tenant_id = p_tenant AND v_role IN ('owner', 'admin') ORDER BY created_at DESC LIMIT 100) e
      LEFT JOIN auth.users u ON u.id = e.user_id LEFT JOIN auth.users ut ON ut.id = e.target_user)
  );
END;
$$;

-- P1 roles: create or update. p_role = {id?, name, description, tier, inherits_from, mfa_required,
--   grants:[{key, effect, scope, conditions}], fields:[{module, field, mode}]}
CREATE FUNCTION public.access_save_role(p_tenant uuid, p_role jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_me text := access.require_manager(p_tenant);
  v_id uuid := nullif(p_role ->> 'id', '')::uuid;
  v_parent uuid := nullif(p_role ->> 'inherits_from', '')::uuid;
  g jsonb;
BEGIN
  IF v_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM access.roles WHERE id = v_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_parent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM access.roles WHERE id = v_parent AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Parent role not found'; END IF;
  IF v_parent = v_id THEN RAISE EXCEPTION 'A role cannot inherit from itself'; END IF;
  IF v_me <> 'owner' AND p_role ->> 'tier' = 'super_admin' THEN RAISE EXCEPTION 'Only owners can create super admin roles'; END IF;
  -- no escalation: an admin cannot hand out access-control rights or '*'
  IF v_me <> 'owner' AND EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(p_role -> 'grants', '[]')) x
       WHERE x ->> 'effect' IS DISTINCT FROM 'deny' AND (x ->> 'key' IN ('*', 'access.*', 'access.manage'))) THEN
    RAISE EXCEPTION 'Only owners can grant access-control rights';
  END IF;

  IF v_id IS NULL THEN
    INSERT INTO access.roles (tenant_id, name, description, tier, inherits_from, mfa_required, created_by)
    VALUES (p_tenant, trim(p_role ->> 'name'), p_role ->> 'description', coalesce(p_role ->> 'tier', 'staff'), v_parent,
            coalesce((p_role ->> 'mfa_required')::boolean, false), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE access.roles SET name = trim(p_role ->> 'name'), description = p_role ->> 'description', tier = coalesce(p_role ->> 'tier', tier),
      inherits_from = v_parent, mfa_required = coalesce((p_role ->> 'mfa_required')::boolean, mfa_required), updated_at = now()
    WHERE id = v_id;
    DELETE FROM access.role_permissions WHERE role_id = v_id;
    DELETE FROM access.field_rules WHERE role_id = v_id;
  END IF;

  FOR g IN SELECT * FROM jsonb_array_elements(coalesce(p_role -> 'grants', '[]')) LOOP
    IF NOT (g ->> 'key' = '*' OR EXISTS (SELECT 1 FROM access.permissions p WHERE access.matches(g ->> 'key', p.key))) THEN
      RAISE EXCEPTION 'Unknown permission %', g ->> 'key';
    END IF;
    INSERT INTO access.role_permissions (role_id, perm_key, effect, scope, conditions)
    VALUES (v_id, g ->> 'key', coalesce(g ->> 'effect', 'allow'), coalesce(g ->> 'scope', 'company'), coalesce(g -> 'conditions', '{}'))
    ON CONFLICT (role_id, perm_key) DO UPDATE SET effect = excluded.effect, scope = excluded.scope, conditions = excluded.conditions;
  END LOOP;
  INSERT INTO access.field_rules (role_id, module, field, mode)
  SELECT v_id, x ->> 'module', x ->> 'field', x ->> 'mode' FROM jsonb_array_elements(coalesce(p_role -> 'fields', '[]')) x
  ON CONFLICT DO NOTHING;

  -- inheritance loop guard
  IF EXISTS (WITH RECURSIVE up AS (SELECT inherits_from AS id, 1 AS d FROM access.roles WHERE id = v_id
             UNION ALL SELECT r.inherits_from, up.d + 1 FROM up JOIN access.roles r ON r.id = up.id WHERE up.d < 10)
             SELECT 1 FROM up WHERE id = v_id) THEN
    RAISE EXCEPTION 'These roles would inherit from each other in a loop';
  END IF;
  PERFORM access.log(p_tenant, 'role_saved', NULL, NULL, jsonb_build_object('role', p_role ->> 'name', 'id', v_id));
  RETURN v_id;
END;
$$;

CREATE FUNCTION public.access_delete_role(p_tenant uuid, p_role uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_name text;
BEGIN
  PERFORM access.require_manager(p_tenant);
  DELETE FROM access.roles WHERE id = p_role AND tenant_id = p_tenant RETURNING name INTO v_name;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.log(p_tenant, 'role_deleted', NULL, NULL, jsonb_build_object('role', v_name));
END;
$$;

-- assign / remove a role; SoD rules in block mode stop a toxic assignment
CREATE FUNCTION public.access_assign(p_tenant uuid, p_user uuid, p_role uuid, p_until timestamptz DEFAULT NULL, p_remove boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me text := access.require_manager(p_tenant); v_tier text; v_conflict text;
BEGIN
  IF access.base_role(p_tenant, p_user) IS NULL THEN RAISE EXCEPTION 'That person is not in this company'; END IF;
  SELECT tier INTO v_tier FROM access.roles WHERE id = p_role AND tenant_id = p_tenant;
  IF v_tier IS NULL THEN RAISE EXCEPTION 'Role not found'; END IF;
  IF v_tier = 'super_admin' AND v_me <> 'owner' THEN RAISE EXCEPTION 'Only owners can give super admin roles'; END IF;
  IF p_remove THEN
    DELETE FROM access.member_roles WHERE tenant_id = p_tenant AND user_id = p_user AND role_id = p_role;
    PERFORM access.log(p_tenant, 'role_removed', NULL, p_user, jsonb_build_object('role_id', p_role));
    RETURN jsonb_build_object('ok', true);
  END IF;
  INSERT INTO access.member_roles (tenant_id, user_id, role_id, valid_until, granted_by)
  VALUES (p_tenant, p_user, p_role, p_until, auth.uid())
  ON CONFLICT (tenant_id, user_id, role_id) DO UPDATE SET valid_until = excluded.valid_until, granted_by = excluded.granted_by, granted_at = now();

  SELECT s.name INTO v_conflict FROM access.sod_rules s
   WHERE s.tenant_id = p_tenant AND s.mode = 'block'
     AND (access.decide(p_tenant, p_user, s.key_a) ->> 'allowed')::boolean
     AND (access.decide(p_tenant, p_user, s.key_b) ->> 'allowed')::boolean LIMIT 1;
  IF v_conflict IS NOT NULL THEN
    RAISE EXCEPTION 'Blocked by segregation of duties rule: %', v_conflict;
  END IF;
  PERFORM access.log(p_tenant, 'role_assigned', NULL, p_user, jsonb_build_object('role_id', p_role, 'until', p_until));
  RETURN jsonb_build_object('ok', true);
END;
$$;

CREATE FUNCTION public.access_set_override(p_tenant uuid, p_user uuid, p_key text, p_effect text, p_reason text DEFAULT NULL, p_expires timestamptz DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me text := access.require_manager(p_tenant);
BEGIN
  IF access.base_role(p_tenant, p_user) IS NULL THEN RAISE EXCEPTION 'That person is not in this company'; END IF;
  IF p_effect IS NULL THEN
    DELETE FROM access.overrides WHERE tenant_id = p_tenant AND user_id = p_user AND perm_key = p_key;
  ELSE
    IF p_effect NOT IN ('allow', 'deny') THEN RAISE EXCEPTION 'Use allow or deny'; END IF;
    IF v_me <> 'owner' AND p_effect = 'allow' AND p_key IN ('*', 'access.*', 'access.manage') THEN RAISE EXCEPTION 'Only owners can grant access-control rights'; END IF;
    IF NOT EXISTS (SELECT 1 FROM access.permissions p WHERE access.matches(p_key, p.key)) THEN RAISE EXCEPTION 'Unknown permission %', p_key; END IF;
    INSERT INTO access.overrides (tenant_id, user_id, perm_key, effect, reason, expires_at, set_by)
    VALUES (p_tenant, p_user, p_key, p_effect, p_reason, p_expires, auth.uid())
    ON CONFLICT (tenant_id, user_id, perm_key) DO UPDATE SET effect = excluded.effect, reason = excluded.reason,
      expires_at = excluded.expires_at, set_by = excluded.set_by, set_at = now();
  END IF;
  PERFORM access.log(p_tenant, 'override', p_key, p_user, jsonb_build_object('effect', p_effect, 'reason', p_reason));
END;
$$;

-- P3 policy
CREATE FUNCTION public.access_save_policy(p_tenant uuid, p jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me text := access.require_manager(p_tenant);
BEGIN
  IF (p ? 'frozen') AND v_me <> 'owner' THEN RAISE EXCEPTION 'Only owners can freeze or unfreeze access'; END IF;
  INSERT INTO access.policy (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  UPDATE access.policy SET
    mfa_tiers = CASE WHEN p ? 'mfa_tiers' THEN ARRAY(SELECT jsonb_array_elements_text(p -> 'mfa_tiers')) ELSE mfa_tiers END,
    work_hours_from = CASE WHEN p ? 'work_hours_from' THEN nullif(p ->> 'work_hours_from', '')::smallint ELSE work_hours_from END,
    work_hours_to = CASE WHEN p ? 'work_hours_to' THEN nullif(p ->> 'work_hours_to', '')::smallint ELSE work_hours_to END,
    timezone = coalesce(p ->> 'timezone', timezone),
    ip_allow = CASE WHEN p ? 'ip_allow' THEN ARRAY(SELECT jsonb_array_elements_text(p -> 'ip_allow')) ELSE ip_allow END,
    session_minutes = coalesce((p ->> 'session_minutes')::int, session_minutes),
    export_alert_per_hour = coalesce((p ->> 'export_alert_per_hour')::int, export_alert_per_hour),
    frozen = coalesce((p ->> 'frozen')::boolean, frozen),
    updated_by = auth.uid(), updated_at = now()
  WHERE tenant_id = p_tenant;
  PERFORM access.log(p_tenant, CASE WHEN coalesce((p ->> 'frozen')::boolean, false) THEN 'frozen' ELSE 'policy_saved' END, NULL, NULL, p);
END;
$$;

-- P3 SoD
CREATE FUNCTION public.access_save_sod(p_tenant uuid, p_a text, p_b text, p_name text, p_severity text DEFAULT 'high', p_mode text DEFAULT 'report', p_remove boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.require_manager(p_tenant);
  IF p_remove THEN
    DELETE FROM access.sod_rules WHERE tenant_id = p_tenant AND key_a = p_a AND key_b = p_b;
  ELSE
    IF NOT EXISTS (SELECT 1 FROM access.permissions WHERE key = p_a) OR NOT EXISTS (SELECT 1 FROM access.permissions WHERE key = p_b) THEN
      RAISE EXCEPTION 'Pick two permissions from the list';
    END IF;
    INSERT INTO access.sod_rules (tenant_id, key_a, key_b, name, severity, mode) VALUES (p_tenant, p_a, p_b, p_name, p_severity, p_mode)
    ON CONFLICT (tenant_id, key_a, key_b) DO UPDATE SET name = excluded.name, severity = excluded.severity, mode = excluded.mode;
  END IF;
  PERFORM access.log(p_tenant, 'sod_saved', NULL, NULL, jsonb_build_object('a', p_a, 'b', p_b, 'mode', p_mode, 'removed', p_remove));
END;
$$;

-- P3 just-in-time access
CREATE FUNCTION public.access_request(p_tenant uuid, p_key text, p_hours int, p_reason text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid;
BEGIN
  IF access.base_role(p_tenant, auth.uid()) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM access.permissions WHERE key = p_key) THEN RAISE EXCEPTION 'Unknown permission %', p_key; END IF;
  IF p_key IN ('access.manage') THEN RAISE EXCEPTION 'Access-control rights cannot be requested'; END IF;
  INSERT INTO access.requests (tenant_id, user_id, perm_key, hours, reason) VALUES (p_tenant, auth.uid(), p_key, p_hours, p_reason) RETURNING id INTO v_id;
  PERFORM access.log(p_tenant, 'requested', p_key, NULL, jsonb_build_object('hours', p_hours, 'reason', p_reason));
  RETURN v_id;
END;
$$;

CREATE FUNCTION public.access_decide_request(p_tenant uuid, p_id uuid, p_approve boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r access.requests;
BEGIN
  PERFORM access.require_manager(p_tenant);
  SELECT * INTO r FROM access.requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'This request was already decided'; END IF;
  IF r.user_id = auth.uid() THEN RAISE EXCEPTION 'You cannot approve your own request'; END IF;
  UPDATE access.requests SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, decided_by = auth.uid(), decided_at = now(),
    expires_at = CASE WHEN p_approve THEN now() + make_interval(hours => r.hours) END
  WHERE id = p_id;
  PERFORM access.log(p_tenant, CASE WHEN p_approve THEN 'request_approved' ELSE 'request_rejected' END, r.perm_key, r.user_id);
END;
$$;

-- P3 delegation (anyone can hand their own access to a colleague for a date range)
CREATE FUNCTION public.access_delegate(p_tenant uuid, p_to uuid, p_ends timestamptz, p_reason text DEFAULT NULL, p_starts timestamptz DEFAULT now())
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid;
BEGIN
  IF access.base_role(p_tenant, auth.uid()) IS NULL OR access.base_role(p_tenant, p_to) IS NULL THEN RAISE EXCEPTION 'Both people must be in this company'; END IF;
  IF p_ends > now() + interval '90 days' THEN RAISE EXCEPTION 'Delegation can last at most 90 days'; END IF;
  INSERT INTO access.delegations (tenant_id, from_user, to_user, starts_at, ends_at, reason)
  VALUES (p_tenant, auth.uid(), p_to, coalesce(p_starts, now()), p_ends, p_reason) RETURNING id INTO v_id;
  PERFORM access.log(p_tenant, 'delegated', NULL, p_to, jsonb_build_object('until', p_ends, 'reason', p_reason));
  RETURN v_id;
END;
$$;

CREATE FUNCTION public.access_revoke_delegation(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE access.delegations SET revoked = true WHERE id = p_id AND tenant_id = p_tenant
    AND (from_user = auth.uid() OR access.base_role(p_tenant, auth.uid()) IN ('owner', 'admin'));
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.log(p_tenant, 'delegation_revoked', NULL, NULL, jsonb_build_object('id', p_id));
END;
$$;

-- P3 break-glass: admins only, max 4 hours, always logged
CREATE FUNCTION public.access_break_glass(p_tenant uuid, p_reason text, p_minutes int DEFAULT 60) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM access.require_manager(p_tenant);
  IF p_minutes NOT BETWEEN 5 AND 240 THEN RAISE EXCEPTION 'Break-glass lasts 5 to 240 minutes'; END IF;
  INSERT INTO access.break_glass (tenant_id, user_id, reason, ends_at) VALUES (p_tenant, auth.uid(), p_reason, now() + make_interval(mins => p_minutes))
  RETURNING id INTO v_id;
  PERFORM access.log(p_tenant, 'break_glass', '*', NULL, jsonb_build_object('reason', p_reason, 'minutes', p_minutes));
  RETURN v_id;
END;
$$;

CREATE FUNCTION public.access_close_break_glass(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.require_manager(p_tenant);
  UPDATE access.break_glass SET closed_at = now() WHERE id = p_id AND tenant_id = p_tenant AND closed_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.log(p_tenant, 'break_glass_closed', NULL, NULL, jsonb_build_object('id', p_id));
END;
$$;

-- P4 least-privilege advisor and anomaly guard
CREATE FUNCTION public.access_advisor(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_out jsonb := '[]'::jsonb; v_pol access.policy;
BEGIN
  PERFORM access.require_manager(p_tenant);
  SELECT * INTO v_pol FROM access.policy WHERE tenant_id = p_tenant;

  -- toxic combinations (SoD) held right now
  v_out := v_out || coalesce((SELECT jsonb_agg(jsonb_build_object('kind', 'sod', 'severity', s.severity, 'user_id', m.user_id, 'email', u.email,
      'title', 'Holds both sides of "' || s.name || '"', 'detail', s.key_a || ' + ' || s.key_b,
      'fix', CASE WHEN s.mode = 'block' THEN 'Remove one of the two permissions' ELSE 'Remove one side, or record a mitigating control' END))
    FROM access.sod_rules s CROSS JOIN public.tenant_members m LEFT JOIN auth.users u ON u.id = m.user_id
    WHERE s.tenant_id = p_tenant AND m.tenant_id = p_tenant AND m.role NOT IN ('owner')
      AND (access.decide(p_tenant, m.user_id, s.key_a) ->> 'allowed')::boolean
      AND (access.decide(p_tenant, m.user_id, s.key_b) ->> 'allowed')::boolean), '[]'::jsonb);

  -- custom roles assigned but never used for 60 days
  v_out := v_out || coalesce((SELECT jsonb_agg(jsonb_build_object('kind', 'unused', 'severity', 'medium', 'user_id', mr.user_id, 'email', u.email,
      'title', 'Role "' || r.name || '" not used in 60 days', 'detail', 'Granted ' || to_char(mr.granted_at, 'YYYY-MM-DD'),
      'fix', 'Remove the role or set an end date', 'role_id', r.id))
    FROM access.member_roles mr JOIN access.roles r ON r.id = mr.role_id LEFT JOIN auth.users u ON u.id = mr.user_id
    WHERE mr.tenant_id = p_tenant AND mr.granted_at < now() - interval '60 days'
      AND NOT EXISTS (SELECT 1 FROM access.usage us JOIN access.role_permissions rp ON rp.role_id = r.id AND access.matches(rp.perm_key, us.perm_key)
                      WHERE us.tenant_id = p_tenant AND us.user_id = mr.user_id AND us.last_used > now() - interval '60 days')), '[]'::jsonb);

  -- too many owners
  IF (SELECT count(*) FROM public.tenant_members WHERE tenant_id = p_tenant AND role = 'owner') > 2 THEN
    v_out := v_out || jsonb_build_object('kind', 'owners', 'severity', 'high', 'title', 'More than two owners',
      'detail', (SELECT count(*) FROM public.tenant_members WHERE tenant_id = p_tenant AND role = 'owner') || ' people have full control',
      'fix', 'Keep two owners; give others an admin or custom role');
  END IF;

  -- overrides with no end date
  v_out := v_out || coalesce((SELECT jsonb_agg(jsonb_build_object('kind', 'override', 'severity', 'low', 'user_id', o.user_id, 'email', u.email,
      'title', 'Permanent override on ' || o.perm_key, 'detail', coalesce(o.reason, 'no reason given'), 'fix', 'Give it an end date'))
    FROM access.overrides o LEFT JOIN auth.users u ON u.id = o.user_id
    WHERE o.tenant_id = p_tenant AND o.effect = 'allow' AND o.expires_at IS NULL), '[]'::jsonb);

  -- anomaly: bulk exports in the last hour
  v_out := v_out || coalesce((SELECT jsonb_agg(jsonb_build_object('kind', 'anomaly', 'severity', 'critical', 'user_id', x.user_id, 'email', u.email,
      'title', x.n || ' exports in the last hour', 'detail', 'Alert limit is ' || coalesce(v_pol.export_alert_per_hour, 20),
      'fix', 'Check with the person; freeze access if unexpected'))
    FROM (SELECT user_id, count(*) n FROM access.events WHERE tenant_id = p_tenant AND kind = 'export' AND created_at > now() - interval '1 hour'
          GROUP BY user_id HAVING count(*) > coalesce(v_pol.export_alert_per_hour, 20)) x LEFT JOIN auth.users u ON u.id = x.user_id), '[]'::jsonb);

  -- anomaly: many denials in 24h (probing)
  v_out := v_out || coalesce((SELECT jsonb_agg(jsonb_build_object('kind', 'anomaly', 'severity', 'high', 'user_id', x.user_id, 'email', u.email,
      'title', x.n || ' blocked attempts in 24 hours', 'detail', 'Someone is trying things their access does not allow', 'fix', 'Review or request the right role'))
    FROM (SELECT user_id, count(*) n FROM access.events WHERE tenant_id = p_tenant AND kind = 'denied' AND created_at > now() - interval '24 hours'
          GROUP BY user_id HAVING count(*) >= 25) x LEFT JOIN auth.users u ON u.id = x.user_id), '[]'::jsonb);

  -- anomaly: work outside set hours
  IF v_pol.work_hours_from IS NOT NULL AND v_pol.work_hours_to IS NOT NULL THEN
    v_out := v_out || coalesce((SELECT jsonb_agg(jsonb_build_object('kind', 'anomaly', 'severity', 'medium', 'user_id', x.user_id, 'email', u.email,
        'title', x.n || ' actions outside work hours this week', 'detail', 'Work hours ' || v_pol.work_hours_from || ':00-' || v_pol.work_hours_to || ':00 ' || v_pol.timezone,
        'fix', 'Confirm it was expected'))
      FROM (SELECT user_id, count(*) n FROM access.events WHERE tenant_id = p_tenant AND created_at > now() - interval '7 days'
              AND extract(hour FROM created_at AT TIME ZONE v_pol.timezone) NOT BETWEEN v_pol.work_hours_from AND v_pol.work_hours_to - 1
            GROUP BY user_id HAVING count(*) >= 5) x LEFT JOIN auth.users u ON u.id = x.user_id), '[]'::jsonb);
  END IF;

  -- open break-glass sessions
  v_out := v_out || coalesce((SELECT jsonb_agg(jsonb_build_object('kind', 'break_glass', 'severity', 'critical', 'user_id', b.user_id, 'email', u.email,
      'title', 'Break-glass session is open', 'detail', b.reason, 'fix', 'Close it when the emergency is over'))
    FROM access.break_glass b LEFT JOIN auth.users u ON u.id = b.user_id WHERE b.tenant_id = p_tenant AND b.closed_at IS NULL AND b.ends_at > now()), '[]'::jsonb);

  RETURN v_out;
END;
$$;

-- P4 role draft from a job title (keyword rules, least privilege; the person reviews before saving)
CREATE FUNCTION public.access_suggest_role(p_tenant uuid, p_title text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t text := lower(coalesce(p_title, ''));
  v_mods text[] := '{}';
  v_actions text[] := ARRAY['view'];
  v_tier text := 'staff';
  v_scope text := 'own';
  v_fields jsonb := '[]'::jsonb;
BEGIN
  PERFORM access.require_manager(p_tenant);
  IF t ~ '(account|finance|bookkeep|cfo|controller|audit)' THEN v_mods := v_mods || ARRAY['accounting','finance','banking','spend','einvoice','analytics']; END IF;
  IF t ~ '(sales|account exec|business dev|bdm)' THEN v_mods := v_mods || ARRAY['crm','revenue','subscriptions','marketing']; v_fields := v_fields || '[{"module":"inventory","field":"cost_price","mode":"hide"}]'; END IF;
  IF t ~ '(market|social|content|brand)' THEN v_mods := v_mods || ARRAY['marketing','social','crm','analytics']; END IF;
  IF t ~ '(warehouse|store ?keeper|inventory|stock|logistic|supply)' THEN v_mods := v_mods || ARRAY['inventory','commerce','manufacturing']; v_fields := v_fields || '[{"module":"inventory","field":"cost_price","mode":"mask"}]'; END IF;
  IF t ~ '(cashier|pos|shop|retail|store)' THEN v_mods := v_mods || ARRAY['commerce','shop','inventory']; END IF;
  IF t ~ '(hr|people|recruit|talent)' THEN v_mods := v_mods || ARRAY['hr','workforce','scheduler','compensation']; END IF;
  IF t ~ '(payroll)' THEN v_mods := v_mods || ARRAY['payroll','hr']; END IF;
  IF t ~ '(project|engineer|developer|consult)' THEN v_mods := v_mods || ARRAY['projects','docs','discuss']; END IF;
  IF t ~ '(field|technician|service|install)' THEN v_mods := v_mods || ARRAY['field','inventory','scheduler']; END IF;
  IF t ~ '(produc|factory|plant|manufactur)' THEN v_mods := v_mods || ARRAY['manufacturing','inventory','iot']; END IF;
  IF t ~ '(support|help ?desk|customer success)' THEN v_mods := v_mods || ARRAY['crm','chat','docs']; END IF;
  IF t ~ '(legal|compliance|risk|governance|company secretary)' THEN v_mods := v_mods || ARRAY['governance','docs','analytics']; END IF;
  IF t ~ '(auditor|external|client|vendor|supplier)' THEN v_tier := 'external'; v_actions := ARRAY['view']; v_scope := 'own'; END IF;

  IF t ~ '(head|director|vp|chief|lead|manager|supervisor)' THEN
    v_tier := CASE WHEN t ~ '(head|director|vp|chief)' THEN 'admin' ELSE 'manager' END;
    v_actions := ARRAY['view','create','edit','approve','export'];
    v_scope := CASE WHEN t ~ '(head|director|vp|chief)' THEN 'company' ELSE 'team' END;
  ELSIF v_tier <> 'external' THEN
    v_actions := ARRAY['view','create','edit'];
  END IF;
  IF t ~ '(intern|trainee|junior)' THEN v_actions := ARRAY['view','create']; v_scope := 'own'; END IF;
  IF cardinality(v_mods) = 0 THEN v_mods := ARRAY['docs','discuss','scheduler']; END IF;
  v_mods := v_mods || ARRAY['discuss','docs'];

  RETURN jsonb_build_object(
    'name', initcap(trim(p_title)), 'tier', v_tier, 'mfa_required', v_tier IN ('admin', 'manager'),
    'description', 'Drafted from the job title "' || trim(p_title) || '". Least privilege: review before saving.',
    'grants', (SELECT jsonb_agg(DISTINCT jsonb_build_object('key', p.key, 'effect', 'allow', 'scope', v_scope))
               FROM access.permissions p WHERE p.module = ANY (v_mods) AND p.action = ANY (v_actions)),
    'fields', v_fields
  );
END;
$$;

-- P5 industry templates
CREATE FUNCTION public.access_install_template(p_tenant uuid, p_industry text) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r access.roles; v_new uuid; n int := 0;
BEGIN
  PERFORM access.require_manager(p_tenant);
  FOR r IN SELECT * FROM access.roles WHERE tenant_id IS NULL AND industry = p_industry LOOP
    IF EXISTS (SELECT 1 FROM access.roles WHERE tenant_id = p_tenant AND lower(name) = lower(r.name)) THEN CONTINUE; END IF;
    INSERT INTO access.roles (tenant_id, name, description, tier, mfa_required, created_by)
    VALUES (p_tenant, r.name, r.description, r.tier, r.mfa_required, auth.uid()) RETURNING id INTO v_new;
    INSERT INTO access.role_permissions (role_id, perm_key, effect, scope, conditions)
      SELECT v_new, perm_key, effect, scope, conditions FROM access.role_permissions WHERE role_id = r.id;
    INSERT INTO access.field_rules (role_id, module, field, mode) SELECT v_new, module, field, mode FROM access.field_rules WHERE role_id = r.id;
    n := n + 1;
  END LOOP;
  IF n > 0 AND NOT EXISTS (SELECT 1 FROM access.sod_rules WHERE tenant_id = p_tenant) THEN
    INSERT INTO access.sod_rules (tenant_id, key_a, key_b, name, severity) VALUES
      (p_tenant, 'spend.create', 'spend.approve', 'Create and approve own spend', 'high'),
      (p_tenant, 'accounting.create', 'accounting.approve', 'Enter and approve own journals', 'high'),
      (p_tenant, 'payroll.edit', 'payroll.approve', 'Change and approve payroll', 'critical'),
      (p_tenant, 'banking.edit', 'banking.approve', 'Change bank details and release payments', 'critical'),
      (p_tenant, 'access.manage', 'accounting.approve', 'Grant access and approve finance', 'medium');
  END IF;
  PERFORM access.log(p_tenant, 'template_installed', NULL, NULL, jsonb_build_object('industry', p_industry, 'roles', n));
  RETURN n;
END;
$$;

-- P5 access review campaigns
CREATE FUNCTION public.access_start_review(p_tenant uuid, p_name text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM access.require_manager(p_tenant);
  INSERT INTO access.reviews (tenant_id, name, created_by) VALUES (p_tenant, coalesce(nullif(trim(p_name), ''), 'Access review ' || to_char(now(), 'YYYY-MM')), auth.uid())
  RETURNING id INTO v_id;
  INSERT INTO access.review_lines (review_id, user_id, snapshot)
  SELECT v_id, m.user_id, jsonb_build_object('base_role', m.role,
     'roles', (SELECT coalesce(jsonb_agg(r.name), '[]'::jsonb) FROM access.member_roles mr JOIN access.roles r ON r.id = mr.role_id WHERE mr.tenant_id = p_tenant AND mr.user_id = m.user_id),
     'allowed', (SELECT count(*) FROM access.effective(p_tenant, m.user_id) e WHERE e.allowed),
     'sensitive', (SELECT count(*) FROM access.effective(p_tenant, m.user_id) e JOIN access.permissions p ON p.key = e.perm_key WHERE e.allowed AND p.sensitive))
  FROM public.tenant_members m WHERE m.tenant_id = p_tenant;
  PERFORM access.log(p_tenant, 'review_started', NULL, NULL, jsonb_build_object('id', v_id));
  RETURN v_id;
END;
$$;

CREATE FUNCTION public.access_review_decide(p_tenant uuid, p_review uuid, p_user uuid, p_decision text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.require_manager(p_tenant);
  IF p_decision NOT IN ('keep', 'revoke') THEN RAISE EXCEPTION 'Use keep or revoke'; END IF;
  IF p_user = auth.uid() THEN RAISE EXCEPTION 'Someone else must review your own access'; END IF;
  UPDATE access.review_lines l SET decision = p_decision, decided_by = auth.uid(), decided_at = now()
  FROM access.reviews r WHERE r.id = l.review_id AND r.id = p_review AND r.tenant_id = p_tenant AND r.status = 'open' AND l.user_id = p_user;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  -- revoke removes every custom role and allow-override (base role changes stay on the Team page)
  IF p_decision = 'revoke' THEN
    DELETE FROM access.member_roles WHERE tenant_id = p_tenant AND user_id = p_user;
    DELETE FROM access.overrides WHERE tenant_id = p_tenant AND user_id = p_user AND effect = 'allow';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM access.review_lines WHERE review_id = p_review AND decision IS NULL) THEN
    UPDATE access.reviews SET status = 'closed', closed_at = now() WHERE id = p_review;
  END IF;
  PERFORM access.log(p_tenant, 'review_' || p_decision, NULL, p_user, jsonb_build_object('review', p_review));
END;
$$;

-- ------------------------------------------------------------------ grants
DO $$
DECLARE f record;
BEGIN
  FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'access' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'public' AND p.proname LIKE 'access\_%' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
  END LOOP;
END $$;

-- ------------------------------------------------------------------ industry templates (P5)
DO $$
DECLARE
  v uuid;
  t record;
BEGIN
  FOR t IN SELECT * FROM (VALUES
    ('retail', 'Store manager', 'manager', true, ARRAY['commerce','shop','inventory','crm','analytics','scheduler'], ARRAY['view','create','edit','approve','export'], 'branch'),
    ('retail', 'Cashier', 'staff', false, ARRAY['commerce'], ARRAY['view','create'], 'own'),
    ('retail', 'Stock keeper', 'staff', false, ARRAY['inventory'], ARRAY['view','create','edit'], 'branch'),
    ('manufacturing', 'Plant manager', 'manager', true, ARRAY['manufacturing','inventory','iot','projects','analytics'], ARRAY['view','create','edit','approve','export'], 'branch'),
    ('manufacturing', 'Production operator', 'staff', false, ARRAY['manufacturing','iot'], ARRAY['view','create'], 'own'),
    ('manufacturing', 'Purchaser', 'staff', false, ARRAY['spend','inventory'], ARRAY['view','create','edit'], 'company'),
    ('services', 'Project manager', 'manager', true, ARRAY['projects','crm','docs','scheduler','revenue'], ARRAY['view','create','edit','approve'], 'team'),
    ('services', 'Consultant', 'staff', false, ARRAY['projects','docs','scheduler'], ARRAY['view','create','edit'], 'own'),
    ('services', 'Field technician', 'staff', false, ARRAY['field','inventory'], ARRAY['view','create','edit'], 'own'),
    ('finance', 'Finance controller', 'admin', true, ARRAY['accounting','finance','banking','spend','einvoice','analytics'], ARRAY['view','create','edit','approve','export'], 'company'),
    ('finance', 'Bookkeeper', 'staff', false, ARRAY['accounting','spend','einvoice'], ARRAY['view','create','edit'], 'company'),
    ('finance', 'External auditor', 'external', true, ARRAY['accounting','finance','governance'], ARRAY['view','export'], 'company'),
    ('people', 'HR manager', 'manager', true, ARRAY['hr','workforce','scheduler','compensation','payroll'], ARRAY['view','create','edit','approve'], 'company'),
    ('people', 'Recruiter', 'staff', false, ARRAY['hr'], ARRAY['view','create','edit'], 'team'),
    ('sales', 'Sales manager', 'manager', true, ARRAY['crm','revenue','subscriptions','marketing','analytics'], ARRAY['view','create','edit','approve','export'], 'team'),
    ('sales', 'Sales rep', 'staff', false, ARRAY['crm','revenue'], ARRAY['view','create','edit'], 'own')
  ) AS x(industry, name, tier, mfa, mods, actions, scope) LOOP
    INSERT INTO access.roles (tenant_id, name, tier, industry, mfa_required, description)
    VALUES (NULL, t.name, t.tier, t.industry, t.mfa, 'Template: ' || t.industry) RETURNING id INTO v;
    INSERT INTO access.role_permissions (role_id, perm_key, scope)
      SELECT v, p.key, t.scope FROM access.permissions p WHERE p.module = ANY (t.mods) AND p.action = ANY (t.actions);
    IF t.name IN ('Cashier', 'Sales rep', 'Production operator') THEN
      INSERT INTO access.field_rules (role_id, module, field, mode) VALUES (v, 'inventory', 'cost_price', 'hide');
    END IF;
    IF t.name IN ('Recruiter') THEN
      INSERT INTO access.field_rules (role_id, module, field, mode) VALUES (v, 'hr', 'salary', 'hide');
    END IF;
    IF t.name = 'External auditor' THEN
      INSERT INTO access.field_rules (role_id, module, field, mode) VALUES (v, 'banking', 'account_number', 'mask');
    END IF;
  END LOOP;
END $$;
