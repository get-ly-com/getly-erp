-- 3070: replace the fixed 10-company cap in create_tenant with a limit per owner.
-- Default 100 companies per owner (enough for a group with a company in every country it trades in).
-- Platform admins can raise or lower it for one person; platform admins themselves have no cap.
-- Additive: one new table, one helper, one admin function; create_tenant and platform_users keep their signatures.

create table if not exists sysadmin.company_limits (
  user_id uuid primary key references auth.users(id) on delete cascade,
  max_companies integer not null check (max_companies between 1 and 10000),
  reason text,
  set_by uuid,
  set_at timestamptz not null default now()
);
alter table sysadmin.company_limits enable row level security;
revoke all on sysadmin.company_limits from public, anon, authenticated;

-- How many companies this person may own (null = no cap)
create or replace function sysadmin.company_limit(p_user uuid)
returns integer language sql stable security definer set search_path to '' as $$
  select case when exists (select 1 from sysadmin.admins a where a.user_id = p_user) then null
              else coalesce((select l.max_companies from sysadmin.company_limits l where l.user_id = p_user), 100) end;
$$;
revoke all on function sysadmin.company_limit(uuid) from public, anon, authenticated;

create or replace function public.create_tenant(company_name text)
returns public.tenants language plpgsql security definer set search_path to '' as $function$
declare
  new_tenant public.tenants;
  v_limit integer;
begin
  if auth.uid() is null then
    raise exception 'Not signed in';
  end if;
  if length(trim(coalesce(company_name, ''))) = 0 then
    raise exception 'Company name is required';
  end if;
  -- One company at a time per person, so two quick clicks can't both slip under the limit
  perform pg_advisory_xact_lock(hashtextextended('create_tenant:' || auth.uid()::text, 0));
  v_limit := sysadmin.company_limit(auth.uid());
  if v_limit is not null and (select count(*) from public.tenant_members where user_id = auth.uid() and role = 'owner') >= v_limit then
    raise exception 'You can own up to % companies. Ask Get-ly support if you need more.', v_limit;
  end if;
  insert into public.tenants (name) values (trim(company_name)) returning * into new_tenant;
  insert into public.tenant_members (tenant_id, user_id, role) values (new_tenant.id, auth.uid(), 'owner');
  return new_tenant;
end;
$function$;

-- Platform admin: set one person's limit (null puts them back on the default)
create or replace function public.platform_set_company_limit(p_user uuid, p_limit integer, p_reason text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_old integer;
begin
  perform sysadmin.require_admin();
  if not exists (select 1 from auth.users u where u.id = p_user) then raise exception 'User not found'; end if;
  if p_limit is not null and (p_limit < 1 or p_limit > 10000) then raise exception 'Limit must be between 1 and 10,000'; end if;
  v_old := sysadmin.company_limit(p_user);
  if p_limit is null then
    delete from sysadmin.company_limits where user_id = p_user;
  else
    insert into sysadmin.company_limits (user_id, max_companies, reason, set_by, set_at)
    values (p_user, p_limit, nullif(trim(coalesce(p_reason, '')), ''), auth.uid(), now())
    on conflict (user_id) do update set max_companies = excluded.max_companies, reason = excluded.reason, set_by = excluded.set_by, set_at = now();
  end if;
  perform sysadmin.log('company_limit_set', p_user, null, jsonb_build_object('from', v_old, 'to', coalesce(p_limit, 100), 'reason', p_reason));
  return jsonb_build_object('user_id', p_user, 'limit', sysadmin.company_limit(p_user));
end;
$$;
revoke all on function public.platform_set_company_limit(uuid, integer, text) from public, anon;
grant execute on function public.platform_set_company_limit(uuid, integer, text) to authenticated;

-- Platform users list: add company_limit and owned count (same signature)
create or replace function public.platform_users(p_query text default null::text, p_limit integer default 50, p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path to '' as $function$
declare v_q text := nullif(trim(coalesce(p_query, '')), '');
begin
  perform sysadmin.require_admin();
  return jsonb_build_object(
    'total', (select count(*) from auth.users u where v_q is null or u.email ilike '%' || v_q || '%'),
    'rows', coalesce((
      select jsonb_agg(r order by r.created_at desc) from (
        select u.id, u.email, u.created_at, u.last_sign_in_at, (u.email_confirmed_at is not null) as confirmed,
          (u.banned_until is not null and u.banned_until > now()) as suspended,
          exists (select 1 from auth.mfa_factors f where f.user_id = u.id and f.status = 'verified') as two_step,
          exists (select 1 from sysadmin.admins a where a.user_id = u.id) as platform_admin,
          sysadmin.company_limit(u.id) as company_limit,
          (select count(*) from public.tenant_members m2 where m2.user_id = u.id and m2.role = 'owner') as owned,
          (select coalesce(jsonb_agg(jsonb_build_object('tenant_id', t.id, 'name', t.name, 'role', m.role, 'active', t.is_active is not false)), '[]'::jsonb)
             from public.tenant_members m join public.tenants t on t.id = m.tenant_id where m.user_id = u.id) as companies
        from auth.users u where v_q is null or u.email ilike '%' || v_q || '%'
        order by u.created_at desc limit least(greatest(coalesce(p_limit, 50), 1), 200) offset greatest(coalesce(p_offset, 0), 0)) r), '[]'::jsonb));
end;
$function$;
