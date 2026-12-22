-- Undo 8960. Companies made with the API stay; what the API knew about them goes. Open owner invitations are removed.
-- platform_set_tenant_plan stays closed to signed-out callers: that was never needed.
begin;
drop trigger if exists app_domain_guard on commerce.shop_domains;
drop function if exists core.shop_domain_not_app(), core.app_domain_save(uuid, text), public.srv_app_domain_checked(text, uuid, text, boolean, boolean, text), core.app_domain(uuid), public.app_by_domain(text);
drop table if exists core.app_domains;
drop function if exists public.companies_api(text, text, uuid, jsonb), platform.api_company_create(platform.api_clients, jsonb), platform.api_company_update(platform.api_clients, uuid, jsonb),
  platform.api_company_json(uuid), platform.api_owner_invite(uuid, text, uuid), public.platform_api_clients(), public.platform_api_client_create(text, text[], text, integer), public.platform_api_client_revoke(uuid), platform.api_key_hash(text);
drop trigger if exists api_status_changed on public.tenants;
drop function if exists platform.api_status_changed(), public.own_address_ok(text);
drop table if exists platform.api_calls, platform.api_companies, platform.api_clients;
do $patch$
declare v_def text := pg_get_functiondef('public.accept_invite(uuid)'::regprocedure); v_new text;
begin
  v_new := regexp_replace(v_def, '  if invite\.role = ''owner'' then.*?\n  end if;\n\n(?=  v_limit := )', '');
  if v_new = v_def then raise exception 'accept_invite is not the text this undo expects'; end if;
  execute v_new;
end $patch$;
delete from public.tenant_invites where role = 'owner' and accepted_at is null;
update public.tenant_invites set role = 'admin' where role = 'owner';
alter table public.tenant_invites drop constraint tenant_invites_role_check;
alter table public.tenant_invites add constraint tenant_invites_role_check check (role in ('admin', 'accountant', 'viewer'));
delete from platform.feature_flags where key in ('app.own_domain', 'app.add_ons');
notify pgrst, 'reload schema';
commit;
