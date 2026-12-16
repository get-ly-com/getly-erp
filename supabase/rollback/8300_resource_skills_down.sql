drop function if exists projects.rp_set_demand(uuid, uuid, text, date, numeric, text, boolean);
drop function if exists projects.rp_set_task_skill(uuid, uuid, text, int);
drop function if exists projects.rp_set_person_skill(uuid, uuid, text, int);
drop function if exists projects.rp_skills_overview(uuid);
drop function if exists projects.rp8300_clean(text);
drop function if exists projects.rp8300_manager(uuid);
drop table if exists projects.rp_demand;
drop table if exists projects.rp_task_skills;
drop table if exists projects.rp_person_skills;
