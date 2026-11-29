-- 1677: four Brain agents for customer revenue messages (batch 6). Rules only, no AI.
--
--   campaign_draft    (Marketing, normal) Public holidays in the next 30 days from the home country's pack
--                     (core.tenant_countries is_home -> accounting.country_packs.pack->holidays), with no campaign
--                     already scheduled/sent around that date and no draft this agent made for it. Prepares an email
--                     campaign from the company's trade landing template (marketing.landing_templates, 464; trade from
--                     core.tenant_classification.primary_code, else core.tenant_industry.template). There is no trade
--                     seasonal calendar table, so only holidays are used. Only proposed when the company has
--                     consented contacts: in opt-in countries (EU/EEA, GB, CH, CA, AU, NZ, ZA, BR, JP, KR, SG) that
--                     means an email consent of 'subscribed'; elsewhere a contact email that is not unsubscribed or
--                     bounced. Approving calls marketing.save_campaign (a DRAFT). Scheduling and sending stay with a
--                     person; this agent never calls marketing.schedule_campaign. The campaign sender already skips
--                     unsubscribed and bounced addresses; in opt-in countries the proposal warns to narrow the
--                     audience to subscribed people before scheduling (the audience filters cannot express consent).
--   churn_save_offer  (Subscriptions, owner) Subscriptions set to cancel at period end, not ended, with no accepted
--                     save offer in the last 30 days. Drafts a retention email. The offer is the company's own best
--                     active discount save offer (billing.save_offers, matching the churn reason or for any reason);
--                     with none configured there is no discount, just a "talk to us" email. Approving queues the email
--                     through the messaging hub and adds a to-do to apply the offer IF the customer accepts. Never
--                     applies a discount or coupon.
--   abandoned_cart    (Shop, normal) commerce.abandoned_carts that are open, have an email and items, were last
--                     touched 1-48 hours ago, have no order, were never emailed, and whose email has a 'subscribed'
--                     email consent. Skips carts the shop's automatic reminder (commerce.growth_tick) will still send:
--                     only carts where that reminder is off, the shop is off, or its send time passed 2+ hours ago
--                     without an email. Approving queues one reminder email listing the cart items with the restore
--                     link and marks the cart emailed (so the automatic reminder never also sends). One per cart ever
--                     (dedupe key cart:<cart id>).
--   dunning_retry     (Subscriptions, owner) past_due subscriptions with an overdue unpaid subscription invoice.
--                     Proposes the next retry date on the existing dunning schedule (billing.dunning_list steps:
--                     due + dunning_days, +7, +21) and a payment-failed email with the invoice pay link. There is NO
--                     saved-card retry path for subscriptions (scheduler.saved_cards / queue_fee_charge only charge
--                     scheduler booking fees, 981/1040; billing.run_due_all only issues invoices, 1144), so approving
--                     queues the email and adds a to-do dated on the retry date. No gateway is called. If the
--                     automatic payment-failed email (billing.sub_email_on_event) went out in the last 3 days, the
--                     email is left out and only the to-do is added.
--
-- Emails are queued only on approval, through core.msg_queue (channel email), never to unsubscribed or bounced
-- addresses. Each agent is a planning.agent_registry row (planning.run_agent calls planning.scan_<key>);
-- planning.decide_agent (1655) calls planning.approve_<key> after marking the proposal approved. Needs 1655 and 1656.
-- Additive only. Undo: supabase/rollback/1677_revenue_comms_agents_down.sql

set local lock_timeout = '10s';

-- shared: load an approved proposal of this agent (decide_agent has already checked the role)
create or replace function planning.rev_proposal(p_tenant uuid, p_proposal uuid, p_agent text)
returns planning.agent_proposals
language plpgsql
stable
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
  v_role text;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  v_role := accounting.require_manager(p_tenant);
  if planning.agent_sensitivity(p_agent) = 'owner' and v_role <> 'owner' then
    raise exception 'Only an owner can approve what this agent prepared' using errcode = '42501';
  end if;
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status <> 'approved' then raise exception 'Approve this from the agent''s proposal first'; end if;
  return p;
end;
$function$;
revoke all on function planning.rev_proposal(uuid, uuid, text) from public, anon, authenticated;

-- shared: valid address that has not unsubscribed or bounced
create or replace function planning.rev_email_ok(p_tenant uuid, p_email text)
returns boolean
language sql
stable
set search_path to ''
as $function$
  select coalesce(btrim(p_email), '') ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
    and not exists (select 1 from marketing.consents mc where mc.tenant_id = p_tenant and mc.channel = 'email'
                      and lower(btrim(mc.address)) = lower(btrim(p_email)) and mc.status in ('unsubscribed', 'bounced'));
$function$;
revoke all on function planning.rev_email_ok(uuid, text) from public, anon, authenticated;

-- shared: explicit email consent ('subscribed')
create or replace function planning.rev_email_subscribed(p_tenant uuid, p_email text)
returns boolean
language sql
stable
set search_path to ''
as $function$
  select exists (select 1 from marketing.consents mc where mc.tenant_id = p_tenant and mc.channel = 'email'
                   and lower(btrim(mc.address)) = lower(btrim(p_email)) and mc.status = 'subscribed');
$function$;
revoke all on function planning.rev_email_subscribed(uuid, text) from public, anon, authenticated;

-- shared: countries where marketing email needs an explicit opt-in (used for wording and counting only)
create or replace function planning.rev_opt_in_country(p_country text)
returns boolean
language sql
immutable
set search_path to ''
as $function$
  select upper(coalesce(p_country, '')) = any (array['AT','BE','BG','HR','CY','CZ','DK','EE','FI','FR','DE','GR','HU','IE',
    'IT','LV','LT','LU','MT','NL','PL','PT','RO','SK','SI','ES','SE','IS','LI','NO','GB','CH','CA','AU','NZ','ZA','BR','JP','KR','SG']);
$function$;
revoke all on function planning.rev_opt_in_country(text) from public, anon, authenticated;

-- shared: queue one approved email (dedupe key given by the caller)
create or replace function planning.rev_queue_email(p_tenant uuid, p_proposal uuid, p_agent text, p_dedupe text,
  p_to text, p_name text, p_subject text, p_body text)
returns jsonb
language plpgsql
set search_path to ''
as $function$
declare v_id uuid;
begin
  if not planning.rev_email_ok(p_tenant, p_to) then
    return jsonb_build_object('to', p_to, 'status', 'not_queued',
      'error', case when coalesce(btrim(p_to), '') = '' then 'No email address' else 'Unsubscribed, bounced or not a valid address' end);
  end if;
  v_id := core.msg_queue(p_tenant, null, 'agent.' || p_agent, 'email', p_to, p_name, p_subject, p_body, null, null, 0,
    'planning.agent_proposals', p_proposal::text, p_dedupe);
  if v_id is null then
    return jsonb_build_object('to', p_to, 'status', 'already_queued');
  end if;
  return jsonb_build_object('outbox_id', v_id, 'to', p_to, 'subject', p_subject,
    'status', (select o.status from core.msg_outbox o where o.id = v_id), 'error', (select o.error from core.msg_outbox o where o.id = v_id));
end;
$function$;
revoke all on function planning.rev_queue_email(uuid, uuid, text, text, text, text, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- campaign_draft
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.campaign_draft_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_country text;
  v_optin boolean;
  v_trade text;
  v_tpl jsonb;
  v_hero jsonb;
  v_sub int; v_ok int; v_reach int;
  v_company text := coalesce(marketing.company_name(p_tenant), 'us');
  h record;
  v_name text; v_utm text; v_subject text; v_heading text; v_text text;
  v_items jsonb := '[]'::jsonb;
begin
  select tc.country into v_country from core.tenant_countries tc where tc.tenant_id = p_tenant and tc.is_home limit 1;
  if v_country is null then return v_items; end if;
  v_optin := planning.rev_opt_in_country(v_country);

  -- consented contacts
  select count(*) filter (where planning.rev_email_subscribed(p_tenant, e)), count(*) filter (where planning.rev_email_ok(p_tenant, e))
    into v_sub, v_ok
  from (select distinct lower(btrim(c.email)) e from crm.contacts c
        where c.tenant_id = p_tenant and coalesce(btrim(c.email), '') <> '') x;
  v_reach := case when v_optin then v_sub else v_ok end;
  if v_reach = 0 then return v_items; end if;

  -- trade template (464)
  select coalesce(cl.primary_code, ti.template) into v_trade
  from (select p_tenant as t) z
  left join core.tenant_classification cl on cl.tenant_id = z.t
  left join core.tenant_industry ti on ti.tenant_id = z.t;
  if v_trade is not null then
    select lt.templates->0 into v_tpl from marketing.landing_templates lt
    where lt.code = v_trade and jsonb_typeof(lt.templates) = 'array';
    select b into v_hero from jsonb_array_elements(coalesce(v_tpl->'blocks', '[]'::jsonb)) b where b->>'type' = 'hero' limit 1;
  end if;

  for h in
    with hol as (
      select (x->>'date')::date as d, btrim(regexp_replace(x->>'name', '\s*\([^)]*\)\s*$', '')) as nm
      from accounting.country_packs cp
      cross join lateral jsonb_array_elements(case when jsonb_typeof(cp.pack->'holidays') = 'array' then cp.pack->'holidays' else '[]'::jsonb end) x
      where cp.country = v_country and coalesce(x->>'date', '') ~ '^\d{4}-\d{2}-\d{2}$' and coalesce(btrim(x->>'name'), '') <> ''
    )
    select distinct on (hol.d) hol.d, hol.nm from hol
    where hol.d between current_date + 1 and current_date + 30
      and not exists (select 1 from hol h2 where h2.d = hol.d - 1)   -- second day of a multi-day holiday
    order by hol.d, hol.nm
  loop
    v_utm := marketing.utm_key('hol-' || to_char(h.d, 'YYYY-MM-DD') || '-' || h.nm);
    continue when exists (
      select 1 from marketing.campaigns c where c.tenant_id = p_tenant and (
           c.utm_campaign = v_utm
        or (c.status in ('scheduled', 'sending', 'sent') and coalesce(c.scheduled_at, c.started_at, c.sent_at)::date between h.d - 21 and h.d)
        or (c.status <> 'cancelled' and c.created_at > now() - interval '90 days' and c.name ilike '%' || h.nm || '%')));

    v_name := left(h.nm || ' ' || to_char(h.d, 'YYYY') || ' campaign', 150);
    v_heading := coalesce(nullif(v_hero->>'heading', ''), 'A note from ' || v_company);
    v_subject := left(h.nm || ': ' || v_heading, 200);
    v_text := 'Hi {{first_name}},' || chr(10) || chr(10)
      || h.nm || ' is on ' || to_char(h.d, 'FMDay FMDD FMMonth') || '.'
      || coalesce(' ' || nullif(v_hero->>'text', ''), '')
      || chr(10) || chr(10) || 'Reply to this email if we can help'
      || coalesce(' (' || lower(nullif(v_hero->>'button', '')) || ')', '') || '.'
      || chr(10) || chr(10) || 'The ' || v_company || ' team';

    v_items := v_items || jsonb_build_object(
      'key', 'hol:' || to_char(h.d, 'YYYY-MM-DD'), 'holiday', h.nm, 'date', h.d, 'country', v_country,
      'opt_in_country', v_optin, 'consented', v_reach, 'subscribed', v_sub, 'not_suppressed', v_ok,
      'trade', v_trade, 'template', v_tpl->>'key',
      'campaign', jsonb_build_object('name', v_name, 'subject', v_subject,
        'preheader', left(h.nm || ', ' || to_char(h.d, 'FMDD FMMonth'), 200),
        'blocks', jsonb_build_array(jsonb_build_object('type', 'heading', 'text', v_heading),
                                    jsonb_build_object('type', 'text', 'text', left(v_text, 5000))),
        'audience', jsonb_build_object('source', 'contacts'), 'utm_campaign', v_utm),
      'title', 'Draft a campaign for ' || h.nm || ' (' || to_char(h.d, 'FMDD Mon') || ')',
      'why', h.nm || ' (' || v_country || ' public holiday) is on ' || to_char(h.d, 'FMDD Mon YYYY')
        || ' and no campaign is scheduled for it. ' || v_reach || case when v_reach = 1 then ' contact has' else ' contacts have' end
        || case when v_optin then ' said yes to email.' else ' an email that is not unsubscribed or bounced.' end
        || case when v_tpl is null then ' No trade template found, so a plain text is used.' else ' Text from your trade template.' end,
      'warning', case when v_optin then v_country || ' needs opt-in for marketing email: before scheduling, send only to people who said yes ('
        || v_sub || ' subscribed).' end,
      'link', '/dashboard/marketing/campaigns');
  end loop;
  return v_items;
end;
$function$;
revoke all on function planning.campaign_draft_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_campaign_draft(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
set search_path to ''
as $function$
declare n int;
begin
  items := planning.campaign_draft_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := 0;
  title := case when n = 0 then 'No holiday campaigns to draft'
                when n = 1 then '1 holiday in the next 30 days has no campaign'
                else n || ' holidays in the next 30 days have no campaign' end;
  summary := 'Public holidays in your home country in the next 30 days with no campaign scheduled. Each has a draft email '
    || 'from your trade template. Approving saves the campaign as a draft only; you choose the audience, schedule and send it. '
    || 'Unsubscribed and bounced addresses are never emailed.';
  return next;
end;
$function$;
revoke all on function planning.scan_campaign_draft(uuid) from public, anon, authenticated;

create or replace function planning.approve_campaign_draft(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.rev_proposal(p_tenant, p_proposal, 'campaign_draft');
  v_skip text[] := coalesce(p.skipped, '{}');
  it jsonb;
  v_id uuid;
  v_made jsonb := '[]'::jsonb;
  v_already int := 0;
begin
  for it in select x from jsonb_array_elements(p.items) x where not (x->>'key' = any(v_skip)) loop
    if exists (select 1 from marketing.campaigns c where c.tenant_id = p_tenant
               and c.utm_campaign = it->'campaign'->>'utm_campaign') then
      v_already := v_already + 1; continue;
    end if;
    v_id := marketing.save_campaign(p_tenant, null, it->'campaign');
    v_made := v_made || jsonb_build_array(jsonb_build_object('key', it->>'key', 'campaign_id', v_id,
      'name', it->'campaign'->>'name', 'status', (select c.status from marketing.campaigns c where c.id = v_id),
      'link', '/dashboard/marketing/campaign/' || v_id));
  end loop;
  return jsonb_build_object('campaigns', v_made, 'already_drafted', v_already,
    'message', jsonb_array_length(v_made) || case when jsonb_array_length(v_made) = 1 then ' campaign' else ' campaigns' end
      || ' saved as a draft. Nothing is scheduled or sent: open it, check the audience and schedule it yourself.'
      || case when v_already > 0 then ' ' || v_already || ' already had a draft.' else '' end);
end;
$function$;
revoke all on function planning.approve_campaign_draft(uuid, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- churn_save_offer
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.churn_save_offer_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  r record;
  o billing.save_offers;
  v_company text := coalesce(marketing.company_name(p_tenant), 'us');
  v_first text; v_end date; v_body text; v_mail text;
  v_items jsonb := '[]'::jsonb;
begin
  for r in
    select s.*, c.name as customer, nullif(btrim(c.email), '') as cmail
    from billing.subscriptions s
    left join accounting.customers c on c.id = s.customer_id
    where s.tenant_id = p_tenant and s.cancel_at_period_end and s.ended_at is null
      and s.status in ('trial', 'active', 'past_due')
      and coalesce(s.end_date, s.next_billing_date, current_date) >= current_date
      and not exists (select 1 from billing.save_offer_responses x where x.tenant_id = p_tenant and x.subscription_id = s.id
                        and x.outcome = 'accepted' and x.created_at > now() - interval '30 days')
    order by coalesce(s.next_billing_date, s.end_date), s.mrr desc nulls last
    limit 200
  loop
    o := null;
    select * into o from billing.save_offers so
    where so.tenant_id = p_tenant and so.is_active and so.offer_type = 'discount' and so.percent_off > 0
      and (coalesce(cardinality(so.reasons), 0) = 0 or r.churn_reason is null or r.churn_reason = any(so.reasons))
    order by so.percent_off desc, so.position nulls last limit 1;
    v_end := coalesce(r.next_billing_date, r.end_date);
    v_first := nullif(split_part(coalesce(r.customer, ''), ' ', 1), '');
    v_mail := r.cmail;
    v_body := 'Hello' || coalesce(' ' || v_first, '') || ',' || chr(10) || chr(10)
      || 'We saw that your subscription SUB-' || lpad(r.number::text, 4, '0') || ' is set to end'
      || coalesce(' on ' || to_char(v_end, 'FMDD FMMonth YYYY'), '') || '. We would be sorry to see you go.' || chr(10) || chr(10)
      || case when o.id is not null
           then 'If you would like to stay, we can take ' || trim(to_char(o.percent_off, 'FM990.##')) || '% off for '
             || o.discount_months || case when o.discount_months = 1 then ' month' else ' months' end
             || '. Just reply to this email and we will set it up for you.'
           else 'If something is not working for you, reply to this email or tell us a good time to talk. We would like to hear what we could do better.' end
      || chr(10) || chr(10) || 'The ' || v_company || ' team';
    v_items := v_items || jsonb_build_object(
      'key', 'churn:' || r.id || ':' || coalesce(v_end::text, 'open'), 'subscription_id', r.id,
      'number', 'SUB-' || lpad(r.number::text, 4, '0'), 'customer_id', r.customer_id, 'customer', r.customer,
      'email', v_mail, 'ends_on', v_end, 'mrr', r.mrr, 'currency', r.currency, 'churn_reason', r.churn_reason,
      'offer_id', o.id, 'offer_name', o.name, 'percent_off', o.percent_off, 'discount_months', o.discount_months,
      'subject', left('Before your ' || v_company || ' subscription ends', 200), 'body', v_body,
      'title', 'Try to keep ' || coalesce(r.customer, 'a customer') || ' (SUB-' || lpad(r.number::text, 4, '0') || ')',
      'why', 'Set to cancel' || coalesce(' on ' || to_char(v_end, 'FMDD Mon YYYY'), '')
        || coalesce('; reason: ' || replace(r.churn_reason, '_', ' '), '') || '. '
        || case when o.id is not null then 'Offer: your save offer "' || o.name || '" (' || trim(to_char(o.percent_off, 'FM990.##')) || '% for '
                  || o.discount_months || ' mo). Nothing is applied unless the customer says yes.'
                else 'No discount save offer is set up, so the email offers a talk, not a discount.' end,
      'warning', case when v_mail is null then 'No email address on the customer, so approving only adds a to-do'
                      when not planning.rev_email_ok(p_tenant, v_mail) then 'This customer has unsubscribed or bounced, so approving only adds a to-do' end,
      'amount', r.mrr, 'link', '/dashboard/subscriptions/' || r.id);
  end loop;
  return v_items;
end;
$function$;
revoke all on function planning.churn_save_offer_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_churn_save_offer(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
set search_path to ''
as $function$
declare n int;
begin
  items := planning.churn_save_offer_candidates(p_tenant);
  n := jsonb_array_length(items);
  select coalesce(sum((x->>'mrr')::numeric), 0) into total from jsonb_array_elements(items) x;
  title := case when n = 0 then 'No subscriptions set to cancel'
                when n = 1 then '1 subscription is set to cancel'
                else n || ' subscriptions are set to cancel' end;
  summary := 'Subscriptions set to cancel at the end of their period. Each has a short email: with your best active discount '
    || 'save offer, or a "talk to us" note when none is set up. Approving queues the email and adds a to-do to apply the offer '
    || 'only if the customer accepts. No discount is ever applied automatically. The total is the monthly revenue at risk.';
  return next;
end;
$function$;
revoke all on function planning.scan_churn_save_offer(uuid) from public, anon, authenticated;

create or replace function planning.approve_churn_save_offer(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.rev_proposal(p_tenant, p_proposal, 'churn_save_offer');
  v_skip text[] := coalesce(p.skipped, '{}');
  it jsonb;
  q jsonb;
  v_queued jsonb := '[]'::jsonb;
  v_tasks jsonb := '[]'::jsonb;
  v_changed int := 0;
  r jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not (x->>'key' = any(v_skip)) loop
    if not exists (select 1 from billing.subscriptions s where s.id = (it->>'subscription_id')::uuid and s.tenant_id = p_tenant
                   and s.cancel_at_period_end and s.ended_at is null) then
      v_changed := v_changed + 1; continue;
    end if;
    q := planning.rev_queue_email(p_tenant, p_proposal, 'churn_save_offer', 'agent:' || (it->>'key'),
      it->>'email', it->>'customer', it->>'subject', it->>'body');
    v_queued := v_queued || jsonb_build_array(q || jsonb_build_object('key', it->>'key'));
    v_tasks := v_tasks || jsonb_build_array(jsonb_build_object('key', it->>'key',
      'task', left(case when it->>'offer_id' is not null
                     then 'If ' || coalesce(it->>'customer', 'the customer') || ' accepts: apply ' || (it->>'percent_off') || '% for '
                       || (it->>'discount_months') || ' mo to ' || (it->>'number')
                     else 'Talk to ' || coalesce(it->>'customer', 'the customer') || ' about cancelling ' || (it->>'number') end, 200),
      'why', case when q->>'status' = 'queued' then 'Retention email queued to ' || (it->>'email') || '. '
                  else 'No email was sent (' || coalesce(q->>'error', q->>'status') || '). ' end
        || case when it->>'offer_id' is not null then 'Apply the save offer "' || (it->>'offer_name') || '" only if they say yes; nothing has been applied.'
                else 'No discount was offered.' end,
      'link', it->>'link', 'due_in_days', 3));
  end loop;
  r := planning.act_registry(p_tenant, v_tasks, '{}', 'churn_save_offer');
  perform planning.audit(p_tenant, p_proposal, 'churn_save_offer', 'queued', jsonb_build_object('queued', v_queued));
  return r || jsonb_build_object('queued', v_queued, 'not_sent_changed', v_changed, 'discounts_applied', 0,
    'emails_queued', (select count(*) from jsonb_array_elements(v_queued) x where x->>'status' = 'queued'),
    'message', (select count(*) from jsonb_array_elements(v_queued) x where x->>'status' = 'queued') || ' retention email(s) queued; '
      || (r->>'message') || ' No discount was applied.'
      || case when v_changed > 0 then ' ' || v_changed || ' no longer set to cancel, left out.' else '' end);
end;
$function$;
revoke all on function planning.approve_churn_save_offer(uuid, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- abandoned_cart
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.abandoned_cart_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  r record;
  v_lines text;
  v_url text;
  v_items jsonb := '[]'::jsonb;
begin
  for r in
    select c.*, s.slug, s.enabled as shop_on, coalesce(s.shop_name, marketing.company_name(c.tenant_id)) as shop,
      coalesce(g.abandoned_on, true) as auto_on, coalesce(g.abandoned_hours, 4) as auto_hours
    from commerce.abandoned_carts c
    left join commerce.settings s on s.tenant_id = c.tenant_id
    left join commerce.growth_settings g on g.tenant_id = c.tenant_id
    where c.tenant_id = p_tenant and c.status = 'open' and c.items > 0 and c.order_id is null
      and c.emailed_at is null and c.send_id is null
      and jsonb_typeof(c.lines) = 'array' and jsonb_array_length(c.lines) > 0
      and coalesce(btrim(c.email), '') <> ''
      and c.updated_at between now() - interval '48 hours' and now() - interval '1 hour'
    order by c.updated_at
    limit 200
  loop
    -- leave carts to the shop's automatic reminder while it can still send them
    continue when coalesce(r.shop_on, false) and r.auto_on and r.updated_at > now() - make_interval(hours => r.auto_hours + 2);
    continue when not planning.rev_email_ok(p_tenant, r.email) or not planning.rev_email_subscribed(p_tenant, r.email);
    continue when r.slug is null;
    select string_agg('- ' || coalesce(l->>'quantity', '1') || ' x ' || coalesce(l->>'name', l->>'sku', 'item'), chr(10) order by o)
      into v_lines from jsonb_array_elements(r.lines) with ordinality t(l, o);
    v_url := accounting.app_url() || '/shop/' || r.slug || '?cart=' || r.token;
    v_items := v_items || jsonb_build_object(
      'key', 'cart:' || r.id, 'cart_id', r.id, 'email', lower(btrim(r.email)), 'name', r.name,
      'items', r.items, 'total', r.total, 'currency', r.currency, 'lines', r.lines, 'last_seen', r.updated_at,
      'subject', left('You left something in your cart at ' || r.shop, 200),
      'body', 'Hi' || coalesce(' ' || nullif(split_part(coalesce(r.name, ''), ' ', 1), ''), '') || ',' || chr(10) || chr(10)
        || 'You were checking out at ' || r.shop || ' and left these in your cart:' || chr(10) || v_lines || chr(10) || chr(10)
        || 'Your cart is saved. Pick up where you left off: ' || v_url || chr(10) || chr(10)
        || 'If you had a problem at checkout, just reply to this email.',
      'title', 'Remind ' || coalesce(r.name, lower(btrim(r.email))) || ' about their cart (' || r.items || case when r.items = 1 then ' item' else ' items' end || ')',
      'why', 'Cart left ' || greatest(1, floor(extract(epoch from now() - r.updated_at) / 3600))::int || ' hours ago, not bought, email consent on file.'
        || case when not coalesce(r.shop_on, false) or not r.auto_on then ' The automatic cart reminder is off.'
                else ' The automatic cart reminder did not send it.' end,
      'amount', r.total, 'link', '/dashboard/shop/abandoned');
  end loop;
  return v_items;
end;
$function$;
revoke all on function planning.abandoned_cart_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_abandoned_cart(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
set search_path to ''
as $function$
declare n int;
begin
  items := planning.abandoned_cart_candidates(p_tenant);
  n := jsonb_array_length(items);
  select coalesce(sum((x->>'total')::numeric), 0) into total from jsonb_array_elements(items) x;
  title := case when n = 0 then 'No abandoned carts to remind'
                when n = 1 then '1 abandoned cart to remind'
                else n || ' abandoned carts to remind' end;
  summary := 'Shop carts left 1 to 48 hours ago with items, an email and email consent, not bought and never emailed (carts the '
    || 'automatic reminder will still handle are left to it). Approving queues one reminder per cart with its items and a link '
    || 'back to the cart. A cart is never reminded twice.';
  return next;
end;
$function$;
revoke all on function planning.scan_abandoned_cart(uuid) from public, anon, authenticated;

create or replace function planning.approve_abandoned_cart(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.rev_proposal(p_tenant, p_proposal, 'abandoned_cart');
  v_skip text[] := coalesce(p.skipped, '{}');
  it jsonb;
  q jsonb;
  c commerce.abandoned_carts;
  v_queued jsonb := '[]'::jsonb;
  v_changed int := 0;
  n int;
begin
  for it in select x from jsonb_array_elements(p.items) x where not (x->>'key' = any(v_skip)) loop
    select * into c from commerce.abandoned_carts where id = (it->>'cart_id')::uuid and tenant_id = p_tenant for update;
    if not found or c.status <> 'open' or c.order_id is not null or c.emailed_at is not null or c.send_id is not null
       or not planning.rev_email_subscribed(p_tenant, c.email) then
      v_changed := v_changed + 1; continue;
    end if;
    q := planning.rev_queue_email(p_tenant, p_proposal, 'abandoned_cart', 'cart:' || c.id, it->>'email', it->>'name', it->>'subject', it->>'body');
    if q->>'status' in ('queued', 'already_queued') then
      update commerce.abandoned_carts set status = 'emailed', emailed_at = now() where id = c.id;
    end if;
    v_queued := v_queued || jsonb_build_array(q || jsonb_build_object('key', it->>'key'));
  end loop;
  n := (select count(*) from jsonb_array_elements(v_queued) x where x->>'status' = 'queued');
  perform planning.audit(p_tenant, p_proposal, 'abandoned_cart', 'queued', jsonb_build_object('queued', v_queued));
  return jsonb_build_object('queued', v_queued, 'emails_queued', n, 'not_sent_changed', v_changed,
    'message', n || case when n = 1 then ' cart reminder' else ' cart reminders' end || ' queued to send from your messaging hub.'
      || case when v_changed > 0 then ' ' || v_changed || ' cart(s) were bought, emailed or lost consent since, left out.' else '' end);
end;
$function$;
revoke all on function planning.approve_abandoned_cart(uuid, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- dunning_retry
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.dunning_retry_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  r record;
  v_days int := coalesce((select bs.dunning_days from billing.settings bs where bs.tenant_id = p_tenant), 7);
  v_company text := coalesce(marketing.company_name(p_tenant), 'us');
  v_retry date; v_step text; v_auto timestamptz; v_mail text;
  v_items jsonb := '[]'::jsonb;
begin
  for r in
    select distinct on (s.id) s.id, s.number, s.mrr, s.currency, c.name as customer, nullif(btrim(c.email), '') as cmail,
      i.id as invoice_id, i.invoice_number, i.due_date,
      i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) as balance, pl.token
    from billing.subscriptions s
    join billing.subscription_invoices si on si.subscription_id = s.id
    join accounting.invoices i on i.id = si.invoice_id and i.tenant_id = p_tenant
    left join accounting.customers c on c.id = s.customer_id
    left join accounting.payment_links pl on pl.invoice_id = i.id
    where s.tenant_id = p_tenant and s.status = 'past_due' and i.status in ('sent', 'partial')
      and i.due_date < current_date and i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0
    order by s.id, i.due_date, i.created_at
  loop
    -- next step on the dunning schedule (billing.dunning_list: link at dunning_days, call at +7, pause at +21)
    select d, st into v_retry, v_step from (values
        (r.due_date + v_days, 'payment link'), (r.due_date + v_days + 7, 'call'), (r.due_date + v_days + 21, 'last try before pause')) x(d, st)
      where d >= current_date + 1 order by d limit 1;
    if v_retry is null then v_retry := current_date + 1; v_step := 'last try before pause'; end if;
    select max(g.created_at) into v_auto from billing.email_log g
      where g.subscription_id = r.id and g.kind = 'payment_failed' and g.status in ('queued', 'sent') and g.created_at > now() - interval '3 days';
    v_mail := r.cmail;
    v_items := v_items || jsonb_build_object(
      'key', 'dun:' || r.invoice_id || ':' || v_retry, 'subscription_id', r.id, 'number', 'SUB-' || lpad(r.number::text, 4, '0'),
      'customer', r.customer, 'email', v_mail, 'invoice_id', r.invoice_id, 'invoice_number', r.invoice_number,
      'due_date', r.due_date, 'balance', r.balance, 'currency', r.currency, 'days_overdue', current_date - r.due_date,
      'retry_on', v_retry, 'step', v_step, 'automatic_email_at', v_auto,
      'send_email', v_auto is null,
      'subject', left('Payment failed: invoice ' || coalesce(r.invoice_number, '') || ' for your ' || v_company || ' subscription', 200),
      'body', 'Hello' || coalesce(' ' || nullif(split_part(coalesce(r.customer, ''), ' ', 1), ''), '') || ',' || chr(10) || chr(10)
        || 'We could not collect payment for invoice ' || coalesce(r.invoice_number, '') || ' ('
        || marketing.notice_money(r.balance, r.currency) || ', due on ' || to_char(r.due_date, 'FMDD Mon YYYY') || ').'
        || ' We will try again on ' || to_char(v_retry, 'FMDD Mon YYYY') || '. You can pay now with the link below so your subscription keeps running.'
        || chr(10) || chr(10) || 'If anything has changed with your payment details, just reply to this email.'
        || chr(10) || chr(10) || 'The ' || v_company || ' team',
      'title', 'Payment retry for ' || coalesce(r.customer, 'a customer') || ' on ' || to_char(v_retry, 'FMDD Mon'),
      'why', 'SUB-' || lpad(r.number::text, 4, '0') || ': invoice ' || coalesce(r.invoice_number, '') || ' is ' || (current_date - r.due_date)
        || ' days overdue. Next step on your dunning schedule (' || v_days || ' days): ' || v_step || ' on ' || to_char(v_retry, 'FMDD Mon') || '.'
        || case when v_auto is not null then ' The automatic payment-failed email went out on ' || to_char(v_auto, 'FMDD Mon') || ', so no second email.' else '' end,
      'warning', case when v_mail is null then 'No email address on the customer, so approving only adds the retry to-do'
                      when not planning.rev_email_ok(p_tenant, v_mail) then 'This customer has unsubscribed or bounced, so approving only adds the retry to-do' end,
      'amount', r.balance, 'link', '/dashboard/subscriptions/' || r.id);
  end loop;
  return v_items;
end;
$function$;
revoke all on function planning.dunning_retry_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_dunning_retry(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
set search_path to ''
as $function$
declare n int;
begin
  items := planning.dunning_retry_candidates(p_tenant);
  n := jsonb_array_length(items);
  select coalesce(sum((x->>'balance')::numeric), 0) into total from jsonb_array_elements(items) x;
  title := case when n = 0 then 'No failed subscription payments'
                when n = 1 then '1 failed subscription payment to retry'
                else n || ' failed subscription payments to retry' end;
  summary := 'Past-due subscriptions with an unpaid invoice. Each has the next retry date on your dunning schedule and a '
    || 'payment-failed email with the pay link. Subscriptions have no saved-card retry, so approving queues the email and puts '
    || 'the retry on your to-do list for that date. No card is charged.';
  return next;
end;
$function$;
revoke all on function planning.scan_dunning_retry(uuid) from public, anon, authenticated;

create or replace function planning.approve_dunning_retry(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.rev_proposal(p_tenant, p_proposal, 'dunning_retry');
  v_skip text[] := coalesce(p.skipped, '{}');
  it jsonb;
  q jsonb;
  v_url text;
  v_queued jsonb := '[]'::jsonb;
  v_tasks jsonb := '[]'::jsonb;
  v_changed int := 0;
  r jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not (x->>'key' = any(v_skip)) loop
    if not exists (select 1 from accounting.invoices i where i.id = (it->>'invoice_id')::uuid and i.tenant_id = p_tenant
                   and i.status in ('sent', 'partial') and i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0) then
      v_changed := v_changed + 1; continue;
    end if;
    q := null;
    if coalesce((it->>'send_email')::boolean, true) then
      v_url := accounting.app_url() || '/pay/' || accounting.pay_token(p_tenant, (it->>'invoice_id')::uuid);
      q := planning.rev_queue_email(p_tenant, p_proposal, 'dunning_retry', 'agent:' || (it->>'key'), it->>'email', it->>'customer',
        it->>'subject', (it->>'body') || chr(10) || chr(10) || 'Pay now: ' || v_url);
      v_queued := v_queued || jsonb_build_array(q || jsonb_build_object('key', it->>'key'));
    end if;
    v_tasks := v_tasks || jsonb_build_array(jsonb_build_object('key', it->>'key',
      'task', left('Retry payment for ' || (it->>'number') || ' (' || coalesce(it->>'invoice_number', 'invoice') || ') on '
        || to_char((it->>'retry_on')::date, 'FMDD Mon'), 200),
      'why', 'Dunning step: ' || (it->>'step') || '. Collect the payment (pay link, card on file with the customer''s OK, or a call). '
        || case when q is null then 'No email sent by this agent.'
                when q->>'status' = 'queued' then 'Payment-failed email queued to ' || (it->>'email') || '.'
                else 'Email not sent (' || coalesce(q->>'error', q->>'status') || ').' end,
      'link', it->>'link', 'due_in_days', greatest(0, (it->>'retry_on')::date - current_date)));
  end loop;
  r := planning.act_registry(p_tenant, v_tasks, '{}', 'dunning_retry');
  perform planning.audit(p_tenant, p_proposal, 'dunning_retry', 'queued', jsonb_build_object('queued', v_queued));
  return r || jsonb_build_object('queued', v_queued, 'not_sent_changed', v_changed, 'charges', 0,
    'retry_path', 'none: subscriptions have no saved-card retry, so the retry is a dated to-do',
    'emails_queued', (select count(*) from jsonb_array_elements(v_queued) x where x->>'status' = 'queued'),
    'message', (select count(*) from jsonb_array_elements(v_queued) x where x->>'status' = 'queued') || ' payment-failed email(s) queued; '
      || (r->>'message') || ' No card was charged.'
      || case when v_changed > 0 then ' ' || v_changed || ' invoice(s) were paid since, left out.' else '' end);
end;
$function$;
revoke all on function planning.approve_dunning_retry(uuid, uuid) from public, anon, authenticated;

insert into planning.agent_registry (key, module, name, sensitivity) values
  ('campaign_draft', 'Marketing', 'Holiday campaigns', 'normal'),
  ('churn_save_offer', 'Subscriptions', 'Cancellation saves', 'owner'),
  ('abandoned_cart', 'Shop', 'Abandoned carts', 'normal'),
  ('dunning_retry', 'Subscriptions', 'Failed payments', 'owner')
on conflict (key) do update set sensitivity = excluded.sensitivity;

notify pgrst, 'reload schema';
