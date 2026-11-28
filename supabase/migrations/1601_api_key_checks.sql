-- 1601: Key checks for the Developer API.
-- One read-only function that looks at each active API key and says, in plain words, what needs doing:
--   * keys that no longer work although they show as Active (expired, or made by someone who is no
--     longer an owner or admin, which integrations.key_tenant refuses),
--   * keys that expire soon,
--   * keys that are never or no longer used, or that can write but never do,
--   * keys whose calls were mostly refused in the last 7 days, with the most common reason and path.
-- Rules only, no AI. Built in place of the Nov 26 "SaaS generator / benchmarking / autonomous services"
-- drafts (unserved backend services and public-schema tables with open grants).
-- Additive only: one new function, no table changes. Undo: supabase/rollback/1601_api_key_checks_down.sql

create or replace function integrations.api_key_health(p_tenant uuid)
returns json
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  now_utc timestamp := now() at time zone 'UTC';
  k record;
  f jsonb;
  out_keys jsonb := '[]'::jsonb;
  stopped int := 0;
  warnings int := 0;
  tips int := 0;
  active int := 0;
  writes_30 bigint;
  reads_30 bigint;
  sent_7 bigint;
  refused_7 bigint;
  top_status int;
  top_count bigint;
  top_path text;
  reason text;
  days int;
begin
  perform accounting.require_manager(p_tenant);

  for k in
    select x.id, x.name, x.prefix, x.scope, x.created_at, x.last_used_at, x.expires_at,
      exists (select 1 from public.tenant_members m
              where m.tenant_id = x.tenant_id and m.user_id = x.created_by and m.role in ('owner', 'admin')) as maker_ok
    from integrations.api_keys x
    where x.tenant_id = p_tenant and x.revoked_at is null
    order by x.created_at
  loop
    active := active + 1;
    f := '[]'::jsonb;

    -- Keys that are refused today even though the list says Active
    if k.expires_at is not null and k.expires_at <= now() then
      f := f || jsonb_build_object('level', 'stopped', 'text',
        format('Expired on %s, so every call with it is refused. Create a new key, switch to it, then revoke this one.',
          to_char(k.expires_at at time zone 'UTC', 'DD Mon YYYY')));
    end if;
    if not k.maker_ok then
      f := f || jsonb_build_object('level', 'stopped', 'text',
        'The person who made it is no longer an owner or admin here, so every call with it is refused. An owner or admin should create a new key and revoke this one.');
    end if;

    -- Expiring soon
    if k.expires_at is not null and k.expires_at > now() and k.expires_at <= now() + interval '14 days' then
      f := f || jsonb_build_object('level', 'warning', 'text',
        format('Expires on %s. Create a new key and switch to it before then.',
          to_char(k.expires_at at time zone 'UTC', 'DD Mon YYYY')));
    end if;

    -- Usage in the last 30 days (daily totals) and refusals in the last 7 days (request log)
    select coalesce(sum(u.writes), 0), coalesce(sum(u.reads), 0) into writes_30, reads_30
      from integrations.api_usage u
      where u.key_id = k.id and u.tenant_id = p_tenant and u.day > (now_utc::date - 30);

    select count(*), count(*) filter (where r.status >= 400) into sent_7, refused_7
      from integrations.api_requests r
      where r.key_id = k.id and r.tenant_id = p_tenant and r.at > now() - interval '7 days';

    if refused_7 >= 5 and refused_7 * 5 >= sent_7 then
      select r.status, count(*) into top_status, top_count
        from integrations.api_requests r
        where r.key_id = k.id and r.tenant_id = p_tenant and r.at > now() - interval '7 days' and r.status >= 400
        group by r.status order by count(*) desc, r.status limit 1;
      select p.path into top_path from (
        select regexp_replace(r.path, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}', ':id', 'g') as path
        from integrations.api_requests r
        where r.key_id = k.id and r.tenant_id = p_tenant and r.at > now() - interval '7 days' and r.status = top_status) p
        group by p.path order by count(*) desc, p.path limit 1;
      reason := case
        when top_status = 400 then 'the request could not be read (check the JSON body and query values)'
        when top_status = 401 then 'the key was not accepted'
        when top_status = 402 then 'the API bill or spend limit stopped calls'
        when top_status = 403 then 'the key is not allowed to do that (a read-only key trying to write, or a resource it was not given)'
        when top_status = 404 then 'the address or record was not found'
        when top_status = 405 then 'that method is not allowed on that address'
        when top_status = 409 then 'the same request was sent again with different data'
        when top_status = 422 then 'some fields were missing or not valid'
        when top_status = 429 then 'too many calls (the per-minute limit or the monthly free allowance)'
        when top_status >= 500 then 'a server error on our side'
        else 'it was refused'
      end;
      f := f || jsonb_build_object('level', 'warning', 'text',
        format('%s of %s calls in the last 7 days were refused. Most often (%s times): %s %s, because %s. Open the request log for details.',
          refused_7, sent_7, top_count, top_status, coalesce(nullif(top_path, ''), '(no path)'), reason));
    end if;

    -- Housekeeping tips (only when the key is not already stopped)
    if k.maker_ok and (k.expires_at is null or k.expires_at > now()) then
      if k.last_used_at is null and k.created_at < now_utc - interval '7 days' then
        f := f || jsonb_build_object('level', 'tip', 'text',
          'Never used since it was made. Revoke it if nothing needs it.');
      elsif k.last_used_at is not null and k.last_used_at < now_utc - interval '30 days' then
        days := (now_utc::date - k.last_used_at::date);
        f := f || jsonb_build_object('level', 'tip', 'text',
          format('Not used for %s days. Revoke it if nothing needs it.', days));
      elsif k.scope = 'write' and k.created_at < now_utc - interval '30 days' and writes_30 = 0 and reads_30 > 0 then
        f := f || jsonb_build_object('level', 'tip', 'text',
          'Can read and write, but made no writes in the last 30 days. A read-only key is safer for this job.');
      end if;
    end if;

    stopped := stopped + (select count(*) from jsonb_array_elements(f) e where e->>'level' = 'stopped');
    warnings := warnings + (select count(*) from jsonb_array_elements(f) e where e->>'level' = 'warning');
    tips := tips + (select count(*) from jsonb_array_elements(f) e where e->>'level' = 'tip');

    if jsonb_array_length(f) > 0 then
      out_keys := out_keys || jsonb_build_object('id', k.id, 'name', k.name, 'prefix', k.prefix,
        'scope', k.scope, 'findings', f);
    end if;
  end loop;

  return json_build_object('active', active, 'stopped', stopped, 'warnings', warnings, 'tips', tips,
    'keys', out_keys);
end;
$$;

revoke all on function integrations.api_key_health(uuid) from public, anon;
grant execute on function integrations.api_key_health(uuid) to authenticated;

notify pgrst, 'reload schema';
