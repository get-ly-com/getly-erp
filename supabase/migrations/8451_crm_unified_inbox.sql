-- 8451 One inbox for every channel (CRM > Inbox, /dashboard/crm/inbox).
--
-- Read only, rules only (no AI), no new tables, nothing is written. It lists, in one common shape, what the separate inboxes
-- already hold:
--   chat     chat.conversations (031, 052): website chat AND inbound WhatsApp chats (channel = 'web' | 'whatsapp').
--            status open / waiting / closed -> open / pending / closed; assigned_to; staff_unread; contact_id link.
--   email    chat.email_threads (802): status open / pending / closed; assignee; unread (true = 1).
--   social   social.inbox_items (149, 154): status open / done -> open / closed; assigned_to.
--            It has no unread flag, so an open item nobody has replied to counts as 1 unread.
--   wa_out   marketing.wa_messages (139): WhatsApp CAMPAIGN sends, one row per phone (latest send). These are outbound only
--            and have no status, assignee or unread, so they show as open / unassigned / 0 unread. Read only.
--   sms_out  marketing.sms_messages (147): SMS CAMPAIGN sends, same as wa_out. There is no inbound SMS table. Read only.
--
-- Replies, assigning and status changes are NOT done here: the screen calls each channel's existing path
-- (chat-service /conversations/:id/reply|assign|status, chat.email_reply / chat.email_thread_update,
-- /api/social/reply or social.inbox_update). Campaign rows cannot be answered.
--
-- Functions (caller must be a member of the company; viewers may read):
--   crm.inbox_list(p_tenant, p_channel, p_status, p_assigned, p_search, p_limit, p_offset)
--       newest first, at most 100 rows a page, plus unread counts per channel (for the whole inbox, not just the page).
--   crm.inbox_contact(p_tenant, p_address, p_contact)
--       the CRM person for the side panel: by the linked contact if given, else exact lower-case email, else the phone
--       with everything but digits removed (5+ digits). Never by name. Gives company, open deals and last activity.
--   crm.inbox_thread(p_tenant, p_channel, p_key)
--       the messages of a social item or a campaign phone (chat and email threads use their own existing reads).
-- Each source is capped at its newest 2000 rows so the list stays fast.
-- Additive only. Undo: drop the four functions below.

create or replace function crm.ib8451_member(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  if auth.uid() is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid() limit 1;
  if v_role is null then raise exception 'Not found' using errcode = '42501'; end if;
  return v_role;
end $$;

-- Every conversation in the common shape. No role check (callers do it).
create or replace function crm.ib8451_rows(p_tenant uuid)
returns table (id text, channel text, subject text, preview text, customer_name text, address text, status text,
               assignee uuid, unread int, last_at timestamptz, contact_id uuid, can_reply boolean)
language sql stable security definer set search_path to '' as $$
  (select c.id::text, case when c.channel = 'whatsapp' then 'whatsapp' else 'chat' end, null::text, left(c.last_message, 200),
          c.visitor_name, coalesce(nullif(lower(btrim(c.visitor_email)), ''), c.visitor_phone),
          case c.status when 'waiting' then 'pending' else c.status end,
          c.assigned_to, c.staff_unread, c.last_message_at, c.contact_id, true
     from chat.conversations c where c.tenant_id = p_tenant order by c.last_message_at desc limit 2000)
  union all
  (select t.id::text, 'email', t.subject,
          (select left(regexp_replace(m.body, '\s+', ' ', 'g'), 200) from chat.email_messages m
            where m.thread_id = t.id and m.kind <> 'note' order by m.created_at desc limit 1),
          t.customer_name, lower(btrim(t.customer_email)), t.status, t.assignee, case when t.unread then 1 else 0 end,
          t.last_message_at, null::uuid, true
     from chat.email_threads t where t.tenant_id = p_tenant order by t.last_message_at desc limit 2000)
  union all
  (select i.id::text, 'social', coalesce(a.platform, 'social') || ' ' || i.kind, left(i.body, 200), i.author_name, null::text,
          case i.status when 'done' then 'closed' else 'open' end, i.assigned_to,
          case when i.status = 'open' and i.replied_at is null then 1 else 0 end, i.received_at, null::uuid, true
     from social.inbox_items i left join social.accounts a on a.id = i.account_id
    where i.tenant_id = p_tenant order by i.received_at desc limit 2000)
  union all
  -- Campaign sends: no status / assignee / unread in the table, so open, unassigned, 0
  (select 'wa:' || w.phone, 'wa_campaign', w.campaign, w.campaign, w.name, w.phone, 'open', null::uuid, 0, w.last_at_, w.contact_id, false
     from (select distinct on (m.phone) m.phone, m.name, m.contact_id, k.name campaign, coalesce(m.sent_at, m.created_at) as last_at_
             from marketing.wa_messages m join marketing.wa_campaigns k on k.id = m.campaign_id
            where m.tenant_id = p_tenant order by m.phone, coalesce(m.sent_at, m.created_at) desc) w
    order by w.last_at_ desc limit 2000)
  union all
  (select 'sms:' || s.phone, 'sms_campaign', s.campaign, left(s.body, 200), s.name, s.phone, 'open', null::uuid, 0, s.last_at_, null::uuid, false
     from (select distinct on (m.phone) m.phone, m.name, k.name campaign, k.body, coalesce(m.sent_at, m.created_at) as last_at_
             from marketing.sms_messages m join marketing.sms_campaigns k on k.id = m.campaign_id
            where m.tenant_id = p_tenant order by m.phone, coalesce(m.sent_at, m.created_at) desc) s
    order by s.last_at_ desc limit 2000)
$$;

create or replace function crm.inbox_list(p_tenant uuid, p_channel text default null, p_status text default null,
  p_assigned text default 'all', p_search text default null, p_limit int default 50, p_offset int default 0)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_channel text := nullif(btrim(coalesce(p_channel, '')), '');
  v_status text := nullif(btrim(coalesce(p_status, '')), '');
  v_assigned text := coalesce(nullif(btrim(p_assigned), ''), 'all');
  v_search text := nullif(btrim(left(coalesce(p_search, ''), 100)), '');
  v_like text;
  v_limit int := least(greatest(coalesce(p_limit, 50), 1), 100);
  v_offset int := least(greatest(coalesce(p_offset, 0), 0), 10000);
  v_rows jsonb; v_counts jsonb;
begin
  perform crm.ib8451_member(p_tenant);
  if v_channel is not null and v_channel not in ('chat', 'whatsapp', 'email', 'social', 'wa_campaign', 'sms_campaign') then
    raise exception 'Choose a channel from the list';
  end if;
  if v_status is not null and v_status not in ('open', 'pending', 'closed') then raise exception 'Choose open, pending or closed'; end if;
  if v_assigned not in ('all', 'me', 'unassigned') then raise exception 'Choose all, mine or unassigned'; end if;
  v_like := '%' || replace(replace(replace(coalesce(v_search, ''), '\', '\\'), '%', '\%'), '_', '\_') || '%';

  with base as (select * from crm.ib8451_rows(p_tenant)),
  picked as (
    select * from base b
     where ((v_channel is null and b.channel not in ('wa_campaign', 'sms_campaign')) or b.channel = v_channel)
       and (v_status is null or b.status = v_status)
       and (v_assigned = 'all' or (v_assigned = 'me' and b.assignee = auth.uid()) or (v_assigned = 'unassigned' and b.assignee is null))
       and (v_search is null or b.customer_name ilike v_like or b.address ilike v_like or b.subject ilike v_like or b.preview ilike v_like)
     order by b.last_at desc nulls last, b.id
     limit v_limit + 1 offset v_offset)
  select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'channel', p.channel, 'subject', p.subject, 'preview', p.preview,
           'customer_name', p.customer_name, 'address', p.address, 'status', p.status, 'assignee', p.assignee,
           'assignee_name', (select coalesce(u.raw_user_meta_data ->> 'full_name', u.email) from auth.users u where u.id = p.assignee),
           'unread', p.unread, 'last_at', p.last_at, 'contact_id', p.contact_id, 'can_reply', p.can_reply)
         order by p.last_at desc nulls last, p.id), '[]'::jsonb)
    into v_rows from picked p;

  select coalesce(jsonb_object_agg(x.channel, x.unread), '{}'::jsonb) into v_counts
    from (select b.channel, sum(b.unread)::int unread from crm.ib8451_rows(p_tenant) b where b.status <> 'closed' group by b.channel) x;

  return jsonb_build_object(
    'me', auth.uid(),
    'rows', case when jsonb_array_length(v_rows) > v_limit then v_rows - v_limit else v_rows end,
    'has_more', jsonb_array_length(v_rows) > v_limit,
    'unread', v_counts,
    'team', coalesce((select jsonb_agg(jsonb_build_object('id', m.user_id,
        'name', coalesce(u.raw_user_meta_data ->> 'full_name', u.email)) order by u.email)
      from public.tenant_members m join auth.users u on u.id = m.user_id
     where m.tenant_id = p_tenant and m.role <> 'viewer'), '[]'::jsonb));
end $$;

create or replace function crm.inbox_contact(p_tenant uuid, p_address text default null, p_contact uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_addr text := lower(btrim(left(coalesce(p_address, ''), 254)));
  v_digits text;
  v_id uuid; v_via text;
  v_contact jsonb;
begin
  perform crm.ib8451_member(p_tenant);
  if p_contact is not null then
    select c.id into v_id from crm.contacts c where c.id = p_contact and c.tenant_id = p_tenant;
    if v_id is not null then v_via := 'link'; end if;
  end if;
  if v_id is null and v_addr like '%@%' then
    select c.id into v_id from crm.contacts c where c.tenant_id = p_tenant and lower(btrim(c.email)) = v_addr
     order by c.created_at limit 1;
    if v_id is not null then v_via := 'email'; end if;
  end if;
  if v_id is null and v_addr not like '%@%' then
    v_digits := regexp_replace(v_addr, '\D', '', 'g');
    if length(v_digits) >= 5 then
      select c.id into v_id from crm.contacts c
       where c.tenant_id = p_tenant and c.phone is not null and regexp_replace(c.phone, '\D', '', 'g') = v_digits
       order by c.created_at limit 1;
      if v_id is not null then v_via := 'phone'; end if;
    end if;
  end if;
  if v_id is null then
    return jsonb_build_object('matched', false, 'address', nullif(v_addr, ''),
      'is_email', v_addr like '%@%', 'phone', case when v_addr not like '%@%' then nullif(v_addr, '') end);
  end if;

  select jsonb_build_object('id', c.id, 'name', c.name, 'email', c.email, 'phone', c.phone, 'job_title', c.job_title,
           'company', case when co.id is null then null else jsonb_build_object('id', co.id, 'name', co.name) end)
    into v_contact
    from crm.contacts c left join crm.companies co on co.id = c.company_id and co.tenant_id = p_tenant
   where c.id = v_id;

  return jsonb_build_object('matched', true, 'via', v_via, 'contact', v_contact,
    'deals', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'title', d.title, 'value', d.value, 'stage', s.name,
                'expected_close', d.expected_close) order by d.created_at desc)
        from (select * from crm.deals d0 where d0.tenant_id = p_tenant and d0.contact_id = v_id order by d0.created_at desc limit 50) d
        left join crm.stages s on s.id = d.stage_id
       where coalesce(s.kind, 'open') = 'open'), '[]'::jsonb),
    'last_activity', (select jsonb_build_object('id', a.id, 'kind', a.kind, 'subject', a.subject, 'at', a.created_at)
        from crm.activities a where a.tenant_id = p_tenant and a.contact_id = v_id order by a.created_at desc limit 1));
end $$;

-- Messages for the channels whose screens have no single-thread read we can reuse.
create or replace function crm.inbox_thread(p_tenant uuid, p_channel text, p_key text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_key text := btrim(left(coalesce(p_key, ''), 100));
  v_phone text; v_item uuid; v_out jsonb;
begin
  perform crm.ib8451_member(p_tenant);
  if p_channel = 'social' then
    begin v_item := v_key::uuid; exception when others then raise exception 'Message not found'; end;
    select jsonb_build_object('id', i.id, 'link_url', i.link_url, 'status', i.status, 'assigned_to', i.assigned_to,
             'can_reply', i.external_id is not null and coalesce(cn.status, '') = 'connected', 'reply_error', i.reply_error,
             'messages', jsonb_build_array(jsonb_build_object('from', 'customer', 'name', i.author_name, 'body', i.body, 'at', i.received_at))
               || case when i.reply_text is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('from', 'staff',
                    'name', (select coalesce(u.raw_user_meta_data ->> 'full_name', u.email) from auth.users u where u.id = i.replied_by),
                    'body', i.reply_text, 'at', i.replied_at)) end)
      into v_out
      from social.inbox_items i left join social.connections cn on cn.account_id = i.account_id
     where i.id = v_item and i.tenant_id = p_tenant;
  elsif p_channel = 'wa_campaign' and v_key like 'wa:%' then
    v_phone := substr(v_key, 4);
    select jsonb_build_object('can_reply', false, 'messages', coalesce(jsonb_agg(jsonb_build_object('from', 'staff', 'name', k.name,
             'body', t.body, 'status', m.status, 'error', m.error, 'at', coalesce(m.sent_at, m.created_at))
             order by coalesce(m.sent_at, m.created_at)), '[]'::jsonb))
      into v_out
      from (select * from marketing.wa_messages x where x.tenant_id = p_tenant and x.phone = v_phone
             order by coalesce(x.sent_at, x.created_at) desc limit 100) m
      join marketing.wa_campaigns k on k.id = m.campaign_id
      left join marketing.wa_templates t on t.id = k.template_id;
  elsif p_channel = 'sms_campaign' and v_key like 'sms:%' then
    v_phone := substr(v_key, 5);
    select jsonb_build_object('can_reply', false, 'messages', coalesce(jsonb_agg(jsonb_build_object('from', 'staff', 'name', k.name,
             'body', k.body, 'status', m.status, 'error', m.error, 'at', coalesce(m.sent_at, m.created_at))
             order by coalesce(m.sent_at, m.created_at)), '[]'::jsonb))
      into v_out
      from (select * from marketing.sms_messages x where x.tenant_id = p_tenant and x.phone = v_phone
             order by coalesce(x.sent_at, x.created_at) desc limit 100) m
      join marketing.sms_campaigns k on k.id = m.campaign_id;
  else
    raise exception 'Choose a channel from the list';
  end if;
  if v_out is null then raise exception 'Message not found'; end if;
  return v_out;
end $$;

revoke all on function crm.ib8451_member(uuid), crm.ib8451_rows(uuid) from public, anon, authenticated;
revoke all on function crm.inbox_list(uuid, text, text, text, text, int, int), crm.inbox_contact(uuid, text, uuid),
  crm.inbox_thread(uuid, text, text) from public, anon;
grant execute on function crm.inbox_list(uuid, text, text, text, text, int, int), crm.inbox_contact(uuid, text, uuid),
  crm.inbox_thread(uuid, text, text) to authenticated;
