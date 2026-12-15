-- 4901: HR module check (module 3 of 27).
-- Problem: a new company starts with no payroll rule pack, so legal items that only the
-- pack computes (UAE/Saudi end-of-service gratuity, GOSI/GPSSA, income tax for packs that
-- have it) silently stay at zero until someone finds Payroll rules and assigns every employee.
--
-- Fix, kept narrow so no company that already pays people sees a change:
--  1. On a company's FIRST pay run, if it has no rule pack at all and no flat rates set in
--     HR settings, add its home country's pack and put every employee without a pack on it.
--  2. When a new employee is added and the company has an active pack for its home country,
--     the new employee goes on that pack (only if they have no payroll profile yet).
-- People can still be moved off the pack on Payroll rules, as before.

CREATE OR REPLACE FUNCTION hr.first_run_rule_pack(p_tenant uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_country text;
  v_pack uuid;
BEGIN
  IF EXISTS (SELECT 1 FROM hr.pay_runs WHERE tenant_id = p_tenant AND status <> 'void') THEN
    RETURN NULL;
  END IF;
  IF EXISTS (SELECT 1 FROM hr.rule_packs WHERE tenant_id = p_tenant) THEN
    RETURN NULL;
  END IF;
  IF EXISTS (SELECT 1 FROM hr.settings s WHERE s.tenant_id = p_tenant
             AND (coalesce(s.income_tax_rate, 0) <> 0 OR coalesce(s.employee_rate, 0) <> 0 OR coalesce(s.employer_rate, 0) <> 0)) THEN
    RETURN NULL;
  END IF;
  SELECT c.country INTO v_country FROM core.tenant_countries c
    WHERE c.tenant_id = p_tenant AND c.is_home ORDER BY c.country LIMIT 1;
  IF v_country IS NULL OR hr.rule_params_for(upper(v_country)) IS NULL THEN
    RETURN NULL;
  END IF;

  v_pack := (hr.add_rule_pack(p_tenant, v_country)->>'id')::uuid;

  INSERT INTO hr.payroll_profiles (employee_id, tenant_id, rule_pack_id)
    SELECT e.id, p_tenant, v_pack FROM hr.employees e WHERE e.tenant_id = p_tenant
  ON CONFLICT (employee_id) DO UPDATE SET rule_pack_id = EXCLUDED.rule_pack_id, updated_at = now()
    WHERE hr.payroll_profiles.rule_pack_id IS NULL;

  RETURN v_pack;
END;
$function$;

CREATE OR REPLACE FUNCTION hr.default_rule_pack(p_tenant uuid, p_employee uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_pack uuid;
BEGIN
  SELECT p.id INTO v_pack FROM hr.rule_packs p
    JOIN core.tenant_countries c ON c.tenant_id = p.tenant_id AND c.is_home AND upper(c.country) = p.country
    WHERE p.tenant_id = p_tenant AND p.is_active
    ORDER BY p.created_at LIMIT 1;
  IF v_pack IS NOT NULL THEN
    INSERT INTO hr.payroll_profiles (employee_id, tenant_id, rule_pack_id)
      VALUES (p_employee, p_tenant, v_pack)
    ON CONFLICT (employee_id) DO NOTHING;
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION hr.first_run_rule_pack(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION hr.default_rule_pack(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- Hook both helpers into the live functions at one exact spot each.
DO $hook$
DECLARE
  def text;
  anchor text;
BEGIN
  def := pg_get_functiondef('hr.create_pay_run(uuid,date,date)'::regprocedure);
  anchor := E'  SELECT coalesce(max(run_number), 0) + 1 INTO next_number FROM hr.pay_runs WHERE tenant_id = p_tenant;\n';
  IF (length(def) - length(replace(def, anchor, ''))) / length(anchor) <> 1 THEN
    RAISE EXCEPTION '4901: create_pay_run anchor not found exactly once';
  END IF;
  IF strpos(def, 'first_run_rule_pack') = 0 THEN
    EXECUTE replace(def, anchor, E'  PERFORM hr.first_run_rule_pack(p_tenant);\n' || anchor);
  END IF;

  def := pg_get_functiondef('hr.save_employee(uuid,uuid,jsonb)'::regprocedure);
  anchor := E'  RETURN (SELECT row_to_json(e) FROM hr.employees e WHERE id = row_id);\n';
  IF (length(def) - length(replace(def, anchor, ''))) / length(anchor) <> 1 THEN
    RAISE EXCEPTION '4901: save_employee anchor not found exactly once';
  END IF;
  IF strpos(def, 'default_rule_pack') = 0 THEN
    EXECUTE replace(def, anchor, E'  IF p_employee IS NULL THEN\n    PERFORM hr.default_rule_pack(p_tenant, row_id);\n  END IF;\n\n' || anchor);
  END IF;
END
$hook$;
