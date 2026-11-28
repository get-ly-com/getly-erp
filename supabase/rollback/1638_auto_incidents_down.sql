-- Undo 1638 (automatic incidents + admin failure feed). Incidents already opened stay on the status page as normal
-- incidents; only the trigger, functions and the two helper tables are removed.
drop trigger if exists status_checks_auto_incident on platform.status_checks;
drop function if exists platform.status_auto_incident_on_check();
drop function if exists public.platform_failure_feed(integer);
drop table if exists platform.status_auto_incidents;
drop table if exists platform.status_streaks;
delete from supabase_migrations.schema_migrations where name = '1638_auto_incidents';
notify pgrst, 'reload schema';
