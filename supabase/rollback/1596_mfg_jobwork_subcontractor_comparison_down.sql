-- Undo 1596 (job work subcontractor comparison). Removes the one read-only function; nothing else is touched.
drop function if exists mfg.jobwork_vendor_comparison(uuid, text);
delete from supabase_migrations.schema_migrations where name = '1596_mfg_jobwork_subcontractor_comparison';
notify pgrst, 'reload schema';
