-- 9083: the same change asked for twice is not queued or saved twice.
-- When ErpJoy is slow, an AI tool can give up waiting although its change went through, and then ask again. Before this,
-- that made a second request to approve or, with "Save straight away", a second record.
-- Needs 9082. Undo: supabase/rollback/9083_mcp_no_duplicates_down.sql

-- The same change from the same connection, if it was asked for a moment ago: still waiting and asked for within the
-- hour, or saved in the last 5 minutes. A saved update doesn't count, because doing it again is harmless and somebody
-- may have changed the record in between.
create or replace function mcp.asked_before(p_connection uuid, p_tool text, a jsonb, p_direct boolean) returns mcp.requests
language sql stable set search_path = '' as $$
  select r from mcp.requests r
    where r.connection_id = p_connection and r.tool = p_tool and r.args = a and not (p_direct and p_tool ~ '^(update|complete)_')
      and case r.status
        when 'done' then r.decided_at > now() - interval '5 minutes' and p_tool !~ '^(update|complete)_'
        when 'pending' then r.expires_at > now() and r.created_at > now() - interval '1 hour'
          -- A later update of the same record is waiting too, so this one has to come after it
          and not exists (select 1 from mcp.requests n where n.connection_id = p_connection and n.tool = p_tool and n.status = 'pending' and n.created_at > r.created_at
            and p_tool ~ '^update_' and n.args ->> (substr(p_tool, 8) || '_id') = a ->> (substr(p_tool, 8) || '_id'))
        else false end
    order by r.created_at desc limit 1
$$;

-- What was saved, as it is now and as this person may see it. Null if it has been deleted since, so it can be added again.
-- Called from mcp_call, so it can tell a deleted record from one this person can no longer open.
create or replace function mcp.still_saved(p_tenant uuid, p_tool text, p_result jsonb) returns jsonb
language plpgsql stable set search_path = '' as $$
declare v_type text; v_table text; v_id text; v_there boolean;
begin
  select k.type, k.tbl, p_result #>> k.path into v_type, v_table, v_id from (values
    ('create_lead', 'leads', 'crm.leads', '{record,id}'::text[]), ('create_contact', 'contacts', 'crm.contacts', '{record,id}'), ('create_deal', 'deals', 'crm.deals', '{record,id}'),
    ('log_activity', 'activities', 'crm.activities', '{record,id}'), ('create_quote', 'quotes', 'crm.quotes', '{record,id}'), ('create_project', 'projects', 'projects.projects', '{record,id}'),
    ('create_task', 'tasks', 'projects.tasks', '{record,id}'), ('create_ticket', 'tickets', 'chat.tickets', '{record,id}'),
    ('comment_on_task', null, 'projects.task_comments', '{comment,id}'), ('add_ticket_note', null, 'chat.ticket_notes', '{note,id}')) k(tool, type, tbl, path) where k.tool = p_tool;
  if v_table is null then raise exception 'mcp.still_saved does not know the tool %', p_tool using errcode = 'XX000'; end if;
  execute format('select exists (select 1 from %s where tenant_id = $1 and id::text = $2)', v_table) into v_there using p_tenant, v_id;
  if not v_there then return null; end if;
  if v_type is null then return p_result; end if;   -- a comment or a private note, which can't be opened by itself
  begin
    return p_result || jsonb_build_object('record',
      (mcp.run_tool(p_tenant, 'get_record', jsonb_build_object('type', v_type, 'id', v_id)) -> 'record') - 'details');
  exception when raise_exception then return p_result - 'record';   -- still there, but no longer theirs to see
  end;
end $$;
revoke all on function mcp.asked_before(uuid, text, jsonb, boolean), mcp.still_saved(uuid, text, jsonb) from public, anon, authenticated;

-- The same as in 9082, plus the check for a repeat
create or replace function public.mcp_call(p_token text, p_tool text, p_args jsonb) returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s' as $$
declare c mcp.connections := mcp.resolve(p_token); s mcp.settings; t mcp.tools; a jsonb; v jsonb; v_req uuid; v_target text; v_before mcp.requests; v_was jsonb; v_from timestamptz := clock_timestamp();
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
    if t.kind = 'write' then
      perform mcp.allow(c.tenant_id, t, a);
      -- A repeat can arrive while the first is still being saved: wait for it, then look
      perform pg_advisory_xact_lock(hashtextextended('mcp_call:' || c.id || ':' || t.name || ':' || a::text, 0));
      v_before := mcp.asked_before(c.id, t.name, a, s.write_mode = 'direct');
      if v_before.status = 'done' then v_was := mcp.still_saved(c.tenant_id, t.name, v_before.result); end if;
    end if;
    if v_was is not null then
      v := jsonb_build_object('again', true, 'result', mcp.redact(c.tenant_id, v_was)
        || jsonb_build_object('message', 'This same change was saved a few minutes ago, so it was not saved again. If the person wants another one, change the wording.'));
    elsif v_before.status = 'pending' then
      v := jsonb_build_object('again', true, 'waiting', v_before.id);
    elsif t.kind = 'read' or s.write_mode = 'direct' then
      if t.kind = 'write' then v_target := mcp.describe(c.tenant_id, a); end if;
      v := jsonb_build_object('result', mcp.perform(c.tenant_id, t, a));
      if t.kind = 'write' then
        insert into mcp.requests (tenant_id, user_id, connection_id, tool, args, target, status, result, decided_at)
          values (c.tenant_id, c.user_id, c.id, t.name, a, v_target, 'done', v -> 'result', now());
      end if;
    else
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
