-- Rollback for 8650 login rules. Sign-in keeps working without it: the API fails open when the enforcer is missing.
drop function if exists grc.login_rules_srv_enforce(text, uuid, text, text, text, uuid);
drop function if exists grc.login_rules_test(uuid, text, text, text, timestamptz);
drop function if exists grc.login_rules_delete(uuid, bigint);
drop function if exists grc.login_rules_save(uuid, bigint, jsonb);
drop function if exists grc.login_rules_list(uuid);
drop function if exists security.login_rules_evaluate(uuid, text, text, inet, timestamptz);
drop table if exists security.login_rules;

delete from security.threat_alerts where rule = 'login_rule';
alter table security.threat_alerts drop constraint if exists threat_alerts_rule_check;
alter table security.threat_alerts add constraint threat_alerts_rule_check
  check (rule in ('new_country', 'odd_hours', 'impossible_travel', 'failed_logins',
                  'bulk_export', 'mass_delete', 'role_grant'));

do $$
begin
  if to_regclass('sysadmin.server_keys') is not null then
    update sysadmin.server_keys set scopes = array_remove(scopes, 'grc.login_rules_srv_') where name = 'guard';
  end if;
end $$;

notify pgrst, 'reload schema';
