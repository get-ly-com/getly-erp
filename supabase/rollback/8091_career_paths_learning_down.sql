drop function if exists hr.skill_course_link(uuid, uuid, uuid, boolean);
drop function if exists hr.career_step_delete(uuid, uuid);
drop function if exists hr.career_step_save(uuid, jsonb);
drop function if exists hr.career_overview(uuid, uuid);
drop function if exists hr.cp_fit(uuid, uuid, uuid);
drop table if exists hr.skill_courses;
drop table if exists hr.career_steps;
