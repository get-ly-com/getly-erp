-- Rules that are live but newer than the local schema copy. Same meaning, shorter.
create or replace function access.signin_ok(p_tenant uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select access.policy_block(p_tenant) is null $$;
grant execute on function access.signin_ok(uuid) to authenticated, anon;
-- Server keys, checked exactly as live does it: a key only opens functions whose names start with one of its scopes
create table if not exists sysadmin.server_keys (name text primary key, key_sha256 bytea not null, scopes text[] not null, created_at timestamptz not null default now(), retired_at timestamptz);
create or replace function sysadmin.server_entry_fn() returns text language plpgsql stable security definer set search_path = '' as $$
declare v_ctx text; v_fn text;
begin
  get diagnostics v_ctx = pg_context;
  select r.m[1] into v_fn from regexp_matches(v_ctx, 'PL/pgSQL function ([a-z_][a-z0-9_]*\.[a-z_][a-z0-9_]*)\(', 'g') with ordinality as r(m, i) order by r.i desc limit 1;
  return v_fn;
end $$;
create or replace function sysadmin.server_key_check(p_key text) returns text language plpgsql stable security definer set search_path = '' as $$
declare k sysadmin.server_keys;
begin
  select * into k from sysadmin.server_keys where key_sha256 = extensions.digest(p_key, 'sha256') and retired_at is null;
  if exists (select 1 from unnest(k.scopes) s where starts_with(sysadmin.server_entry_fn(), s)) then return k.name; end if;
  return null;
end $$;
create or replace function einvoice.require_server(p_key text, p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if sysadmin.server_key_check(p_key) is null then raise exception 'Not set up on this server yet' using errcode = '42501'; end if;
end $$;
truncate sysadmin.server_keys;
insert into sysadmin.server_keys (name, key_sha256, scopes) values
  ('payments', extensions.digest('local-test-key-that-is-at-least-32-long', 'sha256'), '{public.paylink_,public.srv_rate_hit}'),
  ('billing', extensions.digest('local-other-key-that-is-at-least-32-long', 'sha256'), '{public.srv_rate_hit}');
