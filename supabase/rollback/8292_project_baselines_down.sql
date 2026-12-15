drop function if exists projects.baseline_compare(uuid, uuid, uuid);
drop function if exists projects.baseline_delete(uuid, uuid);
drop function if exists projects.baseline_set_primary(uuid, uuid);
drop function if exists projects.baseline_save(uuid, uuid, text, text);
drop table if exists projects.baseline_tasks;
drop table if exists projects.baselines;
notify pgrst, 'reload schema';
