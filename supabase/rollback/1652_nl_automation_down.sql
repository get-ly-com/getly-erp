-- Undo 1652 ("Describe it" for workflows). Workflows made from descriptions stay, as ordinary workflows.
drop trigger if exists wf_nl_guard on core.workflows;
drop function if exists core.workflow_nl_list(uuid, uuid);
drop function if exists core.workflow_nl_activate(uuid, uuid, boolean);
drop function if exists core.workflow_nl_save_draft(uuid, text, text, jsonb, text, jsonb);
drop function if exists core.wf_nl_guard();
drop function if exists core.wf_nl_sensitive(text, jsonb);
drop table if exists core.workflow_nl_requests;
delete from supabase_migrations.schema_migrations where name = '1652_nl_automation';
notify pgrst, 'reload schema';
