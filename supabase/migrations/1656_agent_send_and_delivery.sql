-- 1656: approved agent drafts are queued to send, and pending proposals reach people.
--
-- e. Send on approval. Six agents draft emails that until now said "send the drafted emails from your mail":
--    chase (late supplier deliveries), renewals (end / renegotiate), quotes (follow-up on sent quotes),
--    ship (late shipment heads-up), winback (quiet customers), prepay (reminder before due).
--    (collections already queues its reminders through accounting.reminder_log.)
--    When one of these proposals is approved and finished, planning.decide_agent (1655) calls
--    planning.agent_queue_drafts, which queues each drafted email through the existing messaging hub
--    (core.msg_queue, channel 'email'; the hub's sender core.msg_tick hands it to marketing.sends, skips demo
--    companies). Only items that were not skipped, still hold after the approval (same checks the agent's
--    approval uses), and have an address, subject and body. One message per item, ever (dedupe key
--    agent:<proposal>:<item key>). Nothing is queued before approval. What was queued is added to the
--    proposal result (emails_queued, queued[]) and to planning.agent_audit ('queued').
-- f. Delivery.
--    - In-app notification when a proposal is created (trigger on planning.agent_proposals): to the agent's
--      named owner (brain.agent_profiles, 1639, when present and still a member), else the company's owners
--      and admins. One notification per person per day (dedupe key agents:pending:<date>); later proposals the
--      same day update its text instead of adding another.
--    - planning.agent_digest_daily (pg_cron 07:00 UTC, after the 06:15 agent run): refreshes that one daily
--      notification with the count waiting and how many will be replaced at the next run if nobody decides.
--    - Morning summary: planning.morning_build (kept as morning_build_v0) now adds expires_at and
--      expires_soon to each pending proposal, and expiring_count. The email shows "decide today" on those.
--    Expiry: proposals are replaced (status expired) when the agent runs again. Registry agents run daily at
--    06:15 UTC when they have no proposal from that day; auto agents run every day at 06:15 UTC.
--    planning.proposal_expires_at gives the next such run from now; null for agents that only run when someone runs them.
--
-- Undo: supabase/rollback/1656_agent_send_and_delivery_down.sql

set local lock_timeout = '10s';

-- When a pending proposal will be replaced by the agent's next scheduled run (null: not scheduled).
-- Based on the next 06:15 UTC run from now, so it is never in the past.
create or replace function planning.proposal_expires_at(p_tenant uuid, p_agent text, p_created timestamptz)
returns timestamptz language sql stable security definer set search_path to '' as $$
  with nx as (
    select case when (now() at time zone 'UTC')::time < time '06:15'
                then ((now() at time zone 'UTC')::date + time '06:15') at time zone 'UTC'
                else ((now() at time zone 'UTC')::date + 1 + time '06:15') at time zone 'UTC' end as run)
  select case
    when coalesce(demo.is_demo_tenant(p_tenant), false) then null
    when exists (select 1 from planning.agent_registry r where r.key = p_agent)
         and (planning.agent_setting(p_tenant, p_agent)).enabled
      -- the registry run skips an agent that already has a proposal from that day
      then case when (p_created at time zone 'UTC')::date = (nx.run at time zone 'UTC')::date then nx.run + interval '1 day' else nx.run end
    when p_agent in ('collections', 'purchasing', 'banking', 'triage', 'bills', 'stock') and (
         exists (select 1 from brain.agent_policies bp where bp.tenant_id = p_tenant and bp.agent = p_agent and bp.mode = 'auto' and not bp.paused)
      or exists (select 1 from planning.agent_settings st where st.tenant_id = p_tenant and st.agent = p_agent and st.enabled and st.auto_run))
      then nx.run
    else null end
  from nx;
$$;
revoke all on function planning.proposal_expires_at(uuid, text, timestamptz) from public, anon, authenticated;

-- e. Queue the drafted emails of an approved proposal (called by planning.decide_agent only)
create or replace function planning.agent_queue_drafts(p_tenant uuid, p_proposal uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  p planning.agent_proposals;
  it jsonb;
  v_skip text[];
  v_ok boolean;
  v_id uuid;
  v_queued jsonb := '[]'::jsonb;
  v_nodraft int := 0; v_changed int := 0;
  v_out jsonb;
begin
  select * into p from planning.agent_proposals where id = p_proposal and tenant_id = p_tenant;
  if not found or p.status <> 'done' or p.agent not in ('chase', 'renewals', 'quotes', 'ship', 'winback', 'prepay') then
    return null;
  end if;
  v_skip := coalesce(p.skipped, '{}');
  for it in select x from jsonb_array_elements(p.items) x where not (x->>'key' = any(v_skip)) loop
    v_ok := case p.agent
      when 'chase' then exists (select 1 from accounting.purchase_orders po where po.id = (it->>'po_id')::uuid
          and po.tenant_id = p_tenant and po.status = 'approved')
      when 'renewals' then coalesce(it->>'recommend', '') <> 'renew' and exists (select 1 from revenue.contracts k
          where k.id = (it->>'contract_id')::uuid and k.tenant_id = p_tenant and k.status = 'active' and k.end_date = (it->>'end_date')::date)
      when 'quotes' then it->>'status' = 'sent' and exists (select 1 from crm.quotes q where q.id = (it->>'quote_id')::uuid
          and q.tenant_id = p_tenant and q.status = 'sent' and q.invoice_id is null)
      when 'ship' then exists (select 1 from procure.pick_lists pl where pl.id = (it->>'pick_list_id')::uuid
          and pl.tenant_id = p_tenant and pl.status in ('open', 'picked', 'packed'))
      when 'winback' then not exists (select 1 from accounting.invoices i where i.tenant_id = p_tenant
          and i.customer_id = (it->>'customer_id')::uuid and i.status not in ('draft', 'void') and i.invoice_date > (it->>'last_order')::date)
      when 'prepay' then exists (select 1 from accounting.invoices i where i.id = (it->>'invoice_id')::uuid and i.tenant_id = p_tenant
          and i.status in ('sent', 'partial') and i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0)
      else false end;
    if not v_ok then v_changed := v_changed + 1; continue; end if;
    if coalesce(btrim(it->>'email'), '') = '' or coalesce(btrim(it->>'body'), '') = '' or coalesce(btrim(it->>'subject'), '') = '' then
      v_nodraft := v_nodraft + 1; continue;
    end if;
    v_id := core.msg_queue(p_tenant, null, 'agent.' || p.agent, 'email', it->>'email',
      coalesce(it->>'vendor', it->>'customer', it->>'counterparty', it->>'contact', it->>'company'),
      it->>'subject', it->>'body', null, null, 0, 'planning.agent_proposals', p_proposal::text,
      'agent:' || p_proposal || ':' || (it->>'key'));
    if v_id is not null then
      v_queued := v_queued || jsonb_build_array(jsonb_build_object('outbox_id', v_id, 'to', it->>'email', 'subject', it->>'subject',
        'status', (select o.status from core.msg_outbox o where o.id = v_id), 'error', (select o.error from core.msg_outbox o where o.id = v_id)));
    end if;
  end loop;

  v_out := jsonb_build_object('emails_queued', (select count(*) from jsonb_array_elements(v_queued) q where q->>'status' = 'queued'),
    'queued', v_queued, 'no_draft', v_nodraft, 'not_sent_changed', v_changed);
  update planning.agent_proposals set result = coalesce(result, '{}'::jsonb) || v_out
    || jsonb_build_object('message', case when (v_out->>'emails_queued')::int > 0 and v_nodraft = 0
            then regexp_replace(coalesce(result->>'message', ''), ' \(send the drafted [^)]*\)', '', 'g')
            else coalesce(result->>'message', '') end || ' '
         || (v_out->>'emails_queued') || case when (v_out->>'emails_queued')::int = 1 then ' email' else ' emails' end
         || ' queued to send from your messaging hub' || case when v_nodraft > 0 then '; ' || v_nodraft || ' had no address or draft' else '' end || '.')
    where id = p_proposal;
  perform planning.audit(p_tenant, p_proposal, p.agent, 'queued', v_out);
  return v_out;
end $$;
revoke all on function planning.agent_queue_drafts(uuid, uuid) from public, anon, authenticated;

-- f. Who hears about an agent's proposals
create or replace function planning.agent_recipients(p_tenant uuid, p_agent text)
returns setof uuid language plpgsql stable security definer set search_path to '' as $$
declare v_owner uuid;
begin
  if to_regclass('brain.agent_profiles') is not null then
    execute 'select pr.owner_user from brain.agent_profiles pr join public.tenant_members m on m.tenant_id = pr.tenant_id and m.user_id = pr.owner_user
             where pr.tenant_id = $1 and pr.agent = $2' into v_owner using p_tenant, p_agent;
  end if;
  if v_owner is not null then return next v_owner; return; end if;
  return query select m.user_id from public.tenant_members m where m.tenant_id = p_tenant and m.role in ('owner', 'admin');
end $$;
revoke all on function planning.agent_recipients(uuid, text) from public, anon, authenticated;

-- One in-app notification per person per day, kept up to date
create or replace function planning.agent_notify_user(p_tenant uuid, p_user uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare
  v_n int; v_soon int; v_body text;
begin
  select count(*), count(*) filter (where planning.proposal_expires_at(p_tenant, p.agent, p.created_at) <= now() + interval '1 day')
    into v_n, v_soon
  from planning.agent_proposals p
  where p.tenant_id = p_tenant and p.status = 'pending'
    and (p_user in (select planning.agent_recipients(p_tenant, p.agent)));
  if v_n = 0 then return; end if;
  v_body := v_n || case when v_n = 1 then ' agent proposal is' else ' agent proposals are' end || ' waiting for your yes or no.'
    || case when v_soon > 0 then ' ' || v_soon || case when v_soon = 1 then ' is' else ' are' end
       || ' may be replaced at the next agent run (06:15 UTC) if nobody decides.' else '' end;
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  values (p_tenant, p_user, 'Agents: ' || v_n || ' waiting for you', v_body, '/dashboard/brain/agents',
    'agents:pending:' || to_char((now() at time zone 'UTC')::date, 'YYYY-MM-DD'), 'agents')
  on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null
  do update set title = excluded.title, body = excluded.body;
end $$;
revoke all on function planning.agent_notify_user(uuid, uuid) from public, anon, authenticated;

create or replace function planning.agent_proposal_created()
returns trigger language plpgsql security definer set search_path to '' as $$
declare u uuid;
begin
  begin
    for u in select planning.agent_recipients(new.tenant_id, new.agent) loop
      perform planning.agent_notify_user(new.tenant_id, u);
    end loop;
  exception when others then
    raise warning 'Agent notification for % failed: %', new.id, sqlerrm;
  end;
  return null;
end $$;
revoke all on function planning.agent_proposal_created() from public, anon, authenticated;

create trigger agent_proposal_notify after insert on planning.agent_proposals
  for each row when (new.status = 'pending') execute function planning.agent_proposal_created();

-- Daily refresh (07:00 UTC, after the 06:15 agent run). Service only.
create or replace function planning.agent_digest_daily()
returns integer language plpgsql security definer set search_path to '' as $$
declare r record; n int := 0;
begin
  for r in select distinct p.tenant_id, u.user_id
           from planning.agent_proposals p
           cross join lateral planning.agent_recipients(p.tenant_id, p.agent) as u(user_id)
           where p.status = 'pending'
  loop
    begin
      perform planning.agent_notify_user(r.tenant_id, r.user_id);
      n := n + 1;
    exception when others then
      raise warning 'Agent digest for % failed: %', r.tenant_id, sqlerrm;
    end;
  end loop;
  return n;
end $$;
revoke all on function planning.agent_digest_daily() from public, anon, authenticated;

select cron.schedule('planning-agent-digest', '0 7 * * *', 'SELECT planning.agent_digest_daily()');

-- Morning summary: mark proposals that will be replaced before the next summary
alter function planning.morning_build(uuid) rename to morning_build_v0;
revoke all on function planning.morning_build_v0(uuid) from public, anon, authenticated;

create or replace function planning.morning_build(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  d jsonb := planning.morning_build_v0(p_tenant);
  v_props jsonb;
begin
  select coalesce(jsonb_agg(x || jsonb_build_object('expires_at', e, 'expires_soon', coalesce(e <= now() + interval '1 day', false))
           order by o), '[]'::jsonb)
    into v_props
  from jsonb_array_elements(coalesce(d->'proposals', '[]'::jsonb)) with ordinality t(x, o)
  left join planning.agent_proposals p on p.id = (x->>'id')::uuid and p.tenant_id = p_tenant
  cross join lateral (select planning.proposal_expires_at(p_tenant, p.agent, p.created_at) as e) z;
  return d || jsonb_build_object('proposals', v_props,
    'expiring_count', (select count(*) from jsonb_array_elements(v_props) y where (y->>'expires_soon')::boolean));
end $$;
revoke all on function planning.morning_build(uuid) from public, anon, authenticated;

notify pgrst, 'reload schema';
