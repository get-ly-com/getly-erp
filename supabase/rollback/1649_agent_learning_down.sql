-- Undo 1649_agent_learning. Drops only what 1649 created. Automatic lessons keep their current status.
set local lock_timeout = '10s';

drop trigger if exists lesson_active_needs_approval on planning.agent_lessons;

drop function if exists planning.review_lesson(uuid, uuid, text, text, text, uuid[], uuid[]);
drop function if exists planning.propose_lesson(uuid, text, text, uuid[], uuid[], uuid);
drop function if exists planning.lesson_records_list(uuid);
drop function if exists planning.can_see_money(uuid);
drop function if exists planning.lesson_active_needs_approval();
drop function if exists planning.lesson_evidence_check(uuid, text, uuid[], uuid[]);
drop function if exists planning.lesson_version(planning.lesson_records, text, text);
drop table if exists planning.lesson_record_versions;
drop table if exists planning.lesson_records;

drop function if exists brain.rollback_agent_level(uuid, text, text);
drop function if exists brain.set_agent_level(uuid, text, int, text);
drop function if exists brain.decide_agent_level(uuid, uuid, boolean, text);
drop function if exists brain.request_agent_level(uuid, text, text);
drop function if exists brain.agent_levels(uuid);
drop function if exists brain.agent_granted_level(uuid, text);
drop function if exists brain.agent_level_evidence(uuid, text);
drop function if exists brain.agent_level_unmet(jsonb, int);
drop function if exists brain.agent_level_counts(uuid, text);
drop function if exists brain.agent_level_name(int);
drop table if exists brain.agent_level_grants;
drop table if exists brain.agent_level_requests;

delete from supabase_migrations.schema_migrations where name = '1649_agent_learning';

notify pgrst, 'reload schema';
