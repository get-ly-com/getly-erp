-- 5020 module check: learning
-- Fix: learning.school_tt_autobuild with p_clear = true always failed with
-- 'record "n" is not assigned yet' because the DELETE used table alias "n",
-- which clashes with the RECORD loop variable n. Rename the alias and also
-- limit the needs join to the same tenant.
DO $m$
DECLARE
  d text := pg_get_functiondef('learning.school_tt_autobuild(uuid,integer,uuid,boolean,boolean)'::regprocedure);
  a text := 'DELETE FROM learning.school_timetable x USING learning.school_tt_needs n
      WHERE x.tenant_id = p_tenant AND n.class_id = x.class_id AND n.subject_id = x.subject_id';
  b text := 'DELETE FROM learning.school_timetable x USING learning.school_tt_needs tn
      WHERE x.tenant_id = p_tenant AND tn.tenant_id = p_tenant AND tn.class_id = x.class_id AND tn.subject_id = x.subject_id';
BEGIN
  IF position(b in d) > 0 THEN RETURN; END IF;
  IF (length(d) - length(replace(d, a, ''))) / length(a) <> 1 THEN RAISE EXCEPTION 'anchor count'; END IF;
  EXECUTE replace(d, a, b);
END $m$;
