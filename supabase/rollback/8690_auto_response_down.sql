-- Undo 8690 automatic responses. Lifts nothing by itself: run this only after an owner has undone any live
-- pauses (auth.users.banned_until set by this feature stays set otherwise; see the select below).
--   select a.target_email, a.created_at from security.auto_response_actions a where a.action = 'pause' and a.outcome = 'done';
-- Puts the export guard check (8660) back where it was.

drop trigger if exists auto_response_on_alert on security.threat_alerts;

do $$
begin
  if to_regprocedure('security.export_guard_check_base(uuid, text, text, integer, text[], jsonb)') is not null then
    drop function if exists public.export_guard_check(uuid, text, text, integer, text[], jsonb);
    alter function security.export_guard_check_base(uuid, text, text, integer, text[], jsonb) set schema public;
    alter function public.export_guard_check_base(uuid, text, text, integer, text[], jsonb) rename to export_guard_check;
    grant execute on function public.export_guard_check(uuid, text, text, integer, text[], jsonb) to authenticated;
  end if;
end $$;

drop function if exists grc.auto_response_overview(uuid);
drop function if exists grc.auto_response_rule_save(uuid, bigint, jsonb);
drop function if exists grc.auto_response_rule_delete(uuid, bigint);
drop function if exists grc.auto_response_settings_save(uuid, int, boolean);
drop function if exists grc.auto_response_undo(uuid, bigint);
drop function if exists grc.auto_response_try(uuid, bigint);
drop function if exists public.my_two_step_hold(uuid);
drop function if exists security.auto_response_on_alert();
drop function if exists security.auto_response_handle(security.threat_alerts, boolean);
drop function if exists security.auto_response_do(security.threat_alerts, text, uuid);
drop function if exists security.auto_response_protected(uuid, uuid);
drop function if exists security.auto_response_granted(security.threat_alerts);
drop function if exists security.auto_response_tell(uuid, text, text, text);
drop function if exists security.auto_response_hold_active(uuid, uuid, text);
drop function if exists security.auto_response_sev_rank(text);
drop table if exists security.auto_response_holds;
drop table if exists security.auto_response_actions;
drop table if exists security.auto_response_rules;
drop table if exists security.auto_response_settings;
