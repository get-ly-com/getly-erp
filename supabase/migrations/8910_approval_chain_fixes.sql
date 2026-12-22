-- 8910 Approval chain fixes (follows 8390).
--
-- 1. The person who asked is told when their request is approved, turned down, or cancelled by someone else.
-- 2. "Approvals" becomes a notification type, so people can turn on email and phone alerts for it in Setup.
--    Before, 8390 wrote alerts under a type the settings did not list, so email could never be switched on.
-- 3. Requests waiting on a chain step show in core.approvals_inbox (Today, chat and the phone home).
-- 4. Security: when a chain was shortened under a waiting request, anyone in the company could approve it. Now only
--    an owner can (or the escalation role once it is overdue).
--
-- Undo: supabase/rollback/8910_approval_chain_fixes_down.sql

-- ---------- 2. Notification type ----------
create or replace function core.notification_categories()
returns table(key text, label text, hint text, locked boolean, sort integer)
language sql immutable set search_path to '' as $$
  VALUES
    ('questions', 'Questions for you', 'When someone asks you why a number moved, and the answers to your questions. Email is on unless you turn it off', false, -1),
    ('strategy', 'Benchmarks and strategy', 'At most one note a night when a measure crosses its rule-of-thumb line, falls to the bottom quarter of similar companies, or a new strategy warning appears. Email is on unless you turn it off', false, 0),
    ('approvals', 'Approval chains', 'Requests on an approval chain that wait for your decision, and the answer to requests you made', false, 1),
    ('sales', 'Sales and customers', 'Deals, quotes, leads, customer health and partners', false, 2),
    ('finance', 'Money', 'Invoices, bills, payments, spend and travel', false, 3),
    ('people', 'People and HR', 'Leave, overtime, loans, rota, reviews and contractors', false, 4),
    ('operations', 'Stock and operations', 'Stock, orders, the shop, field jobs and devices', false, 5),
    ('projects', 'Projects and calendar', 'Projects, tasks, time and bookings', false, 6),
    ('documents', 'Documents and contracts', 'Contracts, signatures and shared files', false, 7),
    ('governance', 'Governance and risk', 'Policies, risks, incidents and speak-up cases', false, 8),
    ('messages', 'Messages and social', 'Chat, the team inbox, discussions and social posts', false, 9),
    ('marketing', 'Marketing', 'Campaigns, events and journeys', false, 10),
    ('system', 'Assistant and connections', 'Suggestions from the assistant, connected apps and reports', false, 11),
    ('security', 'Security and access', 'Access changes and account alerts. These always show in the app', true, 12),
    ('general', 'Everything else', 'Alerts that don''t belong to one area', false, 13)
$$;

-- ---------- 1. Tell the person who asked ----------
-- Skipped when they did it themselves or have left the company. Best effort, like core.ac8390_notify.
create or replace function core.ac8390_notify_asker(p_request uuid, p_outcome text, p_note text default null)
returns void language plpgsql security definer set search_path to '' as $$
declare r core.ac8390_requests; v_chain text;
begin
  select * into r from core.ac8390_requests where id = p_request;
  if r.id is null or r.requested_by is not distinct from auth.uid() then return; end if;
  select c.name into v_chain from core.ac8390_chains c where c.id = r.chain_id;
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  select r.tenant_id, m.user_id,
         left(case p_outcome when 'approved' then 'Approved: ' when 'rejected' then 'Turned down: ' else 'Cancelled: ' end || r.title, 200),
         left(v_chain || ', ' || case p_outcome when 'approved' then 'approved' when 'rejected' then 'turned down' else 'cancelled' end
           || ' by ' || coalesce(discuss.display_name(r.tenant_id, auth.uid()), 'someone') || '.'
           || coalesce(' Note: ' || nullif(trim(p_note), ''), ''), 500),
         '/dashboard/integrations/approval-chains', 'ac8390done:' || r.id, 'approvals'
    from public.tenant_members m where m.tenant_id = r.tenant_id and m.user_id = r.requested_by
  on conflict do nothing;
exception when others then
  raise warning 'Approval chain: the person who asked was not told: %', sqlerrm; -- a notice must never block a decision
end $$;
revoke all on function core.ac8390_notify_asker(uuid, text, text) from public, anon, authenticated;

create or replace function core.ac8390_decide(p_tenant uuid, p_request uuid, p_approve boolean, p_note text default null)
returns text language plpgsql security definer set search_path to '' as $$
declare v_role text := core.ac8390_role(p_tenant); r core.ac8390_requests; c core.ac8390_chains; v_step_role text; v_total int;
begin
  select * into r from core.ac8390_requests where id = p_request and tenant_id = p_tenant for update;
  if r.id is null or r.status <> 'waiting' then raise exception 'This request is not waiting for a decision'; end if;
  if r.requested_by = auth.uid() then raise exception 'You cannot decide your own request' using errcode = '42501'; end if;
  select * into c from core.ac8390_chains where id = r.chain_id;
  v_step_role := c.steps -> (r.step - 1) ->> 'role';
  v_total := jsonb_array_length(c.steps);
  -- coalesce: the step may be gone if the chain was shortened, and a null here must mean no
  if not coalesce(v_role = 'owner' or v_role = v_step_role or (r.escalated_at is not null and v_role = c.escalate_role), false) then
    raise exception 'This step waits on %', coalesce('a ' || v_step_role, 'an owner, because the step was removed from the chain') using errcode = '42501'; end if;
  insert into core.ac8390_log (tenant_id, request_id, step, action, by_user, note)
  values (p_tenant, r.id, r.step, case when p_approve then 'approved' else 'rejected' end, auth.uid(), nullif(left(trim(coalesce(p_note, '')), 500), ''));
  if not p_approve then
    update core.ac8390_requests set status = 'rejected', closed_at = now() where id = r.id;
    perform core.ac8390_notify_asker(r.id, 'rejected', p_note);
    return 'rejected';
  end if;
  if r.step >= v_total then
    update core.ac8390_requests set status = 'approved', closed_at = now() where id = r.id;
    perform core.ac8390_notify_asker(r.id, 'approved', p_note);
    return 'approved';
  end if;
  update core.ac8390_requests set step = r.step + 1, step_started_at = now(), escalated_at = null,
         due_at = now() + make_interval(hours => core.ac8390_sla(c.steps, r.step + 1)) where id = r.id;
  perform core.ac8390_notify(p_tenant, c.steps -> r.step ->> 'role', 'Approval needed: ' || r.title,
    'Step ' || (r.step + 1) || ' of ' || c.name || ' waits on you.', 'ac8390:' || r.id || ':' || (r.step + 1));
  return 'next step';
end $$;

create or replace function core.ac8390_cancel(p_tenant uuid, p_request uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare v_role text := core.ac8390_role(p_tenant); r core.ac8390_requests;
begin
  select * into r from core.ac8390_requests where id = p_request and tenant_id = p_tenant for update;
  if r.id is null or r.status <> 'waiting' then raise exception 'This request is not waiting'; end if;
  if r.requested_by <> auth.uid() and v_role not in ('owner', 'admin') then raise exception 'Only the person who asked, an owner or an admin can cancel' using errcode = '42501'; end if;
  update core.ac8390_requests set status = 'cancelled', closed_at = now() where id = r.id;
  insert into core.ac8390_log (tenant_id, request_id, step, action, by_user) values (p_tenant, r.id, r.step, 'cancelled', auth.uid());
  perform core.ac8390_notify_asker(r.id, 'cancelled');
end $$;

-- ---------- 3. Approvals inbox ----------
-- Patched in place, so later changes to the other kinds are kept. Same rule as core.ac8390_decide.
do $patch$
declare
  v_def text := pg_get_functiondef('core.approvals_inbox(uuid)'::regprocedure);
  v_anchor text;
  v_block constant text := $block$
  -- 8910 begin
  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'chain:' || r.id || ':' || r.step, 'kind', 'approval_chain',
      'title', 'Approve: ' || r.title,
      'detail', ch.name || ', step ' || r.step::text || ' of ' || jsonb_array_length(ch.steps)::text
        || coalesce(' · asked by ' || discuss.display_name(p_tenant, r.requested_by), '') || CASE WHEN r.due_at < now() THEN ' · overdue' ELSE '' END,
      'link', '/dashboard/integrations/approval-chains', 'since', r.step_started_at, 'amount', nullif(r.amount, 0))), '[]'::jsonb) INTO part
    FROM core.ac8390_requests r JOIN core.ac8390_chains ch ON ch.id = r.chain_id
    WHERE r.tenant_id = p_tenant AND r.status = 'waiting' AND r.requested_by IS DISTINCT FROM me
      AND (my_role = 'owner' OR my_role = ch.steps -> (r.step - 1) ->> 'role' OR (r.escalated_at IS NOT NULL AND my_role = ch.escalate_role));
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'approval chains'::text;
  END;
  -- 8910 end
$block$;
begin
  if position('8910 begin' in v_def) > 0 then return; end if;
  v_anchor := (regexp_match(v_def, '\r?\n  RETURN json_build_object\(\r?\n'))[1];
  if v_anchor is null then raise exception '8910: core.approvals_inbox has changed, patch it by hand'; end if;
  execute replace(v_def, v_anchor, v_block || v_anchor);
end $patch$;
