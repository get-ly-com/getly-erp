-- Undo 8600. sso_join goes back to the 6820 version (re-run that function from 6820 after this).
drop trigger if exists sso_configs_role_guard on integrations.sso_configs;
drop function if exists integrations.sso_configs_role_guard();
alter table integrations.sso_configs drop constraint if exists sso_configs_default_role_check;
update integrations.sso_configs set default_role = 'member' where default_role not in ('member', 'admin');
alter table integrations.sso_configs alter column default_role set default 'member';
alter table integrations.sso_configs add constraint sso_configs_default_role_check
  check (default_role = any (array['member', 'admin']));
drop function if exists integrations.sso_domain_mark(uuid, text, boolean, text);
drop function if exists integrations.sso_domains_list(uuid);
drop index if exists integrations.sso_domains_one_verified;
-- sso_join still calls sso_role_clean until 6820's sso_join is re-applied; drop it after that.
