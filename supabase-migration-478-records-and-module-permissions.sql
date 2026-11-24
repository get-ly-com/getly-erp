-- 478: Role control for every industry screen, and a permission module for every menu item.
--
-- 1. Industry records (7,962 screen types across 1,339 sub-industries) used to sit under one "commerce"
--    permission. Now:
--      records.<action>          all record screens (view, create, edit, delete, approve, export)
--      rec_<code>.<action>       one screen type, e.g. rec_patient_chart.edit, or rec_patient_chart.* for all actions
--    A rule on one screen type wins: allow it to open just that screen, deny it to close just that screen.
--    Built-in roles keep what they had: owners and admins everything, accountants view/create/edit/export,
--    viewers view only. The per-type keys aren't listed one by one in the catalogue (that would be ~32,000 rows);
--    roles may still use them, checked by pattern.
-- 2. Menu items that had no permission module now have one: pos, tax, contracts, sustainability, meetings,
--    marketplace, school.

-- ---------- catalogue ----------
INSERT INTO access.permissions (key, module, action, label, sensitive)
SELECT m || '.' || a, m, a, initcap(replace(l, '_', ' ')) || ': ' || a, a IN ('delete', 'approve', 'export')
FROM (VALUES ('records', 'industry records'), ('pos', 'point of sale'), ('tax', 'tax'), ('contracts', 'contracts'),
             ('sustainability', 'sustainability'), ('meetings', 'meetings'), ('marketplace', 'marketplace'), ('school', 'school')) m(m, l)
CROSS JOIN unnest(ARRAY['view', 'create', 'edit', 'delete', 'approve', 'export']) a
ON CONFLICT (key) DO NOTHING;

-- ---------- decision for one record type ----------
CREATE OR REPLACE FUNCTION access.records_can(p_tenant uuid, p_type text, p_action text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  d jsonb;
BEGIN
  IF p_type IS NOT NULL THEN
    d := access.decide(p_tenant, (SELECT auth.uid()), 'rec_' || p_type || '.' || p_action);
    -- an explicit rule on this screen type wins (deny beats allow); '*' (owner/admin) also lands here
    IF (d ->> 'allowed')::boolean THEN RETURN true; END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(d -> 'rules') r WHERE r ->> 'effect' = 'deny') THEN RETURN false; END IF;
  END IF;
  RETURN (access.decide(p_tenant, (SELECT auth.uid()), 'records.' || p_action) ->> 'allowed')::boolean;
END;
$function$;
REVOKE ALL ON FUNCTION access.records_can(uuid, text, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION access.records_can(uuid, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION commerce.ir_gate(p_tenant uuid, p_type text, p_action text)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  -- (no denial log here: several record functions are read-only, and the log writes)
  IF NOT access.records_can(p_tenant, p_type, p_action) THEN
    RAISE EXCEPTION 'Your role can''t % these records. Ask an admin for access.', p_action USING ERRCODE = '42501';
  END IF;
END;
$function$;

-- Records screen types this person may open (for the menu and screen lists)
CREATE OR REPLACE FUNCTION public.records_allowed_types(p_tenant uuid)
 RETURNS text[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT coalesce(array_agg(t ->> 'code'), '{}') FROM jsonb_array_elements(commerce.ir_types(p_tenant)) t
  WHERE access.records_can(p_tenant, t ->> 'code', 'view');
$function$;
REVOKE ALL ON FUNCTION public.records_allowed_types(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.records_allowed_types(uuid) TO authenticated;

-- ---------- roles may use per-type keys ----------
DO $patch$
DECLARE
  def text := pg_get_functiondef('public.access_save_role(uuid,jsonb)'::regprocedure);
  old text := $o$IF NOT (g ->> 'key' = '*' OR EXISTS$o$;
  new text := $n$IF NOT (g ->> 'key' = '*' OR (g ->> 'key') ~ '^rec_[a-z0-9_]+\.(\*|view|create|edit|delete|approve|export)$' OR EXISTS$n$;
BEGIN
  IF position(new IN def) > 0 THEN RETURN; END IF;
  IF position(old IN def) = 0 THEN RAISE EXCEPTION 'access_save_role changed; update migration 478'; END IF;
  EXECUTE replace(def, old, new);
END
$patch$;

-- ---------- every record function checks the role ----------
-- The check goes right after the existing company-membership check at the top of each function.
DO $patch$
DECLARE
  f record;
  def text;
  gate text;
  at int;
BEGIN
  FOR f IN SELECT * FROM (VALUES
      ('ir_list',        'p_type',  'view'),
      ('ir_balances',    'p_type',  'view'),
      ('ir_tariff_get',  'p_type',  'view'),
      ('ir_history',     'record',  'view'),
      ('ir_save',        'save',    NULL),
      ('ir_import',      'p_type',  'create'),
      ('ir_bill',        'p_type',  'edit'),
      ('ir_tariff_save', 'p_type',  'edit'),
      ('ir_photo',       'record',  'edit'),
      ('ir_sign',        'record',  'edit'),
      ('ir_share',       'record',  'export')
    ) v(fn, src, action)
  LOOP
    def := pg_get_functiondef(('commerce.' || f.fn)::regproc);
    CONTINUE WHEN position('commerce.ir_gate(' IN def) > 0;  -- already done
    gate := CASE f.src
      WHEN 'p_type' THEN format('PERFORM commerce.ir_gate(p_tenant, p_type, %L);', f.action)
      WHEN 'save'   THEN 'PERFORM commerce.ir_gate(p_tenant, p_type, CASE WHEN p_id IS NULL THEN ''create'' ELSE ''edit'' END);'
      WHEN 'record' THEN format('PERFORM commerce.ir_gate(p_tenant, (SELECT type_code FROM commerce.ir_records WHERE id = p_id AND tenant_id = p_tenant), %L);', f.action)
    END;
    at := position(E'\nBEGIN\n' IN def);
    IF at = 0 THEN RAISE EXCEPTION 'No body start found in %', f.fn; END IF;
    EXECUTE overlay(def PLACING E'\nBEGIN\n  ' || gate || E'\n' FROM at FOR length(E'\nBEGIN\n'));
  END LOOP;
END
$patch$;

-- ---------- records page: only the screen types the role may open (applied as 479) ----------
CREATE OR REPLACE FUNCTION commerce.ir_start(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE r text := commerce.ind3_reader(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    -- only the screen types this person's role may open, each saying whether they may change it
    'types', coalesce((SELECT jsonb_agg(t || jsonb_build_object('can_edit', access.records_can(p_tenant, t ->> 'code', 'edit')))
      FROM jsonb_array_elements(commerce.ir_types(p_tenant)) t WHERE access.records_can(p_tenant, t ->> 'code', 'view')), '[]'),
    'can_edit', r <> 'viewer',
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'phone', phone) ORDER BY name)
      FROM (SELECT id, name, phone FROM accounting.customers WHERE tenant_id = p_tenant AND is_active ORDER BY name LIMIT 3000) c), '[]'),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'sku', sku) ORDER BY name)
      FROM (SELECT id, name, sku FROM inventory.items WHERE tenant_id = p_tenant ORDER BY name LIMIT 3000) i), '[]'));
END $function$;
