-- Undo 1656_agent_send_and_delivery. Run before 1655's undo.
set local lock_timeout = '10s';

select cron.unschedule('planning-agent-digest') where exists (select 1 from cron.job where jobname = 'planning-agent-digest');
drop trigger if exists agent_proposal_notify on planning.agent_proposals;

-- Morning summary back to its previous body (kept unchanged as morning_build_v0)
drop function if exists planning.morning_build(uuid);
alter function planning.morning_build_v0(uuid) rename to morning_build;
revoke all on function planning.morning_build(uuid) from public, anon, authenticated;

drop function if exists planning.agent_digest_daily();
drop function if exists planning.agent_proposal_created();
drop function if exists planning.agent_notify_user(uuid, uuid);
drop function if exists planning.agent_recipients(uuid, text);
drop function if exists planning.agent_queue_drafts(uuid, uuid);
drop function if exists planning.proposal_expires_at(uuid, text, timestamptz);

delete from supabase_migrations.schema_migrations where name = '1656_agent_send_and_delivery';
notify pgrst, 'reload schema';
