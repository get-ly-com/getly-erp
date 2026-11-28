-- Undo 3011 (module manifest). Removes the module list and its health check functions; nothing else is touched.
drop function if exists core.module_detail(uuid, text);
drop function if exists core.module_registry(uuid);
drop function if exists core.module_health(text, jsonb);
drop function if exists core.module_job_stats();
drop function if exists core.module_tables_now(jsonb);
drop table if exists core.module_manifest;
delete from supabase_migrations.schema_migrations where name = '3011_module_manifest';
notify pgrst, 'reload schema';
