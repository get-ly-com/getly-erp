-- Undo 8700_connected_apps.sql: Connected apps check.
-- Puts the security score's 'api_keys' check back to the 8670 version (API keys only), takes 'connected_app' out of
-- the threat watch rule list (its alerts are deleted first), and drops the review table and functions.

do $do$
begin
  if to_regprocedure('security.score_activity_checks(uuid)') is not null then
    execute $ddl$
create or replace function security.score_activity_checks(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $score$
declare
  v_items jsonb := '[]'::jsonb;
  v_n int; v_big int; v_busy int; v_on boolean; v_block boolean;
  c_export_rows constant int := 5000;
  c_exports_per_person constant int := 5;
begin
  if to_regclass('security.threat_alerts') is null then
    v_items := v_items || security.score_item('open_threats', 15, 'skip', 'No open serious threat alerts',
      'Threat watch is not installed yet.', 'Threat watch flags risky sign-ins, big exports and mass deletes.', 'Open threat watch', '/dashboard/security/anomalies');
  else
    execute 'select count(*) from security.threat_alerts where tenant_id = $1 and status = ''open'' and severity = ''high'''
      into v_n using p_tenant;
    v_items := v_items || security.score_item('open_threats', 15, case when v_n = 0 then 'pass' else 'fail' end,
      'No open serious threat alerts',
      case when v_n = 0 then 'No serious alert is waiting.' else v_n || ' serious alert(s) have not been looked at.' end,
      'A serious alert can mean someone is inside an account who should not be. Each one needs a look.',
      'Review alerts', '/dashboard/security/anomalies');
  end if;

  if to_regclass('security.ai_guard_settings') is null then
    v_items := v_items || security.score_item('ai_guard', 10, 'skip', 'AI guard stops unsafe requests',
      'AI guard is not installed yet.', 'AI guard checks what is sent to the AI.', 'Open AI guard', '/dashboard/security/ai-guard');
  else
    execute 'select enabled, block_injection from security.ai_guard_settings where tenant_id = $1' into v_on, v_block using p_tenant;
    v_on := coalesce(v_on, true); v_block := coalesce(v_block, true);
    v_items := v_items || security.score_item('ai_guard', 10, case when v_on and v_block then 'pass' else 'fail' end,
      'AI guard stops unsafe requests',
      case when not v_on then 'AI guard is off.' when not v_block then 'AI guard only flags unsafe requests; it lets them through.'
           else 'AI guard is on and stops unsafe requests.' end,
      'Text in an email or document can try to trick the AI into leaking data. Stopping it is safer than flagging it.',
      'Change AI guard', '/dashboard/security/ai-guard');
  end if;

  select count(*) into v_n from integrations.api_keys k
   where k.tenant_id = p_tenant and k.revoked_at is null and (k.expires_at is null or k.expires_at > now())
     and (coalesce(k.last_used_at, k.created_at::timestamptz) < now() - interval '90 days'
          or k.created_at::timestamptz < now() - interval '365 days');
  v_items := v_items || security.score_item('api_keys', 10, case when v_n = 0 then 'pass' else 'fail' end,
    'No forgotten API keys',
    case when v_n = 0 then 'Every active API key is in use and less than a year old.'
         else v_n || ' active key(s) are unused for 90 days or older than a year.' end,
    'A key that nobody uses still opens your data. Old keys are more likely to have been copied somewhere.',
    'Switch off old keys', '/dashboard/access');

  select count(*) filter (where e.row_count >= c_export_rows) into v_big
    from accounting.data_exports e where e.tenant_id = p_tenant and e.created_at > now() - interval '7 days';
  select count(*) into v_busy from (
    select 1 from accounting.data_exports e where e.tenant_id = p_tenant and e.created_at > now() - interval '7 days'
     group by coalesce(e.user_id::text, e.user_email, '') having count(*) >= c_exports_per_person) s;
  v_items := v_items || security.score_item('mass_exports', 10, case when v_big = 0 and v_busy = 0 then 'pass' else 'fail' end,
    'No big data downloads this week',
    case when v_big = 0 and v_busy = 0 then 'No large or repeated exports in the last 7 days.'
         else v_big || ' export(s) of ' || c_export_rows || '+ rows and ' || v_busy || ' person(s) with '
              || c_exports_per_person || '+ exports in the last 7 days.' end,
    'Taking a full copy of company data is the most common way data leaves with someone who is about to quit.',
    'See who exported', '/dashboard/security/anomalies');
  return v_items;
end;
$score$;
    $ddl$;
  end if;
end $do$;

do $$
begin
  if to_regclass('security.threat_alerts') is not null then
    delete from security.threat_alerts where rule = 'connected_app';
    alter table security.threat_alerts drop constraint if exists threat_alerts_rule_check;
    alter table security.threat_alerts add constraint threat_alerts_rule_check
      check (rule in ('new_country', 'odd_hours', 'impossible_travel', 'failed_logins',
                      'bulk_export', 'mass_delete', 'role_grant', 'login_rule'));
  end if;
end $$;

drop function if exists public.connected_app_mark_reviewed(uuid, text, text, text);
drop function if exists public.connected_app_switch_off(uuid, text, text);
drop function if exists public.connected_apps(uuid);
drop function if exists security.capps_raise_alerts(uuid, jsonb);
drop function if exists security.capps_open_count(uuid);
drop function if exists security.capps_assess(uuid);
drop function if exists security.capps_risk(text, text, text);
drop function if exists security.capps_collect(uuid);
drop function if exists security.capps_plain_secret_keys(jsonb);
drop function if exists security.capps_host(text);
drop function if exists security.capps_row(text, text, text, text, uuid, timestamptz, timestamptz, boolean, timestamptz,
  boolean, boolean, text, text, text, text, jsonb, text, boolean);
drop table if exists security.connected_app_reviews;

notify pgrst, 'reload schema';
