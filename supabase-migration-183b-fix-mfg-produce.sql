-- mfg.produce referenced produce.made_value with no block label, so every run failed.
-- Adds the <<produce>> block label so the variable reference resolves. Applied as 183b_fix_mfg_produce_label.
DO $$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO d FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='mfg' AND p.proname='produce';
  d := replace(d, E'AS $function$\nDECLARE', E'AS $function$\n<<produce>>\nDECLARE');
  EXECUTE d;
END $$;
