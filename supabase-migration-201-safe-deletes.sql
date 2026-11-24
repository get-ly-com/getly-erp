-- 201: The API refuses DELETE without a WHERE clause (safe updates), so these functions failed whenever the
-- app called them: the 13-week cash forecast (Command centre cockpit, Cash shortfall agent), the cash flow
-- statement and the manufacturing levy run. Each clears a scratch table; WHERE true keeps the same behaviour.
-- Applied live by rewriting each function's own definition.
DO $x$ DECLARE f RECORD; src TEXT; out TEXT;
BEGIN
  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname, p.proname) IN (('accounting','cash_forecast_13w'), ('accounting','cash_flow_statement'), ('mfg','res_levy_run')) LOOP
    src := pg_get_functiondef(f.oid);
    out := regexp_replace(src, '(DELETE\s+FROM\s+[a-z_."]+)\s*;', '\1 WHERE true;', 'gi');
    IF out <> src THEN EXECUTE out; END IF;
  END LOOP;
END $x$;
