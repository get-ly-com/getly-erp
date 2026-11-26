-- 809: A plan's max_dependants of 0 (the default; the plan form has no field for it) blocked every
-- spouse/children/family enrolment. Treat 0 or empty as "no set limit" (cap 20), the same as NULL.
DO $m$
DECLARE d text; n text;
BEGIN
  d := pg_get_functiondef('comp.my_enrol(uuid,uuid,text,uuid[])'::regprocedure);
  n := replace(d, 'IF coalesce(b.max_dependants, 20) < v_n THEN RAISE EXCEPTION ''This plan covers at most % dependants'', b.max_dependants; END IF;',
                  'IF coalesce(nullif(b.max_dependants, 0), 20) < v_n THEN RAISE EXCEPTION ''This plan covers at most % dependants'', coalesce(nullif(b.max_dependants, 0), 20); END IF;');
  IF n = d THEN RAISE EXCEPTION 'dependant limit text not found'; END IF;
  EXECUTE n;
END $m$;
