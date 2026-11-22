-- 746: the timetable lists every active service (class rules and deposits apply to one-to-one
-- appointments too); the page offers only group services (capacity > 1) as classes.
DO $$
DECLARE d TEXT := pg_get_functiondef('scheduler.studio_timetable(uuid,date,integer)'::regprocedure);
BEGIN
  d := replace(d, 'FROM scheduler.services WHERE tenant_id = p_tenant AND is_active AND capacity > 1)', 'FROM scheduler.services WHERE tenant_id = p_tenant AND is_active)');
  EXECUTE d;
END $$;
