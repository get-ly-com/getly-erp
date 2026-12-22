-- 8790 Secure messages: send a password, key or other secret as an encrypted link that can delete itself after reading.
--
-- How the secret stays secret
--   * The browser encrypts the text (AES-256-GCM) with a random 32-byte key K. K is only ever in the part of the
--     link after '#', which browsers don't send to a server. An optional password is mixed into the encryption key,
--     so the link alone isn't enough. The database holds scrambled text, a salt and a proof hash.
--   * To get the scrambled text back, the browser must show a proof worked out from K, and a second one from K and the
--     password when there is one. Someone with half a link, or a mail scanner, can neither read a message, use it up
--     nor lock it. Only wrong passwords, sent by someone who does hold K, count towards the lock.
--   * Emails only say a message is waiting. A company can choose to email the full link instead
--     (email_full_link): then K passes through this database and the email provider, and the screens say so.
--     K is never kept in these tables; the outgoing mail queue (pg_net) holds it for the moment it takes to send.
--   * Read-once text belongs to the first browser that opens it: nobody else can get it from then on. It is removed
--     when that browser says it arrived, or after 2 minutes, so a dropped connection doesn't lose it.
--   * Expired text can't be opened and is removed by a timer. Database backups can still hold scrambled text for as
--     long as they are kept.
--   * Whether a sender really used a password is something only their browser knows; the server trusts what it says.
--
-- Where things live: staff functions in chat (Access keys chat.view/create/delete/manage come from their names),
-- portal and public ones in marketing next to the other portal functions. Additive only; rules only, no AI.
-- Undo: supabase/rollback/8790_secure_messages_down.sql

create table if not exists chat.secure_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  default_days int check (default_days in (1, 3, 7, 30)),          -- null: never runs out
  default_burn boolean not null default true,
  require_password boolean not null default false,                 -- messages sent by staff
  email_full_link boolean not null default false,
  portal_page boolean not null default false,
  portal_tickets boolean not null default false,
  -- What a customer sees. choose: they pick; shown: our default, shown; silent: our default, not mentioned
  page_password text not null default 'choose' check (page_password in ('choose', 'required', 'off')),
  page_expiry text not null default 'choose' check (page_expiry in ('choose', 'shown', 'silent')),
  page_burn text not null default 'choose' check (page_burn in ('choose', 'shown', 'silent')),
  ticket_password text not null default 'choose' check (ticket_password in ('choose', 'required', 'off')),
  ticket_expiry text not null default 'shown' check (ticket_expiry in ('choose', 'shown', 'silent')),
  ticket_burn text not null default 'shown' check (ticket_burn in ('choose', 'shown', 'silent')),
  recipients jsonb not null default '[]' check (jsonb_typeof(recipients) = 'array' and jsonb_array_length(recipients) <= 20),
  email_subject text check (length(email_subject) between 1 and 150),
  email_body text check (length(email_body) between 1 and 2000),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists chat.secure_messages (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  origin text not null check (origin in ('staff', 'portal')),
  created_by uuid references auth.users(id) on delete set null,
  portal_user uuid references marketing.portal_users(id) on delete set null,
  ticket_id uuid references chat.tickets(id) on delete set null,
  sender_name text not null check (length(sender_name) <= 200),
  recipient_name text check (length(recipient_name) <= 120),
  recipient_email text check (length(recipient_email) <= 254),
  reference text check (length(reference) <= 200),                 -- for the team only, not encrypted
  ciphertext text check (length(ciphertext) <= 70000),             -- null once read, expired or deleted
  iv text, salt text, proof_hash text, password_hash text,         -- hashes of the two proofs
  claimed_by text, claimed_at timestamptz,                         -- the browser a read-once message was handed to
  has_password boolean not null default false,
  burn boolean not null default true,
  expires_at timestamptz,
  views int not null default 0,
  tries int not null default 0,
  locked_until timestamptz,
  first_read_at timestamptz,
  ended_at timestamptz,
  ended_why text check (ended_why in ('read', 'expired', 'deleted')),
  created_at timestamptz not null default now(),
  check ((ended_at is null) = (ended_why is null)),
  check ((ended_at is null) = (ciphertext is not null))
);
create index if not exists ix_secure_messages_tenant on chat.secure_messages (tenant_id, created_at desc);
create index if not exists ix_secure_messages_ticket on chat.secure_messages (ticket_id);
create index if not exists ix_secure_messages_portal on chat.secure_messages (portal_user, created_at desc);
create index if not exists ix_secure_messages_creator on chat.secure_messages (created_by);
create index if not exists ix_secure_messages_due on chat.secure_messages (expires_at) where ended_at is null;

-- Nobody reads these tables directly, not even members: everything goes through the functions below
alter table chat.secure_settings enable row level security;
alter table chat.secure_messages enable row level security;
revoke all on chat.secure_settings, chat.secure_messages from public, anon, authenticated;

-- ---------- helpers (not callable from outside) ----------

create or replace function chat.secure_settings_row(p_tenant uuid)
returns chat.secure_settings language plpgsql stable security definer set search_path = '' as $$
declare s chat.secure_settings;
begin
  select * into s from chat.secure_settings where tenant_id = p_tenant;
  if found then return s; end if;
  s.tenant_id := p_tenant; s.default_days := 7; s.default_burn := true; s.require_password := false; s.email_full_link := false;
  s.portal_page := false; s.portal_tickets := false; s.page_password := 'choose'; s.page_expiry := 'choose'; s.page_burn := 'choose';
  s.ticket_password := 'choose'; s.ticket_expiry := 'shown'; s.ticket_burn := 'shown'; s.recipients := '[]'::jsonb;
  return s;
end;
$$;

-- Closes a message and removes its text and everything needed to open it
-- Where a message stands: active, read, expired or deleted
create or replace function chat.secure_state(m chat.secure_messages)
returns text language sql stable set search_path = '' as $$
  select case when m.ended_why is not null then m.ended_why when m.claimed_at is not null then 'read' when m.expires_at <= now() then 'expired' else 'active' end;
$$;

create or replace function chat.secure_message_end(p_id uuid, p_why text)
returns void language sql security definer set search_path = '' as $$
  update chat.secure_messages set ciphertext = null, iv = null, salt = null, proof_hash = null, password_hash = null, claimed_by = null,
    ended_at = now(), ended_why = p_why where id = p_id and ended_at is null;
$$;

-- Tells the recipient by email. Without p_url (the normal case) the email holds no link at all.
create or replace function chat.secure_message_mail(m chat.secure_messages, p_url text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  s chat.secure_settings := chat.secure_settings_row(m.tenant_id);
  v_company text := coalesce(marketing.company_name(m.tenant_id), 'ErpJoy');
  v_until text := coalesce(to_char(m.expires_at at time zone 'UTC', 'DD Mon YYYY HH24:MI') || ' UTC', 'no end date');
  v_ticket text := coalesce((select '#' || number || ' ' || subject from chat.tickets where id = m.ticket_id), '');
  v_link text := coalesce(p_url, 'For safety the link is not in this email. ' || m.sender_name || ' will give it to you another way.');
  v_subject text := coalesce(s.email_subject, '{sender} sent you a secure message');
  v_body text := coalesce(s.email_body, E'{sender} sent you a secure message through {company}.\n\n{link}\n\nWorks until: {expires}'
    || case when v_ticket <> '' then E'\nAbout: {ticket}' else '' end
    || case when m.burn then E'\nIt can be read once, then it is deleted.' else '' end
    || case when m.has_password then E'\nYou will also need the password from {sender}.' else '' end);
begin
  if m.recipient_email is null then return false; end if;
  -- A custom email that forgot {link} still has to carry it
  if position('{link}' in v_body) = 0 then v_body := v_body || E'\n\n{link}'; end if;
  -- {link} and our own values first, then names other people typed, so typed text can't bring in a merge field
  v_body := replace(replace(replace(replace(replace(v_body, '{link}', v_link), '{company}', v_company), '{expires}', v_until), '{ticket}', v_ticket), '{sender}', m.sender_name);
  v_subject := replace(replace(replace(replace(replace(v_subject, '{link}', ''), '{company}', v_company), '{expires}', v_until), '{ticket}', v_ticket), '{sender}', m.sender_name);
  return docs.share_mail(m.tenant_id, m.recipient_email, regexp_replace(v_subject, '[[:cntrl:]]+', ' ', 'g'), v_body);
end;
$$;

-- Saves a message the browser already encrypted. Callers have checked who is asking and settled m's people and rules.
create or replace function chat.secure_message_save(m chat.secure_messages, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s chat.secure_settings := chat.secure_settings_row(m.tenant_id);
  v_token text := encode(extensions.gen_random_bytes(16), 'hex');
  v_key text := nullif(p_data->>'link_key', '');
  v_ticket chat.tickets;
  v_mailed boolean;
begin
  if coalesce(p_data->>'ciphertext', '') !~ '^[A-Za-z0-9_-]+$' or length(p_data->>'ciphertext') not between 24 and 70000 or coalesce(p_data->>'iv', '') !~ '^[A-Za-z0-9_-]{16}$'
    or coalesce(p_data->>'salt', '') !~ '^[A-Za-z0-9_-]{22}$' or coalesce(p_data->>'proof', '') !~ '^[A-Za-z0-9_-]{43}$'
    or (m.has_password and coalesce(p_data->>'password_proof', '') !~ '^[A-Za-z0-9_-]{43}$') then
    raise exception 'The message could not be encrypted. Reload the page and try again.';
  end if;
  -- The setting may have been switched off while the form was open: then the email simply goes without the link
  if not s.email_full_link or v_key !~ '^[A-Za-z0-9_-]{43}$' then v_key := null; end if;
  m.id := gen_random_uuid(); m.token_hash := marketing.sha(v_token); m.created_at := now(); m.views := 0; m.tries := 0;
  m.ciphertext := p_data->>'ciphertext'; m.iv := p_data->>'iv'; m.salt := p_data->>'salt'; m.proof_hash := marketing.sha(p_data->>'proof');
  m.password_hash := case when m.has_password then marketing.sha(p_data->>'password_proof') end;
  insert into chat.secure_messages select (m).*;
  v_mailed := chat.secure_message_mail(m, case when v_key is not null then 'https://app.erpjoy.com/secure/' || v_token || '#' || v_key end);
  if m.ticket_id is not null then
    -- The record on the ticket: who and to whom, never the link or the text
    insert into chat.ticket_notes (ticket_id, tenant_id, author_id, kind, body, source)
    values (m.ticket_id, m.tenant_id, m.created_by, 'change',
      m.sender_name || ' sent a secure message to ' || coalesce(m.recipient_name, m.recipient_email, 'the team') || '.',
      case m.origin when 'staff' then 'staff' else 'web' end);
    update chat.tickets set updated_at = now() where id = m.ticket_id returning * into v_ticket;
    if m.origin = 'portal' and v_ticket.assigned_to is not null then
      perform chat.ticket_alert(v_ticket, v_ticket.assigned_to, 'Secure message on ticket #' || v_ticket.number,
        m.sender_name || ' sent you a secure message.', 'secure:' || m.id);
    end if;
  end if;
  return jsonb_build_object('id', m.id, 'token', v_token, 'path', '/secure/' || v_token, 'emailed', v_mailed, 'link_in_email', v_mailed and v_key is not null,
    'to', coalesce(m.recipient_name, m.recipient_email), 'expires_at', m.expires_at, 'burn', m.burn);
end;
$$;

-- Days from the sender's choice: 1, 3, 7, 30 or 'never'
create or replace function chat.secure_until(p_days text)
returns timestamptz language plpgsql stable set search_path = '' as $$
begin
  if p_days = 'never' then return null; end if;
  if coalesce(p_days, '') not in ('1', '3', '7', '30') then raise exception 'Choose how long the link works'; end if;
  return now() + make_interval(days => p_days::int);
end;
$$;

create or replace function chat.secure_view_check(p_tenant uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if not chat.is_member(p_tenant) then raise exception 'Not found'; end if;
  if access.gate(p_tenant, 'chat.view') = 'deny' then raise exception '%', access.deny_message(p_tenant, 'chat.view') using errcode = '42501'; end if;
end;
$$;

-- ---------- staff ----------

create or replace function chat.create_secure_message(p_tenant uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  m chat.secure_messages;
  t chat.tickets;
  s chat.secure_settings;
  v_name text;
begin
  perform accounting.require_member(p_tenant);
  s := chat.secure_settings_row(p_tenant);
  m.tenant_id := p_tenant; m.origin := 'staff'; m.created_by := auth.uid();
  select coalesce(nullif(btrim(raw_user_meta_data->>'full_name'), ''), email) into v_name from auth.users where id = auth.uid();
  m.sender_name := left(regexp_replace(coalesce(v_name, 'A team member'), '[[:cntrl:]]+', ' ', 'g'), 200);
  if nullif(p_data->>'ticket', '') is not null then
    select * into t from chat.tickets where id = (p_data->>'ticket')::uuid and tenant_id = p_tenant;
    if not found then raise exception 'Ticket not found'; end if;
    if t.merged_into is not null or t.status = 'closed' then raise exception 'This ticket is closed. Open a new one to send a secure message.'; end if;
    m.ticket_id := t.id;
    m.recipient_email := marketing.norm_email(coalesce(nullif(btrim(t.customer_email), ''), (select email from crm.contacts where id = t.contact_id and tenant_id = p_tenant)));
    m.recipient_name := left(coalesce(nullif(btrim(t.customer_name), ''), (select name from crm.contacts where id = t.contact_id and tenant_id = p_tenant)), 120);
    if m.recipient_email is null then raise exception 'Add the customer''s email address to the ticket first'; end if;
    m.reference := left('Ticket #' || t.number || ' ' || t.subject, 200);
  else
    m.recipient_name := nullif(left(btrim(coalesce(p_data->>'recipient_name', '')), 120), '');
    if nullif(btrim(coalesce(p_data->>'recipient_email', '')), '') is not null then
      m.recipient_email := marketing.norm_email(p_data->>'recipient_email');
      if m.recipient_email is null then raise exception 'Enter a valid email address'; end if;
    end if;
    m.reference := nullif(left(btrim(coalesce(p_data->>'reference', '')), 200), '');
  end if;
  m.has_password := coalesce((p_data->>'has_password')::boolean, false);
  if s.require_password and not m.has_password then raise exception 'Your company asks for a password on every secure message'; end if;
  m.burn := coalesce((p_data->>'burn')::boolean, s.default_burn);
  m.expires_at := chat.secure_until(coalesce(p_data->>'days', s.default_days::text, 'never'));
  perform pg_advisory_xact_lock(hashtextextended('chat.secure:' || p_tenant::text, 0));
  if (select count(*) from chat.secure_messages where tenant_id = p_tenant and origin = 'staff' and created_at > now() - interval '1 day') >= 300 then
    raise exception 'Your company has sent 300 secure messages today, the most for one day';
  end if;
  return chat.secure_message_save(m, p_data);
end;
$$;

create or replace function chat.list_secure_messages(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text; v_gate text;
begin
  perform chat.secure_view_check(p_tenant);
  select role into v_role from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid();
  v_gate := access.gate(p_tenant, 'chat.create');
  return jsonb_build_object(
    'can_create', v_gate = 'allow' or (v_gate <> 'deny' and v_role <> 'viewer'),
    'can_manage', v_role in ('owner', 'admin') and access.gate(p_tenant, 'chat.manage') <> 'deny',
    'messages', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'origin', x.origin, 'reference', x.reference, 'sender', x.sender_name,
        'recipient_name', x.recipient_name, 'recipient_email', x.recipient_email, 'has_password', x.has_password, 'burn', x.burn,
        'expires_at', x.expires_at, 'views', x.views, 'first_read_at', x.first_read_at, 'created_at', x.created_at,
        'ticket', x.ticket_id, 'ticket_number', x.number,
        'state', x.state,
        'can_delete', (x.created_by = auth.uid() and v_role <> 'viewer') or v_role in ('owner', 'admin')) order by x.created_at desc)
      from (select m.*, chat.secure_state(m) as state, t.number from chat.secure_messages m left join chat.tickets t on t.id = m.ticket_id
        where m.tenant_id = p_tenant order by m.created_at desc limit 500) x), '[]'::jsonb));
end;
$$;

create or replace function chat.delete_secure_message(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare m chat.secure_messages;
begin
  perform accounting.require_member(p_tenant);
  select * into m from chat.secure_messages where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Message not found'; end if;
  if m.created_by is distinct from auth.uid() and not exists (select 1 from public.tenant_members
      where tenant_id = p_tenant and user_id = auth.uid() and role in ('owner', 'admin')) then
    raise exception 'Only the sender, an owner or an admin can delete this message';
  end if;
  if m.ended_at is not null then raise exception 'This message is already gone'; end if;
  perform chat.secure_message_end(p_id, 'deleted');
end;
$$;

create or replace function chat.get_secure_settings(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform chat.secure_view_check(p_tenant);
  return to_jsonb(chat.secure_settings_row(p_tenant)) - 'tenant_id' - 'updated_by';
end;
$$;

create or replace function chat.save_secure_settings(p_tenant uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v jsonb; r jsonb; v_list jsonb := '[]'; v_email text;
begin
  perform accounting.require_manager(p_tenant);
  v := (to_jsonb(chat.secure_settings_row(p_tenant)) || coalesce(p_data, '{}'::jsonb));
  if jsonb_typeof(v->'recipients') <> 'array' or jsonb_array_length(v->'recipients') > 20 then raise exception 'Add up to 20 people'; end if;
  for r in select * from jsonb_array_elements(v->'recipients') loop
    v_email := marketing.norm_email(r->>'email');
    if v_email is null then raise exception 'Enter a valid email address for everyone on the list'; end if;
    if v_list @> jsonb_build_array(jsonb_build_object('email', v_email)) then raise exception '% is on the list twice', v_email; end if;
    v_list := v_list || jsonb_build_object('id', left(marketing.sha(p_tenant::text || v_email), 16), 'email', v_email,
      'name', nullif(left(btrim(regexp_replace(coalesce(r->>'name', ''), '[[:cntrl:]]+', ' ', 'g')), 120), ''));
  end loop;
  if (v->>'portal_page')::boolean and v_list = '[]'::jsonb then raise exception 'Add at least one person to receive messages from the portal page'; end if;
  if coalesce(v->>'default_days', '7') not in ('1', '3', '7', '30') then raise exception 'Choose how long links work'; end if;
  if length(v->>'email_subject') > 150 or length(v->>'email_body') > 2000 then raise exception 'Keep the email under 2,000 characters and its subject under 150'; end if;
  insert into chat.secure_settings as cur (tenant_id, default_days, default_burn, require_password, email_full_link, portal_page, portal_tickets,
    page_password, page_expiry, page_burn, ticket_password, ticket_expiry, ticket_burn, recipients, email_subject, email_body, updated_by, updated_at)
  values (p_tenant, (v->>'default_days')::int, (v->>'default_burn')::boolean, (v->>'require_password')::boolean, (v->>'email_full_link')::boolean,
    (v->>'portal_page')::boolean, (v->>'portal_tickets')::boolean, v->>'page_password', v->>'page_expiry', v->>'page_burn',
    v->>'ticket_password', v->>'ticket_expiry', v->>'ticket_burn', v_list, nullif(btrim(v->>'email_subject'), ''), nullif(btrim(v->>'email_body'), ''),
    auth.uid(), now())
  on conflict (tenant_id) do update set default_days = excluded.default_days, default_burn = excluded.default_burn,
    require_password = excluded.require_password, email_full_link = excluded.email_full_link, portal_page = excluded.portal_page,
    portal_tickets = excluded.portal_tickets, page_password = excluded.page_password, page_expiry = excluded.page_expiry, page_burn = excluded.page_burn,
    ticket_password = excluded.ticket_password, ticket_expiry = excluded.ticket_expiry, ticket_burn = excluded.ticket_burn,
    recipients = excluded.recipients, email_subject = excluded.email_subject, email_body = excluded.email_body,
    updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  return chat.get_secure_settings(p_tenant);
end;
$$;

-- ---------- customer portal (the session is the key, as for every portal function) ----------

-- A ticket this portal person may see, by number: the same rule as portal_tickets
create or replace function marketing.portal_secure_ticket(p_tenant uuid, p_contact uuid, p_email text, p_number int)
returns chat.tickets language sql stable security definer set search_path = '' as $$
  select t.* from chat.tickets t where t.tenant_id = p_tenant and t.number = p_number and t.merged_into is null
    and ((p_contact is not null and t.contact_id = p_contact) or lower(t.customer_email) = p_email);
$$;

create or replace function marketing.portal_secure(p_session text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me record; s chat.secure_settings;
begin
  select * into me from marketing.portal_who(p_session);
  s := chat.secure_settings_row(me.w_tenant);
  return jsonb_build_object('page', s.portal_page, 'tickets', s.portal_tickets, 'email_full_link', s.email_full_link,
    'default_days', s.default_days, 'default_burn', s.default_burn,
    'page_rules', jsonb_build_object('password', s.page_password, 'expiry', s.page_expiry, 'burn', s.page_burn),
    'ticket_rules', jsonb_build_object('password', s.ticket_password, 'expiry', s.ticket_expiry, 'burn', s.ticket_burn),
    'recipients', case when s.portal_page then s.recipients else '[]'::jsonb end,
    'log', coalesce((select jsonb_agg(jsonb_build_object('ticket', x.number, 'at', x.created_at, 'mine', x.portal_user is not distinct from me.w_user,
        'line', x.sender_name || ' sent a secure message to ' || coalesce(x.recipient_name, x.recipient_email, 'the team') || '.',
        'state', x.state) order by x.created_at desc)
      from (select m.*, chat.secure_state(m) as state, t.number from chat.secure_messages m left join chat.tickets t on t.id = m.ticket_id
        where m.tenant_id = me.w_tenant and (m.portal_user = me.w_user
          or (t.id is not null and t.merged_into is null and ((me.w_contact is not null and t.contact_id = me.w_contact) or lower(t.customer_email) = me.w_email)))
        order by m.created_at desc limit 100) x), '[]'::jsonb));
end;
$$;

create or replace function marketing.portal_secure_send(p_session text, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  me record;
  s chat.secure_settings;
  t chat.tickets;
  m chat.secure_messages;
  r jsonb;
  v_ticket int := case when p_data->>'ticket' ~ '^[0-9]{1,9}$' then (p_data->>'ticket')::int end;
  v_password text; v_expiry text; v_burn text;
begin
  select * into me from marketing.portal_who(p_session);
  if me.w_preview then raise exception 'This is a preview, so nothing is sent or saved'; end if;
  s := chat.secure_settings_row(me.w_tenant);
  m.tenant_id := me.w_tenant; m.origin := 'portal'; m.portal_user := me.w_user;
  m.sender_name := left(regexp_replace(coalesce(nullif(btrim(me.w_name), ''), me.w_email), '[[:cntrl:]]+', ' ', 'g'), 200);
  if v_ticket is not null then
    if not s.portal_tickets then raise exception 'Secure messages are not switched on for requests'; end if;
    t := marketing.portal_secure_ticket(me.w_tenant, me.w_contact, me.w_email, v_ticket);
    if t.id is null then raise exception 'Request not found'; end if;
    if t.status = 'closed' then raise exception 'This request is closed. Send a new one first.'; end if;
    m.ticket_id := t.id;
    m.reference := left('Ticket #' || t.number || ' ' || t.subject, 200);
    v_password := s.ticket_password; v_expiry := s.ticket_expiry; v_burn := s.ticket_burn;
    -- The person looking after it, else the first address on the company's list, else the longest-standing owner
    select u.email, coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), marketing.company_name(me.w_tenant)) into m.recipient_email, m.recipient_name
      from auth.users u join public.tenant_members tm on tm.user_id = u.id and tm.tenant_id = me.w_tenant where u.id = t.assigned_to;
    if m.recipient_email is null then
      m.recipient_email := s.recipients->0->>'email';
      m.recipient_name := coalesce(s.recipients->0->>'name', marketing.company_name(me.w_tenant));
    end if;
    if m.recipient_email is null then
      select u.email into m.recipient_email from public.tenant_members tm join auth.users u on u.id = tm.user_id
        where tm.tenant_id = me.w_tenant and tm.role = 'owner' order by tm.created_at nulls last limit 1;
    end if;
    m.recipient_name := left(m.recipient_name, 120);
  else
    if not s.portal_page then raise exception 'Secure messages are not switched on here'; end if;
    -- Only ever an address the company put on its list
    select e into r from jsonb_array_elements(s.recipients) e where e->>'id' = p_data->>'recipient';
    if r is null then raise exception 'Choose who should get this message'; end if;
    m.recipient_email := r->>'email'; m.recipient_name := r->>'name';
    m.reference := nullif(left(btrim(coalesce(p_data->>'reference', '')), 200), '');
    v_password := s.page_password; v_expiry := s.page_expiry; v_burn := s.page_burn;
  end if;
  m.has_password := coalesce((p_data->>'has_password')::boolean, false);
  if v_password = 'required' and not m.has_password then raise exception 'Add a password to this message'; end if;
  if v_password = 'off' and m.has_password then raise exception 'Passwords are not used here. Reload the page and try again.'; end if;
  m.burn := case when v_burn = 'choose' then coalesce((p_data->>'burn')::boolean, s.default_burn) else s.default_burn end;
  m.expires_at := chat.secure_until(coalesce(case when v_expiry = 'choose' then p_data->>'days' end, s.default_days::text, 'never'));
  perform pg_advisory_xact_lock(hashtextextended('chat.secure:' || me.w_user::text, 0));
  if (select count(*) from chat.secure_messages where portal_user = me.w_user and created_at > now() - interval '1 day') >= 20 then
    raise exception 'You have sent 20 secure messages today, the most for one day';
  end if;
  return chat.secure_message_save(m, p_data);
end;
$$;

-- ---------- the public page (no login: link plus proof) ----------

-- What to show before opening. Changes nothing, so link scanners and previews do no harm.
create or replace function marketing.secure_message_look(p_token text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare m chat.secure_messages;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{32}$' then return jsonb_build_object('state', 'none'); end if;
  select * into m from chat.secure_messages where token_hash = marketing.sha(p_token);
  if not found then return jsonb_build_object('state', 'none'); end if;
  if chat.secure_state(m) <> 'active' then return jsonb_build_object('state', chat.secure_state(m)); end if;
  return jsonb_build_object('state', 'active', 'company', marketing.company_name(m.tenant_id), 'sender', m.sender_name,
    'logo', (select logo_url from marketing.settings where tenant_id = m.tenant_id and logo_url ~ '^https://'),
    'has_password', m.has_password, 'burn', m.burn, 'expires_at', m.expires_at, 'salt', m.salt);
end;
$$;

-- Hands over the scrambled text to whoever proves they hold the key (and the password). p_reader is a random value the
-- browser made up: a read-once message is tied to it, so only that browser can ask again if the answer got lost.
create or replace function marketing.secure_message_take(p_token text, p_proof text, p_password_proof text, p_reader text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare m chat.secure_messages; v_reader text; v_tries int; v_again boolean;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{32}$' or coalesce(p_reader, '') !~ '^[A-Za-z0-9_-]{22}$' then return jsonb_build_object('ok', false, 'state', 'none'); end if;
  v_reader := marketing.sha(p_reader);
  select * into m from chat.secure_messages where token_hash = marketing.sha(p_token) for update;
  if not found then return jsonb_build_object('ok', false, 'state', 'none'); end if;
  v_again := m.ended_at is null and m.claimed_by = v_reader and m.claimed_at > now() - interval '2 minutes';
  if not coalesce(v_again, false) and chat.secure_state(m) <> 'active' then return jsonb_build_object('ok', false, 'state', chat.secure_state(m)); end if;
  -- Without the key: refused, and nothing is counted, so half a link can't be used to lock the reader out
  if coalesce(p_proof, '') !~ '^[A-Za-z0-9_-]{43}$' or marketing.sha(p_proof) <> m.proof_hash then return jsonb_build_object('ok', false, 'state', 'badkey'); end if;
  if m.has_password then
    if m.locked_until > now() then return jsonb_build_object('ok', false, 'state', 'locked'); end if;
    if coalesce(p_password_proof, '') !~ '^[A-Za-z0-9_-]{43}$' or marketing.sha(p_password_proof) <> m.password_hash then
      v_tries := m.tries + 1;
      update chat.secure_messages set tries = case when v_tries >= 5 then 0 else v_tries end,
        locked_until = case when v_tries >= 5 then now() + interval '15 minutes' end where id = m.id;
      return jsonb_build_object('ok', false, 'state', case when v_tries >= 5 then 'locked' else 'wrong' end, 'tries_left', greatest(0, 5 - v_tries));
    end if;
  end if;
  if not coalesce(v_again, false) then
    update chat.secure_messages set views = views + 1, first_read_at = coalesce(first_read_at, now()), tries = 0, locked_until = null,
      claimed_by = case when burn then v_reader end, claimed_at = case when burn then now() end where id = m.id;
    if m.first_read_at is null and m.created_by is not null then
      perform revenue.notify(m.tenant_id, array[m.created_by], 'Your secure message was read',
        coalesce(m.reference, 'To ' || coalesce(m.recipient_name, m.recipient_email, 'someone with the link')), '/dashboard/chat/secure', 'secure-read:' || m.id);
    end if;
  end if;
  return jsonb_build_object('ok', true, 'ciphertext', m.ciphertext, 'iv', m.iv, 'burned', m.burn);
end;
$$;

-- The browser has the text on screen: remove ours now
create or replace function marketing.secure_message_done(p_token text, p_reader text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{32}$' or coalesce(p_reader, '') !~ '^[A-Za-z0-9_-]{22}$' then return; end if;
  select id into v_id from chat.secure_messages where token_hash = marketing.sha(p_token) and claimed_by = marketing.sha(p_reader) and ended_at is null for update;
  if v_id is not null then perform chat.secure_message_end(v_id, 'read'); end if;
end;
$$;

-- ---------- timer ----------

create or replace function chat.secure_messages_purge()
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform chat.secure_message_end(id, 'read') from chat.secure_messages where ended_at is null and claimed_at <= now() - interval '2 minutes';
  perform chat.secure_message_end(id, 'expired') from chat.secure_messages where ended_at is null and claimed_at is null and expires_at <= now();
  -- The list of who sent what to whom goes a year after the message ended; the line on the ticket stays
  delete from chat.secure_messages where ended_at < now() - interval '1 year';
end;
$$;

select cron.schedule('secure-messages-purge', '*/5 * * * *', 'select chat.secure_messages_purge()');

-- ---------- grants ----------

revoke all on function chat.secure_settings_row(uuid), chat.secure_message_end(uuid, text), chat.secure_message_mail(chat.secure_messages, text),
  chat.secure_message_save(chat.secure_messages, jsonb), chat.secure_until(text), chat.secure_view_check(uuid), chat.secure_messages_purge(),
  chat.secure_state(chat.secure_messages),
  marketing.portal_secure_ticket(uuid, uuid, text, int) from public, anon, authenticated;
revoke all on function chat.create_secure_message(uuid, jsonb), chat.list_secure_messages(uuid), chat.delete_secure_message(uuid, uuid),
  chat.get_secure_settings(uuid), chat.save_secure_settings(uuid, jsonb) from public, anon;
grant execute on function chat.create_secure_message(uuid, jsonb), chat.list_secure_messages(uuid), chat.delete_secure_message(uuid, uuid),
  chat.get_secure_settings(uuid), chat.save_secure_settings(uuid, jsonb) to authenticated;
revoke all on function marketing.portal_secure(text), marketing.portal_secure_send(text, jsonb), marketing.secure_message_look(text),
  marketing.secure_message_take(text, text, text, text), marketing.secure_message_done(text, text) from public;
grant execute on function marketing.portal_secure(text), marketing.portal_secure_send(text, jsonb), marketing.secure_message_look(text),
  marketing.secure_message_take(text, text, text, text), marketing.secure_message_done(text, text) to anon, authenticated;
