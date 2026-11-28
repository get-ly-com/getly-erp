-- 1668: three Brain sales agents that prepare quotes, follow-ups and renewal quotes for a person to approve.
--
--   quote_expiry   sent quotes (not accepted, not invoiced) whose valid-until date is in the next 3 days and that
--                  have no revised quote yet. Prepares a revised quote: same lines, with the current price list
--                  price for stock items whose price has changed since (both prices are shown per line), and a new
--                  valid-until date (the original validity period, at least 7 days, from today), plus a short email
--                  to the contact. Approving calls crm.save_quote (a new quote, notes "Revised from Q-...") and,
--                  when the contact has an email address and has not unsubscribed, marks it sent and queues the
--                  email. Sensitivity normal (a manager approves).
--   renewal_quote  customer contracts (revenue.contracts, active, not auto-renewing) and subscriptions
--                  (billing.subscriptions, active, not auto-renewing) ending in the next 45 days with no renewal
--                  quote yet. Prepares a renewal quote with the current terms: the contract value for the renewal
--                  period, or the subscription's lines at their current unit price (price list price shown when it
--                  differs), plus an email. Approving calls crm.save_quote (stays a draft) and queues the email.
--                  Sensitivity owner (contracts and prices to customers: only a company owner approves).
--   stale_deal     open deals with no activity (to-dos, calls, emails, notes, sent CRM emails, stage changes) for 14
--                  days and no open to-do. Prepares a follow-up email from a rule template and a to-do for the
--                  deal owner. Approving adds the to-do and queues the email. Sensitivity normal.
--                  If the company has opted into AI (frontend aiFor), the UI may offer to polish the wording before
--                  approval; the database never calls AI and the rule template is always usable as it is.
--
-- Not built here: "sequence_enrol" (open deals whose contact is in no active sequence). The workforce sales_ops agent
-- (core.ai_agent_sales_ops) already proposes exactly this for the company's most-used active sequence and its approval
-- (core.ai_decide_output) calls crm.enroll_in_sequence, which skips unsubscribed contacts and contacts without email.
--
-- Emails: nothing is queued before approval. Approval queues one email per item through the messaging hub
-- (core.msg_queue, channel email, dedupe key agent:<proposal>:<item key>, the same path as 1656), never to an address
-- that is unsubscribed or bounced in marketing.consents (same rule as crm.sequence_suppressed). What was queued is added
-- to the proposal result and to planning.agent_audit ('queued').
--
-- Each agent is a row in planning.agent_registry (planning.run_agent calls planning.scan_<key>); planning.decide_agent
-- (1655) calls planning.approve_<key> after it has marked the proposal approved. Approve functions refuse proposals
-- that are not in that state. Needs 1655 and 1656. Rules only. Additive only.
-- Undo: supabase/rollback/1668_crm_agents_down.sql

-- shared: load a proposal for an approve_ function; only after decide_agent marked it approved
create or replace function planning.crm_proposal(p_tenant uuid, p_proposal uuid, p_agent text)
returns planning.agent_proposals
language plpgsql
stable
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  perform accounting.require_manager(p_tenant);
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status <> 'approved' then raise exception 'Approve this from the agent''s proposal first'; end if;
  return p;
end;
$function$;
revoke all on function planning.crm_proposal(uuid, uuid, text) from public, anon, authenticated;

-- shared: may this address get an email (valid shape, not unsubscribed or bounced)
create or replace function planning.crm_email_ok(p_tenant uuid, p_email text)
returns boolean
language sql
stable
set search_path to ''
as $function$
  select coalesce(btrim(p_email), '') ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
    and not exists (select 1 from marketing.consents mc where mc.tenant_id = p_tenant and mc.channel = 'email'
                      and lower(btrim(mc.address)) = lower(btrim(p_email)) and mc.status in ('unsubscribed', 'bounced'));
$function$;
revoke all on function planning.crm_email_ok(uuid, text) from public, anon, authenticated;

-- shared: queue one approved email (same path and dedupe as planning.agent_queue_drafts, 1656)
create or replace function planning.crm_queue_email(p_tenant uuid, p_proposal uuid, p_agent text, p_key text,
  p_to text, p_name text, p_subject text, p_body text)
returns jsonb
language plpgsql
set search_path to ''
as $function$
declare v_id uuid;
begin
  if not planning.crm_email_ok(p_tenant, p_to) then
    return jsonb_build_object('to', p_to, 'status', 'not_queued',
      'error', case when coalesce(btrim(p_to), '') = '' then 'No email address' else 'Unsubscribed, bounced or not a valid address' end);
  end if;
  v_id := core.msg_queue(p_tenant, null, 'agent.' || p_agent, 'email', p_to, p_name, p_subject, p_body, null, null, 0,
    'planning.agent_proposals', p_proposal::text, 'agent:' || p_proposal || ':' || p_key);
  if v_id is null then
    return jsonb_build_object('to', p_to, 'status', 'already_queued');
  end if;
  return jsonb_build_object('outbox_id', v_id, 'to', p_to, 'subject', p_subject,
    'status', (select o.status from core.msg_outbox o where o.id = v_id), 'error', (select o.error from core.msg_outbox o where o.id = v_id));
end;
$function$;
revoke all on function planning.crm_queue_email(uuid, uuid, text, text, text, text, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- quote_expiry
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.quote_expiry_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  r record;
  ln jsonb; v_lines jsonb; v_cmp jsonb; v_changed int;
  v_cur numeric; v_valid date; v_first text;
  v_items jsonb := '[]'::jsonb;
begin
  for r in
    select q.*, c.name as contact_name, nullif(btrim(c.email), '') as mail, co.name as company_name
    from crm.quotes q
    left join crm.contacts c on c.id = q.contact_id
    left join crm.companies co on co.id = q.company_id
    left join crm.deals d on d.id = q.deal_id
    where q.tenant_id = p_tenant and q.status = 'sent' and q.accepted_at is null and q.invoice_id is null
      and q.valid_until between current_date and current_date + 3
      and (d.id is null or d.closed_at is null)
      and jsonb_typeof(q.line_items) = 'array' and jsonb_array_length(q.line_items) > 0
      and not exists (select 1 from crm.quotes n where n.tenant_id = p_tenant and n.id <> q.id
                        and n.notes like 'Revised from ' || q.quote_number || '.%')
    order by q.valid_until, q.total desc
    limit 200
  loop
    v_lines := '[]'::jsonb; v_cmp := '[]'::jsonb; v_changed := 0;
    for ln in select x from jsonb_array_elements(r.line_items) x loop
      v_cur := null;
      if nullif(ln->>'item_id', '') is not null then
        select i.price into v_cur from inventory.items i where i.id = (ln->>'item_id')::uuid and i.tenant_id = p_tenant;
      end if;
      if v_cur is not null and v_cur >= 0 and v_cur <> (ln->>'unit_price')::numeric then
        v_changed := v_changed + 1;
      else
        v_cur := (ln->>'unit_price')::numeric;
      end if;
      v_lines := v_lines || jsonb_build_object('description', ln->>'description', 'quantity', (ln->>'quantity')::numeric,
        'unit_price', v_cur, 'discount', coalesce((ln->>'discount')::numeric, 0),
        'tax_rate_id', nullif(ln->>'tax_rate_id', ''), 'item_id', nullif(ln->>'item_id', ''));
      v_cmp := v_cmp || jsonb_build_object('description', ln->>'description', 'quantity', (ln->>'quantity')::numeric,
        'quoted_price', (ln->>'unit_price')::numeric, 'price_list_price', v_cur,
        'changed', v_cur <> (ln->>'unit_price')::numeric);
    end loop;
    v_valid := current_date + greatest(coalesce(r.valid_until - r.issue_date, 30), 7);
    v_first := nullif(split_part(coalesce(r.contact_name, ''), ' ', 1), '');

    v_items := v_items || jsonb_build_object(
      'key', 'quote:' || r.id || ':' || r.valid_until, 'quote_id', r.id, 'number', r.quote_number,
      'deal_id', r.deal_id, 'contact_id', r.contact_id, 'contact', r.contact_name, 'company_id', r.company_id,
      'company', r.company_name, 'email', r.mail, 'valid_until', r.valid_until, 'new_valid_until', v_valid,
      'due_days', r.due_days, 'old_total', r.total, 'lines', v_lines, 'price_check', v_cmp, 'prices_changed', v_changed,
      'title', 'Revise ' || r.quote_number || coalesce(' for ' || coalesce(r.company_name, r.contact_name), '')
        || ': runs out ' || to_char(r.valid_until, 'FMDD Mon'),
      'why', 'Sent on ' || to_char(r.issue_date, 'FMDD Mon') || ', not accepted, valid until ' || to_char(r.valid_until, 'FMDD Mon YYYY')
        || '. New date: ' || to_char(v_valid, 'FMDD Mon YYYY') || '. '
        || case when v_changed = 0 then 'Prices unchanged.'
                else v_changed || case when v_changed = 1 then ' line uses' else ' lines use' end || ' the current price list price (old and new shown).' end,
      'warning', case when r.mail is null then 'No email address on the contact, so the revised quote is saved as a draft and no email is sent'
                      when not planning.crm_email_ok(p_tenant, r.mail) then 'This contact has unsubscribed or bounced, so the revised quote is saved as a draft and no email is sent' end,
      'subject', 'Updated quote' || coalesce(' for ' || r.company_name, '') || ': valid until ' || to_char(v_valid, 'FMDD FMMonth YYYY'),
      'body', 'Hello' || coalesce(' ' || v_first, '') || ',' || chr(10) || chr(10)
        || 'Our quote ' || r.quote_number || ' runs out on ' || to_char(r.valid_until, 'FMDD FMMonth YYYY')
        || ', so we have prepared an updated quote that is valid until ' || to_char(v_valid, 'FMDD FMMonth YYYY') || '.'
        || case when v_changed > 0 then ' Some prices have changed since the original quote.' else ' The lines and prices are the same.' end
        || chr(10) || chr(10) || 'Just reply to this email if you would like to go ahead or have any questions.'
        || chr(10) || chr(10) || 'Thank you',
      'link', '/dashboard/crm/quote/' || r.id);
  end loop;
  return v_items;
end;
$function$;
revoke all on function planning.quote_expiry_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_quote_expiry(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
set search_path to ''
as $function$
declare n int;
begin
  items := planning.quote_expiry_candidates(p_tenant);
  n := jsonb_array_length(items);
  select coalesce(sum((x->>'old_total')::numeric), 0) into total from jsonb_array_elements(items) x;
  title := case when n = 0 then 'No quotes about to run out'
                when n = 1 then '1 quote runs out in the next 3 days'
                else n || ' quotes run out in the next 3 days' end;
  summary := 'Sent quotes that have not been accepted and run out within 3 days. Each has a revised quote with a new '
    || 'valid-until date (same lines; stock items use today''s price list price when it changed, old and new shown) and a '
    || 'short email. Approving saves the revised quote and queues the email; nothing is sent before you approve, and '
    || 'never to contacts who unsubscribed.';
  return next;
end;
$function$;
revoke all on function planning.scan_quote_expiry(uuid) from public, anon, authenticated;

create or replace function planning.approve_quote_expiry(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.crm_proposal(p_tenant, p_proposal, 'quote_expiry');
  it jsonb; q crm.quotes;
  v_new uuid; v_num text; m jsonb;
  v_made jsonb := '[]'::jsonb; v_left jsonb := '[]'::jsonb; v_queued jsonb := '[]'::jsonb;
  v_sent int;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select * into q from crm.quotes where id = (it->>'quote_id')::uuid and tenant_id = p_tenant;
    if not found or q.status <> 'sent' or q.accepted_at is not null or q.invoice_id is not null then
      v_left := v_left || jsonb_build_object('number', it->>'number', 'reason', 'no longer an open sent quote'); continue;
    end if;
    if exists (select 1 from crm.quotes n where n.tenant_id = p_tenant and n.id <> q.id and n.notes like 'Revised from ' || q.quote_number || '.%') then
      v_left := v_left || jsonb_build_object('number', it->>'number', 'reason', 'already revised'); continue;
    end if;
    v_new := crm.save_quote(p_tenant, null, q.deal_id, q.contact_id, q.company_id, current_date,
      (it->>'new_valid_until')::date, q.due_days, it->'lines',
      'Revised from ' || q.quote_number || '. ' || coalesce(q.notes, ''));
    select quote_number into v_num from crm.quotes where id = v_new;
    m := null;
    if planning.crm_email_ok(p_tenant, it->>'email') then
      m := planning.crm_queue_email(p_tenant, p_proposal, 'quote_expiry', it->>'key', it->>'email',
        coalesce(it->>'contact', it->>'company'), it->>'subject',
        replace(it->>'body', 'prepared an updated quote', 'prepared an updated quote, ' || v_num || ','));
      if m->>'status' = 'queued' then perform crm.set_quote_status(p_tenant, v_new, 'sent'); end if;
      v_queued := v_queued || m;
    end if;
    v_made := v_made || jsonb_build_object('from', q.quote_number, 'quote_id', v_new, 'number', v_num,
      'valid_until', it->>'new_valid_until', 'status', (select status from crm.quotes where id = v_new),
      'email', coalesce(m->>'status', 'no email (no address or unsubscribed)'));
  end loop;
  select count(*) into v_sent from jsonb_array_elements(v_queued) x where x->>'status' = 'queued';
  if v_sent > 0 or jsonb_array_length(v_queued) > 0 then
    perform planning.audit(p_tenant, p_proposal, 'quote_expiry', 'queued', jsonb_build_object('emails_queued', v_sent, 'queued', v_queued));
  end if;
  return jsonb_build_object('ok', true, 'agent', 'quote_expiry', 'quotes', v_made, 'left', v_left,
    'emails_queued', v_sent, 'queued', v_queued,
    'message', jsonb_array_length(v_made) || ' revised quote' || case when jsonb_array_length(v_made) = 1 then '' else 's' end || ' saved; '
      || v_sent || case when v_sent = 1 then ' email' else ' emails' end || ' queued to send from your messaging hub'
      || case when jsonb_array_length(v_left) > 0 then '; ' || jsonb_array_length(v_left) || ' changed since and left alone' else '' end || '.');
end;
$function$;
revoke all on function planning.approve_quote_expiry(uuid, uuid) from public, anon;
grant execute on function planning.approve_quote_expiry(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- renewal_quote
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.renewal_quote_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  r record; s record;
  v_contact uuid; v_company uuid; v_name text; v_mail text; v_months int;
  v_lines jsonb; v_cmp jsonb; v_list numeric; v_marker text;
  v_items jsonb := '[]'::jsonb;
begin
  -- customer contracts
  for r in
    select k.*, cu.email as cust_email, cu.name as cust_name
    from revenue.contracts k
    left join accounting.customers cu on cu.id = k.customer_id
    where k.tenant_id = p_tenant and k.status = 'active' and k.customer_id is not null and not coalesce(k.auto_renew, false)
      and k.end_date between current_date and current_date + 45 and coalesce(k.value, 0) > 0
    order by k.end_date limit 200
  loop
    v_marker := 'Renewal of contract ' || r.number || ',';
    continue when exists (select 1 from crm.quotes q where q.tenant_id = p_tenant and q.notes like v_marker || '%'
                            and q.created_at >= (r.end_date - 120));
    v_contact := null; v_company := null;
    if r.deal_id is not null then select d.contact_id, d.company_id into v_contact, v_company from crm.deals d where d.id = r.deal_id and d.tenant_id = p_tenant; end if;
    if v_company is null then select co.id into v_company from crm.companies co where co.tenant_id = p_tenant and co.customer_id = r.customer_id order by co.created_at limit 1; end if;
    if v_contact is null then
      select c.id into v_contact from crm.contacts c where c.tenant_id = p_tenant
        and (c.customer_id = r.customer_id or (v_company is not null and c.company_id = v_company))
        order by (nullif(btrim(c.email), '') is null), c.created_at limit 1;
    end if;
    select c.name, nullif(btrim(c.email), '') into v_name, v_mail from crm.contacts c where c.id = v_contact;
    v_mail := coalesce(v_mail, nullif(btrim(r.cust_email), ''));
    v_months := coalesce(nullif(r.renewal_months, 0), 12);
    v_lines := jsonb_build_array(jsonb_build_object('description',
      'Renewal: ' || r.title || ' (' || v_months || ' months from ' || to_char(r.end_date + 1, 'FMDD Mon YYYY') || ')',
      'quantity', 1, 'unit_price', r.value, 'discount', 0));
    v_items := v_items || planning.renewal_quote_item(p_tenant, 'contract', r.id, r.number, r.title, r.end_date,
      coalesce(r.counterparty, r.cust_name), v_contact, v_company, v_name, v_mail, v_lines,
      jsonb_build_array(jsonb_build_object('description', r.title, 'current_value', r.value, 'currency', r.currency)),
      v_marker || ' ' || r.title || ', ending ' || to_char(r.end_date, 'YYYY-MM-DD') || '.', r.deal_id,
      '/dashboard/docs/contracts/' || r.id);
  end loop;

  -- subscriptions
  for s in
    select b.*, cu.email as cust_email, cu.name as cust_name
    from billing.subscriptions b
    left join accounting.customers cu on cu.id = b.customer_id
    where b.tenant_id = p_tenant and b.status = 'active' and not coalesce(b.auto_renew, false)
      and b.end_date between current_date and current_date + 45
    order by b.end_date limit 200
  loop
    v_marker := 'Renewal of subscription ' || s.number || ',';
    continue when exists (select 1 from crm.quotes q where q.tenant_id = p_tenant and q.notes like v_marker || '%'
                            and q.created_at >= (s.end_date - 120));
    v_lines := '[]'::jsonb; v_cmp := '[]'::jsonb;
    for r in select l.quantity, l.unit_price, p.name, p.item_id, p.tax_rate_id, p.interval_unit, p.interval_count
             from billing.subscription_lines l join billing.plans p on p.id = l.plan_id
             where l.subscription_id = s.id and l.tenant_id = p_tenant and l.quantity > 0 loop
      v_list := (select i.price from inventory.items i where i.id = r.item_id and i.tenant_id = p_tenant);
      v_lines := v_lines || jsonb_build_object('description', r.name || ' (renewal from ' || to_char(s.end_date + 1, 'FMDD Mon YYYY') || ')',
        'quantity', r.quantity, 'unit_price', r.unit_price, 'discount', 0, 'tax_rate_id', r.tax_rate_id);
      v_cmp := v_cmp || jsonb_build_object('description', r.name, 'quantity', r.quantity, 'current_price', r.unit_price,
        'price_list_price', v_list, 'differs', v_list is not null and v_list <> r.unit_price);
    end loop;
    continue when jsonb_array_length(v_lines) = 0;
    select co.id into v_company from crm.companies co where co.tenant_id = p_tenant and co.customer_id = s.customer_id order by co.created_at limit 1;
    v_contact := null;
    select c.id, c.name, nullif(btrim(c.email), '') into v_contact, v_name, v_mail from crm.contacts c where c.tenant_id = p_tenant
      and (c.customer_id = s.customer_id or (v_company is not null and c.company_id = v_company))
      order by (nullif(btrim(c.email), '') is null), c.created_at limit 1;
    if v_contact is null then v_name := null; v_mail := null; end if;
    v_mail := coalesce(v_mail, nullif(btrim(s.cust_email), ''));
    v_items := v_items || planning.renewal_quote_item(p_tenant, 'subscription', s.id, s.number, 'Subscription ' || s.number,
      s.end_date, s.cust_name, v_contact, v_company, v_name, v_mail, v_lines, v_cmp,
      v_marker || ' ending ' || to_char(s.end_date, 'YYYY-MM-DD') || '.', null, '/dashboard/billing/subscriptions/' || s.id);
  end loop;
  return v_items;
end;
$function$;

-- one renewal_quote item (helper)
create or replace function planning.renewal_quote_item(p_tenant uuid, p_kind text, p_id uuid, p_number int, p_title text,
  p_end date, p_customer text, p_contact uuid, p_company uuid, p_contact_name text, p_email text, p_lines jsonb,
  p_prices jsonb, p_notes text, p_deal uuid, p_link text)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  select jsonb_build_object(
    'key', p_kind || ':' || p_id || ':' || p_end, 'kind', p_kind, 'source_id', p_id, 'number', p_number,
    'source_title', p_title, 'end_date', p_end, 'customer', p_customer, 'deal_id', p_deal,
    'contact_id', p_contact, 'company_id', p_company, 'contact', p_contact_name, 'email', p_email,
    'lines', p_lines, 'prices', p_prices, 'notes', p_notes,
    'total', (select coalesce(sum((l->>'quantity')::numeric * (l->>'unit_price')::numeric), 0) from jsonb_array_elements(p_lines) l),
    'title', 'Renewal quote for ' || p_title || coalesce(' (' || p_customer || ')', '') || ': ends ' || to_char(p_end, 'FMDD Mon'),
    'why', 'Ends ' || to_char(p_end, 'FMDD Mon YYYY') || ', does not renew automatically, and has no renewal quote yet. '
      || 'The quote uses the current terms.',
    'warning', case when p_contact is null and p_company is null then 'No CRM contact or company is linked to this customer, so no quote can be saved until one is added'
                    when p_email is null then 'No email address, so the quote is saved as a draft and no email is sent'
                    when not planning.crm_email_ok(p_tenant, p_email) then 'This contact has unsubscribed or bounced, so no email is sent' end,
    'subject', 'Renewing ' || p_title,
    'body', 'Hello' || coalesce(' ' || nullif(split_part(coalesce(p_contact_name, ''), ' ', 1), ''), '') || ',' || chr(10) || chr(10)
      || p_title || ' ends on ' || to_char(p_end, 'FMDD FMMonth YYYY') || '. We have prepared a renewal quote on the current terms '
      || 'so there is no gap.' || chr(10) || chr(10)
      || 'Reply to this email to go ahead, or let us know if you would like anything changed.' || chr(10) || chr(10) || 'Thank you',
    'link', p_link);
$function$;
revoke all on function planning.renewal_quote_item(uuid, text, uuid, int, text, date, text, uuid, uuid, text, text, jsonb, jsonb, text, uuid, text) from public, anon, authenticated;
revoke all on function planning.renewal_quote_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_renewal_quote(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
set search_path to ''
as $function$
declare n int;
begin
  items := planning.renewal_quote_candidates(p_tenant);
  n := jsonb_array_length(items);
  select coalesce(sum((x->>'total')::numeric), 0) into total from jsonb_array_elements(items) x;
  title := case when n = 0 then 'No contracts or subscriptions to quote a renewal for'
                when n = 1 then '1 renewal quote to prepare'
                else n || ' renewal quotes to prepare' end;
  summary := 'Customer contracts and subscriptions ending in the next 45 days that do not renew automatically and have no '
    || 'renewal quote yet. Each has a renewal quote on the current terms and an email. Only an owner can approve: '
    || 'approving saves the quotes as drafts and queues the emails; nothing is sent before that, and never to contacts '
    || 'who unsubscribed.';
  return next;
end;
$function$;
revoke all on function planning.scan_renewal_quote(uuid) from public, anon, authenticated;

create or replace function planning.approve_renewal_quote(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.crm_proposal(p_tenant, p_proposal, 'renewal_quote');
  it jsonb; v_new uuid; v_num text; m jsonb; v_marker text;
  v_made jsonb := '[]'::jsonb; v_left jsonb := '[]'::jsonb; v_queued jsonb := '[]'::jsonb;
  v_sent int;
begin
  if planning.agent_sensitivity('renewal_quote') = 'owner'
     and not exists (select 1 from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = auth.uid() and tm.role = 'owner') then
    raise exception 'Only an owner can approve what this agent prepared' using errcode = '42501';
  end if;
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    v_marker := split_part(it->>'notes', ',', 1) || ',';
    if it->>'contact_id' is null and it->>'company_id' is null then
      v_left := v_left || jsonb_build_object('title', it->>'source_title', 'reason', 'no CRM contact or company'); continue;
    end if;
    if exists (select 1 from crm.quotes q where q.tenant_id = p_tenant and q.notes like v_marker || '%'
                 and q.created_at >= ((it->>'end_date')::date - 120)) then
      v_left := v_left || jsonb_build_object('title', it->>'source_title', 'reason', 'already has a renewal quote'); continue;
    end if;
    if (it->>'kind' = 'contract' and not exists (select 1 from revenue.contracts k where k.id = (it->>'source_id')::uuid
          and k.tenant_id = p_tenant and k.status = 'active' and k.end_date = (it->>'end_date')::date))
       or (it->>'kind' = 'subscription' and not exists (select 1 from billing.subscriptions b where b.id = (it->>'source_id')::uuid
          and b.tenant_id = p_tenant and b.status = 'active' and b.end_date = (it->>'end_date')::date)) then
      v_left := v_left || jsonb_build_object('title', it->>'source_title', 'reason', 'changed since (ended, renewed or new end date)'); continue;
    end if;
    v_new := crm.save_quote(p_tenant, null, nullif(it->>'deal_id', '')::uuid, nullif(it->>'contact_id', '')::uuid,
      nullif(it->>'company_id', '')::uuid, current_date, (it->>'end_date')::date, null, it->'lines', it->>'notes');
    select quote_number into v_num from crm.quotes where id = v_new;
    m := null;
    if planning.crm_email_ok(p_tenant, it->>'email') then
      m := planning.crm_queue_email(p_tenant, p_proposal, 'renewal_quote', it->>'key', it->>'email',
        coalesce(it->>'contact', it->>'customer'), it->>'subject' || ' (quote ' || v_num || ')', it->>'body');
      v_queued := v_queued || m;
    end if;
    v_made := v_made || jsonb_build_object('title', it->>'source_title', 'quote_id', v_new, 'number', v_num,
      'email', coalesce(m->>'status', 'no email (no address or unsubscribed)'));
  end loop;
  select count(*) into v_sent from jsonb_array_elements(v_queued) x where x->>'status' = 'queued';
  if jsonb_array_length(v_queued) > 0 then
    perform planning.audit(p_tenant, p_proposal, 'renewal_quote', 'queued', jsonb_build_object('emails_queued', v_sent, 'queued', v_queued));
  end if;
  return jsonb_build_object('ok', true, 'agent', 'renewal_quote', 'quotes', v_made, 'left', v_left,
    'emails_queued', v_sent, 'queued', v_queued,
    'message', jsonb_array_length(v_made) || ' renewal quote' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || case when jsonb_array_length(v_made) = 1 then ' saved as a draft; ' else ' saved as drafts; ' end || v_sent || case when v_sent = 1 then ' email' else ' emails' end || ' queued to send from your messaging hub'
      || case when jsonb_array_length(v_left) > 0 then '; ' || jsonb_array_length(v_left) || ' left alone' else '' end || '.');
end;
$function$;
revoke all on function planning.approve_renewal_quote(uuid, uuid) from public, anon;
grant execute on function planning.approve_renewal_quote(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- stale_deal
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.stale_deal_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  r record; v_first text;
  v_items jsonb := '[]'::jsonb;
begin
  for r in
    with d as (
      select d.*, s.name as stage, c.name as contact_name, nullif(btrim(c.email), '') as mail, co.name as company_name,
        greatest(d.created_at::date, coalesce(d.stage_changed_at::date, d.created_at::date),
          coalesce((select max(coalesce(a.done_at, a.created_at))::date from crm.activities a
                     where a.tenant_id = p_tenant and a.deal_id = d.id), d.created_at::date),
          coalesce((select max(coalesce(e.sent_at, e.created_at))::date from crm.emails e
                     where e.tenant_id = p_tenant and e.deal_id = d.id), d.created_at::date)) as last_touch
      from crm.deals d
      join crm.stages s on s.id = d.stage_id and s.kind = 'open'
      left join crm.contacts c on c.id = d.contact_id
      left join crm.companies co on co.id = d.company_id
      where d.tenant_id = p_tenant and d.closed_at is null
        and not exists (select 1 from crm.activities a where a.tenant_id = p_tenant and a.deal_id = d.id and a.kind = 'task' and a.done_at is null)
    )
    select * from d where d.last_touch <= current_date - 14
    order by d.value desc nulls last, d.last_touch limit 200
  loop
    v_first := nullif(split_part(coalesce(r.contact_name, ''), ' ', 1), '');
    v_items := v_items || jsonb_build_object(
      'key', 'deal:' || r.id || ':' || r.last_touch, 'deal_id', r.id, 'deal', r.title, 'stage', r.stage, 'value', r.value,
      'contact_id', r.contact_id, 'contact', r.contact_name, 'company_id', r.company_id, 'company', r.company_name,
      'email', r.mail, 'owner_id', r.owner_id, 'last_touch', r.last_touch, 'idle_days', current_date - r.last_touch,
      'task', left('Follow up on ' || r.title, 200),
      'title', 'Follow up on ' || r.title || coalesce(' (' || coalesce(r.company_name, r.contact_name) || ')', ''),
      'why', 'In ' || r.stage || ', nothing logged for ' || (current_date - r.last_touch) || ' days (last ' || to_char(r.last_touch, 'FMDD Mon') || ') and no open to-do.',
      'warning', case when r.mail is null then 'No email address on the contact, so only the to-do is added'
                      when not planning.crm_email_ok(p_tenant, r.mail) then 'This contact has unsubscribed or bounced, so only the to-do is added' end,
      'subject', 'Following up' || coalesce(' on ' || r.title, ''),
      'body', 'Hello' || coalesce(' ' || v_first, '') || ',' || chr(10) || chr(10)
        || 'I wanted to follow up on ' || r.title || '. Is this still a priority for you, and is there anything you need from us '
        || 'to move it forward?' || chr(10) || chr(10)
        || 'Happy to set up a short call if that is easier.' || chr(10) || chr(10) || 'Thank you',
      'link', '/dashboard/crm/deal/' || r.id);
  end loop;
  return v_items;
end;
$function$;
revoke all on function planning.stale_deal_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_stale_deal(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
set search_path to ''
as $function$
declare n int;
begin
  items := planning.stale_deal_candidates(p_tenant);
  n := jsonb_array_length(items);
  select coalesce(sum((x->>'value')::numeric), 0) into total from jsonb_array_elements(items) x;
  title := case when n = 0 then 'No open deals gone quiet'
                when n = 1 then '1 open deal with nothing for 14 days'
                else n || ' open deals with nothing for 14 days' end;
  summary := 'Open deals with no to-do, call, email, note or stage change for 14 days and no open to-do. Each has a '
    || 'follow-up email and a to-do for the deal owner. Approving adds the to-dos and queues the emails; nothing is sent '
    || 'before you approve, and never to contacts who unsubscribed.';
  return next;
end;
$function$;
revoke all on function planning.scan_stale_deal(uuid) from public, anon, authenticated;

create or replace function planning.approve_stale_deal(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.crm_proposal(p_tenant, p_proposal, 'stale_deal');
  it jsonb; v_owner uuid; m jsonb;
  v_made jsonb := '[]'::jsonb; v_left jsonb := '[]'::jsonb; v_queued jsonb := '[]'::jsonb;
  v_sent int;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    if not exists (select 1 from crm.deals d join crm.stages s on s.id = d.stage_id and s.kind = 'open'
                    where d.id = (it->>'deal_id')::uuid and d.tenant_id = p_tenant and d.closed_at is null) then
      v_left := v_left || jsonb_build_object('deal', it->>'deal', 'reason', 'no longer open'); continue;
    end if;
    if exists (select 1 from crm.activities a where a.tenant_id = p_tenant and a.deal_id = (it->>'deal_id')::uuid
                 and (a.kind = 'task' and a.done_at is null or a.created_at::date > (it->>'last_touch')::date)) then
      v_left := v_left || jsonb_build_object('deal', it->>'deal', 'reason', 'someone has been in touch or planned a to-do since'); continue;
    end if;
    v_owner := coalesce(case when exists (select 1 from public.tenant_members tm where tm.tenant_id = p_tenant
                                            and tm.user_id = nullif(it->>'owner_id', '')::uuid)
                             then nullif(it->>'owner_id', '')::uuid end, auth.uid());
    insert into crm.activities (tenant_id, kind, subject, body, due_on, deal_id, contact_id, company_id, owner_id, created_by)
    values (p_tenant, 'task', it->>'task', coalesce(it->>'why', '') || chr(10) || 'From the stale_deal agent.',
      current_date + 1, (it->>'deal_id')::uuid, nullif(it->>'contact_id', '')::uuid, nullif(it->>'company_id', '')::uuid, v_owner, auth.uid());
    m := null;
    if planning.crm_email_ok(p_tenant, it->>'email') then
      m := planning.crm_queue_email(p_tenant, p_proposal, 'stale_deal', it->>'key', it->>'email',
        coalesce(it->>'contact', it->>'company'), it->>'subject', it->>'body');
      v_queued := v_queued || m;
    end if;
    v_made := v_made || jsonb_build_object('deal', it->>'deal', 'owner', v_owner, 'email', coalesce(m->>'status', 'no email (no address or unsubscribed)'));
  end loop;
  select count(*) into v_sent from jsonb_array_elements(v_queued) x where x->>'status' = 'queued';
  if jsonb_array_length(v_queued) > 0 then
    perform planning.audit(p_tenant, p_proposal, 'stale_deal', 'queued', jsonb_build_object('emails_queued', v_sent, 'queued', v_queued));
  end if;
  return jsonb_build_object('ok', true, 'agent', 'stale_deal', 'tasks', jsonb_array_length(v_made), 'made', v_made, 'left', v_left,
    'emails_queued', v_sent, 'queued', v_queued,
    'message', jsonb_array_length(v_made) || ' follow-up to-do' || case when jsonb_array_length(v_made) = 1 then '' else 's' end || ' added; '
      || v_sent || case when v_sent = 1 then ' email' else ' emails' end || ' queued to send from your messaging hub'
      || case when jsonb_array_length(v_left) > 0 then '; ' || jsonb_array_length(v_left) || ' changed since and left alone' else '' end || '.');
end;
$function$;
revoke all on function planning.approve_stale_deal(uuid, uuid) from public, anon;
grant execute on function planning.approve_stale_deal(uuid, uuid) to authenticated;

insert into planning.agent_registry (key, module, name, sensitivity) values
  ('quote_expiry', 'Sales', 'Expiring quotes', 'normal'),
  ('renewal_quote', 'Sales', 'Renewal quotes', 'owner'),
  ('stale_deal', 'Sales', 'Quiet deals', 'normal')
on conflict (key) do update set sensitivity = excluded.sensitivity;

notify pgrst, 'reload schema';
