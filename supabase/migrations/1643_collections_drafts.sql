-- 1643: Collections agent drafts one ready-to-send reminder per overdue customer.
-- The collections agent (planning.run_agent 'collections') already proposes one reminder per overdue invoice.
-- This adds, on top of that proposal, one draft per customer: all their overdue invoices from the proposal,
-- days overdue, amounts and the total in the company's base currency, and a tone step:
--   friendly / firm / final = the later of (a) the company's follow-up level reached by the oldest invoice
--   (first level = friendly, last level = final, any other = firm) and (b) reminders already sent for the
--   customer's open invoices (0 = friendly, 1 = firm, 2 or more = final).
-- Wording comes from the company's own reminder wording: its follow-up levels (accounting.followup_levels,
-- or the built-in defaults), or its saved Templates (accounting/email reminder_2 / reminder_final) when it
-- has no follow-up levels, the same order accounting.reminder_text uses. Rules only, no AI.
-- Customers with no valid email, or reminded in the last 4 days, are listed as flagged and not drafted.
--
-- Sending: planning.collections_send is the person's approval. It requires an owner/admin (same check as
-- decide_agent), a signed-in person, and refuses to run inside an agent run (rule from 1640: an agent never
-- approves). It queues each reminder on the existing path (accounting.reminder_log, sent by the existing
-- reminder sender), logs a follow-up per customer, and closes the proposal as done.
--
-- Additive: one new table, three new functions. Nothing existing is replaced.
-- Undo: supabase/rollback/1643_collections_drafts_down.sql

create table if not exists planning.collections_draft_log (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  proposal_id uuid not null references planning.agent_proposals(id) on delete cascade,
  customer_id uuid references accounting.customers(id) on delete set null,
  tone text not null check (tone in ('friendly', 'firm', 'final')),
  to_address text,
  subject text not null check (length(subject) <= 200),
  body text not null check (length(body) <= 10000),
  edited boolean not null default false,
  queued boolean not null default false,
  invoice_ids uuid[] not null default '{}',
  base_total numeric not null default 0,
  sent_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists idx_collections_draft_log_tenant on planning.collections_draft_log (tenant_id, created_at desc);
alter table planning.collections_draft_log enable row level security;
revoke all on planning.collections_draft_log from public, anon, authenticated;

-- Internal: build the drafts for one collections proposal. Callers check access first.
create or replace function planning.coll_build_drafts(p_tenant uuid, p_proposal uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_base text := accounting.base_currency(p_tenant);
  v_company text := (select name from public.tenants where id = p_tenant);
  v_custom boolean := exists (select 1 from accounting.followup_levels where tenant_id = p_tenant);
  v_n int;
  v_lv jsonb;
  v_out jsonb := '[]'::jsonb;
  c record;
  v_k int; v_days_tone int; v_prior_tone int; v_tone int;
  v_lvl record; v_tpl jsonb; v_lines text; v_subject text; v_body text; v_numbers text;
  v_total_txt text;
begin
  select coalesce(jsonb_agg(jsonb_build_object('rn', q.rn, 'days_overdue', q.days_overdue, 'name', q.name, 'message', q.message) order by q.rn), '[]'::jsonb)
    into v_lv from (
      select row_number() over (order by x.days_overdue) as rn, x.days_overdue, x.name, x.message from (
        select l.days_overdue, l.name, l.message from accounting.followup_levels l where l.tenant_id = p_tenant
        union all
        select d.days_overdue, d.name, d.message from accounting.default_followup_levels() d where not v_custom
      ) x
    ) q;
  v_n := greatest(jsonb_array_length(v_lv), 1);

  for c in
    with ids as (
      select distinct (x->>'invoice_id')::uuid as id
      from planning.agent_proposals p, jsonb_array_elements(p.items) x
      where p.id = p_proposal and p.tenant_id = p_tenant and x->>'invoice_id' ~ '^[0-9a-f-]{36}$'
    ), inv as (
      select i.id, i.invoice_number, i.customer_id, coalesce(cu.name, i.customer_name) as customer,
        nullif(lower(btrim(coalesce(cu.email, i.customer_email, ''))), '') as email,
        i.amount - i.amount_paid - i.amount_credited as open, coalesce(nullif(i.currency, ''), v_base) as currency,
        round(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0), 2) as base_open,
        i.due_date, current_date - i.due_date as days
      from ids join accounting.invoices i on i.id = ids.id and i.tenant_id = p_tenant
      left join accounting.customers cu on cu.id = i.customer_id
      where i.status in ('sent', 'partial') and i.due_date < current_date
        and i.amount - i.amount_paid - i.amount_credited > 0 and i.customer_id is not null
    )
    select inv.customer_id, max(inv.customer) as customer, max(inv.email) as email,
      sum(inv.base_open) as base_total, max(inv.days) as oldest, count(*) as n_inv,
      (array_agg(inv.id order by inv.days desc, inv.invoice_number))[1] as oldest_invoice,
      array_agg(inv.id order by inv.days desc, inv.invoice_number) as invoice_ids,
      jsonb_agg(jsonb_build_object('invoice_id', inv.id, 'number', inv.invoice_number, 'due_date', inv.due_date,
        'days_overdue', inv.days, 'amount', inv.open, 'currency', inv.currency, 'base_amount', inv.base_open)
        order by inv.days desc, inv.invoice_number) as invoices,
      (select count(*) from accounting.reminder_log g
        where g.tenant_id = p_tenant and g.status <> 'failed'
          and g.invoice_id in (select i2.id from accounting.invoices i2 where i2.tenant_id = p_tenant and i2.customer_id = inv.customer_id
            and i2.status in ('sent', 'partial') and i2.amount - i2.amount_paid - i2.amount_credited > 0)) as prior,
      (select max(g.created_at) from accounting.reminder_log g
        where g.tenant_id = p_tenant and g.customer_id = inv.customer_id and g.status <> 'failed') as last_reminder
    from inv group by inv.customer_id
    order by sum(inv.base_open) desc
  loop
    -- Tone: days overdue against the company's levels, and reminders already sent
    select coalesce(max((l->>'rn')::int), 1) into v_k from jsonb_array_elements(v_lv) l where (l->>'days_overdue')::int <= c.oldest;
    v_days_tone := case when v_k <= 1 then 0 when v_k >= v_n then 2 else 1 end;
    v_prior_tone := least(c.prior, 2);
    v_tone := greatest(v_days_tone, v_prior_tone);
    select l->>'name' as name, l->>'message' as message into v_lvl from jsonb_array_elements(v_lv) l
      where (l->>'rn')::int = case v_tone when 0 then 1 when 1 then least(2, v_n) else v_n end;

    v_lines := (select string_agg((e->>'number') || ': ' || (e->>'currency') || ' ' || to_char((e->>'amount')::numeric, 'FM999,999,999,990.00')
                 || ', due ' || to_char((e->>'due_date')::date, 'FMDD Mon YYYY') || ' (' || (e->>'days_overdue') || ' days overdue)', E'\n')
                from jsonb_array_elements(c.invoices) e);
    v_numbers := (select string_agg(e->>'number', ', ') from jsonb_array_elements(c.invoices) e);
    v_total_txt := v_base || ' ' || to_char(c.base_total, 'FM999,999,999,990.00');

    v_tpl := null;
    if not v_custom then
      v_tpl := core.saved_template(p_tenant, 'accounting', 'email', case when v_tone = 2 then 'reminder_final' else 'reminder_2' end);
      if v_tpl is null and v_tone = 2 then v_tpl := core.saved_template(p_tenant, 'accounting', 'email', 'reminder_2'); end if;
      if btrim(coalesce(v_tpl->'body'->>'body', '')) = '' then v_tpl := null; end if;
    end if;

    v_subject := coalesce(v_lvl.name, 'Payment reminder') || ': '
      || case when c.n_inv = 1 then 'invoice ' || v_numbers else c.n_inv || ' overdue invoices' end || ' from ' || v_company;
    if v_tpl is not null then
      v_subject := left(core.tpl_render(coalesce(v_tpl->'body'->>'subject', v_subject), jsonb_build_object(
        'name', coalesce(nullif(btrim(c.customer), ''), 'there'), 'invoice_no', v_numbers, 'total', v_total_txt, 'amount', v_total_txt,
        'due_date', '', 'days_overdue', c.oldest::text, 'company', v_company, 'link', '')), 200);
      v_body := core.tpl_render(v_tpl->'body'->>'body', jsonb_build_object(
        'name', coalesce(nullif(btrim(c.customer), ''), 'there'), 'invoice_no', v_numbers, 'total', v_total_txt, 'amount', v_total_txt,
        'due_date', '', 'days_overdue', c.oldest::text, 'company', v_company, 'link', ''));
      if c.n_inv > 1 then v_body := v_body || E'\n\nInvoices:\n' || v_lines || E'\n\nTotal overdue: ' || v_total_txt; end if;
    else
      v_body := replace(replace(replace(replace(replace(replace(
        coalesce(v_lvl.message, E'Hello {customer},\n\nThe following invoices are past due:\n\n{invoices}\n\nTotal overdue: {total}\n\n{company}'),
        '{late_fees}', ''), '{customer}', coalesce(nullif(btrim(c.customer), ''), 'there')),
        '{invoices}', v_lines), '{total}', v_total_txt), '{days}', c.oldest::text), '{company}', v_company);
    end if;

    v_out := v_out || jsonb_build_object(
      'customer_id', c.customer_id, 'customer', c.customer, 'email', c.email,
      'invoices', c.invoices, 'invoice_count', c.n_inv, 'oldest_days', c.oldest, 'base_total', c.base_total, 'currency', v_base,
      'oldest_invoice', c.oldest_invoice, 'invoice_ids', to_jsonb(c.invoice_ids),
      'prior_reminders', c.prior, 'last_reminder', c.last_reminder,
      'tone', (array['friendly', 'firm', 'final'])[v_tone + 1],
      'tone_why', format('Oldest invoice %s days overdue (%s level), %s reminder%s already sent', c.oldest, coalesce(v_lvl.name, 'reminder'),
        c.prior, case when c.prior = 1 then '' else 's' end),
      'level', coalesce(v_lvl.name, 'Payment reminder'),
      'wording', case when v_tpl is not null then 'saved template' when v_custom then 'your follow-up levels' else 'built-in follow-up levels' end,
      'subject', left(v_subject, 200), 'body', left(v_body, 10000),
      'flag', case
        when c.email is null or not accounting.doc_email_valid(c.email) then 'No valid email address for this customer, so no reminder was drafted. Add one on the customer and run the agent again.'
        when c.last_reminder > now() - interval '4 days' then 'Reminded in the last 4 days, so no new reminder was drafted.'
      end);
  end loop;
  return v_out;
end $$;
revoke all on function planning.coll_build_drafts(uuid, uuid) from public, anon, authenticated;

-- Drafts for a collections proposal: ready to preview and edit
create or replace function planning.collections_drafts(p_tenant uuid, p_proposal uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare p planning.agent_proposals; d jsonb;
begin
  perform accounting.require_member(p_tenant);
  select * into p from planning.agent_proposals where id = p_proposal and tenant_id = p_tenant;
  if not found or p.agent <> 'collections' then raise exception 'Proposal not found'; end if;
  d := planning.coll_build_drafts(p_tenant, p_proposal);
  return jsonb_build_object(
    'proposal_id', p.id, 'status', p.status, 'currency', accounting.base_currency(p_tenant),
    'email_connected', accounting.email_connected() and not coalesce(demo.is_demo_tenant(p_tenant), false),
    'drafts', coalesce((select jsonb_agg(x) from jsonb_array_elements(d) x where x->>'flag' is null), '[]'::jsonb),
    'flagged', coalesce((select jsonb_agg(x - 'subject' - 'body') from jsonb_array_elements(d) x where x->>'flag' is not null), '[]'::jsonb),
    'base_total', coalesce((select sum((x->>'base_total')::numeric) from jsonb_array_elements(d) x where x->>'flag' is null), 0),
    'sent', coalesce((select jsonb_agg(jsonb_build_object('customer_id', l.customer_id, 'to', l.to_address, 'tone', l.tone,
        'queued', l.queued, 'edited', l.edited, 'at', l.created_at) order by l.created_at)
      from planning.collections_draft_log l where l.proposal_id = p.id and l.tenant_id = p_tenant), '[]'::jsonb));
end $$;

-- A person approves and sends. p_edits: {"<customer_id>": {"subject": "...", "body": "..."}}; p_skip: customers left out.
create or replace function planning.collections_send(p_tenant uuid, p_proposal uuid, p_edits jsonb, p_skip uuid[], p_note text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  p planning.agent_proposals;
  v_ctx text;
  d jsonb; x jsonb; e jsonb;
  v_subject text; v_body text; v_edited boolean; v_queued boolean;
  v_email boolean := accounting.email_connected() and not coalesce(demo.is_demo_tenant(p_tenant), false);
  n_sent int := 0; n_queued int := 0; n_flagged int := 0; n_skipped int := 0;
  v_skip_keys text[] := '{}';
  res jsonb;
begin
  perform accounting.require_manager(p_tenant);
  if auth.uid() is null then raise exception 'A signed-in person has to approve this'; end if;
  get diagnostics v_ctx = pg_context;
  if v_ctx ~ 'function planning\.run_agent\(' then
    raise exception 'An agent prepared this, so a person needs to approve it';
  end if;
  if p_edits is not null and jsonb_typeof(p_edits) <> 'object' then raise exception 'Edits must be an object keyed by customer'; end if;
  if length(coalesce(p_note, '')) > 1000 then raise exception 'Keep the note under 1000 characters'; end if;

  select * into p from planning.agent_proposals where id = p_proposal and tenant_id = p_tenant for update;
  if not found or p.agent <> 'collections' then raise exception 'Proposal not found'; end if;
  if p.status <> 'pending' then raise exception 'This proposal was already %', p.status; end if;
  if brain.agent_stopped(p_tenant, p.agent, p_proposal) then
    return jsonb_build_object('status', 'blocked', 'error', 'This agent is paused or set to off, so nothing it prepared can be carried out. Change its limits first.');
  end if;

  d := planning.coll_build_drafts(p_tenant, p_proposal);
  for x in select y from jsonb_array_elements(d) y loop
    if x->>'flag' is not null then n_flagged := n_flagged + 1; continue; end if;
    if (x->>'customer_id')::uuid = any(coalesce(p_skip, '{}')) then
      n_skipped := n_skipped + 1;
      v_skip_keys := v_skip_keys || array(select jsonb_array_elements_text(x->'invoice_ids'));
      continue;
    end if;
    e := coalesce(p_edits, '{}'::jsonb)->(x->>'customer_id');
    v_subject := btrim(coalesce(e->>'subject', x->>'subject'));
    v_body := btrim(coalesce(e->>'body', x->>'body'));
    if v_subject = '' or v_body = '' then raise exception 'The reminder to % needs a subject and a message', x->>'customer'; end if;
    if length(v_subject) > 200 then raise exception 'Keep the subject to % under 200 characters', x->>'customer'; end if;
    if length(v_body) > 10000 then raise exception 'Keep the message to % under 10,000 characters', x->>'customer'; end if;
    v_edited := v_subject <> (x->>'subject') or v_body <> (x->>'body');
    v_queued := false;

    if v_email then
      -- The existing reminder path: one row = one email, sent by the reminder sender
      insert into accounting.reminder_log (tenant_id, invoice_id, customer_id, step, step_label, to_address, subject, body)
        values (p_tenant, (x->>'oldest_invoice')::uuid, (x->>'customer_id')::uuid, 'after:' || least((x->>'oldest_days')::int, 9999),
          left(x->>'level', 80), x->>'email', v_subject, v_body)
        on conflict (invoice_id, step) do nothing;
      v_queued := found;
      if v_queued then n_queued := n_queued + 1; end if;
    end if;

    perform accounting.log_followup(p_tenant, (x->>'customer_id')::uuid, x->>'level',
      left(format('%s reminder for %s (%s) approved from the collections agent%s', initcap(x->>'tone'),
        (select string_agg(i->>'number', ', ') from jsonb_array_elements(x->'invoices') i),
        accounting.doc_money((x->>'base_total')::numeric, x->>'currency'),
        case when v_queued then ' and queued to ' || (x->>'email') else '' end), 2000), null);

    insert into planning.collections_draft_log (tenant_id, proposal_id, customer_id, tone, to_address, subject, body, edited, queued,
        invoice_ids, base_total, sent_by)
      values (p_tenant, p_proposal, (x->>'customer_id')::uuid, x->>'tone', x->>'email', v_subject, v_body, v_edited, v_queued,
        array(select jsonb_array_elements_text(x->'invoice_ids'))::uuid[], (x->>'base_total')::numeric, auth.uid());
    n_sent := n_sent + 1;
  end loop;

  if n_sent = 0 then raise exception 'Nothing to send: every customer was left out or flagged'; end if;

  res := jsonb_build_object('customers', n_sent, 'emails_queued', n_queued, 'flagged', n_flagged, 'left_out', n_skipped,
    'email_connected', v_email,
    'message', case when v_email then n_queued || ' reminder' || case when n_queued = 1 then '' else 's' end || ' queued to send and '
        || n_sent || ' follow-up' || case when n_sent = 1 then '' else 's' end || ' logged'
      else n_sent || ' follow-up' || case when n_sent = 1 then '' else 's' end || ' logged. Email isn''t connected, so nothing was emailed.' end);

  update planning.agent_proposals set status = 'done', decided_by = auth.uid(), decided_at = now(), executed_at = now(),
    decision_note = nullif(btrim(coalesce(p_note, '')), ''), skipped = v_skip_keys, result = res
    where id = p_proposal;
  perform planning.audit(p_tenant, p_proposal, p.agent, 'approved', jsonb_build_object('note', p_note, 'via', 'collections_send', 'result', res));
  return jsonb_build_object('status', 'done', 'result', res);
end $$;

revoke all on function planning.collections_drafts(uuid, uuid) from public, anon;
revoke all on function planning.collections_send(uuid, uuid, jsonb, uuid[], text) from public, anon;
grant execute on function planning.collections_drafts(uuid, uuid) to authenticated;
grant execute on function planning.collections_send(uuid, uuid, jsonb, uuid[], text) to authenticated;

notify pgrst, 'reload schema';
