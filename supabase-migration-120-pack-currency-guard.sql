-- Run after supabase-migration-119.
-- Fix: install_country_pack must never set a base currency for a company that has already posted entries,
-- even when it has no accounting.settings row yet. Patches the live function in place (same change as in 116).
DO $m$
DECLARE d text;
BEGIN
  d := pg_get_functiondef('accounting.install_country_pack(uuid, text)'::regprocedure);
  IF position('INSERT INTO accounting.settings (tenant_id, base_currency) VALUES (p_tenant, v_cur) ON CONFLICT (tenant_id) DO NOTHING;' IN d) = 0 THEN
    RAISE EXCEPTION 'install_country_pack: expected text not found';
  END IF;
  d := replace(d,
    'INSERT INTO accounting.settings (tenant_id, base_currency) VALUES (p_tenant, v_cur) ON CONFLICT (tenant_id) DO NOTHING;',
    'INSERT INTO accounting.settings (tenant_id, base_currency) SELECT p_tenant, v_cur
      WHERE NOT EXISTS (SELECT 1 FROM accounting.journal_entries j WHERE j.tenant_id = p_tenant)
      ON CONFLICT (tenant_id) DO NOTHING;');
  EXECUTE d;
END $m$;
NOTIFY pgrst, 'reload schema';
