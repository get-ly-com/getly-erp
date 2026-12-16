drop function if exists integrations.api_rate_limit_hits_recent(uuid, int);

create or replace function integrations.key_tenant(p_key text)
 returns uuid language plpgsql security definer set search_path to ''
as $function$
declare found_key record;
begin
  if p_key is null or p_key !~ '^gk_[0-9a-f]{48}$' then
    raise exception 'Invalid API key' using errcode = 'PT401';
  end if;
  update integrations.api_keys k set
    last_used_at = now(),
    window_start = case when k.window_start is null or k.window_start < now() - interval '1 minute' then now() else k.window_start end,
    window_count = case when k.window_start is null or k.window_start < now() - interval '1 minute' then 1 else k.window_count + 1 end
  where k.key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex')
    and k.revoked_at is null
    and (k.expires_at is null or k.expires_at > now())
    and exists (select 1 from public.tenant_members m where m.tenant_id = k.tenant_id and m.user_id = k.created_by and m.role in ('owner', 'admin'))
    and exists (select 1 from public.tenants t where t.id = k.tenant_id and t.is_active is not false)
    and not exists (select 1 from access.policy p where p.tenant_id = k.tenant_id and p.frozen)
  returning k.tenant_id, k.window_count into found_key;
  if found_key.tenant_id is null then
    raise exception 'Invalid API key' using errcode = 'PT401';
  end if;
  if found_key.window_count > integrations.key_rate_limit(found_key.tenant_id) then
    raise exception 'Too many requests. Wait a minute and try again.' using errcode = 'PT429';
  end if;
  return found_key.tenant_id;
end;
$function$;

drop policy if exists api_rate_limit_hits_select on integrations.api_rate_limit_hits;
drop table if exists integrations.api_rate_limit_hits;
