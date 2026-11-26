-- 341b: journal source for cash call reclass must be an allowed source type (applied to production; 341 file already carries the fix)
DO $$ BEGIN EXECUTE replace(pg_get_functiondef('mfg.og_cash_call_issue(uuid,uuid,numeric,date,text)'::regprocedure), '''adjustment''', '''manual'''); END $$;
-- 341c: loop variable clashed with the table alias in og_allocation_post (applied to production; 341 file already carries the fix)
DO $$ BEGIN EXECUTE replace(pg_get_functiondef('mfg.og_allocation_post(uuid,uuid)'::regprocedure),
 'SELECT l.*, s.unit, s.unit_price FROM mfg.og_allocation_lines l JOIN mfg.res_sites s ON s.id = l.site_id WHERE l.allocation_id = al.id AND l.oil_bbl > 0',
 'SELECT x.*, s.unit, s.unit_price FROM mfg.og_allocation_lines x JOIN mfg.res_sites s ON s.id = x.site_id WHERE x.allocation_id = al.id AND x.oil_bbl > 0'); END $$;
