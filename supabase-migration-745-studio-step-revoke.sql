-- 745: studio_step is an internal date helper; keep it off the public API
REVOKE ALL ON FUNCTION scheduler.studio_step(DATE, TEXT) FROM PUBLIC, anon, authenticated;
