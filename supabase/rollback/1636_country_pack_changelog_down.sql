-- Undo 1636 (country pack change history and notices). Pack data itself is never changed by 1636.
drop trigger if exists country_pack_changelog on accounting.country_packs;
drop trigger if exists country_pack_changelog on core.country_packs;
drop function if exists core.country_pack_acknowledge(uuid, bigint);
drop function if exists core.country_pack_history(uuid, integer);
drop function if exists core.country_pack_notices(uuid);
drop function if exists core.country_pack_change_json(core.country_pack_changes);
drop function if exists core.country_pack_tenant_codes(uuid);
drop function if exists core.country_pack_log_core();
drop function if exists core.country_pack_log_accounting();
drop function if exists core.country_pack_source();
drop function if exists core.country_pack_diff(jsonb, jsonb);
drop function if exists core.country_pack_map_diff(text, jsonb, jsonb);
drop function if exists core.country_pack_show(jsonb, boolean);
drop table if exists core.country_pack_acks;
drop table if exists core.country_pack_changes;
delete from supabase_migrations.schema_migrations where name = '1636_country_pack_changelog';
notify pgrst, 'reload schema';
