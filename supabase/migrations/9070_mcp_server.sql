-- 9070: ErpJoy MCP server, part 1: connections, sign-in (OAuth 2.1), approvals and the log. Tools are in 9071.
-- Lets an AI tool (Claude, ChatGPT, Cursor and others) work with a company's records over one web address, /api/mcp.
--
-- How it stays safe:
--   * Off for every company until an owner or admin switches it on. By default only owners and admins may connect.
--   * A connection belongs to one person in one company and works AS that person. mcp.run_tool is owned by the
--     "authenticated" role, so the same row rules, roles, plan limits and sign-in rules apply as in the app.
--   * Tokens are random text, kept only as SHA-256 hashes, and work nowhere except the mcp_* functions here.
--     They are not Supabase sign-ins, so a leaked one can't reach the rest of the API.
--   * Changes wait for a click on Approve in the app unless an owner or admin chooses "straight away".
--     Only the person the connection belongs to can approve, and the change runs under their own sign-in.
--   * No tool deletes, moves money, or sends invoices, quotes or emails.
--   * Fields hidden or masked on the Access page are removed here, in the database.
--   * The existing company keys (gk_...) are not accepted: they were made for five kinds of record only.
--
-- The mcp schema is not exposed by the API. The browser and the web server use the public.mcp_* functions.
-- NOT APPLIED. Additive. Undo: supabase/rollback/9070_mcp_server_down.sql

create schema if not exists mcp;
revoke all on schema mcp from public, anon;
grant usage on schema mcp to authenticated;

create table mcp.settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  enabled boolean not null default false,
  who text not null default 'managers' check (who in ('managers', 'everyone')),
  write_mode text not null default 'approve' check (write_mode in ('off', 'approve', 'direct')),
  disabled_tools text[] not null default '{}',
  updated_by uuid,
  updated_at timestamptz not null default now()
);

create table mcp.clients (
  id text primary key check (id ~ '^ejc_[0-9a-f]{32}$'),
  name text not null check (length(name) between 1 and 100),
  redirect_uris text[] not null check (cardinality(redirect_uris) between 1 and 10),
  created_at timestamptz not null default now()
);
create index on mcp.clients (created_at);

create table mcp.connections (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  client_id text references mcp.clients(id) on delete set null,
  kind text not null check (kind in ('oauth', 'key')),
  name text not null check (length(name) between 1 and 100),
  scope text not null check (scope in ('read', 'write')),
  claims jsonb not null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  last_used_at timestamptz,
  revoked_at timestamptz,
  revoked_by uuid,
  revoke_reason text
);
create index on mcp.connections (tenant_id, user_id);
create index on mcp.connections (user_id);
create index on mcp.connections (client_id);

create table mcp.codes (
  code_hash bytea primary key,
  client_id text not null references mcp.clients(id) on delete cascade,
  connection_id uuid not null references mcp.connections(id) on delete cascade,
  redirect_uri text not null,
  challenge text not null,
  expires_at timestamptz not null,
  used_at timestamptz
);
create index on mcp.codes (connection_id);
create index on mcp.codes (client_id);

create table mcp.tokens (
  token_hash bytea primary key,
  connection_id uuid not null references mcp.connections(id) on delete cascade,
  kind text not null check (kind in ('access', 'refresh', 'key')),
  expires_at timestamptz not null,
  used_at timestamptz
);
create index on mcp.tokens (connection_id);
create index on mcp.tokens (expires_at);

-- Changes an AI tool asked for. Kept so the person can see exactly what was asked and what happened.
create table mcp.requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  connection_id uuid not null references mcp.connections(id) on delete cascade,
  tool text not null,
  args jsonb not null,
  target text,
  status text not null default 'pending' check (status in ('pending', 'done', 'rejected', 'failed')),
  result jsonb,
  error text,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '7 days',
  decided_at timestamptz
);
create index on mcp.requests (tenant_id, user_id, created_at desc);
create index on mcp.requests (user_id);
create index on mcp.requests (connection_id);

-- What was called and how it went. Never what was sent or returned.
create table mcp.calls (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  connection_id uuid not null references mcp.connections(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  tool text not null,
  outcome text not null check (outcome in ('ok', 'waiting', 'error')),
  ms int,
  at timestamptz not null default now()
);
create index on mcp.calls (tenant_id, at desc);
create index on mcp.calls (connection_id);
create index on mcp.calls (user_id);
create index on mcp.calls (at);

-- One row for each request, to count the last minute. Rows rather than a counter, so requests sent together don't
-- wait for each other.
create table mcp.hits (
  connection_id uuid not null references mcp.connections(id) on delete cascade,
  at timestamptz not null default now()
);
create index on mcp.hits (connection_id, at);
create index on mcp.hits (at);

create table mcp.tools (
  name text primary key check (name ~ '^[a-z][a-z_]{2,59}$'),
  title text not null,
  description text not null,
  area text not null,
  kind text not null check (kind in ('read', 'write')),
  gate text,
  input jsonb not null default '{"type":"object","properties":{}}'::jsonb,
  position int not null
);

alter table mcp.settings enable row level security;
alter table mcp.clients enable row level security;
alter table mcp.connections enable row level security;
alter table mcp.codes enable row level security;
alter table mcp.tokens enable row level security;
alter table mcp.requests enable row level security;
alter table mcp.calls enable row level security;
alter table mcp.tools enable row level security;
alter table mcp.hits enable row level security;
revoke all on all tables in schema mcp from public, anon, authenticated;

-- ------------------------------------------------------------------------------------------------ small helpers

create function mcp.hash(p text) returns bytea language sql immutable set search_path = '' as $$
  select extensions.digest(p, 'sha256')
$$;

create function mcp.secret(p_prefix text) returns text language sql volatile set search_path = '' as $$
  select p_prefix || encode(extensions.gen_random_bytes(32), 'hex')
$$;

-- Where a sign-in may send the person back to: https anywhere, http on this computer only, or an app's own
-- address (cursor://...). Never script or data addresses, a name before the host, or a # part.
create function mcp.redirect_ok(p text) returns boolean language sql immutable set search_path = '' as $$
  select coalesce(length(p) between 8 and 2000
    and p !~ '[[:space:][:cntrl:]#<>"\\]'
    and (p ~ '^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?([/?]|$)'
      or p ~ '^http://(localhost|127\.0\.0\.1|\[::1\])(:[0-9]{1,5})?([/?]|$)'
      or (p ~ '^[a-z][a-z0-9+.-]{1,40}://[^@]*$'
        and p !~ '^(https?|javascript|vbscript|data|file|blob|about|ws|wss|ftp|intent|view-source)://')), false)
$$;

-- Same address as registered. Tools on this computer pick a new port each time, so the port may differ there (RFC 8252).
create function mcp.redirect_match(p_known text[], p text) returns boolean language sql immutable set search_path = '' as $$
  select mcp.redirect_ok(p) and exists (
    select 1 from unnest(p_known) k
     where k = p
        or (p ~ '^http://(localhost|127\.0\.0\.1|\[::1\])[:/?]' and
            regexp_replace(k, '^(http://(localhost|127\.0\.0\.1|\[::1\])):[0-9]+', '\1')
          = regexp_replace(p, '^(http://(localhost|127\.0\.0\.1|\[::1\])):[0-9]+', '\1')))
$$;

create function mcp.settings_of(p_tenant uuid) returns mcp.settings
language plpgsql stable security definer set search_path = '' as $$
declare s mcp.settings;
begin
  select * into s from mcp.settings where tenant_id = p_tenant;
  if not found then
    s.tenant_id := p_tenant; s.enabled := false; s.who := 'managers'; s.write_mode := 'approve'; s.disabled_tools := '{}';
  end if;
  return s;
end $$;

-- Why this person may not use AI connections in this company, or null when they may
create function mcp.blocked(p_tenant uuid, p_user uuid) returns text
language plpgsql stable security definer set search_path = '' as $$
declare s mcp.settings := mcp.settings_of(p_tenant); v_role text := access.base_role(p_tenant, p_user);
begin
  if v_role is null then return 'You are not in this company'; end if;
  if not s.enabled then return 'AI connections are switched off for this company'; end if;
  if s.who = 'managers' and v_role not in ('owner', 'admin') then
    return 'Only owners and admins can connect AI tools in this company';
  end if;
  -- Calls come from the AI company's servers, never from an approved address, so say so before anyone connects
  if v_role <> 'owner' and exists (select 1 from access.policy where tenant_id = p_tenant and cardinality(ip_allow) > 0) then
    return 'This company only allows access from approved network addresses, so only an owner can connect an AI tool';
  end if;
  if exists (select 1 from access.policy where tenant_id = p_tenant and frozen) then
    return 'Access to this company is frozen';
  end if;
  if exists (select 1 from public.tenants where id = p_tenant and is_active is false) then
    return 'This company is not active';
  end if;
  if exists (select 1 from auth.users where id = p_user and (deleted_at is not null or banned_until > now())) then
    return 'This account is not active';
  end if;
  return null;
end $$;

-- The live connection behind a token, or no row. Counts the call; more than 120 a minute raises PT429.
create function mcp.resolve(p_token text) returns mcp.connections
language plpgsql security definer set search_path = '' as $$
declare c mcp.connections;
begin
  if p_token is null or p_token !~ '^ejm_(at|key)_[0-9a-f]{64}$' then return null; end if;
  select x.* into c from mcp.tokens t join mcp.connections x on x.id = t.connection_id
   where t.token_hash = mcp.hash(p_token) and t.kind in ('access', 'key') and t.expires_at > now()
     and x.revoked_at is null and x.expires_at > now();
  if c.id is null then return null; end if;
  if access.base_role(c.tenant_id, c.user_id) is null then   -- left the company: ended for good, even if they come back
    perform mcp.revoke(c.id, 'No longer in the company');
    return null;
  end if;
  if mcp.blocked(c.tenant_id, c.user_id) is not null then return null; end if;
  if (select count(*) from mcp.hits where connection_id = c.id and at > now() - interval '1 minute') >= 120 then
    raise exception 'Too many requests. Wait a minute and try again.' using errcode = 'PT429';
  end if;
  insert into mcp.hits (connection_id) values (c.id);
  -- To the minute is enough, and skip locked keeps requests sent together from waiting
  if c.last_used_at is null or c.last_used_at < now() - interval '1 minute' then
    update mcp.connections set last_used_at = now()
     where id in (select id from mcp.connections where id = c.id for update skip locked);
  end if;
  return c;
end $$;

create function mcp.revoke(p_connection uuid, p_reason text) returns void
language sql security definer set search_path = '' as $$
  update mcp.connections set revoked_at = now(), revoked_by = auth.uid(), revoke_reason = p_reason
   where id = p_connection and revoked_at is null;
  delete from mcp.tokens where connection_id = p_connection and kind <> 'refresh';
$$;

-- The parts of this sign-in that the company's sign-in rules look at (two-step level, SSO). Not the session itself.
create function mcp.my_claims() returns jsonb language sql stable set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object('sub', auth.uid(), 'role', 'authenticated', 'email', auth.jwt() ->> 'email',
    'aal', coalesce(auth.jwt() ->> 'aal', 'aal1'), 'amr', auth.jwt() -> 'amr'))
$$;

-- ------------------------------------------------------------------------------------------ OAuth 2.1 (web server)

-- Only our own web server may register tools (it limits them by address), or anyone could use up the hourly limit
create function public.mcp_register_client(p_key text, p_name text, p_redirects text[]) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id text := 'ejc_' || encode(extensions.gen_random_bytes(16), 'hex');
  v_name text := left(btrim(regexp_replace(coalesce(p_name, ''), '[[:cntrl:]<>]', '', 'g')), 100);
begin
  perform einvoice.require_server(p_key, null);
  if coalesce(cardinality(p_redirects), 0) not between 1 and 10
     or exists (select 1 from unnest(p_redirects) u where not mcp.redirect_ok(u)) then
    return jsonb_build_object('error', 'invalid_redirect_uri');
  end if;
  -- Registrations nobody finished signing in with are cleared after a day
  delete from mcp.clients c where c.created_at < now() - interval '1 day'
    and not exists (select 1 from mcp.connections x where x.client_id = c.id);
  if (select count(*) from mcp.clients where created_at > now() - interval '1 hour') >= 1000 then
    return jsonb_build_object('error', 'temporarily_unavailable');
  end if;
  insert into mcp.clients (id, name, redirect_uris) values (v_id, coalesce(nullif(v_name, ''), 'AI tool'), p_redirects);
  return jsonb_build_object('client_id', v_id, 'client_name', coalesce(nullif(v_name, ''), 'AI tool'), 'redirect_uris', p_redirects);
end $$;

create function mcp.issue(p_connection uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare a text := mcp.secret('ejm_at_'); r text := mcp.secret('ejm_rt_'); c mcp.connections;
begin
  select * into c from mcp.connections where id = p_connection;
  insert into mcp.tokens (token_hash, connection_id, kind, expires_at) values
    (mcp.hash(a), c.id, 'access', least(now() + interval '1 hour', c.expires_at)),
    (mcp.hash(r), c.id, 'refresh', c.expires_at);
  return jsonb_build_object('access_token', a, 'refresh_token', r, 'token_type', 'Bearer', 'expires_in', 3600,
    'scope', case c.scope when 'write' then 'read write' else 'read' end);
end $$;

create function public.mcp_exchange_code(p_client text, p_code text, p_redirect text, p_verifier text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare k mcp.codes; c mcp.connections; v_bad constant jsonb := '{"error":"invalid_grant"}';
begin
  select * into k from mcp.codes where code_hash = mcp.hash(coalesce(p_code, '')) for update;
  if not found or k.client_id is distinct from p_client then return v_bad; end if;
  if k.used_at is not null then   -- a code used twice may have been stolen: end the connection it made
    perform mcp.revoke(k.connection_id, 'Sign-in code was used twice');
    return v_bad;
  end if;
  update mcp.codes set used_at = now() where code_hash = k.code_hash;
  if k.expires_at < now() or k.redirect_uri is distinct from p_redirect
     or coalesce(p_verifier, '') !~ '^[A-Za-z0-9._~-]{43,128}$'
     or rtrim(translate(encode(mcp.hash(p_verifier), 'base64'), '+/', '-_'), '=') is distinct from k.challenge then
    return v_bad;
  end if;
  select * into c from mcp.connections where id = k.connection_id;
  if c.revoked_at is not null or mcp.blocked(c.tenant_id, c.user_id) is not null then return v_bad; end if;
  return mcp.issue(c.id);
end $$;

create function public.mcp_refresh(p_client text, p_refresh text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare t mcp.tokens; c mcp.connections; v_bad constant jsonb := '{"error":"invalid_grant"}';
begin
  select * into t from mcp.tokens where token_hash = mcp.hash(coalesce(p_refresh, '')) and kind = 'refresh' for update;
  if not found then return v_bad; end if;
  select * into c from mcp.connections where id = t.connection_id;
  if c.client_id is distinct from p_client or c.revoked_at is not null or t.expires_at < now()
     or mcp.blocked(c.tenant_id, c.user_id) is not null then return v_bad; end if;
  if t.used_at is not null then
    -- Two requests at the same moment are normal; an old one coming back later means it was copied
    if t.used_at < now() - interval '1 minute' then perform mcp.revoke(c.id, 'An old sign-in was used again'); end if;
    return v_bad;
  end if;
  update mcp.tokens set used_at = now() where token_hash = t.token_hash;
  delete from mcp.tokens where connection_id = c.id and kind = 'access' and expires_at < now();
  return mcp.issue(c.id);
end $$;

create function public.mcp_revoke_token(p_token text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  select connection_id into v_id from mcp.tokens where token_hash = mcp.hash(coalesce(p_token, '')) and kind <> 'key';
  if v_id is not null then perform mcp.revoke(v_id, 'Disconnected in the AI tool'); end if;
end $$;

-- ----------------------------------------------------------------------------------------- consent (signed in)

create function public.mcp_consent_info(p_client text, p_redirect text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare k mcp.clients;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  select * into k from mcp.clients where id = p_client;
  if not found or not mcp.redirect_match(k.redirect_uris, p_redirect) then
    raise exception 'This connection link is not valid. Start again from your AI tool.';
  end if;
  return jsonb_build_object('client', k.name, 'companies', coalesce((
    select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'role', m.role, 'blocked', mcp.blocked(t.id, m.user_id),
        'can_switch_on', m.role in ('owner', 'admin'), 'write_mode', (mcp.settings_of(t.id)).write_mode) order by t.name)
      from public.tenant_members m join public.tenants t on t.id = m.tenant_id where m.user_id = auth.uid()), '[]'));
end $$;

create function public.mcp_consent(p_tenant uuid, p_client text, p_redirect text, p_challenge text, p_scope text) returns text
language plpgsql security definer set search_path = '' as $$
declare k mcp.clients; v_why text; v_id uuid; v_old uuid; v_code text := mcp.secret('ejm_code_');
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  select * into k from mcp.clients where id = p_client;
  if not found or not mcp.redirect_match(k.redirect_uris, p_redirect) or coalesce(p_challenge, '') !~ '^[A-Za-z0-9_-]{43}$'
     or coalesce(p_scope, '') not in ('read', 'write') then
    raise exception 'This connection link is not valid. Start again from your AI tool.';
  end if;
  v_why := mcp.blocked(p_tenant, auth.uid());
  if v_why is not null then raise exception '%', v_why; end if;
  if p_scope = 'write' and access.base_role(p_tenant, auth.uid()) = 'viewer' then raise exception 'Your role can only view this company'; end if;
  if access.policy_block(p_tenant) is not null then
    raise exception '%', access.deny_message(p_tenant, null);
  end if;
  if not coalesce(integrations.sso_session_ok(), true) then raise exception 'Your company requires single sign-on. Sign in with SSO first.'; end if;
  for v_old in select id from mcp.connections where tenant_id = p_tenant and user_id = auth.uid() and client_id = k.id and revoked_at is null loop
    perform mcp.revoke(v_old, 'Connected again');
  end loop;
  insert into mcp.connections (tenant_id, user_id, client_id, kind, name, scope, claims, expires_at)
    values (p_tenant, auth.uid(), k.id, 'oauth', k.name, p_scope, mcp.my_claims(), now() + interval '90 days') returning id into v_id;
  insert into mcp.codes (code_hash, client_id, connection_id, redirect_uri, challenge, expires_at)
    values (mcp.hash(v_code), k.id, v_id, p_redirect, p_challenge, now() + interval '5 minutes');
  perform access.log(p_tenant, 'ai_connected', null, null, jsonb_build_object('name', k.name, 'scope', p_scope));
  return v_code;
end $$;

-- ----------------------------------------------------------------------------------------- settings screen

create function public.mcp_settings_save(p_tenant uuid, p_data jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare s mcp.settings;
begin
  perform access.require_manager(p_tenant);
  s := mcp.settings_of(p_tenant);
  if p_data ? 'enabled' then s.enabled := (p_data ->> 'enabled')::boolean; end if;
  if p_data ? 'who' then s.who := p_data ->> 'who'; end if;
  if p_data ? 'write_mode' then s.write_mode := p_data ->> 'write_mode'; end if;
  if p_data ? 'disabled_tools' then
    select coalesce(array_agg(t.name order by t.position), '{}') into s.disabled_tools
      from mcp.tools t where t.name in (select jsonb_array_elements_text(p_data -> 'disabled_tools'));
  end if;
  insert into mcp.settings (tenant_id, enabled, who, write_mode, disabled_tools, updated_by, updated_at)
    values (p_tenant, s.enabled, s.who, s.write_mode, s.disabled_tools, auth.uid(), now())
    on conflict (tenant_id) do update set enabled = excluded.enabled, who = excluded.who, write_mode = excluded.write_mode,
      disabled_tools = excluded.disabled_tools, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  perform access.log(p_tenant, 'ai_settings_changed', null, null,
    jsonb_build_object('enabled', s.enabled, 'who', s.who, 'write_mode', s.write_mode, 'disabled_tools', s.disabled_tools));
end $$;

create function public.mcp_key_create(p_tenant uuid, p_name text, p_scope text, p_days int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_why text := mcp.blocked(p_tenant, auth.uid()); v_id uuid; v_key text := mcp.secret('ejm_key_'); v_name text := btrim(coalesce(p_name, ''));
  v_until timestamptz := now() + make_interval(days => coalesce(p_days, 90));
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if v_why is not null then raise exception '%', v_why; end if;
  if access.policy_block(p_tenant) is not null then
    raise exception '%', access.deny_message(p_tenant, null);
  end if;
  if not coalesce(integrations.sso_session_ok(), true) then raise exception 'Your company requires single sign-on. Sign in with SSO first.'; end if;
  if length(v_name) not between 1 and 80 then raise exception 'Give the key a name, up to 80 characters'; end if;
  if coalesce(p_scope, '') not in ('read', 'write') then raise exception 'Choose what the key can do'; end if;
  if p_scope = 'write' and access.base_role(p_tenant, auth.uid()) = 'viewer' then raise exception 'Your role can only view this company'; end if;
  if coalesce(p_days, 90) not between 1 and 365 then raise exception 'A key can last from 1 to 365 days'; end if;
  if (select count(*) from mcp.connections where tenant_id = p_tenant and user_id = auth.uid() and kind = 'key'
        and revoked_at is null and expires_at > now()) >= 10 then
    raise exception 'You have 10 active keys, the most allowed. Disconnect one first.';
  end if;
  insert into mcp.connections (tenant_id, user_id, kind, name, scope, claims, expires_at)
    values (p_tenant, auth.uid(), 'key', v_name, p_scope, mcp.my_claims(), v_until) returning id into v_id;
  insert into mcp.tokens (token_hash, connection_id, kind, expires_at) values (mcp.hash(v_key), v_id, 'key', v_until);
  perform access.log(p_tenant, 'ai_key_made', null, null, jsonb_build_object('name', v_name, 'scope', p_scope, 'expires_at', v_until));
  return jsonb_build_object('id', v_id, 'key', v_key);
end $$;

create function public.mcp_disconnect(p_tenant uuid, p_connection uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare c mcp.connections; v_role text := access.base_role(p_tenant, auth.uid());
begin
  select * into c from mcp.connections where id = p_connection and tenant_id = p_tenant;
  if v_role is null or c.id is null or (c.user_id <> auth.uid() and v_role not in ('owner', 'admin')) then
    raise exception 'Connection not found';
  end if;
  perform mcp.revoke(c.id, 'Disconnected in ErpJoy');
  perform access.log(p_tenant, 'ai_disconnected', null, c.user_id, jsonb_build_object('name', c.name));
end $$;

create function public.mcp_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_role text := access.base_role(p_tenant, auth.uid()); v_mgr boolean; s mcp.settings;
begin
  if v_role is null then raise exception 'Not found' using errcode = '42501'; end if;
  v_mgr := v_role in ('owner', 'admin');
  s := mcp.settings_of(p_tenant);
  return jsonb_build_object(
    'is_manager', v_mgr, 'can_write', v_role <> 'viewer' and s.write_mode <> 'off', 'blocked', mcp.blocked(p_tenant, v_uid),
    'settings', jsonb_build_object('enabled', s.enabled, 'who', s.who, 'write_mode', s.write_mode, 'disabled_tools', s.disabled_tools),
    'tools', (select jsonb_agg(jsonb_build_object('name', t.name, 'title', t.title, 'description', t.description, 'area', t.area, 'kind', t.kind)
        order by t.position) from mcp.tools t),
    'connections', coalesce((select jsonb_agg(x order by x ->> 'created_at' desc) from (
        select jsonb_build_object('id', c.id, 'name', c.name, 'kind', c.kind, 'scope', c.scope, 'mine', c.user_id = v_uid, 'person', u.email,
          'created_at', c.created_at, 'expires_at', c.expires_at, 'last_used_at', c.last_used_at,
          'calls_7d', (select count(*) from mcp.calls l where l.connection_id = c.id and l.at > now() - interval '7 days')) x
        from mcp.connections c join auth.users u on u.id = c.user_id
        where c.tenant_id = p_tenant and c.revoked_at is null and c.expires_at > now() and access.base_role(p_tenant, c.user_id) is not null and (v_mgr or c.user_id = v_uid)
          and (c.kind = 'key' or exists (select 1 from mcp.tokens t where t.connection_id = c.id))
        order by c.created_at desc limit 200) q), '[]'),
    'requests', coalesce((select jsonb_agg(x order by x ->> 'created_at' desc) from (
        select jsonb_build_object('id', r.id, 'tool', r.tool, 'title', t.title, 'args', r.args, 'target', r.target, 'connection', c.name,
          'status', case when r.status = 'pending' and r.expires_at < now() then 'expired' else r.status end,
          'result', r.result, 'error', r.error, 'created_at', r.created_at, 'decided_at', r.decided_at) x
        from mcp.requests r join mcp.connections c on c.id = r.connection_id left join mcp.tools t on t.name = r.tool
        where r.tenant_id = p_tenant and r.user_id = v_uid
        order by (r.status = 'pending' and r.expires_at > now()) desc, r.created_at desc limit 80) q), '[]'),
    'calls', coalesce((select jsonb_agg(x order by x ->> 'at' desc) from (
        select jsonb_build_object('at', l.at, 'tool', coalesce(t.title, l.tool), 'outcome', l.outcome, 'ms', l.ms, 'connection', c.name, 'person', u.email) x
        from mcp.calls l join mcp.connections c on c.id = l.connection_id join auth.users u on u.id = l.user_id left join mcp.tools t on t.name = l.tool
        where l.tenant_id = p_tenant and (v_mgr or l.user_id = v_uid) order by l.at desc limit 50) q), '[]'));
end $$;

-- Waiting changes and finished ones are kept 90 days, like the log
create function mcp.purge() returns void language sql security definer set search_path = '' as $$
  delete from mcp.codes where expires_at < now() - interval '1 day';
  delete from mcp.tokens where expires_at < now() - interval '1 day';
  select mcp.revoke(c.id, 'No longer in the company') from mcp.connections c
   where c.revoked_at is null and not exists (select 1 from public.tenant_members m where m.tenant_id = c.tenant_id and m.user_id = c.user_id);
  delete from mcp.hits where at < now() - interval '1 hour';
  delete from mcp.calls where at < now() - interval '90 days';
  delete from mcp.requests where created_at < now() - interval '90 days';
  delete from mcp.connections where coalesce(revoked_at, expires_at) < now() - interval '90 days';
$$;
do $$ begin
  if to_regnamespace('cron') is not null then
    perform cron.schedule('mcp-purge', '47 3 * * *', 'select mcp.purge()');
  end if;
end $$;

revoke all on all functions in schema mcp from public, anon, authenticated;
revoke all on function public.mcp_register_client(text, text, text[]), public.mcp_exchange_code(text, text, text, text),
  public.mcp_refresh(text, text), public.mcp_revoke_token(text) from public, authenticated;
grant execute on function public.mcp_register_client(text, text, text[]), public.mcp_exchange_code(text, text, text, text),
  public.mcp_refresh(text, text), public.mcp_revoke_token(text) to anon;
revoke all on function public.mcp_consent_info(text, text), public.mcp_consent(uuid, text, text, text, text),
  public.mcp_settings_save(uuid, jsonb), public.mcp_key_create(uuid, text, text, int), public.mcp_disconnect(uuid, uuid),
  public.mcp_overview(uuid) from public, anon;
grant execute on function public.mcp_consent_info(text, text), public.mcp_consent(uuid, text, text, text, text),
  public.mcp_settings_save(uuid, jsonb), public.mcp_key_create(uuid, text, text, int), public.mcp_disconnect(uuid, uuid),
  public.mcp_overview(uuid) to authenticated;
