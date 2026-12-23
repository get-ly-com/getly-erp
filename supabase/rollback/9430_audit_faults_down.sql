-- Undo 9430. Roll the app back first. Refuses while work saved with it would be lost.
do $$ begin
  if exists (select 1 from projects.baselines) or exists (select 1 from projects.task_estimates)
     or exists (select 1 from projects.tasks where parent_task_id is not null) or exists (select 1 from hr.okr_objectives where closed) then
    raise exception 'Baselines, estimates, work breakdown links or closed objectives exist. Export or remove them first';
  end if;
end $$;

delete from sysadmin.module_calls where (schema_name = 'hr' and name in ('okr_overview', 'okr_objective_save', 'okr_objective_delete', 'okr_key_result_save', 'okr_key_result_delete'))
  or (schema_name = 'projects' and name in ('wbs_tree', 'wbs_set_parent', 'critical_path', 'task_estimate_save', 'baseline_save', 'baseline_set_primary', 'baseline_delete', 'baseline_compare', 'baselines', 'baseline_tasks', 'task_estimates'));
update sysadmin.server_keys set scopes = array_remove(array_remove(scopes, 'planning.sheet_feed_srv_'), 'planning.bill_inbox_srv_') where name = 'automations';

drop policy if exists bill_inbox_server_upload on storage.objects;
drop function if exists planning.sheet_feed_srv_serve(text, text, text), planning.bill_inbox_srv_find(text, text, text), planning.bill_inbox_srv_slot(text, uuid, text, text),
  planning.bill_inbox_srv_add(text, uuid, text, text, text, text), planning.bill_inbox_srv_save(text, uuid, uuid, jsonb, jsonb, text, text), planning.bill_inbox_slot_open(text);
drop table if exists accounting.bill_inbox_slots;

do $$ begin
  execute replace(pg_get_functiondef('core.clone_company(uuid, text, text, text, text[])'::regprocedure), 'DELETE FROM clone_map WHERE true;', 'DELETE FROM clone_map;');
  execute replace(pg_get_functiondef('distribution.admin_save_settings(jsonb)'::regprocedure), 'updated_at = now() where true;', 'updated_at = now();');
end $$;

drop function if exists projects.baseline_compare(uuid, uuid, uuid), projects.baseline_delete(uuid, uuid), projects.baseline_set_primary(uuid, uuid), projects.baseline_save(uuid, uuid, text, text),
  projects.task_estimate_save(uuid, uuid, numeric, numeric, numeric), projects.critical_path(uuid, uuid), projects.cp_compute(uuid, uuid), projects.cp_normal_cdf(numeric),
  projects.wbs_set_parent(uuid, uuid, uuid), projects.wbs_tree(uuid, uuid);
drop table if exists projects.baseline_tasks, projects.baselines, projects.task_estimates;
drop index if exists projects.tasks_parent_8290;
alter table projects.tasks drop column if exists parent_task_id;

drop function if exists hr.okr_key_result_delete(uuid, uuid), hr.okr_key_result_save(uuid, jsonb), hr.okr_objective_delete(uuid, uuid), hr.okr_objective_save(uuid, jsonb),
  hr.okr_overview(uuid, date), hr.okr8120_progress(text, numeric, numeric, numeric), hr.okr8120_can_edit(uuid, uuid);
alter table hr.okr_objectives drop column if exists closed;

notify pgrst, 'reload schema';
