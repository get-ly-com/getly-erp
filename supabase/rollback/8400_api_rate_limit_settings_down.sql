drop function if exists integrations.api_rate_limit_set(uuid, int);
drop function if exists integrations.api_rate_limit_view(uuid);

create or replace function integrations.key_rate_limit(p_tenant uuid)
 returns int language sql stable security definer set search_path to ''
as $function$
  select coalesce(
    (select o.per_minute from integrations.api_cap_overrides o where o.tenant_id = p_tenant),
    (integrations.limits()->>'api_requests_per_minute')::int);
$function$;
revoke all on function integrations.key_rate_limit(uuid) from public, anon, authenticated;

drop policy if exists api_rate_settings_select on integrations.api_rate_settings;
drop table if exists integrations.api_rate_settings;
