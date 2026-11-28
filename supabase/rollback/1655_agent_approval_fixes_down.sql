-- Undo 1655_agent_approval_fixes. Run 1656's undo first.
set local lock_timeout = '10s';

-- decide_agent back to its previous body (kept unchanged as decide_agent_v0) and its previous grant
drop function if exists planning.decide_agent(uuid, uuid, boolean, text, text[]);
alter function planning.decide_agent_v0(uuid, uuid, boolean, text, text[]) rename to decide_agent;
revoke all on function planning.decide_agent(uuid, uuid, boolean, text, text[]) from public, anon;
grant execute on function planning.decide_agent(uuid, uuid, boolean, text, text[]) to authenticated;

drop function if exists planning.approve_close(uuid, uuid);
drop function if exists planning.agent_sensitivity(text);
alter table planning.agent_registry drop column if exists sensitivity;

delete from supabase_migrations.schema_migrations where name = '1655_agent_approval_fixes';
notify pgrst, 'reload schema';
