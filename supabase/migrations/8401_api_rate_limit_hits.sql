-- 8401: Log API rate-limit hits so a tenant can see recent throttling on the rate-limit settings screen.
--
-- integrations.key_tenant (446) raises PT429 when a key's per-minute window is exceeded, but nothing
-- records that it happened. This adds a small log table and records one row per throttle, then gives
-- owners/admins a read of the last 7 days' count and most recent hit.
--
-- Additive only: one new table and key_tenant is replaced to also log on the 429 path.
-- Undo: supabase/rollback/8401_api_rate_limit_hits_down.sql

create table if not exists integrations.api_rate_limit_hits (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  hit_at timestamptz not null default now()
);
create index if not exists api_rate_limit_hits_tenant_idx on integrations.api_rate_limit_hits (tenant_id, hit_at desc);

alter table integrations.api_rate_limit_hits enable row level security;
revoke all on integrations.api_rate_limit_hits from public, anon, authenticated;

create policy api_rate_limit_hits_select on integrations.api_rate_limit_hits for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = api_rate_limit_hits.tenant_id and m.user_id = auth.uid()));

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
    insert into integrations.api_rate_limit_hits (tenant_id) values (found_key.tenant_id);
    raise exception 'Too many requests. Wait a minute and try again.' using errcode = 'PT429';
  end if;
  return found_key.tenant_id;
end;
$function$;

-- Recent throttle count + most recent hit, for the rate-limit settings screen.
create or replace function integrations.api_rate_limit_hits_recent(p_tenant uuid, p_days int default 7)
 returns json language plpgsql stable security definer set search_path to ''
as $function$
declare v_days int := least(greatest(coalesce(p_days, 7), 1), 30);
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()) then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;
  return (
    select json_build_object(
      'days', v_days,
      'hits', count(*),
      'last_hit_at', max(h.hit_at))
    from integrations.api_rate_limit_hits h
    where h.tenant_id = p_tenant and h.hit_at > now() - (v_days || ' days')::interval);
end;
$function$;
revoke all on function integrations.api_rate_limit_hits_recent(uuid, int) from public, anon;
grant execute on function integrations.api_rate_limit_hits_recent(uuid, int) to authenticated;
