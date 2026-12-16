-- 8400: Tenant-facing API rate limit settings.
--
-- Today a company's per-minute API rate limit is a platform-admin-only row in
-- integrations.api_cap_overrides (per_minute), read by integrations.key_rate_limit. There is no
-- self-service way for an owner/admin to see their current limit or ask for a higher one within a
-- safe range. This adds that: a tenant-scoped settings row an owner/admin can read and change
-- themselves, bounded to [60, 1200] requests/minute, which integrations.key_rate_limit now prefers
-- under any platform override (the platform override, when present, still wins as the ceiling/floor
-- set by support for a specific company).
--
-- Additive only: one new table + two RPCs, and key_rate_limit is replaced to also consult it.
-- Undo: supabase/rollback/8400_api_rate_limit_settings_down.sql

create table if not exists integrations.api_rate_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  requests_per_minute int not null check (requests_per_minute between 60 and 1200),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id)
);

alter table integrations.api_rate_settings enable row level security;
revoke all on integrations.api_rate_settings from public, anon, authenticated;

create policy api_rate_settings_select on integrations.api_rate_settings for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = api_rate_settings.tenant_id and m.user_id = auth.uid()));

-- Admin-set platform ceiling/floor (api_cap_overrides.per_minute) still wins when present; otherwise
-- the tenant's own self-service setting; otherwise the global default from integrations.limits().
create or replace function integrations.key_rate_limit(p_tenant uuid)
 returns int language sql stable security definer set search_path to ''
as $function$
  select coalesce(
    (select o.per_minute from integrations.api_cap_overrides o where o.tenant_id = p_tenant),
    (select s.requests_per_minute from integrations.api_rate_settings s where s.tenant_id = p_tenant),
    (integrations.limits()->>'api_requests_per_minute')::int);
$function$;
revoke all on function integrations.key_rate_limit(uuid) from public, anon, authenticated;

-- What the rate-limit settings screen reads: the effective limit, who set it (platform/self/default),
-- the allowed self-service range, and whether the caller can change it.
create or replace function integrations.api_rate_limit_view(p_tenant uuid)
 returns json language plpgsql stable security definer set search_path to ''
as $function$
declare
  v_default int;
  v_admin int;
  v_self int;
  v_is_manager boolean;
begin
  v_is_manager := exists (
    select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid() and m.role in ('owner', 'admin'));
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()) then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;

  v_default := (integrations.limits()->>'api_requests_per_minute')::int;
  select o.per_minute into v_admin from integrations.api_cap_overrides o where o.tenant_id = p_tenant;
  select s.requests_per_minute into v_self from integrations.api_rate_settings s where s.tenant_id = p_tenant;

  return json_build_object(
    'effective_per_minute', coalesce(v_admin, v_self, v_default),
    'default_per_minute', v_default,
    'platform_override', v_admin,
    'self_service_value', v_self,
    'min_allowed', 60,
    'max_allowed', 1200,
    'can_change', v_is_manager,
    'locked_by_platform', v_admin is not null);
end;
$function$;
revoke all on function integrations.api_rate_limit_view(uuid) from public, anon;
grant execute on function integrations.api_rate_limit_view(uuid) to authenticated;

-- Owner/admin sets their own self-service per-minute limit, within [60, 1200]. A platform override
-- (api_cap_overrides), when present, keeps controlling the effective limit regardless of this value.
create or replace function integrations.api_rate_limit_set(p_tenant uuid, p_requests_per_minute int)
 returns json language plpgsql volatile security definer set search_path to ''
as $function$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid() and m.role in ('owner', 'admin')) then
    raise exception 'Only an owner or admin can change the rate limit' using errcode = '42501';
  end if;
  if p_requests_per_minute is null or p_requests_per_minute < 60 or p_requests_per_minute > 1200 then
    raise exception 'Choose a limit between 60 and 1,200 requests a minute' using errcode = '22023';
  end if;

  insert into integrations.api_rate_settings (tenant_id, requests_per_minute, updated_at, updated_by)
  values (p_tenant, p_requests_per_minute, now(), auth.uid())
  on conflict (tenant_id) do update set
    requests_per_minute = excluded.requests_per_minute, updated_at = now(), updated_by = auth.uid();

  return integrations.api_rate_limit_view(p_tenant);
end;
$function$;
revoke all on function integrations.api_rate_limit_set(uuid, int) from public, anon;
grant execute on function integrations.api_rate_limit_set(uuid, int) to authenticated;
