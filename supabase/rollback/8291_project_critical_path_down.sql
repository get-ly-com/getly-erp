drop function if exists projects.task_estimate_save(uuid, uuid, numeric, numeric, numeric);
drop function if exists projects.critical_path(uuid, uuid);
drop function if exists projects.cp_compute(uuid, uuid);
drop function if exists projects.cp_normal_cdf(numeric);
drop table if exists projects.task_estimates;
notify pgrst, 'reload schema';
