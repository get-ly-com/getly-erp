-- Undo 3020_autopilot_autonomy_levels. Restores brain.agent_auto_ok to its exact original body
-- (prosrc md5 eb8c7d742185a4d130b299d5acb646f8) and removes everything 3020 added.
-- Level settings, history, suggestions, verification results and learned rules are deleted with the tables.

set local lock_timeout = '10s';

do $cron$
begin
  if exists (select 1 from cron.job where jobname = 'brain-autonomy-verify') then perform cron.unschedule('brain-autonomy-verify'); end if;
  if exists (select 1 from cron.job where jobname = 'brain-autonomy-daily') then perform cron.unschedule('brain-autonomy-daily'); end if;
end $cron$;

drop trigger if exists autonomy_guard_approve on planning.agent_proposals;
drop trigger if exists autonomy_after_status on planning.agent_proposals;
drop trigger if exists autonomy_after_auto on planning.agent_proposals;
drop trigger if exists autonomy_after_status on brain.proposals;

CREATE OR REPLACE FUNCTION brain.agent_auto_ok(p_tenant uuid, p_agent text, p_proposal uuid, p_total numeric, p_count integer, p_legacy boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  pol brain.agent_policies;
  done_actions INT; done_spend NUMERIC;
  amt NUMERIC := coalesce(p_total, 0);
BEGIN
  SELECT * INTO pol FROM brain.agent_policies WHERE tenant_id = p_tenant AND agent = p_agent;
  IF NOT FOUND THEN RETURN coalesce(p_legacy, false); END IF;

  IF pol.paused OR pol.mode = 'off' THEN RETURN false; END IF;
  IF pol.mode = 'suggest' THEN
    IF coalesce(p_legacy, false) THEN
      PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'suggest_only',
        'Held for approval: the agent is set to suggest only', jsonb_build_object('total', amt));
    END IF;
    RETURN false;
  END IF;

  IF pol.updated_by IS NULL OR auth.uid() IS DISTINCT FROM pol.updated_by
     OR NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = pol.updated_by AND role IN ('owner', 'admin')) THEN
    PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'no_manager',
      'Held for approval: only the owner or admin who turned on auto mode can have it approve on its own');
    RETURN false;
  END IF;

  IF pol.auto_approve_below IS NULL OR amt >= pol.auto_approve_below THEN
    PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'over_amount',
      'Held for approval: the total is over the auto-approve limit',
      jsonb_build_object('total', amt, 'limit', pol.auto_approve_below));
    RETURN false;
  END IF;

  SELECT coalesce(sum(jsonb_array_length(items) - coalesce(cardinality(skipped), 0)), 0), coalesce(sum(total), 0)
    INTO done_actions, done_spend
    FROM planning.agent_proposals
    WHERE tenant_id = p_tenant AND agent = p_agent AND auto AND status = 'done' AND executed_at >= date_trunc('day', now());

  IF pol.daily_action_cap IS NOT NULL AND done_actions + p_count > pol.daily_action_cap THEN
    PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'action_cap',
      'Held for approval: this would go over the daily action limit',
      jsonb_build_object('today', done_actions, 'this_run', p_count, 'limit', pol.daily_action_cap));
    RETURN false;
  END IF;
  IF pol.daily_spend_cap IS NOT NULL AND done_spend + amt > pol.daily_spend_cap THEN
    PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'spend_cap',
      'Held for approval: this would go over the daily spend limit',
      jsonb_build_object('today', done_spend, 'this_run', amt, 'limit', pol.daily_spend_cap));
    RETURN false;
  END IF;
  RETURN true;
END;
$function$;
revoke all on function brain.agent_auto_ok(uuid, text, uuid, numeric, integer, boolean) from public, anon, authenticated;

drop function if exists brain.autonomy_overview(uuid);
drop function if exists brain.autonomy_step_allowed(uuid, text, text);
drop function if exists brain.autonomy_refresh(uuid);
drop function if exists brain.autonomy_accept(uuid, uuid, text);
drop function if exists brain.autonomy_set_rule(uuid, uuid, boolean);
drop function if exists brain.autonomy_decide_suggestion(uuid, uuid, boolean, text);
drop function if exists brain.autonomy_set_level(uuid, text, text, int, text, boolean);
drop function if exists brain.autonomy_daily();
drop function if exists brain.autonomy_suggest(uuid);
drop function if exists brain.autonomy_learn(uuid);
drop function if exists brain.autonomy_verify_due(int);
drop function if exists brain.autonomy_apply_check(uuid);
drop function if exists brain.autonomy_check(uuid);
drop function if exists brain.autonomy_after_brain_status();
drop function if exists brain.autonomy_after_agent_auto();
drop function if exists brain.autonomy_after_agent_status();
drop function if exists brain.autonomy_demote(uuid, text, text, text, text, uuid, uuid);
drop function if exists brain.autonomy_guard_approve();
drop function if exists brain.autonomy_auto_ok(uuid, text, uuid, numeric, int);
drop function if exists brain.agent_auto_ok_base(uuid, text, uuid, numeric, integer, boolean);
drop function if exists brain.autonomy_needs(int);
drop function if exists brain.autonomy_record(uuid, text, text, timestamptz);
drop function if exists brain.autonomy_notify(uuid, text, text, text);
drop function if exists brain.autonomy_level_of(uuid, text, text);
drop function if exists brain.autonomy_kind_for(text);
drop function if exists brain.autonomy_cap(int, text, boolean);
drop function if exists brain.autonomy_level_name(int);

drop table if exists brain.autonomy_rules;
drop table if exists brain.autonomy_verifications;
drop table if exists brain.autonomy_suggestions;
drop table if exists brain.autonomy_history;
drop table if exists brain.autonomy_levels;
drop table if exists brain.autonomy_kinds;

delete from supabase_migrations.schema_migrations where name = 'autopilot_autonomy_levels' or version = '3020';
