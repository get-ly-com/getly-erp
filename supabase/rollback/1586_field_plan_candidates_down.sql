-- Undo 1586 (customers to offer a service agreement). Read-only function, so no data is lost.
drop function if exists field.plan_candidates(uuid);
delete from supabase_migrations.schema_migrations where name = '1586_field_plan_candidates';
notify pgrst, 'reload schema';
