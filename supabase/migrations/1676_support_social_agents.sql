-- 1676: three Brain agents for support and social. Rules only, no AI in the database.
--
--   ticket_reply_draft   Open tickets (new or in progress, not merged or paused) where the customer is waiting
--                        for a staff reply past the SLA: no staff reply yet and the first-response time has passed,
--                        or the customer wrote last and the resolution time has passed. Each item carries a reply
--                        drafted from the company's own saved replies (chat.canned_replies) and reply macros
--                        (chat.macros), picked by the words they share with the ticket subject, description, type
--                        and tags; when none match, a plain holding reply. A published help article whose title
--                        matches is named at the end of the reply. A matching SOP from the knowledge library
--                        (docs.kb_sops, 1632, when present) is shown to the approver only, never sent.
--                        Templates that still hold a blank after filling ([...] or {...}) are never used.
--                        Approving re-checks that the customer is still waiting, posts the reply on the ticket with
--                        the existing chat.ticket_message (kind reply, by the approver; sets the first response),
--                        and queues one email to the customer through the messaging hub (planning.crm_queue_email,
--                        1668: never to an unsubscribed or bounced address). Nothing is sent before approval.
--   social_reply_draft   Social inbox messages (social.inbox_items) open with no reply for more than 4 hours. Each item
--                        carries a reply drafted from the company's text snippets (social.snippets, kind text) by
--                        shared words, else a plain reply for the kind of message. There is no outbound path in the
--                        database: a network reply is only sent by the app route POST /api/social/reply, which calls
--                        social.reply_begin and sends in the same request with the server key. So approving does NOT
--                        post anything: it re-checks the message is still unanswered, assigns it to the approver
--                        when nobody has it, and adds a "post this reply" to-do with the ready text. The message is
--                        not marked replied (social.inbox_update reply_text would set replied_at, which would claim
--                        it was answered).
--   social_post_draft    The next free time in the weekly posting schedule (social.queue_slots, 1617; same rule as
--                        social.queue_next_slot: first schedule time from now with no post at that minute, 8 weeks).
--                        The post is drafted from the company's trade pitch (marketing.landing_templates for the trade
--                        in core.tenant_classification / core.tenant_industry): the hero, then one feature per post in
--                        turn; else the base weekly post ideas. Text for each active account except Instagram (needs an
--                        image), cut to the network's limit. Approving re-checks the time is still free, saves the post
--                        with social.save_post (draft) and submits it for approval (status needs_approval, with the same
--                        checks and notice as social.submit_post). social.submit_post itself is not called: for an owner
--                        or admin it approves and schedules at once, and the publish job would then post it. A person
--                        still approves it with social.decide_post. Wording can be polished with the opt-in AI helper
--                        (aiFor) in the post editor; nothing here calls AI.
--
-- Existing agents left unchanged: triage (sets priority, type, team), socialreply (registry, a to-do per message over
-- 24 hours), the support workforce agent (core.ai_agents). Needs 1655 (approve hook) and 1668 (crm_queue_email).
-- Additive only. Undo: supabase/rollback/1676_support_social_agents_down.sql

-- shared: load a proposal for an approve_ function; only after decide_agent marked it approved
create or replace function planning.sup_proposal(p_tenant uuid, p_proposal uuid, p_agent text)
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
revoke all on function planning.sup_proposal(uuid, uuid, text) from public, anon, authenticated;

-- shared: the words of a text (4+ letters, common words left out), for matching templates
create or replace function planning.sup_words(p text)
returns text[]
language sql
immutable
set search_path to ''
as $function$
  select coalesce(array_agg(distinct w), '{}') from regexp_split_to_table(lower(coalesce(p, '')), '[^a-z0-9]+') w
  where length(w) >= 4 and w not in ('this', 'that', 'with', 'from', 'have', 'your', 'about', 'there', 'their', 'would',
    'could', 'should', 'please', 'thanks', 'thank', 'hello', 'regards', 'what', 'when', 'where', 'which', 'will', 'just',
    'they', 'them', 'been', 'were', 'into', 'also', 'more', 'some', 'only', 'very', 'still', 'need', 'help', 'name',
    'company', 'customer', 'ticket');
$function$;
revoke all on function planning.sup_words(text) from public, anon, authenticated;

create or replace function planning.sup_score(p_words text[], p_text text)
returns integer
language sql
immutable
set search_path to ''
as $function$
  select count(*)::int from unnest(coalesce(p_words, '{}')) w where w = any (planning.sup_words(p_text));
$function$;
revoke all on function planning.sup_score(text[], text) from public, anon, authenticated;

-- shared: fill the usual blanks; a text that still has a blank is never used
create or replace function planning.sup_fill(p_body text, p_name text, p_company text, p_number text, p_subject text)
returns text
language sql
immutable
set search_path to ''
as $function$
  select regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(coalesce(p_body, ''),
    '\{\{?\s*(first_name|firstname)\s*\}?\}', coalesce(nullif(split_part(btrim(coalesce(p_name, '')), ' ', 1), ''), 'there'), 'gi'),
    '\{\{?\s*(customer_name|customer|name|contact)\s*\}?\}', coalesce(nullif(btrim(coalesce(p_name, '')), ''), 'there'), 'gi'),
    '(\{\{?\s*(company|company_name|business)\s*\}?\}|\[\s*your company\s*\])', coalesce(p_company, ''), 'gi'),
    '\{\{?\s*(ticket|ticket_number|number)\s*\}?\}', coalesce(p_number, ''), 'gi'),
    '\{\{?\s*subject\s*\}?\}', coalesce(p_subject, ''), 'gi'),
    '\{\{?\s*(agent|agent_name|signature)\s*\}?\}', coalesce(p_company, ''), 'gi');
$function$;
revoke all on function planning.sup_fill(text, text, text, text, text) from public, anon, authenticated;

create or replace function planning.sup_has_blank(p text)
returns boolean
language sql
immutable
set search_path to ''
as $function$
  select coalesce(p, '') ~ '(\{[^{}]{1,60}\}|\[[^\[\]]{2,80}\])';
$function$;
revoke all on function planning.sup_has_blank(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- ticket_reply_draft
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.ticket_reply_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  r record;
  v_items jsonb := '[]'::jsonb;
  v_company text := (select t.name from public.tenants t where t.id = p_tenant);
  v_words text[];
  v_tpl record;
  v_art text;
  v_sop text;
  v_body text;
  v_has_sop boolean := to_regclass('docs.kb_sops') is not null and to_regclass('docs.kb_pages') is not null;
begin
  for r in
    select t.id, t.number, t.subject, t.description, t.type, t.tags, t.priority, t.customer_name,
      nullif(btrim(coalesce(t.customer_email, '')), '') as email, t.first_response_due_at, t.due_at,
      t.first_responded_at, t.last_customer_at, coalesce(t.last_customer_at, t.created_at) as waiting_since,
      case when t.first_responded_at is null and t.first_response_due_at < now() then 'first'
           else 'followup' end as breach
    from chat.tickets t
    where t.tenant_id = p_tenant and t.status in ('new', 'in_progress') and t.merged_into is null and t.paused_at is null
      and not exists (select 1 from chat.ticket_notes n where n.ticket_id = t.id and n.kind = 'reply' and n.source = 'staff'
                        and n.created_at >= coalesce(t.last_customer_at, t.created_at))
      and ((t.first_responded_at is null and t.first_response_due_at < now())
        or (t.first_responded_at is not null and t.last_customer_at is not null
            and t.last_customer_at > coalesce(t.last_agent_at, '-infinity'::timestamptz) and t.due_at < now()))
    order by coalesce(t.first_response_due_at, t.due_at), t.number
    limit 200
  loop
    v_words := planning.sup_words(concat_ws(' ', r.subject, r.description, r.type, array_to_string(r.tags, ' ')));

    select z.src, z.label, z.body into v_tpl from (
      select 'saved reply' as src, c.shortcut as label,
        planning.sup_fill(c.body, r.customer_name, v_company, r.number::text, r.subject) as body,
        planning.sup_score(v_words, c.shortcut || ' ' || c.body) as score
      from chat.canned_replies c where c.tenant_id = p_tenant
      union all
      select 'macro', m.name, planning.sup_fill(m.body, r.customer_name, v_company, r.number::text, r.subject),
        planning.sup_score(v_words, m.name || ' ' || m.body)
      from chat.macros m where m.tenant_id = p_tenant and coalesce(m.reply_kind, 'reply') = 'reply' and coalesce(btrim(m.body), '') <> ''
    ) z
    where z.score > 0 and not planning.sup_has_blank(z.body) and btrim(z.body) <> ''
    order by z.score desc, z.src desc, z.label
    limit 1;

    select a.title into v_art from chat.help_articles a
    where a.tenant_id = p_tenant and a.status = 'published' and planning.sup_score(v_words, a.title) > 0
    order by planning.sup_score(v_words, a.title) desc, a.title limit 1;

    v_sop := null;
    if v_has_sop then
      execute $q$
        select pg.title from docs.kb_sops s join docs.kb_pages pg on pg.id = s.page_id
        where s.tenant_id = $1 and pg.deleted_at is null and planning.sup_score($2, pg.title || ' ' || s.category) > 0
        order by planning.sup_score($2, pg.title || ' ' || s.category) desc, pg.title limit 1 $q$
        into v_sop using p_tenant, v_words;
    end if;

    v_body := coalesce(v_tpl.body,
      'Hello ' || coalesce(nullif(split_part(btrim(coalesce(r.customer_name, '')), ' ', 1), ''), 'there') || ',' || chr(10) || chr(10)
      || 'Thank you for your message about "' || r.subject || '", and sorry for the wait. Your ticket number is #' || r.number
      || '. Someone from our team is looking into it now and will update you as soon as we can.' || chr(10) || chr(10)
      || coalesce(v_company, ''));
    if v_art is not null then
      v_body := v_body || chr(10) || chr(10) || 'This help article may answer your question: ' || v_art;
    end if;
    v_body := left(btrim(v_body), 8000);

    v_items := v_items || jsonb_build_object(
      'key', 'tkt:' || r.id || ':' || floor(extract(epoch from r.waiting_since))::bigint,
      'ticket_id', r.id, 'number', r.number, 'ticket_subject', r.subject, 'customer', r.customer_name, 'email', r.email,
      'priority', r.priority, 'waiting_since', r.waiting_since,
      'due', case when r.breach = 'first' then r.first_response_due_at else r.due_at end,
      'template_source', coalesce(v_tpl.src, 'holding reply'), 'template', v_tpl.label,
      'article', v_art, 'sop', v_sop,
      'subject', left('Re: [#' || r.number || '] ' || r.subject, 200),
      'body', v_body,
      'title', 'Reply to ticket #' || r.number || ': ' || r.subject,
      'why', case when r.breach = 'first' then 'No reply yet; first reply was due ' else 'The customer wrote last; it was due ' end
        || to_char(case when r.breach = 'first' then r.first_response_due_at else r.due_at end, 'FMDD Mon YYYY HH24:MI') || ' UTC.'
        || case when v_tpl.src is not null then ' Drafted from your ' || v_tpl.src || ' "' || v_tpl.label || '".'
                else ' No saved reply matched, so this is a holding reply.' end
        || case when v_sop is not null then ' Your SOP "' || v_sop || '" may apply (not sent).' else '' end,
      'warning', case when r.email is null then 'No customer email, so the reply is posted on the ticket only' end,
      'link', '/dashboard/chat/tickets?ticket=' || r.id);
  end loop;
  return v_items;
end;
$function$;
revoke all on function planning.ticket_reply_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_ticket_reply_draft(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.ticket_reply_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := 0;
  title := case when n = 0 then 'No tickets waiting past their SLA'
                when n = 1 then '1 ticket waiting past its SLA'
                else n || ' tickets waiting past their SLA' end;
  summary := 'Tickets where the customer is waiting for a reply past the SLA, each with a reply drafted from your saved '
    || 'replies and macros (a holding reply when none match). Approving posts each reply on its ticket and queues one '
    || 'email to the customer from your messaging hub, never to an address that unsubscribed. Nothing is sent before you approve.';
  return next;
end;
$function$;
revoke all on function planning.scan_ticket_reply_draft(uuid) from public, anon, authenticated;

create or replace function planning.approve_ticket_reply_draft(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.sup_proposal(p_tenant, p_proposal, 'ticket_reply_draft');
  c jsonb := planning.ticket_reply_candidates(p_tenant);
  it jsonb;
  m jsonb;
  v_done jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
  v_emails int := 0;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    if not exists (select 1 from jsonb_array_elements(c) y where y->>'key' = it->>'key') then
      v_skipped := v_skipped || jsonb_build_object('ticket', it->>'number', 'reason', 'already answered or no longer waiting'); continue;
    end if;
    perform chat.ticket_message(p_tenant, (it->>'ticket_id')::uuid, 'reply', it->>'body', null);
    m := null;
    if it->>'email' is not null then
      m := planning.crm_queue_email(p_tenant, p_proposal, 'ticket_reply_draft', it->>'key', it->>'email', it->>'customer',
        it->>'subject', it->>'body');
      if m->>'status' = 'queued' then v_emails := v_emails + 1; end if;
    end if;
    v_done := v_done || jsonb_build_object('ticket_id', it->>'ticket_id', 'ticket', it->>'number',
      'email', coalesce(m->>'status', 'no email address'), 'email_error', m->>'error');
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'ticket_reply_draft', 'replied', v_done, 'skipped', v_skipped,
    'emails_queued', v_emails,
    'message', jsonb_array_length(v_done) || case when jsonb_array_length(v_done) = 1 then ' reply' else ' replies' end
      || ' posted on tickets; ' || v_emails || case when v_emails = 1 then ' email' else ' emails' end
      || ' queued to customers from your messaging hub.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;
revoke all on function planning.approve_ticket_reply_draft(uuid, uuid) from public, anon;
grant execute on function planning.approve_ticket_reply_draft(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- social_reply_draft
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.social_reply_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  r record;
  v_items jsonb := '[]'::jsonb;
  v_company text := (select t.name from public.tenants t where t.id = p_tenant);
  v_tpl record;
  v_body text;
  v_task text;
begin
  for r in
    select i.id, i.kind, i.author_name, i.body, i.received_at, i.reply_error, i.external_id, i.assigned_to,
      a.platform, a.handle,
      (i.external_id is not null and exists (select 1 from social.connections sc where sc.account_id = i.account_id and sc.status = 'connected')
        and not coalesce(demo.is_demo_tenant(p_tenant), false)) as can_reply_in_app
    from social.inbox_items i
    left join social.accounts a on a.id = i.account_id
    where i.tenant_id = p_tenant and i.status = 'open' and i.replied_at is null and i.received_at < now() - interval '4 hours'
    order by i.received_at
    limit 200
  loop
    v_task := left('Post this reply on ' || coalesce(initcap(r.platform), 'social') || ' to ' || coalesce(r.author_name, 'a ' || r.kind)
      || ' (' || left(r.id::text, 8) || ')', 200);
    continue when exists (select 1 from crm.activities x where x.tenant_id = p_tenant and x.kind = 'task' and x.done_at is null and x.subject = v_task);

    select s.name, planning.sup_fill(s.body, r.author_name, v_company, null, null) as body into v_tpl
    from social.snippets s
    where s.tenant_id = p_tenant and s.kind = 'text'
      and planning.sup_score(planning.sup_words(r.body), s.name || ' ' || s.body) > 0
      and not planning.sup_has_blank(planning.sup_fill(s.body, r.author_name, v_company, null, null))
    order by planning.sup_score(planning.sup_words(r.body), s.name || ' ' || s.body) desc, s.name
    limit 1;

    v_body := coalesce(v_tpl.body, case
      when r.kind ~* 'review' then 'Thank you for taking the time to leave a review' || coalesce(', ' || split_part(r.author_name, ' ', 1), '')
        || '. We read every one and have passed your comments to the team.'
      when r.kind ~* '(message|dm|direct)' then 'Hi' || coalesce(' ' || split_part(r.author_name, ' ', 1), '')
        || ', thanks for your message and sorry for the slow reply. How can we help?'
      else 'Thanks for your comment' || coalesce(', ' || split_part(r.author_name, ' ', 1), '') || '! We appreciate you getting in touch.' end);
    v_body := left(btrim(v_body), 4000);

    v_items := v_items || jsonb_build_object(
      'key', 'socrep:' || r.id, 'item_id', r.id, 'kind', r.kind, 'author', r.author_name, 'platform', r.platform,
      'account', r.handle, 'message', left(r.body, 300), 'received_at', r.received_at,
      'template', v_tpl.name, 'template_source', case when v_tpl.name is not null then 'snippet' else 'plain reply' end,
      'reply', v_body, 'can_reply_in_app', r.can_reply_in_app,
      'title', initcap(r.kind) || coalesce(' from ' || r.author_name, ''),
      'task', v_task,
      'why', 'Waiting ' || floor(extract(epoch from now() - r.received_at) / 3600)::int || ' hours with no reply.'
        || case when r.reply_error is not null then ' The last reply failed: ' || left(r.reply_error, 80) || '.' else '' end,
      'warning', 'Approving does not post the reply. It adds a to-do with the reply ready to post'
        || case when r.can_reply_in_app then ' from the Get-ly social inbox.' else ' on the network (this message cannot be answered from Get-ly).' end,
      'link', '/dashboard/social/inbox');
  end loop;
  return v_items;
end;
$function$;
revoke all on function planning.social_reply_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_social_reply_draft(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.social_reply_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := 0;
  title := case when n = 0 then 'No social messages waiting'
                when n = 1 then '1 social message waiting over 4 hours'
                else n || ' social messages waiting over 4 hours' end;
  summary := 'Comments, messages and reviews open with no reply for more than 4 hours, each with a reply drafted from your '
    || 'text snippets. Approving does not post anything: it adds a to-do with each reply ready to post and assigns the '
    || 'message to you if nobody has it.';
  return next;
end;
$function$;
revoke all on function planning.scan_social_reply_draft(uuid) from public, anon, authenticated;

create or replace function planning.approve_social_reply_draft(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.sup_proposal(p_tenant, p_proposal, 'social_reply_draft');
  it jsonb;
  i social.inbox_items;
  v_ready jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select * into i from social.inbox_items s where s.id = (it->>'item_id')::uuid and s.tenant_id = p_tenant;
    if not found or i.status <> 'open' or i.replied_at is not null then
      v_skipped := v_skipped || jsonb_build_object('item_id', it->>'item_id', 'reason', 'already answered or closed'); continue;
    end if;
    if exists (select 1 from crm.activities a where a.tenant_id = p_tenant and a.kind = 'task' and a.done_at is null and a.subject = it->>'task') then
      v_skipped := v_skipped || jsonb_build_object('item_id', it->>'item_id', 'reason', 'reply already on the to-do list'); continue;
    end if;
    if i.assigned_to is null then
      perform social.inbox_update(p_tenant, i.id, jsonb_build_object('assigned_to', auth.uid()));
    end if;
    insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
    values (p_tenant, 'task', it->>'task',
      'Reply ready to post:' || chr(10) || (it->>'reply') || chr(10) || chr(10)
        || 'Their ' || coalesce(i.kind, 'message') || coalesce(' (' || (it->>'platform') || ')', '') || ': "' || left(coalesce(i.body, ''), 300) || '"' || chr(10)
        || case when (it->>'can_reply_in_app')::boolean then 'Post it with Reply in the social inbox: ' || (it->>'link')
                else 'Post it on the network itself, then mark the message done in the social inbox: ' || (it->>'link') end || chr(10)
        || 'Not posted yet. From the social_reply_draft agent.',
      current_date, coalesce(i.assigned_to, auth.uid()), auth.uid());
    v_ready := v_ready || jsonb_build_object('item_id', i.id, 'reply', it->>'reply', 'posted', false,
      'can_reply_in_app', (it->>'can_reply_in_app')::boolean);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'social_reply_draft', 'ready', v_ready, 'skipped', v_skipped, 'posted', 0,
    'message', jsonb_array_length(v_ready) || case when jsonb_array_length(v_ready) = 1 then ' reply is' else ' replies are' end
      || ' ready on your to-do list. Nothing was posted: post each reply yourself.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;
revoke all on function planning.approve_social_reply_draft(uuid, uuid) from public, anon;
grant execute on function planning.approve_social_reply_draft(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- social_post_draft
-- ---------------------------------------------------------------------------------------------------------------
-- next free schedule time (same rule as social.queue_next_slot, without its membership check so the scan can run)
create or replace function planning.social_next_free_slot(p_tenant uuid)
returns timestamptz
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_tz text := coalesce((select s.timezone from social.settings s where s.tenant_id = p_tenant), 'UTC');
  v_today date;
  v_at timestamptz;
begin
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = v_tz) then v_tz := 'UTC'; end if;
  v_today := (now() at time zone v_tz)::date;
  select (d.day + q.at_time) at time zone v_tz into v_at
  from generate_series(v_today, v_today + 55, interval '1 day') as d(day)
  join social.queue_slots q on q.tenant_id = p_tenant and q.weekday = extract(dow from d.day)::int
  where (d.day + q.at_time) at time zone v_tz > now()
    and not exists (select 1 from social.posts p where p.tenant_id = p_tenant
      and p.scheduled_at >= (d.day + q.at_time) at time zone v_tz
      and p.scheduled_at < ((d.day + q.at_time) at time zone v_tz) + interval '1 minute')
  order by 1 limit 1;
  return v_at;
end;
$function$;
revoke all on function planning.social_next_free_slot(uuid) from public, anon, authenticated;

create or replace function planning.social_post_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_at timestamptz := planning.social_next_free_slot(p_tenant);
  v_company text := (select t.name from public.tenants t where t.id = p_tenant);
  v_code text;
  v_tpl jsonb;
  v_pieces jsonb := '[]'::jsonb;
  v_n int;
  v_piece jsonb;
  v_text text;
  v_targets jsonb;
  v_tz text := coalesce((select s.timezone from social.settings s where s.tenant_id = p_tenant), 'UTC');
begin
  if v_at is null then return '[]'::jsonb; end if;
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = v_tz) then v_tz := 'UTC'; end if;

  -- the company's trade, as core.my_templates finds it
  select c.primary_code into v_code from core.tenant_classification c where c.tenant_id = p_tenant;
  if v_code is null then
    select x.code into v_code from core.tenant_industry ti join core.industry_taxonomy x on x.pack = ti.code
    where ti.tenant_id = p_tenant order by x.level, x.sort limit 1;
  end if;
  if v_code is not null then
    select l.templates->0 into v_tpl from marketing.landing_templates l
    where l.code = v_code or l.code like v_code || '.%' order by (l.code = v_code) desc, l.code limit 1;
  end if;

  if v_tpl is not null then
    select coalesce(jsonb_agg(z.p order by z.o), '[]'::jsonb) into v_pieces from (
      select 0 as o, jsonb_build_object('heading', b->>'heading', 'text', b->>'text', 'source', 'trade pitch') p
      from jsonb_array_elements(v_tpl->'blocks') b where b->>'type' = 'hero'
      union all
      select 1 + fi.n, jsonb_build_object('heading', f->>'title', 'text', f->>'text', 'source', 'trade pitch')
      from jsonb_array_elements(v_tpl->'blocks') b, jsonb_array_elements(b->'items') with ordinality fi(f, n)
      where b->>'type' = 'features') z
    where not planning.sup_has_blank(planning.sup_fill(concat_ws(' ', z.p->>'heading', z.p->>'text'), null, v_company, null, null));
  end if;
  if jsonb_array_length(v_pieces) = 0 then
    select coalesce(jsonb_agg(jsonb_build_object('heading', planning.sup_fill(i, null, v_company, null, null), 'text', null, 'source', 'weekly idea')), '[]'::jsonb)
      into v_pieces
    from core.module_templates m, jsonb_array_elements_text(m.body->'ideas') i
    where m.scope = '' and m.module_key = 'social' and m.kind = 'post' and m.key = 'weekly'
      and not planning.sup_has_blank(planning.sup_fill(i, null, v_company, null, null));
  end if;
  if jsonb_array_length(v_pieces) = 0 then
    v_pieces := jsonb_build_array(jsonb_build_object('heading', 'News from ' || coalesce(v_company, 'us'), 'text', null, 'source', 'plain'));
  end if;

  -- one piece per post, in turn
  v_n := (select count(*) from social.posts p where p.tenant_id = p_tenant and p.notes like '%[agent:social_post_draft]%')::int;
  v_piece := v_pieces -> (v_n % jsonb_array_length(v_pieces));
  v_text := btrim(planning.sup_fill(concat_ws(chr(10) || chr(10), v_piece->>'heading', v_piece->>'text'), null, v_company, null, null));

  select coalesce(jsonb_agg(jsonb_build_object('account_id', a.id, 'platform', a.platform, 'handle', a.handle,
           'body', left(v_text, coalesce(social.char_limit(a.platform), 280))) order by a.platform, a.handle), '[]'::jsonb)
    into v_targets
  from social.accounts a where a.tenant_id = p_tenant and a.is_active and a.platform <> 'instagram';

  return jsonb_build_array(jsonb_build_object(
    'key', 'post:' || floor(extract(epoch from v_at))::bigint, 'scheduled_at', v_at,
    'local_time', to_char(v_at at time zone v_tz, 'Dy FMDD Mon YYYY HH24:MI') || ' ' || v_tz,
    'post_title', left(coalesce(v_piece->>'heading', 'Post'), 200), 'text', v_text, 'targets', v_targets,
    'source', v_piece->>'source', 'trade', v_code,
    'title', 'Post for ' || to_char(v_at at time zone v_tz, 'Dy FMDD Mon HH24:MI'),
    'why', 'Next free time in your posting schedule. Drafted from your ' || (v_piece->>'source') || '.',
    'warning', case when jsonb_array_length(v_targets) = 0 then 'No active account to post to (Instagram needs an image), so it is saved as a draft only' end,
    'link', '/dashboard/social'));
end;
$function$;
revoke all on function planning.social_post_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_social_post_draft(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.social_post_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := 0;
  title := case when n = 0 then 'No free time in your posting schedule' else 'Post drafted for your next free time' end;
  summary := 'A post for the next free time in your weekly posting schedule, drafted from your trade''s pitch. Approving '
    || 'saves it and sends it for approval; an owner or admin still approves it before it can go out. Nothing is published now.';
  return next;
end;
$function$;
revoke all on function planning.scan_social_post_draft(uuid) from public, anon, authenticated;

create or replace function planning.approve_social_post_draft(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.sup_proposal(p_tenant, p_proposal, 'social_post_draft');
  it jsonb;
  v_at timestamptz;
  v_saved json;
  v_post social.posts;
  v_made jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
  v_submitted boolean;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    v_at := (it->>'scheduled_at')::timestamptz;
    if v_at <= now() or exists (select 1 from social.posts sp where sp.tenant_id = p_tenant
         and sp.scheduled_at >= v_at and sp.scheduled_at < v_at + interval '1 minute') then
      v_skipped := v_skipped || jsonb_build_object('scheduled_at', v_at, 'reason', 'that time is no longer free'); continue;
    end if;
    v_saved := social.save_post(p_tenant, null, jsonb_build_object(
      'title', it->>'post_title', 'scheduled_at', v_at,
      'notes', 'Drafted by the social_post_draft agent from your ' || coalesce(it->>'source', 'templates') || ' [agent:social_post_draft].',
      'targets', (select coalesce(jsonb_agg(jsonb_build_object('account_id', t->>'account_id', 'body', t->>'body')), '[]'::jsonb)
                  from jsonb_array_elements(coalesce(it->'targets', '[]'::jsonb)) t
                  where exists (select 1 from social.accounts a where a.id = (t->>'account_id')::uuid and a.tenant_id = p_tenant and a.is_active))));
    select * into v_post from social.posts sp where sp.id = (v_saved->'post'->>'id')::uuid;
    -- Submit for approval: same checks as social.submit_post, but always to needs_approval so a person decides
    v_submitted := exists (select 1 from social.post_targets t where t.post_id = v_post.id)
      and not exists (select 1 from social.post_targets t where t.post_id = v_post.id and btrim(t.body) = '' and v_post.image_path is null)
      and not exists (select 1 from social.post_targets t where t.post_id = v_post.id and t.platform = 'instagram' and v_post.image_path is null);
    if v_submitted then
      update social.posts set status = 'needs_approval', submitted_by = auth.uid(), submitted_at = now(), review_note = null, updated_at = now()
        where id = v_post.id returning * into v_post;
      perform social.notify(p_tenant, array(select m.user_id from public.tenant_members m where m.tenant_id = p_tenant and m.role in ('owner', 'admin')),
        'Post waiting for approval: ' || v_post.title, 'Planned for ' || coalesce(it->>'local_time', v_at::text) || '. Drafted by an agent.',
        v_post.id, 'social:' || v_post.id || ':submitted:' || extract(epoch from v_post.submitted_at)::bigint);
    end if;
    v_made := v_made || jsonb_build_object('post_id', v_post.id, 'status', v_post.status, 'scheduled_at', v_at,
      'targets', (select count(*) from social.post_targets t where t.post_id = v_post.id));
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'social_post_draft', 'posts', v_made, 'skipped', v_skipped, 'published', 0,
    'message', case when jsonb_array_length(v_made) = 0 then 'No post saved.'
                    when (v_made->0->>'status') = 'needs_approval' then 'Post saved and waiting for approval in Social. It is not published until an owner or admin approves it.'
                    else 'Post saved as a draft in Social (no account to post to yet). Nothing is published.' end
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;
revoke all on function planning.approve_social_post_draft(uuid, uuid) from public, anon;
grant execute on function planning.approve_social_post_draft(uuid, uuid) to authenticated;

insert into planning.agent_registry (key, module, name, sensitivity) values
  ('ticket_reply_draft', 'Support', 'Ticket replies past SLA', 'normal'),
  ('social_reply_draft', 'Social', 'Social replies waiting', 'normal'),
  ('social_post_draft', 'Social', 'Next scheduled post', 'normal')
on conflict (key) do nothing;

notify pgrst, 'reload schema';
