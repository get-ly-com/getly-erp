-- Run after supabase-migration-135. Makes "team" and "branch" reach real.
--
-- Org structure: branches, and teams (a team can sit inside a branch). People belong to any number of units.
-- A custom role that grants <module>.view with scope:
--   own     -> rows the person owns (owner_id / assigned_to / assignee_id equals them)
--   team    -> rows owned by anyone in a team they belong to (plus their own)
--   branch  -> rows owned by anyone in a branch they belong to, or in a team inside that branch (plus their own)
--   company / group -> everything (no limit)
-- Same rule as before for who is limited: base role not owner/admin, and every custom/override allow for that key is
-- narrower than company. The widest of their custom grants wins (team beats own, branch beats team).
-- Reads only; applies to the 20 tables with an owner or assignee column. Rows with no owner stay hidden.

CREATE TABLE IF NOT EXISTS access.org_units (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 80),
  kind text NOT NULL CHECK (kind IN ('branch', 'team')),
  parent_id uuid REFERENCES access.org_units(id) ON DELETE SET NULL,   -- a team's branch
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, kind, name)
);
CREATE INDEX IF NOT EXISTS org_units_tenant ON access.org_units (tenant_id);

CREATE TABLE IF NOT EXISTS access.org_members (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  unit_id uuid NOT NULL REFERENCES access.org_units(id) ON DELETE CASCADE,
  PRIMARY KEY (tenant_id, user_id, unit_id)
);
CREATE INDEX IF NOT EXISTS org_members_unit ON access.org_members (unit_id);
ALTER TABLE access.org_units ENABLE ROW LEVEL SECURITY;
ALTER TABLE access.org_members ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON access.org_units, access.org_members FROM PUBLIC, anon, authenticated;

-- companies where the signed-in user is limited, and how far their reach goes
CREATE OR REPLACE FUNCTION access.restricted_tenants(p_key text) RETURNS TABLE (t uuid, s text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT m.tenant_id,
    (SELECT g.scope FROM access.grants(m.tenant_id, m.user_id) g
      WHERE g.effect = 'allow' AND g.source NOT LIKE 'base role:%' AND access.matches(g.perm_key, p_key)
      ORDER BY array_position(ARRAY['group', 'company', 'branch', 'team', 'own'], g.scope) LIMIT 1)
  FROM public.tenant_members m
  WHERE m.user_id = (SELECT auth.uid()) AND m.role NOT IN ('owner', 'admin')
    AND EXISTS (SELECT 1 FROM access.grants(m.tenant_id, m.user_id) g
                WHERE g.effect = 'allow' AND g.source NOT LIKE 'base role:%' AND access.matches(g.perm_key, p_key))
    AND NOT EXISTS (SELECT 1 FROM access.grants(m.tenant_id, m.user_id) g
                WHERE g.effect = 'allow' AND g.source NOT LIKE 'base role:%' AND access.matches(g.perm_key, p_key) AND g.scope IN ('company', 'group'));
$$;

-- (company, person) pairs the signed-in user may see through team or branch reach
CREATE OR REPLACE FUNCTION access.visible_owners(p_key text) RETURNS TABLE (t uuid, u uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH me AS (SELECT r.t, r.s FROM access.restricted_tenants(p_key) r WHERE r.s IN ('team', 'branch')),
  my_units AS (
    SELECT om.tenant_id, om.unit_id FROM access.org_members om JOIN me ON me.t = om.tenant_id
    WHERE om.user_id = (SELECT auth.uid())
  ),
  teams AS (   -- team reach: the teams I belong to
    SELECT mu.tenant_id, mu.unit_id FROM my_units mu JOIN access.org_units ou ON ou.id = mu.unit_id AND ou.kind = 'team'
    WHERE (SELECT s FROM me WHERE me.t = mu.tenant_id) IN ('team', 'branch')
  ),
  branches AS (   -- branch reach: branches I belong to, and the branch of each team I belong to
    SELECT mu.tenant_id, ou.id AS unit_id FROM my_units mu JOIN access.org_units ou ON ou.id = mu.unit_id AND ou.kind = 'branch'
    UNION
    SELECT mu.tenant_id, ou.parent_id FROM my_units mu JOIN access.org_units ou ON ou.id = mu.unit_id AND ou.kind = 'team' AND ou.parent_id IS NOT NULL
  ),
  units AS (
    SELECT tenant_id, unit_id FROM teams
    UNION
    SELECT b.tenant_id, b.unit_id FROM branches b WHERE (SELECT s FROM me WHERE me.t = b.tenant_id) = 'branch'
    UNION   -- teams inside my branches
    SELECT b.tenant_id, ou.id FROM branches b JOIN access.org_units ou ON ou.parent_id = b.unit_id
    WHERE (SELECT s FROM me WHERE me.t = b.tenant_id) = 'branch'
  )
  SELECT DISTINCT om.tenant_id, om.user_id FROM units un JOIN access.org_members om ON om.unit_id = un.unit_id AND om.tenant_id = un.tenant_id;
$$;

CREATE OR REPLACE FUNCTION access.apply_own_policies() RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r record; v_mod text; v_key text; n int := 0;
BEGIN
  FOR r IN
    SELECT t.schemaname AS s, t.tablename AS tbl,
      (SELECT array_agg(c2.column_name ORDER BY c2.column_name) FROM information_schema.columns c2
        WHERE c2.table_schema = t.schemaname AND c2.table_name = t.tablename
          AND c2.column_name IN ('owner_id', 'assigned_to', 'assignee_id') AND c2.data_type = 'uuid') AS cols
    FROM pg_tables t
    WHERE t.rowsecurity AND EXISTS (SELECT 1 FROM pg_policies p WHERE p.schemaname = t.schemaname AND p.tablename = t.tablename AND p.policyname = 'access_view')
  LOOP
    CONTINUE WHEN r.cols IS NULL;
    v_mod := CASE WHEN r.s IN ('hr', 'comp') AND r.tbl ~ '^(compensation|pay_|payslip|payroll)' THEN 'payroll'
                  ELSE access.module_of(r.s, r.tbl) END;
    CONTINUE WHEN v_mod IS NULL;
    v_key := v_mod || '.view';
    EXECUTE format('DROP POLICY IF EXISTS access_own ON %I.%I', r.s, r.tbl);
    EXECUTE format(
      'CREATE POLICY access_own ON %I.%I AS RESTRICTIVE FOR SELECT TO authenticated USING (tenant_id NOT IN (SELECT rt.t FROM access.restricted_tenants(%L) rt) OR %s)',
      r.s, r.tbl, v_key,
      (SELECT string_agg(format('%1$I = (SELECT auth.uid()) OR (tenant_id, %1$I) IN (SELECT vo.t, vo.u FROM access.visible_owners(%2$L) vo)', c, v_key), ' OR ') FROM unnest(r.cols) c));
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;

-- ------------------------------------------------------------------ management (owners and admins)
CREATE OR REPLACE FUNCTION public.access_org(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.require_manager(p_tenant);
  RETURN jsonb_build_object('units', (
    SELECT coalesce(jsonb_agg(jsonb_build_object('id', ou.id, 'name', ou.name, 'kind', ou.kind, 'parent_id', ou.parent_id,
      'members', (SELECT coalesce(jsonb_agg(om.user_id), '[]'::jsonb) FROM access.org_members om WHERE om.unit_id = ou.id)) ORDER BY ou.kind, ou.name), '[]'::jsonb)
    FROM access.org_units ou WHERE ou.tenant_id = p_tenant));
END;
$$;

CREATE OR REPLACE FUNCTION public.access_org_save_unit(p_tenant uuid, p_id uuid, p_name text, p_kind text, p_parent uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := p_id;
BEGIN
  PERFORM access.require_manager(p_tenant);
  IF p_kind NOT IN ('branch', 'team') THEN RAISE EXCEPTION 'Use branch or team'; END IF;
  IF p_parent IS NOT NULL AND (p_kind <> 'team' OR NOT EXISTS (SELECT 1 FROM access.org_units WHERE id = p_parent AND tenant_id = p_tenant AND kind = 'branch')) THEN
    RAISE EXCEPTION 'Only a team can sit inside a branch';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO access.org_units (tenant_id, name, kind, parent_id) VALUES (p_tenant, trim(p_name), p_kind, p_parent) RETURNING id INTO v_id;
  ELSE
    UPDATE access.org_units SET name = trim(p_name), parent_id = p_parent WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  PERFORM access.log(p_tenant, 'org_saved', NULL, NULL, jsonb_build_object('unit', trim(p_name), 'kind', p_kind));
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.access_org_delete_unit(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.require_manager(p_tenant);
  DELETE FROM access.org_units WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.log(p_tenant, 'org_deleted', NULL, NULL, jsonb_build_object('id', p_id));
END;
$$;

CREATE OR REPLACE FUNCTION public.access_org_set_members(p_tenant uuid, p_unit uuid, p_users uuid[]) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM access.org_units WHERE id = p_unit AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  DELETE FROM access.org_members WHERE unit_id = p_unit AND tenant_id = p_tenant;
  INSERT INTO access.org_members (tenant_id, user_id, unit_id)
  SELECT p_tenant, m.user_id, p_unit FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = ANY (coalesce(p_users, '{}'));
  PERFORM access.log(p_tenant, 'org_members', NULL, NULL, jsonb_build_object('unit', p_unit, 'people', coalesce(array_length(p_users, 1), 0)));
END;
$$;

REVOKE ALL ON FUNCTION access.restricted_tenants(text), access.visible_owners(text), access.apply_own_policies() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION access.restricted_tenants(text), access.visible_owners(text) TO authenticated;
REVOKE ALL ON FUNCTION public.access_org(uuid), public.access_org_save_unit(uuid, uuid, text, text, uuid),
  public.access_org_delete_unit(uuid, uuid), public.access_org_set_members(uuid, uuid, uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.access_org(uuid), public.access_org_save_unit(uuid, uuid, text, text, uuid),
  public.access_org_delete_unit(uuid, uuid), public.access_org_set_members(uuid, uuid, uuid[]) TO authenticated;

SELECT access.apply_own_policies();
