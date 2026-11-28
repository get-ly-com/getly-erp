-- Undo 1639 (AI agent profiles and track record). Removes the profiles, the auto-needs-an-owner
-- triggers and the functions. Agent policies, settings, proposals and outcomes are not touched.
-- Audit rows written by save_agent_profile (planning.agent_audit, action 'profile') are history and are kept.
drop trigger if exists agent_auto_needs_owner on brain.agent_policies;
drop trigger if exists agent_auto_needs_owner on planning.agent_settings;
drop function if exists brain.agent_auto_needs_owner();
drop function if exists brain.save_agent_profile(uuid, text, uuid, uuid, text);
drop function if exists brain.agent_profiles(uuid);
drop function if exists brain.agent_track_record(uuid, text, text, timestamptz);
drop function if exists brain.agent_catalog();
drop table if exists brain.agent_profiles;
delete from supabase_migrations.schema_migrations where name = '1639_ai_agent_profile';
notify pgrst, 'reload schema';
