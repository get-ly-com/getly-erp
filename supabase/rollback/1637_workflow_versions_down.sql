-- Undo 1637 (workflow version history and test runs). Removes the history; workflows themselves are not touched.
drop trigger if exists wf_keep_version_upd on core.workflows;
drop trigger if exists wf_keep_version_ins on core.workflows;
drop function if exists core.workflow_test_run(uuid, uuid, uuid, int);
drop function if exists core.workflow_version_restore(uuid, uuid, int);
drop function if exists core.workflow_versions(uuid, uuid);
drop function if exists core.wf_keep_version();
drop table if exists core.workflow_versions;
delete from supabase_migrations.schema_migrations where name = '1637_workflow_versions';
notify pgrst, 'reload schema';
