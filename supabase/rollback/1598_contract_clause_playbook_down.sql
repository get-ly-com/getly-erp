-- Undo 1598 (clause playbook and clause check). Removes every playbook entry; contracts and clauses are not touched.
drop function if exists revenue.contract_clause_check(uuid, uuid);
drop function if exists revenue.save_clause_playbook(uuid, uuid, jsonb);
drop function if exists revenue.clause_playbook(uuid);
drop function if exists revenue.clause_section(text, text);
drop function if exists revenue.clause_text_matches(text, text);
drop function if exists revenue.clause_text_norm(text);
drop table if exists revenue.clause_playbooks;
delete from supabase_migrations.schema_migrations where name = '1598_contract_clause_playbook';
notify pgrst, 'reload schema';
