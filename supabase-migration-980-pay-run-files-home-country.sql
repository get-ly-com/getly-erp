-- 980: Pay run files say the company's home country, so the screen can offer the right salary payment file
-- (SEPA for euro countries, NACHA ACH for the US, WPS in the Gulf, ISO 20022 everywhere else).

DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.pay_run_files(uuid,uuid)'::regprocedure);
BEGIN
  IF position('home_country' IN def) = 0 THEN
    def := replace(def,
      E'    ''currency'', coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant), ''USD''),',
      E'    ''currency'', coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant), ''USD''),\n'
      || E'    ''home_country'', (SELECT tc.country FROM core.tenant_countries tc WHERE tc.tenant_id = p_tenant ORDER BY tc.is_home DESC, tc.added_at LIMIT 1),');
    IF position('home_country' IN def) = 0 THEN
      RAISE EXCEPTION '980: could not patch hr.pay_run_files';
    END IF;
    EXECUTE def;
  END IF;
END;
$migration$;
