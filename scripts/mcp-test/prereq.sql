-- Rules that are live but newer than the local schema copy. Same meaning, shorter.
create or replace function access.signin_ok(p_tenant uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select access.policy_block(p_tenant) is null $$;
grant execute on function access.signin_ok(uuid) to authenticated, anon;
-- Live accepts each service's own key here; the tests use one made-up key
create or replace function einvoice.require_server(p_key text, p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_key is distinct from 'local-test-key-that-is-at-least-32-long' then raise exception 'Not set up on this server yet' using errcode = '42501'; end if;
end $$;
