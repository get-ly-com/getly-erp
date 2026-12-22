-- Undo 8910: back to the 8390 functions, the earlier notification types and an inbox without approval chains.
do $patch$
declare v_def text := pg_get_functiondef('core.approvals_inbox(uuid)'::regprocedure);
begin
  if position('8910 begin' in v_def) > 0 then
    execute regexp_replace(v_def, '\r?\n  -- 8910 begin.*  -- 8910 end\r?\n', '');
  end if;
end $patch$;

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
  if not (v_role = 'owner' or v_role = v_step_role or (r.escalated_at is not null and v_role = c.escalate_role)) then
    raise exception 'This step waits on a %', v_step_role using errcode = '42501'; end if;
  insert into core.ac8390_log (tenant_id, request_id, step, action, by_user, note)
  values (p_tenant, r.id, r.step, case when p_approve then 'approved' else 'rejected' end, auth.uid(), nullif(left(trim(coalesce(p_note, '')), 500), ''));
  if not p_approve then
    update core.ac8390_requests set status = 'rejected', closed_at = now() where id = r.id;
    return 'rejected';
  end if;
  if r.step >= v_total then
    update core.ac8390_requests set status = 'approved', closed_at = now() where id = r.id;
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
end $$;

drop function if exists core.ac8390_notify_asker(uuid, text, text);

-- Alerts of a type the settings no longer list would stop the email job, so close them first.
update core.notification_outbox set done_at = now() where category = 'approvals' and done_at is null;
delete from core.notification_prefs where category = 'approvals';
delete from core.push_prefs where category = 'approvals';

create or replace function core.notification_categories()
returns table(key text, label text, hint text, locked boolean, sort integer)
language sql immutable set search_path = '' as $function$
  VALUES
    ('questions', 'Questions for you', 'When someone asks you why a number moved, and the answers to your questions. Email is on unless you turn it off', false, -1),
    ('strategy', 'Benchmarks and strategy', 'At most one note a night when a measure crosses its rule-of-thumb line, falls to the bottom quarter of similar companies, or a new strategy warning appears. Email is on unless you turn it off', false, 0),
    ('sales', 'Sales and customers', 'Deals, quotes, leads, customer health and partners', false, 1),
    ('finance', 'Money', 'Invoices, bills, payments, spend and travel', false, 2),
    ('people', 'People and HR', 'Leave, overtime, loans, rota, reviews and contractors', false, 3),
    ('operations', 'Stock and operations', 'Stock, orders, the shop, field jobs and devices', false, 4),
    ('projects', 'Projects and calendar', 'Projects, tasks, time and bookings', false, 5),
    ('documents', 'Documents and contracts', 'Contracts, signatures and shared files', false, 6),
    ('governance', 'Governance and risk', 'Policies, risks, incidents and speak-up cases', false, 7),
    ('messages', 'Messages and social', 'Chat, the team inbox, discussions and social posts', false, 8),
    ('marketing', 'Marketing', 'Campaigns, events and journeys', false, 9),
    ('system', 'Assistant and connections', 'Suggestions from the assistant, connected apps and reports', false, 10),
    ('security', 'Security and access', 'Access changes and account alerts. These always show in the app', true, 11),
    ('general', 'Everything else', 'Alerts that don''t belong to one area', false, 12)
$function$;
