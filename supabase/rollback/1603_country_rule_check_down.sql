-- Undo 1603 (country rule check). Read-only function, so nothing else to clean up.
drop function if exists core.country_rule_check(uuid);
delete from supabase_migrations.schema_migrations where name = '1603_country_rule_check';
notify pgrst, 'reload schema';
