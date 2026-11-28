-- 1655: agent approvals that do the work, and owner-only approval for sensitive agents.
--
-- planning.decide_agent is the one place a Brain agent proposal is approved or rejected. The existing body
-- (30k chars, unchanged) is kept as planning.decide_agent_v0 and a new planning.decide_agent in front of it adds:
--
--   a. Generic approve hook. If planning.approve_<agent>(p_tenant uuid, p_proposal uuid) returns jsonb exists,
--      approving calls it (the proposal is already marked approved and its skipped keys saved, so the hook reads
--      planning.agent_proposals.skipped). Its jsonb result is stored on the proposal and in planning.agent_audit;
--      status becomes done, or failed if it raises or returns {"status":"failed"}. Agents without a hook keep
--      today's behaviour (registry agents: a to-do per item via planning.act_registry).
--      Rules kept: a signed-in person is required; inside an automatic agent run (planning.run_agent) a
--      sensitive agent can never be approved (same rule as 1640).
--   Sensitivity: planning.agent_registry.sensitivity ('normal' | 'owner'). Owner sensitivity means only a company
--      owner can approve (managers and admins may still reject). Built-in agents treated as owner-only:
--      payroll (approves pay runs), margin (raises prices), markdown (lowers prices), expenses (approves claims).
--      Builders of new registry agents for payments, payroll, tax filing prep or price changes set 'owner'.
--   b. Month-end close: planning.approve_close re-reads accounting.close_checklist (1644) for the proposal's month
--      and adds one to-do per item that is still blocking (items fixed since are reported, not tasked). Without
--      1644 it adds a to-do per proposal item, with its label and detail.
--   c. Owner-only approval for payroll, margin, markdown and expenses (above).
--   d. Purchasing: the one live failure (Northwind, Nov 12) was a proposal whose only item had no supplier.
--      Approving raised "Nothing left to order once the skipped items are taken out", which was wrong (nothing
--      was skipped) and left the proposal failed. Now, when no item that was not skipped can be ordered, approval
--      adds a to-do per item to set its supplier and finishes as done with a plain message.
--
-- Undo: supabase/rollback/1655_agent_approval_fixes_down.sql (drops the new functions and column, renames
-- decide_agent_v0 back to decide_agent with its old grant).

set local lock_timeout = '10s';

alter table planning.agent_registry add column if not exists sensitivity text not null default 'normal'
  check (sensitivity in ('normal', 'owner'));

-- Which agents need an owner to approve
create or replace function planning.agent_sensitivity(p_agent text)
returns text language sql stable security definer set search_path to '' as $$
  select case
    when p_agent in ('payroll', 'margin', 'markdown', 'expenses') then 'owner'
    else coalesce((select r.sensitivity from planning.agent_registry r where r.key = p_agent), 'normal') end;
$$;
revoke all on function planning.agent_sensitivity(text) from public, anon;
grant execute on function planning.agent_sensitivity(text) to authenticated;

-- Keep the existing body, callable only from the new front function
alter function planning.decide_agent(uuid, uuid, boolean, text, text[]) rename to decide_agent_v0;
revoke all on function planning.decide_agent_v0(uuid, uuid, boolean, text, text[]) from public, anon, authenticated;

-- Month-end close: a to-do for each item still blocking
create or replace function planning.approve_close(p_tenant uuid, p_proposal uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  p planning.agent_proposals;
  v_skip text[];
  v_end date;
  c jsonb;
  v_items jsonb := '[]'::jsonb;
  v_fixed int := 0;
  it jsonb; x jsonb;
  v_month text;
  r jsonb;
begin
  select * into p from planning.agent_proposals where id = p_proposal and tenant_id = p_tenant;
  if not found then raise exception 'Proposal not found'; end if;
  v_skip := coalesce(p.skipped, '{}');

  if to_regprocedure('accounting.close_checklist(uuid,date)') is not null
     and exists (select 1 from jsonb_array_elements(p.items) y where y->>'key' like 'close:%') then
    -- 1644 items: key close:YYYY-MM:<check>. Re-check the books now.
    v_end := (to_date(split_part(p.items->0->>'key', ':', 2) || '-01', 'YYYY-MM-DD') + interval '1 month')::date - 1;
    v_month := to_char(v_end, 'FMMonth YYYY');
    execute 'select accounting.close_checklist($1, $2)' into c using p_tenant, v_end;
    for it in select y from jsonb_array_elements(p.items) y where not (y->>'key' = any(v_skip)) loop
      select z into x from jsonb_array_elements(c->'items') z
        where z->>'key' = it->>'kind' and z->>'status' = 'blocking' limit 1;
      if x is null then v_fixed := v_fixed + 1; continue; end if;
      v_items := v_items || jsonb_build_array(jsonb_build_object('key', it->>'key',
        'task', left(v_month || ' close: ' || (x->>'label'), 200),
        'why', x->>'detail', 'link', x->>'link', 'due_in_days', 1));
    end loop;
  else
    -- Older close proposals (label, detail, link per item)
    for it in select y from jsonb_array_elements(p.items) y where not (y->>'key' = any(v_skip)) loop
      v_items := v_items || jsonb_build_array(jsonb_build_object('key', it->>'key',
        'task', left('Close: ' || coalesce(it->>'label', it->>'title', 'checklist item')
                     || coalesce(' (' || nullif(it->>'detail', '') || ')', ''), 200),
        'why', coalesce(it->>'why', it->>'detail'), 'link', it->>'link', 'due_in_days', 1));
    end loop;
  end if;

  r := planning.act_registry(p_tenant, v_items, '{}', 'close');
  return r || jsonb_build_object('still_blocking', jsonb_array_length(v_items), 'fixed_since', v_fixed,
    'message', (r->>'message') || case when v_fixed > 0 then ' ' || v_fixed || case when v_fixed = 1 then ' item was' else ' items were' end
      || ' already fixed, so no to-do was added for ' || case when v_fixed = 1 then 'it' else 'them' end || '.' else '' end);
end $$;
revoke all on function planning.approve_close(uuid, uuid) from public, anon, authenticated;

create or replace function planning.decide_agent(p_tenant uuid, p_proposal uuid, p_approve boolean, p_note text, p_skip text[])
returns json language plpgsql security definer set search_path to '' as $$
declare
  p planning.agent_proposals;
  v_role text;
  v_ctx text;
  v_sens text;
  v_hook regprocedure;
  v_skip text[] := coalesce(p_skip, '{}');
  v_mode text;          -- 'hook' | 'purchasing_nosupplier' | null (old path)
  res jsonb;
  v_status text;
  v_out json;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  v_role := accounting.require_manager(p_tenant);
  select * into p from planning.agent_proposals where id = p_proposal and tenant_id = p_tenant;
  if not found then raise exception 'Proposal not found'; end if;

  if p_approve then
    v_sens := planning.agent_sensitivity(p.agent);
    if v_sens = 'owner' then
      get diagnostics v_ctx = pg_context;
      if v_ctx ~ 'function planning\.run_agent\(' then
        raise exception 'An agent prepared this, so a person needs to approve it';
      end if;
      if v_role <> 'owner' then
        raise exception 'Only an owner can approve what this agent prepared' using errcode = '42501';
      end if;
    end if;

    if p.agent ~ '^[a-z0-9_]{1,40}$' then
      v_hook := to_regprocedure(format('planning.%I(uuid,uuid)', 'approve_' || p.agent));
    end if;
    if v_hook is not null then
      v_mode := 'hook';
    elsif p.agent = 'purchasing' and exists (select 1 from jsonb_array_elements(p.items) x where not (x->>'key' = any(v_skip)))
      and not exists (select 1 from jsonb_array_elements(p.items) x where not (x->>'key' = any(v_skip))
                      and x->>'vendor_id' is not null and coalesce((x->>'quantity')::int, 0) > 0) then
      v_mode := 'purchasing_nosupplier';
    end if;
  end if;

  if v_mode is null then
    v_out := planning.decide_agent_v0(p_tenant, p_proposal, p_approve, p_note, p_skip);
    begin
      -- 1656 adds sending of drafted emails for approved proposals (no-op until then)
      if p_approve and (v_out->>'status') = 'done' and to_regprocedure('planning.agent_queue_drafts(uuid,uuid)') is not null then
        execute 'select planning.agent_queue_drafts($1, $2)' using p_tenant, p_proposal;
        v_out := json_build_object('status', 'done', 'result', (select result from planning.agent_proposals where id = p_proposal));
      end if;
    end;
    return v_out;
  end if;

  -- Same checks and records as decide_agent_v0
  select * into p from planning.agent_proposals where id = p_proposal and tenant_id = p_tenant for update;
  if p.status <> 'pending' then raise exception 'This proposal was already %', p.status; end if;
  if brain.agent_stopped(p_tenant, p.agent, p_proposal) then
    return json_build_object('status', 'blocked', 'result', json_build_object('error', 'This agent is paused or set to off, so nothing it prepared can be carried out. Change its limits first.'));
  end if;
  if length(p_note) > 1000 then raise exception 'Keep the note under 1000 characters'; end if;

  update planning.agent_proposals set status = 'approved', decided_by = auth.uid(), decided_at = now(),
    decision_note = nullif(btrim(coalesce(p_note, '')), ''), skipped = v_skip where id = p_proposal;
  perform planning.audit(p_tenant, p_proposal, p.agent, 'approved', jsonb_build_object('note', p_note, 'skipped', v_skip));

  begin
    if v_mode = 'hook' then
      execute format('select %s($1, $2)', v_hook::regproc) into res using p_tenant, p_proposal;
      res := coalesce(res, '{}'::jsonb) || jsonb_build_object('hook', v_hook::text);
    else
      res := planning.act_registry(p_tenant,
        (select coalesce(jsonb_agg(jsonb_build_object('key', x->>'key',
            'task', left('Set a supplier for ' || coalesce(x->>'name', 'item') || coalesce(' (' || (x->>'sku') || ')', ''), 200),
            'why', 'The purchasing agent wanted to reorder ' || coalesce(x->>'quantity', '?') || ' but no supplier is set on the item.',
            'link', '/dashboard/inventory/items/' || (x->>'item_id'), 'due_in_days', 2)), '[]'::jsonb)
         from jsonb_array_elements(p.items) x where not (x->>'key' = any(v_skip))), '{}', 'purchasing');
      res := res || jsonb_build_object('orders', '[]'::jsonb,
        'message', 'No purchase order made: none of these items has a supplier set. ' || (res->>'message'));
    end if;
    v_status := case when res->>'status' = 'failed' then 'failed' else 'done' end;
    update planning.agent_proposals set status = v_status, executed_at = now(), result = res where id = p_proposal;
    perform planning.audit(p_tenant, p_proposal, p.agent, v_status, res);
  exception when others then
    res := jsonb_build_object('error', SQLERRM);
    update planning.agent_proposals set status = 'failed', executed_at = now(), result = res where id = p_proposal;
    perform planning.audit(p_tenant, p_proposal, p.agent, 'failed', res);
  end;
  return json_build_object('status', (select status from planning.agent_proposals where id = p_proposal), 'result', res);
end $$;
revoke all on function planning.decide_agent(uuid, uuid, boolean, text, text[]) from public, anon;
grant execute on function planning.decide_agent(uuid, uuid, boolean, text, text[]) to authenticated;

notify pgrst, 'reload schema';
