drop function if exists projects.wbs_set_parent(uuid, uuid, uuid);
drop function if exists projects.wbs_tree(uuid, uuid);
drop index if exists projects.tasks_parent_8290;
alter table projects.tasks drop column if exists parent_task_id;
notify pgrst, 'reload schema';
