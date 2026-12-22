-- 8960: a company's own web address for the app, and an API that creates and manages companies.
--   Own address   app.brand.com opens ErpJoy. Two DNS records: one points it here, one (a secret text) proves the company
--                 controls the domain. Only the server can say a domain is proven, never the browser.
--   Company API   keys made by platform admins. A key can only see and change companies it created itself.
--   Two features start switched off: app.own_domain and app.add_ons.
begin;

-- ---------------------------------------------------------------- own web address
create table core.app_domains (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  domain text not null check (domain = lower(domain) and length(domain) <= 253),
  proof text not null default 'erpjoy-' || replace(gen_random_uuid()::text, '-', ''),
  status text not null default 'pending' check (status in ('pending', 'live', 'problem')),
  detail text check (length(detail) <= 300),
  checked_at timestamptz, live_at timestamptz, set_by uuid, updated_at timestamptz not null default now()
);
-- Anyone may ask for a domain; only one company can have it live
create unique index app_domains_live on core.app_domains (domain) where status = 'live';
create index app_domains_domain on core.app_domains (domain);
alter table core.app_domains enable row level security;
revoke all on core.app_domains from public, anon, authenticated;

create function core.app_domain(p_tenant uuid) returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare d core.app_domains;
begin
  perform access.check(p_tenant, true, access.base_role(p_tenant, auth.uid()) in ('owner', 'admin'), 'Only owners and admins can see the web address');
  select * into d from core.app_domains where tenant_id = p_tenant;
  if d.tenant_id is null then return jsonb_build_object('domain', null); end if;
  return jsonb_build_object('domain', d.domain, 'status', d.status, 'detail', d.detail, 'checked_at', d.checked_at, 'live_at', d.live_at,
    'proof_name', '_erpjoy.' || d.domain, 'proof', d.proof);
end $$;

create function core.app_domain_save(p_tenant uuid, p_domain text) returns jsonb language plpgsql security definer set search_path to '' as $$
declare v text := regexp_replace(regexp_replace(lower(btrim(coalesce(p_domain, ''))), '^https?://', ''), '[/:].*$', ''); v_old text;
begin
  perform access.check(p_tenant, true, access.base_role(p_tenant, auth.uid()) in ('owner', 'admin'), 'Only owners and admins can change the web address');
  select domain into v_old from core.app_domains where tenant_id = p_tenant for update;
  if v = '' then
    delete from core.app_domains where tenant_id = p_tenant;
    if v_old is not null then perform access.log(p_tenant, 'app_domain_removed', null, null, jsonb_build_object('domain', v_old)); end if;
    return core.app_domain(p_tenant);
  end if;
  if not platform.feature_enabled(p_tenant, 'app.own_domain') then raise exception 'Your own web address is not available for your company yet'; end if;
  if length(v) > 253 or v !~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.){2,}[a-z]{2,63}$' then raise exception 'Enter a full address like app.yourbrand.com'; end if;
  if v ~ '(^|\.)(erpjoy\.com|get-ly\.com|vercel\.app|vercel\.com|supabase\.co|railway\.app|localhost)$' then raise exception 'Use a domain your business owns'; end if;
  if exists (select 1 from commerce.shop_domains where tenant_id = p_tenant and domain = v) then raise exception 'Your online shop already uses that address. Choose another one, like app.yourbrand.com'; end if;
  if v is distinct from v_old then
    insert into core.app_domains (tenant_id, domain, set_by) values (p_tenant, v, auth.uid())
      on conflict (tenant_id) do update set domain = excluded.domain, proof = excluded.proof, status = 'pending', detail = null,
        checked_at = null, live_at = null, set_by = excluded.set_by, updated_at = now();
    perform access.log(p_tenant, 'app_domain_saved', null, null, jsonb_build_object('before', v_old, 'after', v));
  end if;
  return core.app_domain(p_tenant);
end $$;

-- The server looked the records up. p_proved = the secret text was found; p_points = it points here and HTTPS is on.
create function public.srv_app_domain_checked(p_key text, p_tenant uuid, p_domain text, p_proved boolean, p_points boolean, p_detail text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare d core.app_domains; v_live boolean := coalesce(p_proved, false) and coalesce(p_points, false);
begin
  if sysadmin.server_key_check(p_key) is null then raise exception 'Domain checks are not switched on for this server yet' using errcode = '42501'; end if;
  perform access.check(p_tenant, true, access.base_role(p_tenant, auth.uid()) in ('owner', 'admin'), 'Only owners and admins can change the web address');
  select * into d from core.app_domains where tenant_id = p_tenant and domain = p_domain for update;
  if d.tenant_id is null then raise exception 'The address changed. Load the page again.'; end if;
  if v_live and d.status <> 'live' then
    -- Whoever can put the secret text in the domain's records now is its owner now
    update core.app_domains set status = 'problem', live_at = null, detail = 'Another company has since proved it owns this domain.', updated_at = now()
      where domain = p_domain and tenant_id <> p_tenant and status = 'live';
    perform access.log(p_tenant, 'app_domain_live', null, null, jsonb_build_object('domain', p_domain));
  end if;
  update core.app_domains set status = case when v_live then 'live' when d.live_at is not null then 'problem' else 'pending' end,
    live_at = case when v_live then coalesce(live_at, now()) else live_at end, detail = left(p_detail, 300), checked_at = now(), updated_at = now()
    where tenant_id = p_tenant;
  return core.app_domain(p_tenant);
end $$;

-- Asked before sign-in: is this one of ours, and whose name goes on the sign-in page?
create function public.app_by_domain(p_host text) returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('company', t.name) from core.app_domains d join public.tenants t on t.id = d.tenant_id
  where d.domain = lower(btrim(p_host)) and d.status = 'live' and t.is_active is not false
    and platform.feature_enabled(d.tenant_id, 'app.own_domain');
$$;

-- May this person stay signed in at this address? A sign-in there is kept by a domain the company controls and reaches every
-- company the person belongs to, so it is only for people whose companies all belong to that customer, and never for our admins.
create function public.own_address_ok(p_host text) returns boolean language sql stable security definer set search_path to '' as $$
  select auth.uid() is not null
    and not exists (select 1 from sysadmin.admins where user_id = auth.uid())
    and exists (select 1 from core.app_domains d where d.domain = lower(btrim(p_host)) and d.status = 'live'
      and not exists (select 1 from public.tenant_members m where m.user_id = auth.uid() and m.tenant_id <> d.tenant_id
        and not exists (select 1 from platform.account_tenants a join platform.account_tenants b on b.account_id = a.account_id where a.tenant_id = d.tenant_id and b.tenant_id = m.tenant_id)));
$$;

-- A shop cannot take an address that already opens a company's app
create function core.shop_domain_not_app() returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if exists (select 1 from core.app_domains where domain = new.domain and (status = 'live' or tenant_id = new.tenant_id)) then
    raise exception 'That address already opens ErpJoy. Choose another one for the shop, like shop.yourbrand.com';
  end if;
  return new;
end $$;
create trigger app_domain_guard before insert or update of domain on commerce.shop_domains for each row execute function core.shop_domain_not_app();

-- ---------------------------------------------------------------- company API
create table platform.api_clients (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 2 and 80),
  key_start text not null, key_hash text not null unique,
  scopes text[] not null check (scopes <@ array['read', 'create', 'plan', 'status', 'space'] and cardinality(scopes) > 0),
  environment text not null check (environment in ('live', 'test')),
  max_companies int not null check (max_companies between 1 and 10000),
  created_by uuid not null, created_at timestamptz not null default now(), last_used_at timestamptz, revoked_at timestamptz
);
create table platform.api_companies (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  client_id uuid not null references platform.api_clients(id),
  external_id text check (length(external_id) between 1 and 100),
  owner_email text not null, created_at timestamptz not null default now(),
  suspended_by_key boolean not null default false,
  unique (client_id, external_id)
);
create table platform.api_calls (
  id bigint generated always as identity primary key, client_id uuid not null references platform.api_clients(id),
  action text not null, tenant_id uuid, status int not null, detail jsonb not null default '{}', at timestamptz not null default now()
);
create index api_companies_client on platform.api_companies (client_id, created_at desc);
create index api_calls_client on platform.api_calls (client_id, at desc);
alter table platform.api_clients enable row level security;
alter table platform.api_companies enable row level security;
alter table platform.api_calls enable row level security;
revoke all on platform.api_clients, platform.api_companies, platform.api_calls from public, anon, authenticated;

create function platform.api_key_hash(p_key text) returns text language sql immutable set search_path to '' as $$ select encode(sha256(convert_to(p_key, 'UTF8')), 'hex') $$;

create function public.platform_api_clients() returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'key_start', c.key_start, 'scopes', to_jsonb(c.scopes), 'environment', c.environment,
      'max_companies', c.max_companies, 'companies', (select count(*) from platform.api_companies a where a.client_id = c.id),
      'created_at', c.created_at, 'last_used_at', c.last_used_at, 'revoked_at', c.revoked_at,
      'working', c.revoked_at is null and exists (select 1 from sysadmin.admins a where a.user_id = c.created_by),
      'calls', coalesce((select jsonb_agg(jsonb_build_object('at', x.at, 'action', x.action, 'status', x.status, 'company', t.name) order by x.id desc)
        from (select * from platform.api_calls l where l.client_id = c.id order by l.id desc limit 20) x left join public.tenants t on t.id = x.tenant_id), '[]'::jsonb))
    order by c.revoked_at is not null, c.created_at desc) from platform.api_clients c), '[]'::jsonb);
end $$;

create function public.platform_api_client_create(p_name text, p_scopes text[], p_env text, p_max integer) returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin(); v_key text; v_id uuid;
begin
  if length(btrim(coalesce(p_name, ''))) not between 2 and 80 then raise exception 'Give the key a name'; end if;
  if coalesce(cardinality(p_scopes), 0) = 0 or not p_scopes <@ array['read', 'create', 'plan', 'status', 'space'] then raise exception 'Choose what the key may do'; end if;
  if p_env is null or p_env not in ('live', 'test') then raise exception 'Choose live or test'; end if;
  if p_max is null or p_max not between 1 and 10000 then raise exception 'Choose from 1 to 10,000 companies'; end if;
  v_key := 'ejp_' || p_env || '_' || replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into platform.api_clients (name, key_start, key_hash, scopes, environment, max_companies, created_by)
    values (btrim(p_name), left(v_key, 14), platform.api_key_hash(v_key), (select array_agg(distinct s) from unnest(p_scopes) s), p_env, p_max, me) returning id into v_id;
  perform sysadmin.log('api_key_created', null, null, jsonb_build_object('id', v_id, 'name', btrim(p_name), 'scopes', p_scopes, 'environment', p_env, 'max', p_max));
  return jsonb_build_object('id', v_id, 'key', v_key);
end $$;

create function public.platform_api_client_revoke(p_id uuid) returns void language plpgsql security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  update platform.api_clients set revoked_at = now() where id = p_id and revoked_at is null;
  if not found then raise exception 'Not found'; end if;
  perform sysadmin.log('api_key_revoked', null, null, jsonb_build_object('id', p_id));
end $$;

create function platform.api_company_json(p_tenant uuid) returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', t.id, 'name', t.name, 'external_id', a.external_id, 'environment', platform.env_of(t.id), 'plan', sysadmin.tenant_plan(t.id),
    'status', case when t.is_active is false then 'suspended' else 'active' end,
    'space_gb', trim_scale(round(docs.space_limit(t.id) / 1073741824.0, 2)), 'created_at', a.created_at,
    'owner', jsonb_build_object('email', a.owner_email, 'joined', exists (select 1 from public.tenant_members m where m.tenant_id = t.id and m.role = 'owner')))
  from public.tenants t join platform.api_companies a on a.tenant_id = t.id where t.id = p_tenant;
$$;

create function platform.api_owner_invite(p_tenant uuid, p_email text, p_by uuid) returns void language sql security definer set search_path to '' as $$
  delete from public.tenant_invites where tenant_id = p_tenant and role = 'owner' and accepted_at is null;
  insert into public.tenant_invites (tenant_id, email, role, invited_by, expires_at) values (p_tenant, p_email, 'owner', p_by, now() + interval '30 days');
$$;

create function platform.api_company_create(c platform.api_clients, b jsonb) returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_name text := btrim(coalesce(b->>'name', '')); v_email text := lower(btrim(coalesce(b->>'owner_email', ''))); v_ext text := nullif(btrim(coalesce(b->>'external_id', '')), ''); t uuid;
begin
  if length(v_name) not between 2 and 120 then return jsonb_build_object('status', 400, 'error', 'name must be 2 to 120 characters'); end if;
  if length(v_email) > 254 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return jsonb_build_object('status', 400, 'error', 'owner_email must be a valid email address'); end if;
  if length(v_ext) > 100 then return jsonb_build_object('status', 400, 'error', 'external_id can be up to 100 characters'); end if;
  -- One at a time per key, so a repeated request cannot make the company twice or slip past the limit
  perform pg_advisory_xact_lock(hashtextextended('api_company:' || c.id, 0));
  select tenant_id into t from platform.api_companies where client_id = c.id and external_id = v_ext;
  if t is not null then return jsonb_build_object('status', 200, 'tenant', t, 'body', platform.api_company_json(t)); end if;
  if (select count(*) from platform.api_companies where client_id = c.id) >= c.max_companies then return jsonb_build_object('status', 403, 'error', format('This key has reached its limit of %s companies', c.max_companies)); end if;
  insert into public.tenants (name) values (v_name) returning id into t;
  insert into sysadmin.tenant_plans (tenant_id, plan, reason) values (t, 'free', 'Created by API') on conflict (tenant_id) do nothing;
  if c.environment = 'test' then
    insert into platform.company_env (tenant_id, environment, reason) values (t, 'test', 'Created with a test API key')
      on conflict (tenant_id) do update set environment = 'test', reason = excluded.reason, set_at = now();
  end if;
  insert into platform.api_companies (tenant_id, client_id, external_id, owner_email) values (t, c.id, v_ext, v_email);
  perform platform.api_owner_invite(t, v_email, c.created_by);
  return jsonb_build_object('status', 201, 'tenant', t, 'body', platform.api_company_json(t));
end $$;

-- Everything is checked first, then changed together, so a refused request changes nothing
create function platform.api_company_update(c platform.api_clients, t uuid, b jsonb) returns jsonb language plpgsql security definer set search_path to '' as $$
declare k text; v_need text; v_gb numeric; v_email text := lower(btrim(b->>'owner_email'));
begin
  if b = '{}'::jsonb then return jsonb_build_object('status', 400, 'error', 'Send at least one of plan, status, space_gb, owner_email'); end if;
  for k in select jsonb_object_keys(b) loop
    v_need := case k when 'plan' then 'plan' when 'status' then 'status' when 'space_gb' then 'space' when 'owner_email' then 'create' end;
    if v_need is null then return jsonb_build_object('status', 400, 'error', format('%s cannot be changed', left(k, 40))); end if;
    if not v_need = any (c.scopes) then return jsonb_build_object('status', 403, 'error', format('This key may not change %s', k)); end if;
  end loop;
  if b ? 'plan' and not exists (select 1 from sysadmin.plan_limits where plan = b->>'plan') then return jsonb_build_object('status', 400, 'error', 'There is no plan with that name'); end if;
  if b ? 'status' and coalesce(b->>'status', '') not in ('active', 'suspended') then return jsonb_build_object('status', 400, 'error', 'status must be active or suspended'); end if;
  if b ? 'space_gb' and jsonb_typeof(b->'space_gb') <> 'null' then
    if jsonb_typeof(b->'space_gb') <> 'number' then return jsonb_build_object('status', 400, 'error', 'space_gb must be a number or null'); end if;
    v_gb := (b->>'space_gb')::numeric;
    if v_gb < 0.1 or v_gb > 10000 then return jsonb_build_object('status', 400, 'error', 'space_gb must be from 0.1 to 10000'); end if;
  end if;
  -- What ErpJoy decided, or the customer pays for, is not the partner's to change
  if b ? 'plan' and exists (select 1 from sysadmin.tenant_plans where tenant_id = t and reason is distinct from 'Created by API' and reason is distinct from 'Set by API') then
    return jsonb_build_object('status', 409, 'error', 'The plan was set by ErpJoy or by a payment, so this key cannot change it'); end if;
  if b->>'status' = 'active' and exists (select 1 from public.tenants x join platform.api_companies a on a.tenant_id = x.id where x.id = t and x.is_active is false and not a.suspended_by_key) then
    return jsonb_build_object('status', 409, 'error', 'ErpJoy suspended this company, so this key cannot reopen it'); end if;
  if b ? 'space_gb' and exists (select 1 from sysadmin.storage_limits where tenant_id = t and reason is distinct from 'Set by API') then
    return jsonb_build_object('status', 409, 'error', 'The file space was set by ErpJoy, so this key cannot change it'); end if;
  if b ? 'owner_email' then
    if v_email is null or length(v_email) > 254 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return jsonb_build_object('status', 400, 'error', 'owner_email must be a valid email address'); end if;
    -- Once an owner has joined, a key can never name another one, even if that owner is later gone
    if exists (select 1 from public.tenant_members where tenant_id = t and role = 'owner')
        or exists (select 1 from public.tenant_invites where tenant_id = t and role = 'owner' and accepted_at is not null) then return jsonb_build_object('status', 409, 'error', 'The owner has already joined'); end if;
    update platform.api_companies set owner_email = v_email where tenant_id = t;
    perform platform.api_owner_invite(t, v_email, c.created_by);
  end if;
  if b ? 'plan' then
    insert into sysadmin.tenant_plans (tenant_id, plan, reason) values (t, b->>'plan', 'Set by API')
      on conflict (tenant_id) do update set plan = excluded.plan, reason = excluded.reason, set_by = null, set_at = now();
  end if;
  if b ? 'status' then
    update public.tenants set is_active = (b->>'status' = 'active') where id = t and is_active is distinct from (b->>'status' = 'active');
    if found then update platform.api_companies set suspended_by_key = (b->>'status' = 'suspended') where tenant_id = t; end if;
  end if;
  if b ? 'space_gb' then
    if v_gb is null then delete from sysadmin.storage_limits where tenant_id = t;
    else insert into sysadmin.storage_limits (tenant_id, gb, reason) values (t, v_gb, 'Set by API') on conflict (tenant_id) do update set gb = excluded.gb, reason = excluded.reason, set_by = null, set_at = now(); end if;
  end if;
  return jsonb_build_object('status', 200, 'tenant', t, 'body', platform.api_company_json(t));
end $$;

-- Any other change to a company's status takes the decision away from the key
create function platform.api_status_changed() returns trigger language plpgsql security definer set search_path to '' as $$
begin
  update platform.api_companies set suspended_by_key = false where tenant_id = new.id and suspended_by_key;
  return null;
end $$;
create trigger api_status_changed after update of is_active on public.tenants for each row when (new.is_active is distinct from old.is_active) execute function platform.api_status_changed();

-- The one door. Answers {status, body} or {status, error}; it does not raise, so refused calls are counted and recorded too.
create function public.companies_api(p_key text, p_action text, p_id uuid default null, p_body jsonb default '{}') returns jsonb language plpgsql security definer set search_path to '' as $$
declare c platform.api_clients; r jsonb; n int; v_after timestamptz; b jsonb := case when jsonb_typeof(p_body) = 'object' then p_body else '{}'::jsonb end;
begin
  if coalesce(length(p_key), 0) not between 40 and 100 then return jsonb_build_object('status', 401, 'error', 'The API key is missing or wrong'); end if;
  select * into c from platform.api_clients where key_hash = platform.api_key_hash(p_key) and revoked_at is null;
  -- A key stops working when the admin who made it stops being an admin
  if c.id is null or not exists (select 1 from sysadmin.admins where user_id = c.created_by) then return jsonb_build_object('status', 401, 'error', 'The API key is missing or wrong'); end if;
  insert into public.srv_rate_buckets as q (bucket, window_start, hits) values ('companies_api:' || c.id, now(), 1)
    on conflict (bucket) do update set window_start = case when q.window_start < now() - interval '1 minute' then now() else q.window_start end,
      hits = case when q.window_start < now() - interval '1 minute' then 1 else q.hits + 1 end returning hits into n;
  if n > 60 then return jsonb_build_object('status', 429, 'error', 'Up to 60 calls a minute. Wait a moment and try again.'); end if;
  update platform.api_clients set last_used_at = now() where id = c.id;

  if p_action is null or p_action not in ('list', 'get', 'create', 'update') then return jsonb_build_object('status', 400, 'error', 'Unknown action'); end if;
  if p_action in ('list', 'get') and not 'read' = any (c.scopes) then r := jsonb_build_object('status', 403, 'error', 'This key may not read companies');
  elsif p_action = 'create' and not 'create' = any (c.scopes) then r := jsonb_build_object('status', 403, 'error', 'This key may not create companies');
  elsif p_action in ('get', 'update') and not exists (select 1 from platform.api_companies where tenant_id = p_id and client_id = c.id) then
    r := jsonb_build_object('status', 404, 'error', 'There is no company with that id made by this key');
  elsif p_action = 'list' then
    select created_at into v_after from platform.api_companies where tenant_id = p_id and client_id = c.id;
    r := jsonb_build_object('status', 200, 'body', jsonb_build_object('companies', coalesce((select jsonb_agg(platform.api_company_json(x.tenant_id) order by x.created_at desc, x.tenant_id desc)
      from (select tenant_id, created_at from platform.api_companies where client_id = c.id and (p_id is null or (created_at, tenant_id) < (v_after, p_id)) order by created_at desc, tenant_id desc limit 50) x), '[]'::jsonb)));
  elsif p_action = 'get' then r := jsonb_build_object('status', 200, 'tenant', p_id, 'body', platform.api_company_json(p_id));
  elsif p_action = 'create' then r := platform.api_company_create(c, b);
  else r := platform.api_company_update(c, p_id, b);
  end if;

  if p_action in ('create', 'update') or (r->>'status')::int >= 400 then
    insert into platform.api_calls (client_id, action, tenant_id, status, detail) values (c.id, p_action, (r->>'tenant')::uuid, (r->>'status')::int,
      case when r ? 'error' then jsonb_build_object('error', r->>'error') else b - 'owner_email' end);
    if r ? 'tenant' then
      insert into sysadmin.audit (admin_id, action, target_tenant, detail) values (c.created_by, 'company_api_' || p_action, (r->>'tenant')::uuid,
        jsonb_build_object('by_api_key', c.name, 'key_id', c.id, 'changes', b - 'owner_email'));
    end if;
  end if;
  return r - 'tenant';
end $$;

-- The owner of an API-made company joins with the same invitation screen as everyone else
alter table public.tenant_invites drop constraint tenant_invites_role_check;
alter table public.tenant_invites add constraint tenant_invites_role_check check (role in ('owner', 'admin', 'accountant', 'viewer'));
do $patch$
declare v_def text := pg_get_functiondef('public.accept_invite(uuid)'::regprocedure); v_new text;
  v_at text := '  v_limit := sysadmin.plan_limit(invite.tenant_id, ''users'');';
begin
  v_new := replace(v_def, v_at, $q$  if invite.role = 'owner' then
    if exists (select 1 from public.tenant_members where tenant_id = invite.tenant_id and role = 'owner') then raise exception 'This company already has an owner'; end if;
    if (select count(*) from public.tenant_members where user_id = auth.uid() and role = 'owner') >= sysadmin.company_limit(auth.uid()) then
      raise exception 'You already own the most companies allowed. Ask ErpJoy support if you need more.';
    end if;
  end if;

$q$ || v_at);
  if v_new = v_def then raise exception 'accept_invite is not the text this migration expects; look at it before going on'; end if;
  execute v_new;
end $patch$;

-- ---------------------------------------------------------------- features that start switched off, and tidier rights
insert into platform.feature_flags (key, title, description) values
  ('app.own_domain', 'Own web address', 'A company can open ErpJoy at its own address, like app.theirbrand.com.'),
  ('app.add_ons', 'Add-ons', 'A company can browse, install and publish packages and agents.')
  on conflict (key) do nothing;
-- Switching this one off closes addresses people already use, so only a person does that, never the automatic stop
update platform.feature_flags set stop_percent = null where key = 'app.own_domain';

revoke execute on function public.platform_set_tenant_plan(uuid, text, text) from public, anon;
grant execute on function public.platform_set_tenant_plan(uuid, text, text) to authenticated;

do $grants$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, n.nspname as s, p.proname as name from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'public' and p.proname in ('srv_app_domain_checked', 'app_by_domain', 'platform_api_clients', 'platform_api_client_create', 'platform_api_client_revoke', 'companies_api', 'own_address_ok'))
      or (n.nspname = 'core' and p.proname in ('app_domain', 'app_domain_save', 'shop_domain_not_app'))
      or (n.nspname = 'platform' and p.proname in ('api_key_hash', 'api_company_json', 'api_owner_invite', 'api_company_create', 'api_company_update', 'api_status_changed')) loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.name in ('app_by_domain', 'companies_api') then execute format('grant execute on function %s to anon, authenticated', f.sig);
    elsif f.s = 'public' or f.name in ('app_domain', 'app_domain_save') then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $grants$;
notify pgrst, 'reload schema';
commit;
