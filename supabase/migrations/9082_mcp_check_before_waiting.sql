-- 9082: refuse a change that could never be saved when the AI tool asks for it, not when a person approves it.
-- Before this, only the access checks ran at that point. Rules such as "a lead needs an email or a phone number" ran on
-- approval, so a bad request sat in the approval list and the AI tool heard about it too late.
-- Needs 9071. Undo: supabase/rollback/9082_mcp_check_before_waiting_down.sql

-- Saves the change and undoes it. Any problem comes back as the same message that approving would have given.
create or replace function mcp.rehearse(p_tenant uuid, t mcp.tools, a jsonb) returns void
language plpgsql set search_path = '' as $$
begin
  perform mcp.perform(p_tenant, t, a);
  raise exception using errcode = 'MCP00', message = 'It would have been saved';   -- leaving with an error is what undoes the save
exception when sqlstate 'MCP00' then null;
end $$;
revoke all on function mcp.rehearse(uuid, mcp.tools, jsonb) from public, anon, authenticated;

-- The same as in 9071, plus the call to mcp.rehearse
create or replace function public.mcp_call(p_token text, p_tool text, p_args jsonb) returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s' as $$
declare c mcp.connections := mcp.resolve(p_token); s mcp.settings; t mcp.tools; a jsonb; v jsonb; v_req uuid; v_target text; v_from timestamptz := clock_timestamp();
begin
  if c.id is null then return null; end if;
  s := mcp.settings_of(c.tenant_id);
  select * into t from mcp.tools where name = p_tool;
  if t.name is null or t.name = any (s.disabled_tools) or (t.kind = 'write' and s.write_mode = 'off') then
    return jsonb_build_object('error', 'This tool is not available in this company');
  end if;
  if t.kind = 'write' and c.scope <> 'write' then return jsonb_build_object('error', 'This connection can only read. Connect again and allow changes.'); end if;
  -- From here on this is the person the connection belongs to
  perform set_config('request.jwt.claims', c.claims::text, true), set_config('request.jwt.claim.sub', c.user_id::text, true), set_config('request.jwt.claim.role', 'authenticated', true);
  begin
    a := mcp.clean_args(t.input, p_args);
    if t.kind = 'read' or s.write_mode = 'direct' then
      if t.kind = 'write' then v_target := mcp.describe(c.tenant_id, a); end if;
      v := jsonb_build_object('result', mcp.perform(c.tenant_id, t, a));
      if t.kind = 'write' then
        insert into mcp.requests (tenant_id, user_id, connection_id, tool, args, target, status, result, decided_at)
          values (c.tenant_id, c.user_id, c.id, t.name, a, v_target, 'done', v -> 'result', now());
      end if;
    else
      perform mcp.allow(c.tenant_id, t, a);
      if (select count(*) from mcp.requests where user_id = c.user_id and tenant_id = c.tenant_id and status = 'pending' and expires_at > now()) >= 50 then
        raise exception '50 changes are already waiting for approval. Decide on some in ErpJoy first.';
      end if;
      v_target := mcp.describe(c.tenant_id, a);   -- first, so a record this person cannot see is refused the same way whether it exists or not
      perform mcp.rehearse(c.tenant_id, t, a);
      insert into mcp.requests (tenant_id, user_id, connection_id, tool, args, target)
        values (c.tenant_id, c.user_id, c.id, t.name, a, v_target) returning id into v_req;
      insert into crm.notifications (tenant_id, user_id, category, title, body, link, dedupe_key)
        values (c.tenant_id, c.user_id, 'approvals', left(c.name || ' wants to: ' || t.title, 200), 'Approve or reject it in AI connections', '/dashboard/integrations/mcp', 'mcp-requests:' || c.id || ':' || to_char(now(), 'YYYYMMDDHH24'))
        on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
      v := jsonb_build_object('waiting', v_req);
    end if;
  exception when query_canceled or others then   -- others alone leaves out a timeout
    v := jsonb_build_object('error', mcp.say(sqlstate, sqlerrm));
  end;
  insert into mcp.calls (tenant_id, connection_id, user_id, tool, outcome, ms) values (c.tenant_id, c.id, c.user_id, t.name,
    case when v ? 'error' then 'error' when v ? 'waiting' then 'waiting' else 'ok' end, (extract(epoch from clock_timestamp() - v_from) * 1000)::int);
  return v;
end $$;
