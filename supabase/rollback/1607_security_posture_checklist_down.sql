-- Undo 1607 (security posture checklist). Drops the one read-only function; no data was stored.
drop function if exists public.security_posture(uuid);
delete from supabase_migrations.schema_migrations where name = '1607_security_posture_checklist';
notify pgrst, 'reload schema';
