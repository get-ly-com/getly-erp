-- Undo 1653: drop the read-only data quality, lineage and governance functions.
drop function if exists analytics.data_governance(uuid);
drop function if exists analytics.figure_lineage(uuid, text);
drop function if exists analytics.data_quality(uuid);
drop function if exists analytics.dq_origin(uuid, regclass, text, uuid);
delete from supabase_migrations.schema_migrations where name = '1653_data_quality_lineage' or name like '%data_quality_lineage%';
notify pgrst, 'reload schema';
