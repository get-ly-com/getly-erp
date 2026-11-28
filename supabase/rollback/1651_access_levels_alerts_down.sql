-- Undo 1651_access_levels_alerts.sql
drop function if exists public.access_alert_review(uuid, text, text, text);
drop function if exists public.access_alerts(uuid, integer, integer);
drop function if exists public.access_levels(uuid);
drop table if exists access.alert_reviews;
delete from supabase_migrations.schema_migrations where name = 'access_levels_alerts' or version = '1651';
notify pgrst, 'reload schema';
