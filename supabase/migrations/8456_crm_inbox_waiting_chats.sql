-- 8456: a website chat waiting for a person ("waiting") is one that needs a reply, so the CRM inbox shows it as
-- Open. 8451 mapped it to "pending" (Waiting), which for email means waiting on the customer, so new chats asking
-- for a person were hidden by the default Open filter. Only the chat status line changes.
-- Undo: rerun the crm.ib8451_rows block from 8451_crm_unified_inbox.sql.

create or replace function crm.ib8451_rows(p_tenant uuid)
returns table (id text, channel text, subject text, preview text, customer_name text, address text, status text,
               assignee uuid, unread int, last_at timestamptz, contact_id uuid, can_reply boolean)
language sql stable security definer set search_path to '' as $$
  (select c.id::text, case when c.channel = 'whatsapp' then 'whatsapp' else 'chat' end, null::text, left(c.last_message, 200),
          c.visitor_name, coalesce(nullif(lower(btrim(c.visitor_email)), ''), c.visitor_phone),
          case c.status when 'waiting' then 'open' else c.status end,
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

revoke all on function crm.ib8451_rows(uuid) from public, anon, authenticated;
