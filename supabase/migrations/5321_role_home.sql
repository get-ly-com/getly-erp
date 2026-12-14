-- 5321 Role-Only Screens (wave 3, pain: "software is too complicated for my staff")
-- Access Brain (127) already decides what each role may open, and hides menu items. Staff still landed on the full
-- Today page. Added: a home of 3-5 big task tiles per job role.
--   access.role_home         tiles an owner set for a role (optional)
--   public.my_home           the tiles for the signed-in person: their roles' own tiles, or sensible defaults from
--                            the role name (Cashier -> till, Technician -> my jobs, ...), plus leave/expenses for all.
--                            Owners and admins get mode 'full' (normal Today page).
--   public.role_home_save    owners/admins set a role's tiles
-- Tiles are links only; every page still checks permission as before.

CREATE TABLE IF NOT EXISTS access.role_home (
  role_id    uuid PRIMARY KEY REFERENCES access.roles(id) ON DELETE CASCADE,
  tenant_id  uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  tiles      jsonb NOT NULL CHECK (jsonb_typeof(tiles) = 'array' AND jsonb_array_length(tiles) BETWEEN 1 AND 6),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid
);
ALTER TABLE access.role_home ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON access.role_home FROM PUBLIC, anon, authenticated;

-- Default tiles from words in the role name. First match wins; everyone also gets the self-service tiles.
CREATE OR REPLACE FUNCTION access.role_home_default(p_name text)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE
    WHEN n ~ '(cashier|till|counter|front desk|customer desk|sales assistant|barista)' THEN
      '[{"label":"Open the till","href":"/dashboard/shop/register","icon":"money"},
        {"label":"Today''s orders","href":"/dashboard/shop/orders","icon":"invoice"}]'
    WHEN n ~ '(kitchen|chef|cook)' THEN
      '[{"label":"Kitchen screen","href":"/dashboard/shop/kitchen","icon":"inventory"},
        {"label":"Today''s orders","href":"/dashboard/shop/orders","icon":"invoice"}]'
    WHEN n ~ '(technician|engineer|installer|cleaner|plumber|electrician|field|crew|operative)' THEN
      '[{"label":"My jobs today","href":"/dashboard/field/my-jobs","icon":"calendar"}]'
    WHEN n ~ '(driver|courier|delivery)' THEN
      '[{"label":"My deliveries","href":"/dashboard/field/my-jobs","icon":"calendar"},
        {"label":"Routes","href":"/dashboard/field/routes","icon":"map"}]'
    WHEN n ~ '(dispatcher|coordinator|scheduler|supervisor)' THEN
      '[{"label":"Dispatch board","href":"/dashboard/field/dispatch","icon":"calendar"},
        {"label":"Team rota","href":"/dashboard/hr/rota","icon":"people"}]'
    WHEN n ~ '(nurse|doctor|clinician|therapist|receptionist|dentist)' THEN
      '[{"label":"Today''s appointments","href":"/dashboard/scheduler","icon":"calendar"},
        {"label":"Patients","href":"/dashboard/scheduler/patients","icon":"people"}]'
    WHEN n ~ '(stock|store ?keeper|warehouse|picker|purchas)' THEN
      '[{"label":"Receive goods","href":"/dashboard/inventory/receiving","icon":"inventory"},
        {"label":"Stock","href":"/dashboard/inventory","icon":"inventory"}]'
    WHEN n ~ '(sales|account manager|business development)' THEN
      '[{"label":"My leads","href":"/dashboard/crm/leads","icon":"deal"},
        {"label":"My tasks","href":"/dashboard/crm/tasks","icon":"check"}]'
    WHEN n ~ '(bookkeeper|accountant|billing|finance|accounts)' THEN
      '[{"label":"Invoices and expenses","href":"/dashboard/accounting","icon":"invoice"},
        {"label":"Bills","href":"/dashboard/accounting/bills","icon":"invoice"}]'
    WHEN n ~ '(operator|production)' THEN
      '[{"label":"Production","href":"/dashboard/manufacturing","icon":"inventory"}]'
    WHEN n ~ '(project|consultant)' THEN
      '[{"label":"My projects","href":"/dashboard/projects","icon":"calendar"}]'
    ELSE '[]' END::jsonb
  FROM (SELECT lower(coalesce(p_name, '')) AS n) x
$$;

CREATE OR REPLACE FUNCTION public.my_home(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_role text; v_tiles jsonb := '[]'; v_roles jsonb; r record;
BEGIN
  SELECT m.role INTO v_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_role IN ('owner', 'admin') THEN RETURN jsonb_build_object('mode', 'full'); END IF;

  FOR r IN
    SELECT ro.id, ro.name, h.tiles
    FROM access.member_roles mr
    JOIN access.roles ro ON ro.id = mr.role_id
    LEFT JOIN access.role_home h ON h.role_id = ro.id
    WHERE mr.tenant_id = p_tenant AND mr.user_id = auth.uid()
      AND (mr.valid_until IS NULL OR mr.valid_until > now())
    ORDER BY ro.name
  LOOP
    v_tiles := v_tiles || coalesce(r.tiles, access.role_home_default(r.name));
  END LOOP;
  SELECT jsonb_agg(ro.name ORDER BY ro.name) INTO v_roles
  FROM access.member_roles mr JOIN access.roles ro ON ro.id = mr.role_id
  WHERE mr.tenant_id = p_tenant AND mr.user_id = auth.uid() AND (mr.valid_until IS NULL OR mr.valid_until > now());

  -- Self-service for everyone, then drop duplicates by link, keep at most 6
  v_tiles := v_tiles || '[{"label":"Clock in or out","href":"/dashboard/hr/attendance","icon":"clock"},
                          {"label":"Ask for leave","href":"/dashboard/hr/leave","icon":"leave"},
                          {"label":"Claim an expense","href":"/dashboard/hr/expenses","icon":"money"}]'::jsonb;
  SELECT coalesce(jsonb_agg(t ORDER BY ord), '[]') INTO v_tiles FROM (
    SELECT DISTINCT ON (t->>'href') t, ord
    FROM jsonb_array_elements(v_tiles) WITH ORDINALITY AS x(t, ord)
    ORDER BY t->>'href', ord) d
  WHERE ord IS NOT NULL;
  SELECT coalesce(jsonb_agg(t ORDER BY ord), '[]') INTO v_tiles
  FROM (SELECT t, ord FROM jsonb_array_elements(v_tiles) WITH ORDINALITY AS x(t, ord) ORDER BY ord LIMIT 6) y;

  RETURN jsonb_build_object('mode', 'staff', 'roles', coalesce(v_roles, '[]'), 'tiles', v_tiles);
END $$;

CREATE OR REPLACE FUNCTION public.role_home_save(p_tenant uuid, p_role uuid, p_tiles jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE t jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can set a role''s home screen';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM access.roles WHERE id = p_role AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Role not found'; END IF;
  IF p_tiles IS NULL OR jsonb_typeof(p_tiles) <> 'array' OR jsonb_array_length(p_tiles) = 0 THEN
    DELETE FROM access.role_home WHERE role_id = p_role;   -- back to the defaults
    RETURN jsonb_build_object('role_id', p_role, 'tiles', access.role_home_default((SELECT name FROM access.roles WHERE id = p_role)), 'custom', false);
  END IF;
  IF jsonb_array_length(p_tiles) > 6 THEN RAISE EXCEPTION 'Pick up to 6 tiles'; END IF;
  FOR t IN SELECT * FROM jsonb_array_elements(p_tiles) LOOP
    IF coalesce(btrim(t->>'label'), '') = '' OR length(t->>'label') > 40 THEN RAISE EXCEPTION 'Each tile needs a name up to 40 characters'; END IF;
    IF coalesce(t->>'href', '') !~ '^/dashboard/[a-z0-9/_-]*$' THEN RAISE EXCEPTION 'Each tile must link to a page inside the app'; END IF;
  END LOOP;
  INSERT INTO access.role_home (role_id, tenant_id, tiles, updated_by) VALUES (p_role, p_tenant, p_tiles, auth.uid())
  ON CONFLICT (role_id) DO UPDATE SET tiles = excluded.tiles, updated_at = now(), updated_by = auth.uid();
  RETURN jsonb_build_object('role_id', p_role, 'tiles', p_tiles, 'custom', true);
END $$;

-- For the setup screen: every role with its current tiles
CREATE OR REPLACE FUNCTION public.role_home_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can set home screens';
  END IF;
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('role_id', ro.id, 'name', ro.name, 'tier', ro.tier,
      'people', (SELECT count(*) FROM access.member_roles mr WHERE mr.role_id = ro.id),
      'custom', h.role_id IS NOT NULL, 'tiles', coalesce(h.tiles, access.role_home_default(ro.name))) ORDER BY ro.name), '[]')
    FROM access.roles ro LEFT JOIN access.role_home h ON h.role_id = ro.id
    WHERE ro.tenant_id = p_tenant);
END $$;

REVOKE ALL ON FUNCTION access.role_home_default(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.my_home(uuid), public.role_home_save(uuid, uuid, jsonb), public.role_home_list(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_home(uuid), public.role_home_save(uuid, uuid, jsonb), public.role_home_list(uuid) TO authenticated;
