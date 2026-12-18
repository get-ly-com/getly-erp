-- 8600: finish single sign-on (Step 1 of docs/IDENTITY-SSO-SCIM-SIGNIN-RULES-PLAN.md).
--
-- SSO tables and functions already exist (integrations.sso_configs / sso_domains, sso_save, sso_join,
-- sso_lookup, sso_blocks ...). Two gaps stopped it working or made it risky:
--   1. Nothing ever marked a domain 'verified', so sso_lookup / sso_join never matched anyone.
--      Owners now add a DNS TXT record and the server checks it (api/enterprise/sso-verify-domain).
--   2. A company could make every new SSO person an admin. New SSO people now start as viewer or
--      accountant only; owners promote people by hand.

-- 1a. Domains an owner/admin can see, with the DNS record to add
create or replace function integrations.sso_domains_list(p_tenant uuid)
 returns json
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
begin
  perform integrations.sso_manager(p_tenant);
  return coalesce((
    select json_agg(json_build_object(
      'domain', d.domain,
      'status', d.status,
      'verified_at', d.verified_at,
      'last_checked_at', d.last_checked_at,
      'last_error', d.last_error,
      'record_name', '_erpjoy-verify.' || d.domain,
      'record_value', 'erpjoy-verify=' || d.token
    ) order by d.domain)
    from integrations.sso_domains d
    join integrations.sso_configs c on c.tenant_id = d.tenant_id and d.domain = any (c.domains)
    where d.tenant_id = p_tenant), '[]'::json);
end $function$;

revoke all on function integrations.sso_domains_list(uuid) from public, anon;
grant execute on function integrations.sso_domains_list(uuid) to authenticated;

-- 1b. One company per verified domain, even under a race
create unique index if not exists sso_domains_one_verified
  on integrations.sso_domains (domain) where status = 'verified';

-- 1c. Server-only: record the result of a DNS check
create or replace function integrations.sso_domain_mark(p_tenant uuid, p_domain text, p_ok boolean, p_error text)
 returns text
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare v_domain text := lower(btrim(coalesce(p_domain, '')));
begin
  if not exists (select 1 from integrations.sso_configs c where c.tenant_id = p_tenant and v_domain = any (c.domains)) then
    raise exception 'That domain isn''t in your single sign-on settings';
  end if;
  if p_ok and exists (select 1 from integrations.sso_domains x
                      where x.domain = v_domain and x.status = 'verified' and x.tenant_id <> p_tenant) then
    p_ok := false;
    p_error := 'This domain is already verified by another company';
  end if;
  update integrations.sso_domains
     set status = case when p_ok then 'verified' when status = 'verified' then 'verified' else 'failed' end,
         verified_at = case when p_ok then coalesce(verified_at, now()) else verified_at end,
         last_checked_at = now(),
         last_error = case when p_ok then null else left(coalesce(p_error, 'Record not found'), 300) end
   where tenant_id = p_tenant and domain = v_domain;
  if not found then raise exception 'That domain isn''t in your single sign-on settings'; end if;
  return (select status from integrations.sso_domains where tenant_id = p_tenant and domain = v_domain);
end $function$;

revoke all on function integrations.sso_domain_mark(uuid, text, boolean, text) from public, anon, authenticated;
grant execute on function integrations.sso_domain_mark(uuid, text, boolean, text) to service_role;

-- 2. New SSO people are never admins
alter table integrations.sso_configs drop constraint if exists sso_configs_default_role_check;
update integrations.sso_configs set default_role = 'viewer' where default_role not in ('viewer', 'accountant');
alter table integrations.sso_configs alter column default_role set default 'viewer';
alter table integrations.sso_configs add constraint sso_configs_default_role_check
  check (default_role = any (array['viewer', 'accountant']));

-- sso_save passes the screen's value straight in; anything but accountant becomes viewer
create or replace function integrations.sso_role_clean(p_role text)
 returns text language sql immutable set search_path to ''
as $$ select case when p_role = 'accountant' then 'accountant' else 'viewer' end $$;

create or replace function integrations.sso_configs_role_guard()
 returns trigger language plpgsql set search_path to ''
as $$ begin new.default_role := integrations.sso_role_clean(new.default_role); return new; end $$;

drop trigger if exists sso_configs_role_guard on integrations.sso_configs;
create trigger sso_configs_role_guard before insert or update of default_role on integrations.sso_configs
  for each row execute function integrations.sso_configs_role_guard();

create or replace function integrations.sso_join()
 returns json
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  me uuid := auth.uid();
  mail text;
  cfg record;
  v_limit integer;
begin
  if me is null then return null; end if;
  select lower(email) into mail from auth.users where id = me;
  select s.tenant_id, s.default_role into cfg from integrations.sso_configs s
    where s.status = 'registered' and s.provider_id is not null and split_part(mail, '@', 2) = any (s.domains)
      and integrations.sso_domain_verified(s.tenant_id, split_part(mail, '@', 2))
      and exists (select 1 from auth.identities i where i.user_id = me and i.provider = 'sso:' || s.provider_id)
    limit 1;
  if not found then return null; end if;

  if exists (select 1 from public.tenant_members m where m.tenant_id = cfg.tenant_id and m.user_id = me) then
    return json_build_object('company_id', cfg.tenant_id);
  end if;

  v_limit := sysadmin.plan_limit(cfg.tenant_id, 'users');
  if v_limit is not null and (select count(*) from public.tenant_members where tenant_id = cfg.tenant_id) >= v_limit then
    raise exception 'This company has reached its free-plan user limit. Ask an owner to upgrade.';
  end if;

  insert into public.tenant_members (tenant_id, user_id, role)
    values (cfg.tenant_id, me, integrations.sso_role_clean(cfg.default_role));
  return json_build_object('company_id', cfg.tenant_id);
end;
$function$;
