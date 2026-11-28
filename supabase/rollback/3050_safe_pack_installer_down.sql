-- Undo 3050 (safe pack installer and deployment choice). Removes the install history, the run records and the
-- deployment requests. Rows that installs already added to a company (accounts, tax rates, holidays...) stay;
-- they are ordinary company data once the history is gone. accounting.install_country_pack / install_industry_pack
-- were never changed and keep working.
drop function if exists public.platform_deployment_request_set(uuid, text, text, text);
drop function if exists public.platform_deployment_requests();
drop function if exists accounting.deployment_withdraw(uuid, uuid);
drop function if exists accounting.deployment_request(uuid, text, jsonb, text);
drop function if exists accounting.deployment_get(uuid);
drop function if exists accounting.pack_run_detail(uuid, uuid);
drop function if exists accounting.pack_runs_list(uuid);
drop function if exists accounting.pack_run_undo(uuid, uuid, boolean);
drop function if exists accounting.pack_run_install(uuid, uuid);
drop function if exists accounting.pack_run_approve(uuid, text, text, text, text);
drop function if exists accounting.pack_compat(uuid, text, text);
drop function if exists accounting.pack_preview(uuid, text, text);
drop function if exists accounting.pack_compat_core(uuid, text, text, jsonb);
drop function if exists accounting.pack_counts(jsonb);
drop function if exists accounting.pack_plan_step(uuid, text, text, text, uuid);
drop function if exists accounting.pack_steps(text);
drop function if exists accounting.pack_plan(uuid, text, text);
drop function if exists accounting.pack_plan_record(uuid, text, text, integer, uuid);
drop function if exists accounting.pack_plan_industry(uuid, text, text, uuid);
drop function if exists accounting.pack_plan_country(uuid, text, text, uuid);
drop function if exists accounting.pack_line(text, text, text, text, text);
drop function if exists accounting.pack_snap(uuid, text);
drop function if exists accounting.pack_note(uuid, uuid, text, text, text, text, uuid, text, text, jsonb);
drop function if exists accounting.pack_row_uses(text, uuid, uuid);
drop function if exists accounting.pack_row_delete(text, uuid, uuid, text);
drop function if exists accounting.pack_row(text, uuid, uuid, text);
drop table if exists accounting.deployment_requests;
drop table if exists accounting.pack_run_items;
drop table if exists accounting.pack_runs;
delete from supabase_migrations.schema_migrations where name = '3050_safe_pack_installer';
notify pgrst, 'reload schema';
