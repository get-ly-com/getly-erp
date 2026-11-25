-- 1128: Keep companies' payroll rule packs up to date.
-- A rule pack keeps its own copy of a country's figures (hr.rule_packs.params, copied by hr.add_rule_pack), so later
-- fixes to Get-ly's figures (hr.income_tax_tables, country packs, the built-in SA/AE/GB/US defaults) don't reach it.
--   hr.rule_pack_latest(country, params)  {differs, changed:[...], current_year, latest_year}: what differs from
--       Get-ly's latest (hr.rule_params_for), ignoring dates and source links. A pack the company edited also differs.
--   hr.refresh_rule_pack(tenant, pack)     takes the latest figures; the old copy is kept in prev_params
--   hr.undo_rule_pack_refresh(tenant, pack) puts the old copy back (once)
--   hr.payroll_setup now returns latest, can_undo and refreshed_at with each pack.
-- Owners and admins (and accountants where allowed) only, through hr.require_payroll, like every rule pack change.

ALTER TABLE hr.rule_packs ADD COLUMN IF NOT EXISTS prev_params jsonb;
ALTER TABLE hr.rule_packs ADD COLUMN IF NOT EXISTS refreshed_at timestamptz;

CREATE OR REPLACE FUNCTION hr.rule_params_core(p jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN jsonb_typeof(p) <> 'object' THEN p
    WHEN jsonb_typeof(p->'income_tax') = 'object'
      THEN (p - 'pack_updated' - 'pack_status' - 'to_check') || jsonb_build_object('income_tax', (p->'income_tax') - 'sources' - 'checked_on' - 'note')
    ELSE p - 'pack_updated' - 'pack_status' - 'to_check' END $$;

CREATE OR REPLACE FUNCTION hr.rule_pack_latest(p_country text, p_params jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE
  latest jsonb := hr.rule_params_for(p_country);
  a jsonb; b jsonb; changed jsonb := '[]'::jsonb;
BEGIN
  IF latest IS NULL THEN
    RETURN jsonb_build_object('differs', false, 'available', false);
  END IF;
  a := hr.rule_params_core(p_params);
  b := hr.rule_params_core(latest);
  IF a IS NOT DISTINCT FROM b THEN
    RETURN jsonb_build_object('differs', false, 'available', true, 'latest_year', latest #>> '{income_tax,tax_year}');
  END IF;
  -- Name what changed: income tax settings one by one, then the other top-level parts
  SELECT coalesce(jsonb_agg(DISTINCT k ORDER BY k), '[]'::jsonb) INTO changed FROM (
    SELECT 'income_tax.' || k AS k FROM (
      SELECT jsonb_object_keys(coalesce(a->'income_tax', '{}'::jsonb)) k UNION SELECT jsonb_object_keys(coalesce(b->'income_tax', '{}'::jsonb))) x
      WHERE (a->'income_tax'->k) IS DISTINCT FROM (b->'income_tax'->k)
    UNION
    SELECT k FROM (SELECT jsonb_object_keys(a) k UNION SELECT jsonb_object_keys(b)) y
      WHERE k <> 'income_tax' AND (a->k) IS DISTINCT FROM (b->k)) z;
  RETURN jsonb_build_object('differs', true, 'available', true, 'changed', changed,
    'current_year', p_params #>> '{income_tax,tax_year}', 'latest_year', latest #>> '{income_tax,tax_year}');
END $$;
REVOKE ALL ON FUNCTION hr.rule_pack_latest(text, jsonb) FROM public, anon;

CREATE OR REPLACE FUNCTION hr.refresh_rule_pack(p_tenant uuid, p_pack uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pack hr.rule_packs; latest jsonb;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO pack FROM hr.rule_packs WHERE id = p_pack AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule pack not found'; END IF;
  latest := hr.rule_params_for(pack.country);
  IF latest IS NULL THEN RAISE EXCEPTION 'Get-ly has no figures for that country to refresh from'; END IF;
  IF hr.rule_params_core(pack.params) IS NOT DISTINCT FROM hr.rule_params_core(latest) THEN
    RAISE EXCEPTION 'This pack already has the latest figures';
  END IF;
  PERFORM hr.check_rule_params(pack.country, latest);
  UPDATE hr.rule_packs SET prev_params = params, params = latest, refreshed_at = now(), updated_at = now(),
      checked_on = NULL, checked_by = NULL
    WHERE id = p_pack;
  RETURN (SELECT row_to_json(p) FROM hr.rule_packs p WHERE id = p_pack);
END $$;
REVOKE ALL ON FUNCTION hr.refresh_rule_pack(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.refresh_rule_pack(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION hr.undo_rule_pack_refresh(p_tenant uuid, p_pack uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pack hr.rule_packs;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO pack FROM hr.rule_packs WHERE id = p_pack AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule pack not found'; END IF;
  IF pack.prev_params IS NULL THEN RAISE EXCEPTION 'There is no earlier copy to go back to'; END IF;
  UPDATE hr.rule_packs SET params = prev_params, prev_params = NULL, refreshed_at = NULL, updated_at = now(),
      checked_on = NULL, checked_by = NULL
    WHERE id = p_pack;
  RETURN (SELECT row_to_json(p) FROM hr.rule_packs p WHERE id = p_pack);
END $$;
REVOKE ALL ON FUNCTION hr.undo_rule_pack_refresh(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.undo_rule_pack_refresh(uuid, uuid) TO authenticated;

-- The payroll screen sees the status of each pack
DO $do$
DECLARE d text := pg_get_functiondef('hr.payroll_setup'::regproc); n2 text;
BEGIN
  IF position('rule_pack_latest' IN d) = 0 THEN
    n2 := replace(d, $q$'people', (SELECT count(*) FROM hr.payroll_profiles f WHERE f.rule_pack_id = p.id))$q$,
      $q$'people', (SELECT count(*) FROM hr.payroll_profiles f WHERE f.rule_pack_id = p.id),
        'latest', hr.rule_pack_latest(p.country, p.params), 'can_undo', p.prev_params IS NOT NULL, 'refreshed_at', p.refreshed_at)$q$);
    IF n2 = d THEN RAISE EXCEPTION '1128: payroll_setup patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Checks, rolled back by raising at the end of a block
DO $check$
DECLARE t uuid := (SELECT id FROM public.tenants ORDER BY created_at LIMIT 1); v_pack uuid; l jsonb; ok boolean := false;
BEGIN
  BEGIN
    -- An old Spain pack (no solidarity line, older ES table) differs, names what changed, refreshes and undoes
    INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params)
      VALUES (t, 'ES', 'zz refresh test', 'EUR', hr.rule_params_for('ES') #- '{income_tax,withholding_limit}' #- '{income_tax,options}') RETURNING id INTO v_pack;
    l := hr.rule_pack_latest('ES', (SELECT params FROM hr.rule_packs WHERE id = v_pack));
    IF NOT (l->>'differs')::boolean OR NOT (l->'changed') ? 'income_tax.withholding_limit' OR NOT (l->'changed') ? 'income_tax.options' THEN
      RAISE EXCEPTION '1128: old pack not flagged: %', l; END IF;
    UPDATE hr.rule_packs SET prev_params = params, params = hr.rule_params_for('ES'), refreshed_at = now() WHERE id = v_pack;
    l := hr.rule_pack_latest('ES', (SELECT params FROM hr.rule_packs WHERE id = v_pack));
    IF (l->>'differs')::boolean THEN RAISE EXCEPTION '1128: refreshed pack still differs: %', l; END IF;
    -- A fresh pack does not differ, even though pack_updated / checked_on dates move
    IF (hr.rule_pack_latest('PL', hr.rule_params_for('PL') || '{"pack_updated":"2020-01-01"}'::jsonb)->>'differs')::boolean THEN
      RAISE EXCEPTION '1128: dates alone flag a pack'; END IF;
    -- Built-in countries compare too
    IF (hr.rule_pack_latest('GB', hr.rule_params_for('GB'))->>'differs')::boolean THEN RAISE EXCEPTION '1128: fresh GB pack differs'; END IF;
    ok := true;
    RAISE EXCEPTION 'rule_pack_refresh_rollback';
  EXCEPTION WHEN raise_exception THEN
    IF sqlerrm <> 'rule_pack_refresh_rollback' THEN RAISE; END IF;
  END;
  IF NOT ok THEN RAISE EXCEPTION '1128: checks did not finish'; END IF;
END
$check$;
