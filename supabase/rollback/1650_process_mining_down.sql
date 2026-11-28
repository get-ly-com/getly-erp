-- Undo 1650
drop function if exists analytics.process_mining(uuid, text, int);
drop function if exists analytics.process_steps(uuid, text);
delete from supabase_migrations.schema_migrations where name = '1650_process_mining';
notify pgrst, 'reload schema';
