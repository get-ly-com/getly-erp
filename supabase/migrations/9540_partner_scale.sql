-- 9540: a partner network that runs itself with thousands of partners. On top of 9510.
--   * Applications are approved by rules. Only the odd ones wait for an admin, with the reason.
--   * Leads go only to partners who proved themselves: a paying customer of their own, or an admin said yes.
--   * Leads are shared out: a higher level and more wins bring more leads, but nobody gets all of them.
--   * Emails wait in a queue, go out 100 at a time, and are tried again when they fail.
--   * Money that looks wrong is held for an admin. The rest is paid in batches, one file for the bank or Wise.
--   * A partner can add staff. Only the owner can sign or change how they are paid.
-- Nothing here sends money. Undo: supabase/rollback/9540_partner_scale_down.sql

-- ------------------------------------------------------------------ Tables
alter table distribution.distributors
  add column kind text not null default 'reseller' check (kind in ('accountant', 'consultant', 'reseller', 'referrer', 'other')),
  add column review_reasons text[] not null default '{}', add column ip_hash text,
  add column leads_ok boolean not null default false,   -- may receive customers' leads
  add column missed_leads int not null default 0, add column last_lead_at timestamptz,
  add column win_rate numeric(5,4) not null default 0.5;
alter table distribution.leads add column checked_at timestamptz;
alter table distribution.autopilot_settings
  add column auto_approve boolean not null default true,
  add column auto_approve_daily int not null default 200 check (auto_approve_daily between 0 and 10000),
  add column min_payout numeric(14,2) not null default 25 check (min_payout between 0 and 1000),
  add column payout_wait_days int not null default 3 check (payout_wait_days between 0 and 30);

create table distribution.staff (
  id uuid primary key default gen_random_uuid(),
  distributor_id uuid not null references distribution.distributors(id) on delete cascade,
  email text not null check (length(email) <= 200), user_id uuid references auth.users(id) on delete set null,
  added_at timestamptz not null default now(), joined_at timestamptz, removed_at timestamptz   -- someone removed is kept, so their own company is still noticed
);
create unique index staff_email_uq on distribution.staff (distributor_id, lower(email)) where removed_at is null;
create unique index staff_user_uq on distribution.staff (user_id) where removed_at is null;
create index staff_lookup_idx on distribution.staff (lower(email)) where removed_at is null;

-- Something about a partner that a person should look at before money goes out. One row for each thing found, so a cleared one stays cleared.
create table distribution.flags (
  id uuid primary key default gen_random_uuid(),
  distributor_id uuid not null references distribution.distributors(id) on delete cascade,
  kind text not null check (kind in ('same_payout', 'own_company', 'many_refunds')), subject text not null, detail text not null,
  created_at timestamptz not null default now(), cleared_at timestamptz, cleared_by uuid, cleared_note text,
  unique (distributor_id, kind, subject)
);
create index flags_open_idx on distribution.flags (distributor_id) where cleared_at is null;

create table distribution.payout_batches (
  id uuid primary key default gen_random_uuid(), number int generated always as identity,
  currency char(3) not null, method text not null, payouts int not null, total numeric(14,2) not null,
  started_by uuid not null, started_at timestamptz not null default now(), finished_at timestamptz
);
-- account: the fingerprint of the account when the amount was locked. Another account after that is never paid.
alter table distribution.payouts add column batch_id uuid references distribution.payout_batches(id), add column account text,
  add column shown_at timestamptz;   -- when the admin was first given the account to pay. Never shown means never sent.
alter table distribution.payout_details add column fingerprint text;
-- The digits of a bank account, so other words around it make no difference. An email as it is.
create function distribution._print(p_text text) returns text language sql immutable set search_path = '' as $$
  select encode(extensions.digest(case when p_text !~ '@' and length(regexp_replace(p_text, '\D', '', 'g')) >= 6 then regexp_replace(p_text, '\D', '', 'g')
    else lower(regexp_replace(p_text, '[^A-Za-z0-9@.+_-]', '', 'g')) end, 'sha256'), 'hex')
$$;
update distribution.payout_details p set fingerprint = distribution._print(s.decrypted_secret)
  from vault.decrypted_secrets s where s.id = p.secret_id;

-- 9510 kept only the key. Now the email itself waits here until it is sent, then its text is removed.
alter table distribution.emails
  add column status text not null default 'sent' check (status in ('queued', 'sending', 'sent', 'failed')),
  add column to_email text, add column subject text, add column body text, add column queued_at timestamptz not null default now(),
  add column batch_id uuid, add column request_id bigint, add column split int not null default 0, add column priority int not null default 1, add column attempts int not null default 0,
  add column next_try_at timestamptz not null default now(), add column error text;

create index emails_waiting_idx on distribution.emails (priority, queued_at) where status in ('queued', 'sending');
create index emails_failed_idx on distribution.emails (queued_at) where status = 'failed';
create index leads_open_idx on distribution.leads (distributor_id) where status in ('routed', 'accepted');
create index deals_customer_idx on distribution.deals (country, lower(customer_name));
create index commissions_ready_idx on distribution.commissions (payable_at) where status = 'accrued' and payout_id is null;
create index commissions_payout_idx on distribution.commissions (payout_id) where payout_id is not null;
create index payouts_distributor_idx on distribution.payouts (distributor_id);
create index payouts_draft_idx on distribution.payouts (created_at) where status = 'draft';
create index payouts_batch_idx on distribution.payouts (batch_id) where batch_id is not null;
create index distributors_user_idx on distribution.distributors (user_id);
create index distributors_ip_idx on distribution.distributors (ip_hash, created_at) where ip_hash is not null;
create index autopilot_log_ran_idx on distribution.autopilot_log (ran_at);
create index autopilot_log_payout_idx on distribution.autopilot_log (subject_id, ran_at) where action = 'payout_details_changed';

alter table distribution.staff enable row level security;
alter table distribution.flags enable row level security;
alter table distribution.payout_batches enable row level security;
revoke all on distribution.staff, distribution.flags, distribution.payout_batches from public, anon, authenticated;

-- ------------------------------------------------------------------ Email queue
-- A name in an email: short, and without phone numbers
create function distribution._short(p text) returns text language sql immutable set search_path = '' as $$
  select left(btrim(regexp_replace(distribution._line(p), '\+?\d[\d\s().-]{5,}', ' ', 'g')), 60)
$$;
create function distribution._queue_email(p_partner uuid, p_key text, p_to text, p_who text, p_subject text, p_body text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_known boolean := exists (select 1 from distribution.distributors where id = p_partner and user_id is not null and lower(email) = lower(p_to));
begin
  if coalesce(p_to, '') = '' then return; end if;
  -- Until someone has signed in with an address it may be a stranger's: nothing typed by the applicant goes in the greeting, and it is sent
  -- after and apart from the others, so a bad address never delays them. Leads and security come first.
  insert into distribution.emails (key, distributor_id, status, priority, to_email, subject, body) values (p_key, p_partner, 'queued',
    case when not v_known then 2 when p_key like 'lead%' or p_key like 'payout-details:%' then 0 else 1 end, p_to, left(distribution._line(p_subject), 150),
    'Hello' || case when v_known then ' ' || distribution._short(p_who) else '' end || E',\n\n' || p_body || E'\n\nhttps://app.erpjoy.com/partners/portal\n\nThe ErpJoy team\nsupport@erpjoy.com')
  on conflict do nothing;
exception when others then
  insert into distribution.autopilot_log (action, subject_id, detail) values ('email_error', p_partner, jsonb_build_object('key', p_key, 'error', sqlerrm));
end $$;

-- As 9510, but the email waits in the queue instead of being sent at once and forgotten
create or replace function distribution._email(p_partner uuid, p_key text, p_subject text, p_body text) returns void
language plpgsql security definer set search_path = '' as $$
declare d record;
begin
  select email, coalesce(nullif(trim(contact_name), ''), company_name) as who into d from distribution.distributors where id = p_partner;
  perform distribution._queue_email(p_partner, p_key, d.email, d.who, p_subject, p_body);
end $$;

-- Every minute: read the answers to what was sent, then send the next ones. Up to 4 requests of up to 100 emails.
-- One bad address makes Resend refuse all 100, so those are sent again in tens and then one by one, and only the bad one fails.
-- A request that got no clear answer is repeated with the same Idempotency-Key, so nobody gets an email twice.
create function distribution._send_emails() returns int
language plpgsql security definer set search_path = '' as $$
declare k text; g record; v_keys text[]; v_batch uuid; v_split int; v_first int; v_req bigint; v_body jsonb; v_n int := 0;
begin
  if not exists (select 1 from distribution.emails where status in ('queued', 'sending')) then return 0; end if;
  if not pg_try_advisory_xact_lock(hashtext('distribution.emails')) then return 0; end if;

  for g in select e.batch_id, e.request_id, count(*) n, max(e.sent_at) as at from distribution.emails e where e.status = 'sending' group by e.batch_id, e.request_id loop
    declare r record;
    begin
      select status_code, coalesce(error_msg, left(content, 300)) as said into r from net._http_response where id = g.request_id;
      if not found and g.at > now() - interval '10 minutes' then continue; end if;
      if r.status_code between 200 and 299 then
        update distribution.emails set status = 'sent', body = null, error = null where batch_id = g.batch_id and status = 'sending';
      elsif r.status_code in (400, 422) and g.n = 1 then
        update distribution.emails set status = 'failed', error = r.said where batch_id = g.batch_id and status = 'sending';
      elsif r.status_code in (400, 422) then
        update distribution.emails set status = 'queued', split = least(split + 1, 2), batch_id = null, error = r.said where batch_id = g.batch_id and status = 'sending';
      else
        update distribution.emails set attempts = attempts + 1, status = case when attempts >= 11 then 'failed' else 'queued' end,
          next_try_at = now() + make_interval(mins => least(2 ^ attempts, 360)::int), error = coalesce(r.said, 'No answer') where batch_id = g.batch_id and status = 'sending';
      end if;
    end;
  end loop;

  select decrypted_secret into k from vault.decrypted_secrets where name = 'resend_api_key' limit 1;
  if coalesce(k, '') = '' then return 0; end if;
  for i in 1..4 loop
    select batch_id into v_batch from distribution.emails where status = 'queued' and batch_id is not null and next_try_at <= now() order by priority, queued_at limit 1;
    if v_batch is not null then
      select array_agg(key) into v_keys from distribution.emails where batch_id = v_batch and status = 'queued';
    else
      select split, priority into v_split, v_first from distribution.emails where status = 'queued' and batch_id is null order by (i > 2 and split = 2), priority, split, queued_at limit 1;   -- one by one never takes more than half
      exit when not found;
      select array_agg(key) into v_keys from (select key from distribution.emails where status = 'queued' and batch_id is null and split = v_split and priority = v_first
        order by queued_at limit case v_split when 0 then 100 when 1 then 10 else 1 end) q;
      v_batch := gen_random_uuid();
    end if;
    select jsonb_agg(jsonb_build_object('from', '"ErpJoy Partners" <support@erpjoy.com>', 'to', jsonb_build_array(to_email), 'subject', subject, 'text', body) order by key)
      into v_body from distribution.emails where key = any (v_keys);
    v_req := net.http_post(url := 'https://api.resend.com/emails/batch', body := v_body,
      headers := jsonb_build_object('Authorization', 'Bearer ' || k, 'Content-Type', 'application/json', 'Idempotency-Key', v_batch::text), timeout_milliseconds := 15000);
    update distribution.emails set status = 'sending', batch_id = v_batch, request_id = v_req, sent_at = now() where key = any (v_keys);
    v_n := v_n + cardinality(v_keys);
  end loop;
  return v_n;
end $$;

-- As 9510, with what is needed before leads start
create or replace function distribution._welcome_email() returns trigger
language plpgsql security definer set search_path = '' as $$
declare t record;
begin
  select name, commission_pct, recurring_pct into t from distribution.tiers where code = new.tier;
  perform distribution._email(new.id, 'welcome:' || new.id, 'Welcome to the ErpJoy partner network',
    'You are approved as a ' || t.name || '. You earn ' || t.commission_pct || '% of what each customer pays in their first year'
    || case when t.recurring_pct > 0 then ' and ' || t.recurring_pct || '% after that' else '' end || E'.\n\nSign in to your partner portal with this email address. A short checklist gets you ready:\n'
    || E'1. Read and accept the partner agreement.\n2. Say how you want to be paid.\n3. Read the training.\n4. List ten businesses you know.\n5. Give your first demo.\n\nYou can share your own partner link as soon as you accept the agreement. We send you leads after your first customer pays.');
  return new;
end $$;

-- ------------------------------------------------------------------ Applications
create function distribution._host(p_url text) returns text language sql immutable set search_path = '' as $$
  select nullif(lower(substring(coalesce(p_url, '') from '^(?:https?://)?(?:www\.)?([^/:?#\s]+)')), '')
$$;

-- Where the caller is, as the gateway saw it. A visitor can write x-forwarded-for themselves, so it is only the last choice.
create function distribution._visitor() returns text language plpgsql stable set search_path = '' as $$
declare h jsonb := nullif(current_setting('request.headers', true), '')::jsonb; v text := coalesce(h->>'cf-connecting-ip', h->>'x-forwarded-for', 'none');
begin
  -- One home or office has a whole /64 of version 6 addresses
  begin if family(v::inet) = 6 then return host(network(set_masklen(v::inet, 64))); end if; exception when others then null; end;
  return v;
end $$;

-- As 6910, but anyone who looks fine starts as a referral partner at once. They can share a link and earn when
-- a customer pays, but see no leads yet, so the score is kept to look at and no longer stops anyone.
create or replace function distribution.apply(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_country text := upper(trim(coalesce(p->>'country', '')));
  v_email text := lower(trim(coalesce(p->>'email', '')));
  v_name text := distribution._plain(p->>'company_name');
  v_kind text := case when p->>'kind' in ('accountant', 'consultant', 'reseller', 'referrer') then p->>'kind' else 'other' end;
  v_phone text := regexp_replace(coalesce(p->>'phone', ''), '\D', '', 'g');
  v_host text := distribution._host(p->>'website');
  v_staff int := least(greatest(coalesce((p->>'sales_staff')::int, 0), 0), 10000);
  v_clients int := least(greatest(coalesce((p->>'current_clients')::int, 0), 0), 1000000);
  v_trades text[] := coalesce(array(select left(x, 100) from jsonb_array_elements_text(coalesce(p->'trades','[]'::jsonb)) x limit 20), '{}');
  v_ip_hash text := encode(extensions.digest(distribution._visitor(), 'sha256'), 'hex');
  s distribution.autopilot_settings; v_score int; v_id uuid; v_status text; v_n int; v_why text[] := '{}';
begin
  if length(v_name) < 2 then raise exception 'Please enter your company name'; end if;
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v_email) > 200 then raise exception 'Please enter a valid email'; end if;
  if v_country !~ '^[A-Z]{2}$' then raise exception 'Please choose your country'; end if;

  insert into distribution.apply_throttle (ip_hash, n) values (v_ip_hash, 1)
  on conflict (day, ip_hash) do update set n = distribution.apply_throttle.n + 1 returning n into v_n;
  if v_n > 5 then raise exception 'Too many applications today. Please try again tomorrow.'; end if;

  if exists (select 1 from distribution.distributors where lower(email) = v_email) then
    return jsonb_build_object('status', 'already_applied');
  end if;

  v_score := least(100, least(v_staff, 20) * 2 + least(v_clients / 10, 30) + case when v_host is not null then 10 else 0 end
    + case when coalesce(p->>'erp_experience','') in ('yes','true') then 15 else 0 end + least(coalesce(array_length(v_trades, 1), 0) * 3, 15));

  select * into s from distribution.autopilot_settings;
  -- Two applications at the same moment would each miss the other
  perform pg_advisory_xact_lock(hashtext('distribution.apply'));
  if not s.auto_approve then v_why := v_why || 'approval_by_hand'::text; end if;
  if v_host is not null and exists (select 1 from distribution.distributors where distribution._host(website) = v_host) then v_why := v_why || 'same_website'::text; end if;
  if length(v_phone) >= 7 and exists (select 1 from distribution.distributors where regexp_replace(coalesce(phone, ''), '\D', '', 'g') = v_phone) then v_why := v_why || 'same_phone'::text; end if;
  if exists (select 1 from distribution.distributors where lower(company_name) = lower(v_name) and home_country = v_country) then v_why := v_why || 'same_name'::text; end if;
  if (select count(*) from distribution.distributors where ip_hash = v_ip_hash and created_at > now() - interval '30 days') >= 2 then v_why := v_why || 'same_connection'::text; end if;
  if cardinality(v_why) = 0 and (select count(*) from distribution.autopilot_log where ran_at >= date_trunc('day', now()) and action = 'application' and detail->>'status' = 'active') >= s.auto_approve_daily then
    v_why := v_why || 'daily_limit'::text; end if;
  v_status := case when cardinality(v_why) = 0 then 'active' else 'vetting' end;

  insert into distribution.distributors (company_name, contact_name, email, phone, website, home_country, trades, status, fit_score, last_activity_at, notes, kind, review_reasons, ip_hash)
  values (v_name, left(distribution._plain(p->>'contact_name'), 200), v_email, left(p->>'phone', 50), left(p->>'website', 300), v_country,
    v_trades, v_status, v_score, now(), left(p->>'pitch', 2000), v_kind, v_why, v_ip_hash)
  returning id into v_id;
  if v_status = 'active' then insert into distribution.territories (distributor_id, country) values (v_id, v_country); end if;
  insert into distribution.autopilot_log (action, subject_id, detail)
    values ('application', v_id, jsonb_build_object('country', v_country, 'score', v_score, 'status', v_status, 'why', v_why));
  return jsonb_build_object('status', case when v_status = 'active' then 'approved' else 'in_review' end);
end $$;

-- ------------------------------------------------------------------ Who is signed in
-- As 6925, and staff who said yes to an owner
create or replace function distribution._me() returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_email text;
begin
  if auth.uid() is null then raise exception 'Please sign in' using errcode = '42501'; end if;
  select id into v_id from distribution.distributors where user_id = auth.uid() and status in ('active','paused','dormant');
  if v_id is not null then return v_id; end if;
  select f.distributor_id into v_id from distribution.staff f join distribution.distributors d on d.id = f.distributor_id
    where f.user_id = auth.uid() and f.removed_at is null and d.status in ('active','paused','dormant');
  if v_id is not null then return v_id; end if;

  select lower(email) into v_email from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if v_email is null then raise exception 'Not a distributor account' using errcode = '42501'; end if;
  update distribution.distributors set user_id = auth.uid(), updated_at = now()
    where lower(email) = v_email and user_id is null and status in ('active','paused','dormant') returning id into v_id;
  if v_id is null then raise exception 'Not a distributor account' using errcode = '42501'; end if;
  return v_id;
end $$;

create function distribution._me_owner() returns uuid language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  if not exists (select 1 from distribution.distributors where id = v and user_id = auth.uid()) then
    raise exception 'Only the owner of this partner account can do that' using errcode = '42501'; end if;
  return v;
end $$;

-- As 6925, and being here starts their leads again
create or replace function distribution._touch(p_id uuid) returns void
language sql security definer set search_path = '' as $$
  update distribution.distributors set last_activity_at = now(), missed_leads = 0,
    status = case when status = 'dormant' then 'active' else status end where id = p_id;
$$;

create function distribution.portal_team() returns jsonb language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  return jsonb_build_object('owner', exists (select 1 from distribution.distributors where id = v and user_id = auth.uid()),
    'kind', (select kind from distribution.distributors where id = v), 'min_payout', (select min_payout from distribution.autopilot_settings),
    'staff', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'email', email, 'joined', joined_at is not null) order by added_at), '[]') from distribution.staff where distributor_id = v and removed_at is null and (joined_at is not null or added_at > now() - interval '14 days')));
end $$;

-- Invitations for the person signed in. Nobody joins a partner without saying yes, and an invitation never stands in the way of their own application.
create function distribution.portal_invites() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'partner', d.company_name) order by f.added_at), '[]')
    from distribution.staff f join distribution.distributors d on d.id = f.distributor_id join auth.users u on lower(u.email) = lower(f.email)
   where u.id = auth.uid() and u.email_confirmed_at is not null and f.joined_at is null and f.removed_at is null and f.added_at > now() - interval '14 days' and d.status in ('active','paused','dormant')
$$;
create function distribution.portal_join(p_invite uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists (select 1 from jsonb_array_elements(distribution.portal_invites()) x where x->>'id' = p_invite::text) then
    raise exception 'This invitation has ended. Ask for a new one.' using errcode = '42501'; end if;
  if exists (select 1 from distribution.distributors where user_id = auth.uid()) or exists (select 1 from distribution.staff where user_id = auth.uid() and removed_at is null) then
    raise exception 'You already have a partner account'; end if;
  update distribution.staff set user_id = auth.uid(), joined_at = now() where id = p_invite and joined_at is null and removed_at is null;
end $$;

-- add: p_value is an email. remove: p_value is the id. leave: for staff, and takes nothing.
create function distribution.portal_team_change(p_action text, p_value text) returns void language plpgsql security definer set search_path = '' as $$
declare v uuid := case when p_action = 'leave' then distribution._me() else distribution._me_owner() end; v_email text := lower(btrim(coalesce(p_value, ''))); v_id uuid;
begin
  if p_action = 'leave' then
    update distribution.staff set removed_at = now() where user_id = auth.uid() and distributor_id = v and removed_at is null;
    if not found then raise exception 'The owner cannot leave. Email support@erpjoy.com to close the account.'; end if;
  elsif p_action = 'add' then
    if not distribution._agreed(v) then raise exception 'Accept the partner agreement first'; end if;
    if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v_email) > 200 then raise exception 'Enter a valid email'; end if;
    perform 1 from distribution.distributors where id = v for update;
    if (select count(*) from distribution.staff where distributor_id = v and removed_at is null) >= 25 then raise exception 'You can add up to 25 people'; end if;
    -- Adding and removing people is no way to send emails to strangers
    if (select count(*) from distribution.emails where distributor_id = v and key like 'team:%' and queued_at > now() - interval '1 day') >= 25 then raise exception 'Too many invitations today. Try again tomorrow.'; end if;
    delete from distribution.staff where distributor_id = v and lower(email) = v_email and joined_at is null;   -- a new invitation in place of an old one
    insert into distribution.staff (distributor_id, email) values (v, v_email) on conflict do nothing returning id into v_id;
    if v_id is null then raise exception 'That person is already on your team'; end if;
    perform distribution._queue_email(v, 'team:' || v_id, v_email, 'there', 'An invitation to an ErpJoy partner account',
      distribution._short((select company_name from distribution.distributors where id = v)) || E' invited you to work in their ErpJoy partner account.\n\nSign in with this email address within 14 days and choose to join. If you did not expect this, you can ignore it.');
  elsif p_action = 'remove' then
    update distribution.staff set removed_at = now() where id::text = p_value and distributor_id = v and removed_at is null;
    if not found then raise exception 'That person is no longer on your team'; end if;
  else raise exception 'Unknown action';
  end if;
  insert into distribution.autopilot_log (action, subject_id) values ('team_' || p_action, v);
end $$;

-- As 9510, but only the owner signs for the company
create or replace function distribution.portal_agree(p_version int, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me_owner(); v_name text := distribution._plain(p_name);
begin
  if p_version is distinct from (select max(id) from distribution.agreement_versions where published_at is not null) then raise exception 'The agreement has changed. Reload the page and read it again.'; end if;
  if length(v_name) < 2 then raise exception 'Type your full name'; end if;
  insert into distribution.agreements (distributor_id, version, signed_name, signed_by, tier, commission_pct, recurring_pct)
  select v, p_version, v_name, auth.uid(), t.name, t.commission_pct, t.recurring_pct from distribution.distributors d join distribution.tiers t on t.code = d.tier where d.id = v
  on conflict do nothing;
  perform distribution._touch(v);
end $$;

-- As 9510, but only the owner, and it keeps a fingerprint so two partners with one account are noticed
create or replace function distribution.portal_payout_details(p_method text, p_name text, p_details text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me_owner(); v_text text := btrim(coalesce(p_details, '')); v_name text := distribution._plain(p_name); v_secret uuid; v_hint text; v_print text;
begin
  if not distribution._agreed(v) then raise exception 'Accept the partner agreement first'; end if;
  if coalesce(p_method, '') not in ('bank', 'wise', 'paypal') then raise exception 'Choose how you want to be paid'; end if;
  if length(v_name) < 2 then raise exception 'Enter the name on the account'; end if;
  if p_method = 'bank' and length(v_text) not between 8 and 500 then raise exception 'Enter the bank name and account number or IBAN'; end if;
  if p_method <> 'bank' and v_text !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter the email address of your account'; end if;
  v_hint := case when p_method = 'bank' then 'ends in ' || right(regexp_replace(v_text, '[^A-Za-z0-9]', '', 'g'), 4) else left(v_text, 2) || '…' || substring(v_text from '@.*$') end;
  v_print := distribution._print(v_text);
  perform 1 from distribution.distributors where id = v for update;
  if (select count(*) from distribution.autopilot_log where subject_id = v and action = 'payout_details_changed' and ran_at > now() - interval '1 day') >= 5 then raise exception 'You changed this a few times today. Try again tomorrow.'; end if;
  select secret_id into v_secret from distribution.payout_details where distributor_id = v;
  if v_secret is null then v_secret := vault.create_secret(v_text, 'partner_payout_' || v);
  else perform vault.update_secret(v_secret, v_text); end if;
  insert into distribution.payout_details (distributor_id, method, account_name, hint, secret_id, fingerprint) values (v, p_method, v_name, v_hint, v_secret, v_print)
  on conflict (distributor_id) do update set method = excluded.method, account_name = excluded.account_name, hint = excluded.hint, fingerprint = excluded.fingerprint, changed_at = now();
  insert into distribution.autopilot_log (action, subject_id) values ('payout_details_changed', v);
  perform distribution._email(v, 'payout-details:' || v || ':' || extract(epoch from clock_timestamp()), 'Your payout details were changed',
    'The details we use to pay your commission were changed just now. If this was not you, reply to this email at once.');
  perform distribution._touch(v);
end $$;

-- As 9470, and the partner's staff can't refer their own company either
create or replace function distribution.claim_referral(p_tenant uuid, p_code text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare d record; v_name text;
begin
  if auth.uid() is null or not exists (
    select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid()) then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;
  -- Only a brand-new company can be claimed (stops later self-attribution)
  if (select created_at from public.tenants where id = p_tenant) < now() - interval '1 day' then return false; end if;
  select id, user_id, email into d from distribution.distributors
    where ref_code = lower(trim(coalesce(p_code, ''))) and status in ('active','paused','dormant');
  if d.id is null then return false; end if;
  -- A partner can't refer their own company
  if d.user_id = auth.uid() or exists (select 1 from distribution.staff f join auth.users u on u.id = auth.uid() where f.distributor_id = d.id and (f.user_id = u.id or lower(f.email) = lower(u.email))) or exists (select 1 from auth.users where id = auth.uid() and lower(email) = lower(d.email)) then return false; end if;
  if exists (select 1 from distribution.deals where tenant_id = p_tenant) then return false; end if;
  select coalesce(nullif(trim(name), ''), 'New company') into v_name from public.tenants where id = p_tenant;
  insert into distribution.deals (distributor_id, customer_name, country, tenant_id, source, protected_until)
  values (d.id, v_name,
    coalesce((select upper(country) from core.tenant_countries where tenant_id = p_tenant and is_home limit 1), 'XX'),
    p_tenant, 'referral', now() + interval '365 days')
  on conflict do nothing;
  -- Stop the sign-up feed offering this company to another partner
  delete from distribution.leads where tenant_id = p_tenant and status in ('new','routed','returned');
  perform distribution._touch(d.id);
  insert into distribution.autopilot_log (action, subject_id, detail)
    values ('referral_signup', p_tenant, jsonb_build_object('distributor', d.id));
  return true;
end $$;

-- As 9510, but staff do not see the account the money goes to
create or replace function distribution.portal_work() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me(); v_days int := (select rescue_stale_days from distribution.autopilot_settings); v_latest int := (select max(id) from distribution.agreement_versions where published_at is not null);
begin
  return jsonb_build_object(
    'start', distribution._start(v), 'leads_ok', (select leads_ok from distribution.distributors where id = v),
    'agreement', (select jsonb_build_object('version', a.id, 'body', a.body, 'published_at', a.published_at,
        'signed', (select jsonb_build_object('name', g.signed_name, 'at', g.signed_at) from distribution.agreements g where g.distributor_id = v and g.version = a.id))
      from distribution.agreement_versions a where a.id = v_latest),
    'payout', (select jsonb_build_object('method', method, 'account_name', account_name, 'hint', hint, 'changed_at', changed_at) from distribution.payout_details where distributor_id = v
      and exists (select 1 from distribution.distributors where id = v and user_id = auth.uid())),
    'lead_days', v_days,
    'leads', (select coalesce(jsonb_object_agg(id, routed_at + make_interval(days => v_days)), '{}') from distribution.leads where distributor_id = v and status = 'routed'),
    'deals', (select coalesce(jsonb_object_agg(dl.id, jsonb_build_object('next_step', dl.next_step, 'next_on', dl.next_on, 'lost_reason', dl.lost_reason, 'lost_note', dl.lost_note,
        'lead', dl.lead_id is not null, 'intro_asked', l.intro_asked_at is not null, 'declined', dl.tenant_id is not null and distribution._declined(dl.tenant_id),
        'contact', (select jsonb_build_object('name', c.name, 'email', c.email) from distribution.partner_contacts c
          where c.tenant_id = dl.tenant_id and dl.stage <> 'lost' and distribution._agreed(v)))), '{}')
      from distribution.deals dl left join distribution.leads l on l.id = dl.lead_id and l.distributor_id = v where dl.distributor_id = v),
    'prospects', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'business', business, 'trade', trade, 'contacted', contacted_at is not null, 'deal', deal_id is not null) order by created_at), '[]')
      from distribution.prospects where distributor_id = v));
end $$;

-- ------------------------------------------------------------------ Leads
create function distribution._held(p_partner uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from distribution.flags where distributor_id = p_partner and cleared_at is null)
$$;

-- As 9510, but shared out. A partner's share grows with their level and how often they win: level 4 holds about four times
-- the open leads of level 1, not all of them. Someone who let three leads go by gets no more until they come back to the portal.
create or replace function distribution._best_distributor(p_country char(2), p_trade text, p_tried uuid[]) returns uuid
language sql stable security definer set search_path = '' as $$
  select d.id
  from distribution.distributors d
  join distribution.territories t on t.distributor_id = d.id and t.country = p_country and (t.trade is null or t.trade = p_trade)
  join distribution.tiers tr on tr.code = d.tier
  cross join lateral (select count(*) n from distribution.leads l where l.distributor_id = d.id and l.status in ('routed','accepted')) o
  where d.status = 'active' and d.leads_ok and d.trained_at is not null and d.missed_leads < 3 and o.n < d.capacity and d.id <> all (p_tried)
    and exists (select 1 from distribution.agreements g where g.distributor_id = d.id)
    and not exists (select 1 from distribution.flags f where f.distributor_id = d.id and f.cleared_at is null)
  order by t.exclusive desc, (o.n + 1) / (tr.rank * greatest(d.win_rate, 0.05)), d.last_lead_at nulls first, d.id
  limit 1
$$;

-- As 9510, 500 leads at a time. Those that waited longest without being looked at come first, so leads from a country with no partner never block the rest.
create or replace function distribution._run_leads() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s distribution.autopilot_settings; r record; v_target uuid; v_routed int := 0; v_rescued int := 0; v_by timestamptz;
begin
  select * into s from distribution.autopilot_settings;
  -- 1. Take back what nobody accepted in time
  for r in select id, distributor_id from distribution.leads
    where status = 'routed' and routed_at < now() - make_interval(days => s.rescue_stale_days) for update skip locked loop
    update distribution.leads set status = 'returned', distributor_id = null, tried = array_append(tried, r.distributor_id) where id = r.id;
    update distribution.distributors set missed_leads = missed_leads + 1 where id = r.distributor_id;
    insert into distribution.autopilot_log (action, subject_id, detail) values ('lead_rescued', r.id, jsonb_build_object('from', r.distributor_id));
    v_rescued := v_rescued + 1;
  end loop;
  -- 2. Offer new and returned leads, and tell the partner
  if s.route_leads then
    v_by := now() + make_interval(days => s.rescue_stale_days);
    for r in select id, company_name, country, trade, tried from distribution.leads where status in ('new','returned') order by checked_at nulls first, created_at limit case when auth.uid() is null then 500 else 50 end for update skip locked loop
      v_target := distribution._best_distributor(r.country, r.trade, r.tried);
      if v_target is null then update distribution.leads set checked_at = now() where id = r.id; continue; end if;
      update distribution.leads set distributor_id = v_target, status = 'routed', routed_at = now(), checked_at = null where id = r.id;
      update distribution.distributors set last_lead_at = clock_timestamp() where id = v_target;
      insert into distribution.autopilot_log (action, subject_id, detail) values ('lead_routed', r.id, jsonb_build_object('distributor', v_target));
      perform distribution._email(v_target, 'lead:' || r.id || ':' || v_target, 'New lead: ' || r.company_name,
        'We have a lead for you: ' || distribution._line(r.company_name) || ', country ' || r.country || E'.\n\nAccept it in your portal by '
        || to_char(v_by at time zone 'UTC', 'FMDD FMMonth YYYY, HH24:MI') || E' UTC. After that it goes to another partner.');
      v_routed := v_routed + 1;
    end loop;
  end if;
  -- 3. One reminder when half the time has gone
  for r in select l.id, l.company_name, l.distributor_id, l.routed_at from distribution.leads l
    where l.status = 'routed' and l.routed_at < now() - make_interval(hours => s.rescue_stale_days * 12)
      and not exists (select 1 from distribution.emails e where e.key = 'lead-reminder:' || l.id || ':' || l.distributor_id) loop
    perform distribution._email(r.distributor_id, 'lead-reminder:' || r.id || ':' || r.distributor_id, 'Still waiting for you: ' || r.company_name,
      distribution._line(r.company_name) || ' is still waiting. Accept it by '
      || to_char((r.routed_at + make_interval(days => s.rescue_stale_days)) at time zone 'UTC', 'FMDD FMMonth YYYY, HH24:MI') || ' UTC, or pass it on if you are busy.');
  end loop;
  return jsonb_build_object('routed', v_routed, 'rescued', v_rescued);
end $$;

-- ------------------------------------------------------------------ Every night
-- What a person should look at before money goes out
create function distribution._run_checks() returns int
language plpgsql security definer set search_path = '' as $$
declare v_a int; v_b int; v_c int;
begin
  insert into distribution.flags (distributor_id, kind, subject, detail)
  select p.distributor_id, 'same_payout', p.fingerprint, 'Gave the same account as ' || string_agg(d.company_name, ', ' order by d.company_name)
    from distribution.payout_details p join distribution.payout_details o on o.fingerprint = p.fingerprint and (o.changed_at, o.distributor_id) < (p.changed_at, p.distributor_id)   -- the one who gave it first is not stopped by someone copying it
    join distribution.distributors d on d.id = o.distributor_id group by p.distributor_id, p.fingerprint
  on conflict do nothing;
  get diagnostics v_a = row_count;

  -- An accountant is often a member of a customer's company, so only owning it counts
  insert into distribution.flags (distributor_id, kind, subject, detail)
  select distinct on (dl.distributor_id, dl.tenant_id) dl.distributor_id, 'own_company', dl.tenant_id::text, 'The customer ' || dl.customer_name || ' looks like the partner''s own company'
    from distribution.deals dl join distribution.distributors d on d.id = dl.distributor_id
    join public.tenant_members m on m.tenant_id = dl.tenant_id and m.role = 'owner' join auth.users u on u.id = m.user_id
   where dl.stage = 'won' and (m.user_id = d.user_id or lower(u.email) = lower(d.email)
      or exists (select 1 from distribution.staff f where f.distributor_id = d.id and (f.user_id = m.user_id or lower(f.email) = lower(u.email)))
      or (lower(split_part(u.email, '@', 2)) = lower(split_part(d.email, '@', 2)) and lower(split_part(d.email, '@', 2)) <> all (array['gmail.com', 'googlemail.com', 'outlook.com', 'hotmail.com',
        'hotmail.co.uk', 'live.com', 'msn.com', 'yahoo.com', 'yahoo.co.uk', 'yahoo.co.in', 'ymail.com', 'icloud.com', 'me.com', 'mac.com', 'aol.com', 'proton.me', 'protonmail.com', 'gmx.com', 'gmx.de',
        'gmx.net', 'web.de', 'mail.com', 'mail.ru', 'yandex.ru', 'yandex.com', 'qq.com', '163.com', '126.com', 'zoho.com', 'btinternet.com', 'orange.fr', 'free.fr', 'libero.it', 't-online.de', 'naver.com'])))
  on conflict do nothing;
  get diagnostics v_b = row_count;

  -- The subject counts every refund ever, so a check that was closed opens again only after a new one
  insert into distribution.flags (distributor_id, kind, subject, detail)
  select distributor_id, 'many_refunds', ever::text, refunded || ' of ' || total || ' customer payments were refunded in the last 12 months' from (
    select r.distributor_id, count(*) filter (where recent) total, count(*) filter (where recent and refunded) refunded, count(*) filter (where refunded) ever from (
      select c.distributor_id, c.period > current_date - interval '12 months' recent,
        c.refund_cancelled or exists (select 1 from distribution.commissions a where a.adjusts = c.id and a.amount < 0) refunded
        from distribution.commissions c where c.invoice is not null) r group by r.distributor_id) q
   where total >= 3 and refunded * 3 >= total and not exists (select 1 from distribution.flags f where f.distributor_id = q.distributor_id and f.kind = 'many_refunds' and f.cleared_at is null)
  on conflict do nothing;
  get diagnostics v_c = row_count;
  return v_a + v_b + v_c;
end $$;

-- A partner stuck on a step hears about that one step after 3, 10 and 30 days, then no more
create function distribution._run_nudges() returns int
language plpgsql security definer set search_path = '' as $$
declare r record; v_n int := 0; v_ready boolean := exists (select 1 from distribution.agreement_versions where published_at is not null); v_step text;
begin
  for r in select d.id, d.user_id, d.after, distribution._start(d.id) as s from (
      select id, user_id, case when age >= 30 then 30 when age >= 10 then 10 else 3 end as after, age from (
        select id, user_id, current_date - welcomed_at::date as age from distribution.distributors where status = 'active' and welcomed_at is not null) x where age between 3 and 36) d
      where d.age < d.after + 7 and (d.user_id is not null or d.after = 3)   -- an address nobody signed in with gets one reminder, no more
        and not exists (select 1 from distribution.emails e where e.key = 'nudge:' || d.after || ':' || d.id) loop
    v_step := case when r.user_id is null then 'Sign in to your partner portal with this email address. There is no password: we email you a link.'
      when v_ready and not (r.s->>'agreed')::boolean then 'Read and accept the partner agreement. Then you can share your partner link and earn.'
      when not (r.s->>'trained')::boolean then 'Read the training. It takes about ten minutes, and shows you how to win your first customer.'
      when v_ready and not (r.s->>'payout')::boolean then 'Tell us how you want to be paid, so your first commission is not held up.'
      when (r.s->>'listed')::int < 10 then 'List ten businesses where you know the owner. That is where most first customers come from.'
      when not (r.s->>'demo')::boolean then 'Give your first demo. Pick one business from your list and show them ErpJoy for 15 minutes.' end;
    continue when v_step is null;
    perform distribution._email(r.id, 'nudge:' || r.after || ':' || r.id, 'Your next step as an ErpJoy partner',
      v_step || E'\n\nStuck? Reply to this email and we will help. If you no longer want to be a partner, reply and we will close your account.');
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

create function distribution.run_scale_daily() returns void language plpgsql security definer set search_path = '' as $$
begin
  if not (select enabled from distribution.autopilot_settings) then return; end if;
  -- One win and one loss are added to everyone, so a new partner starts in the middle
  update distribution.distributors d set win_rate = q.rate from (
    select distributor_id, (count(*) filter (where stage = 'won') + 1)::numeric / (count(*) filter (where stage in ('won', 'lost')) + 2) as rate
      from distribution.deals group by distributor_id) q where q.distributor_id = d.id and d.win_rate is distinct from round(q.rate, 4);
  perform distribution._run_checks();
  -- A customer of their own who still pays opens the leads
  update distribution.distributors d set leads_ok = true where not leads_ok and status = 'active'
    and not exists (select 1 from distribution.flags f where f.distributor_id = d.id and f.cleared_at is null)
    and exists (select 1 from distribution.commissions c join distribution.deals x on x.id = c.deal_id where c.distributor_id = d.id and c.status <> 'clawed_back' and c.amount > 0
      and c.payable_at <= now() and x.source <> 'lead');
  perform distribution._run_nudges();
  delete from distribution.apply_throttle where day < current_date - 7;
  delete from distribution.autopilot_log where ran_at < now() - interval '1 year';
end $$;
create function distribution.run_emails() returns void language sql security definer set search_path = '' as $$ select distribution._send_emails() $$;

-- ------------------------------------------------------------------ Payouts
-- As 9510, in one go for everyone, without partners who are held and without small change
create or replace function distribution.admin_build_payouts() returns integer
language plpgsql security definer set search_path = '' as $$
declare v_n int; v_min numeric;
begin
  perform distribution._guard();
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  perform distribution._run_checks();
  select min_payout into v_min from distribution.autopilot_settings;
  with ready as (
    select c.id, c.distributor_id, c.currency, c.amount from distribution.commissions c
     where c.status = 'accrued' and (c.invoice is not null or c.adjusts is not null) and c.payout_id is null and c.payable_at <= now() and c.amount <> 0
       and exists (select 1 from distribution.payout_details p where p.distributor_id = c.distributor_id)
       and not exists (select 1 from distribution.flags f where f.distributor_id = c.distributor_id and f.cleared_at is null) for update of c
  ), made as (
    insert into distribution.payouts (distributor_id, amount, currency)
    select distributor_id, sum(amount), currency from ready group by distributor_id, currency
    having sum(amount) > 0 and (sum(amount) >= v_min or currency not in ('USD', 'EUR', 'GBP'))   -- the minimum is a dollar-sized number
    returning id, distributor_id, currency
  ), lines as (
    update distribution.commissions c set payout_id = m.id, status = 'approved' from ready r join made m on m.distributor_id = r.distributor_id and m.currency = r.currency where c.id = r.id returning 1
  ) select count(*) into v_n from made;
  perform sysadmin.log('partner_payouts_built', null, null, jsonb_build_object('payouts', v_n));
  return v_n;
end $$;

-- As 9470, and never for a partner who is held
create or replace function distribution.admin_lock_payout(p_id uuid, p_amount numeric) returns void
language plpgsql security definer set search_path = '' as $$
declare p distribution.payouts;
begin
  perform sysadmin.require_admin();
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  select * into p from distribution.payouts where id = p_id for update;
  if not found then raise exception 'Payout not found'; end if;
  if p.status <> 'draft' then raise exception 'This payout is already %', case p.status when 'approved' then 'being sent' else p.status end; end if;
  if distribution._held(p.distributor_id) then raise exception 'This partner is held. Look at the check under Needs you first.'; end if;
  if p.amount is distinct from p_amount then raise exception 'This payout changed to % %. Nothing was locked. Reload the page.', p.amount, p.currency; end if;
  if (select changed_at from distribution.payout_details where distributor_id = p.distributor_id) > now() - make_interval(days => (select payout_wait_days from distribution.autopilot_settings)) then
    raise exception 'This partner changed their payout details in the last days. Wait, so the real owner has time to tell us if it was not them.'; end if;
  update distribution.payouts set status = 'approved', account = (select fingerprint from distribution.payout_details where distributor_id = p.distributor_id) where id = p_id;
  perform sysadmin.log('partner_payout_locked', null, null, jsonb_build_object('payout', p_id, 'partner', p.distributor_id, 'amount', p.amount, 'currency', p.currency));
end $$;

-- As 9510, but never an account given after the amount was locked
create or replace function distribution.admin_payout_details(p_payout uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v jsonb; v_partner uuid; v_same boolean;
begin
  perform distribution._guard();
  if (select status = 'draft' from distribution.payouts where id = p_payout) then raise exception 'Start the payment first'; end if;
  select p.distributor_id, p.account is null or p.account = d.fingerprint, jsonb_build_object('method', d.method, 'account_name', d.account_name, 'details', s.decrypted_secret, 'changed_at', d.changed_at) into v_partner, v_same, v
    from distribution.payouts p join distribution.payout_details d on d.distributor_id = p.distributor_id join vault.decrypted_secrets s on s.id = d.secret_id where p.id = p_payout;
  if v is null then raise exception 'This partner has not said how to pay them'; end if;
  if not v_same then raise exception 'The account was changed after this payment was started. Mark it as not sent. It goes in a later payout.'; end if;
  update distribution.payouts set shown_at = now() where id = p_payout and shown_at is null;
  perform sysadmin.log('partner_payout_details_seen', null, null, jsonb_build_object('partner', v_partner, 'payout', p_payout));
  return v;
end $$;

-- Drafts that can go in the next batch, up to 500 for each currency and way to pay. Details changed in the last days wait, in case someone else changed them.
create function distribution._batch_ready() returns table (id uuid, currency char(3), method text, amount numeric)
language sql stable security definer set search_path = '' as $$
  select id, currency, method, amount from (
    select p.id, p.currency, d.method, p.amount, row_number() over (partition by p.currency, d.method order by p.created_at, p.id) n
      from distribution.payouts p join distribution.payout_details d on d.distributor_id = p.distributor_id
     where p.status = 'draft' and not distribution._held(p.distributor_id)
       and d.changed_at <= now() - make_interval(days => (select payout_wait_days from distribution.autopilot_settings))) q where n <= 500
$$;
create function distribution._payout_ref(p_id uuid) returns text language sql immutable set search_path = '' as $$ select 'EJ-' || upper(left(p_id::text, 8)) $$;

create function distribution.admin_batches() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s distribution.autopilot_settings;
begin
  perform distribution._guard();
  select * into s from distribution.autopilot_settings;
  return jsonb_build_object(
    'ready', (select coalesce(jsonb_agg(to_jsonb(q) order by q.currency, q.method), '[]') from (
      select currency, method, count(*) payouts, sum(amount) total from distribution._batch_ready() group by currency, method) q),
    'waiting', jsonb_build_object(
      'changed', (select count(*) from distribution.payouts p join distribution.payout_details d on d.distributor_id = p.distributor_id
        where p.status = 'draft' and d.changed_at > now() - make_interval(days => s.payout_wait_days)),
      'held', (select count(distinct c.distributor_id) from distribution.commissions c where c.status in ('accrued', 'approved') and c.amount > 0 and distribution._held(c.distributor_id)),
      'no_details', (select count(distinct c.distributor_id) from distribution.commissions c where c.status = 'accrued' and c.amount > 0 and c.payable_at <= now()
        and not exists (select 1 from distribution.payout_details d where d.distributor_id = c.distributor_id)),
      'small', (select count(*) from (select 1 from distribution.commissions where status = 'accrued' and payout_id is null and payable_at <= now() and currency in ('USD', 'EUR', 'GBP')
        group by distributor_id, currency having sum(amount) > 0 and sum(amount) < s.min_payout) q)),
    'batches', (select coalesce(jsonb_agg(to_jsonb(q) order by q.number desc), '[]') from (
      select b.id, b.number, b.currency, b.method, b.payouts, b.total, b.started_at, b.finished_at,
        (select count(*) from distribution.payouts p where p.batch_id = b.id and p.status = 'cancelled') as not_sent
      from distribution.payout_batches b order by b.finished_at is not null, b.number desc limit 20) q));
end $$;

-- Locks the amounts. The count and total must be what the admin was looking at. If not, nothing is locked and it returns null: an error would also
-- undo what the checks just found, and the next try would fail the same way.
create function distribution.admin_batch_start(p_currency text, p_method text, p_payouts int, p_total numeric) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_ids uuid[]; v_total numeric; v_id uuid;
begin
  perform distribution._guard();
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  perform distribution._run_checks();
  select array_agg(id), sum(amount) into v_ids, v_total from distribution._batch_ready() where currency = p_currency and method = p_method;
  if v_ids is null or cardinality(v_ids) <> p_payouts or v_total is distinct from p_total then return null; end if;
  insert into distribution.payout_batches (currency, method, payouts, total, started_by) values (p_currency, p_method, p_payouts, p_total, auth.uid()) returning id into v_id;
  update distribution.payouts p set status = 'approved', batch_id = v_id, account = d.fingerprint from distribution.payout_details d where d.distributor_id = p.distributor_id and p.id = any (v_ids);
  perform sysadmin.log('partner_batch_started', null, null, jsonb_build_object('batch', v_id, 'payouts', p_payouts, 'total', p_total, 'currency', p_currency));
  return v_id;
end $$;

-- What to send, for the file. An account changed after the batch started comes without its details, so nobody can slip a new one in.
create function distribution.admin_batch_file(p_batch uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare b distribution.payout_batches; v jsonb;
begin
  perform distribution._guard();
  select * into b from distribution.payout_batches where id = p_batch;
  if not found then raise exception 'Batch not found'; end if;
  if b.finished_at is not null then raise exception 'This batch is finished'; end if;
  update distribution.payouts p set shown_at = now() from distribution.payout_details x
    where p.batch_id = p_batch and p.status = 'approved' and p.shown_at is null and x.distributor_id = p.distributor_id and x.fingerprint = p.account and x.method = b.method;
  select coalesce(jsonb_agg(jsonb_build_object('shown', p.shown_at is not null, 'reference', distribution._payout_ref(p.id), 'partner', d.company_name, 'account_name', x.account_name, 'method', x.method,
      'amount', p.amount, 'currency', p.currency, 'changed', x.fingerprint is distinct from p.account or x.method <> b.method,
      'details', case when x.fingerprint = p.account and x.method = b.method then s.decrypted_secret end) order by d.company_name, p.id), '[]') into v
    from distribution.payouts p join distribution.distributors d on d.id = p.distributor_id join distribution.payout_details x on x.distributor_id = p.distributor_id
    join vault.decrypted_secrets s on s.id = x.secret_id where p.batch_id = p_batch and p.status = 'approved';
  perform sysadmin.log('partner_batch_file', null, null, jsonb_build_object('batch', p_batch, 'rows', jsonb_array_length(v)));
  return v;
end $$;

-- Who is in a batch, without their accounts, to look at before finishing it
create function distribution.admin_batch_rows(p_batch uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform distribution._guard();
  return (select coalesce(jsonb_agg(jsonb_build_object('reference', distribution._payout_ref(p.id), 'partner', d.company_name, 'amount', p.amount, 'currency', p.currency, 'shown', p.shown_at is not null) order by d.company_name, p.id), '[]')
    from distribution.payouts p join distribution.distributors d on d.id = p.distributor_id where p.batch_id = p_batch and p.status = 'approved');
end $$;

-- After the money has gone. The ones that did not go wait for the next payout, and everyone else is told.
-- An account that was never in a file cannot have been paid, so it waits too, whether the admin lists it or not.
create function distribution.admin_batch_finish(p_batch uuid, p_not_sent text[] default '{}') returns int
language plpgsql security definer set search_path = '' as $$
declare b distribution.payout_batches; r record; v_ref text; v_bad uuid[] := '{}'; v_ids uuid[]; v_paid uuid[] := '{}'; v_n int := 0;
begin
  perform distribution._guard();
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  select * into b from distribution.payout_batches where id = p_batch for update;
  if not found then raise exception 'Batch not found'; end if;
  if b.finished_at is not null then raise exception 'This batch is finished'; end if;
  for v_ref in select distinct upper(btrim(x)) from unnest(coalesce(p_not_sent, '{}')) x where btrim(x) <> '' loop
    select array_agg(id) into v_ids from distribution.payouts where batch_id = p_batch and status = 'approved' and distribution._payout_ref(id) = v_ref;
    if coalesce(cardinality(v_ids), 0) <> 1 then raise exception '% is not in this batch. Nothing was changed.', left(v_ref, 40); end if;
    v_bad := v_bad || v_ids;
  end loop;
  select v_bad || coalesce(array_agg(id), '{}') into v_bad from distribution.payouts where batch_id = p_batch and status = 'approved' and shown_at is null and id <> all (v_bad);
  foreach v_ref in array v_bad::text[] loop perform distribution.admin_unlock_payout(v_ref::uuid); end loop;
  for r in update distribution.payouts set status = 'paid', paid_at = now() where batch_id = p_batch and status = 'approved' returning id, distributor_id, amount, currency loop
    perform distribution._email(r.distributor_id, 'paid:' || r.id, 'Your commission is on its way',
      'We sent you ' || to_char(r.amount, 'FM999,999,999,990.00') || ' ' || r.currency || '. The reference is ' || distribution._payout_ref(r.id) || '. It can take a few days to arrive.');
    v_paid := v_paid || r.id; v_n := v_n + 1;
  end loop;
  update distribution.commissions set status = 'paid' where payout_id = any (v_paid) and status = 'approved';
  update distribution.payout_batches set finished_at = now() where id = p_batch;
  perform sysadmin.log('partner_batch_finished', null, null, jsonb_build_object('batch', p_batch, 'paid', v_n, 'not_sent', cardinality(v_bad)));
  return v_n;
end $$;

-- ------------------------------------------------------------------ The admin's page
-- Only what needs a person, and how the network is doing
create function distribution.admin_inbox() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform distribution._guard();
  return jsonb_build_object(
    'review_count', (select count(*) from distribution.distributors where status in ('applied', 'vetting')),
    'review', (select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at), '[]') from (
      select id, company_name, contact_name, email, website, kind, home_country, fit_score, review_reasons, notes, created_at
        from distribution.distributors where status in ('applied', 'vetting') order by created_at limit 50) q),
    'flag_count', (select count(*) from distribution.flags where cleared_at is null),
    'flags', (select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at), '[]') from (
      select f.id, f.kind, f.detail, f.created_at, d.company_name as partner, d.email from distribution.flags f join distribution.distributors d on d.id = f.distributor_id
       where f.cleared_at is null order by f.created_at limit 50) q),
    'intros', (select count(*) from distribution.leads l where l.intro_asked_at is not null and l.status = 'accepted'
      and not exists (select 1 from distribution.partner_contacts c where c.tenant_id = l.tenant_id)),
    'emails', (select jsonb_build_object('waiting', (select count(*) from distribution.emails where status in ('queued', 'sending')),
      'failed', (select count(*) from distribution.emails where status = 'failed'),
      'error', (select error from distribution.emails where status = 'failed' or (status = 'queued' and attempts > 0) order by queued_at desc limit 1))),
    'settings', (select jsonb_build_object('auto_approve', auto_approve, 'auto_approve_daily', auto_approve_daily, 'min_payout', min_payout, 'payout_wait_days', payout_wait_days) from distribution.autopilot_settings),
    'agreement', exists (select 1 from distribution.agreement_versions where published_at is not null),
    'funnel', (select jsonb_build_object('applied', count(*), 'approved', count(*) filter (where welcomed_at is not null), 'signed_in', count(*) filter (where user_id is not null),
        'agreed', count(*) filter (where distribution._agreed(id)), 'first_deal', count(*) filter (where exists (select 1 from distribution.deals where distributor_id = d.id)),
        'earning', count(*) filter (where exists (select 1 from distribution.deals where distributor_id = d.id and stage = 'won')))
      from distribution.distributors d where status <> 'rejected'),
    'joined', (select coalesce(jsonb_agg(jsonb_build_object('week', w::date, 'partners', (select count(*) from distribution.distributors where status <> 'rejected' and created_at >= w and created_at < w + interval '7 days')) order by w), '[]')
      from generate_series(date_trunc('week', now()) - interval '11 weeks', date_trunc('week', now()), interval '7 days') w));
end $$;

-- 50 partners at a time. p: search, status, kind, country, tier, page
create function distribution.admin_partners(p jsonb default '{}') returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_page int := least(greatest(coalesce((p->>'page')::int, 1), 1), 10000); v_find text := lower(btrim(coalesce(p->>'search', ''))); v jsonb;
begin
  perform distribution._guard();
  with hits as (
    select d.* from distribution.distributors d where (v_find = '' or strpos(lower(d.company_name || ' ' || d.email || ' ' || coalesce(d.contact_name, '')), v_find) > 0)
      and (coalesce(p->>'status', '') = '' and d.status <> 'rejected' or d.status = p->>'status') and (coalesce(p->>'kind', '') = '' or d.kind = p->>'kind')
      and (coalesce(p->>'tier', '') = '' or d.tier = p->>'tier')
      and (coalesce(p->>'country', '') = '' or exists (select 1 from distribution.territories t where t.distributor_id = d.id and t.country = upper(p->>'country')))
  ), page as (select * from hits order by created_at desc, id limit 50 offset (v_page - 1) * 50)
  select jsonb_build_object('total', (select count(*) from hits), 'page', v_page, 'partners', coalesce(jsonb_agg(jsonb_build_object(
      'id', d.id, 'company_name', d.company_name, 'email', d.email, 'kind', d.kind, 'home_country', d.home_country, 'tier', d.tier, 'tier_locked', d.tier_locked, 'status', d.status,
      'countries', (select coalesce(array_agg(distinct country), '{}') from distribution.territories where distributor_id = d.id),
      'open_leads', (select count(*) from distribution.leads where distributor_id = d.id and status in ('routed', 'accepted')),
      'customers', (select count(*) from distribution.deals where distributor_id = d.id and stage = 'won'),
      'won', (select coalesce(sum(paid_amount), 0) from distribution.commissions where distributor_id = d.id and currency = 'USD' and status <> 'clawed_back'),
      'held', distribution._held(d.id), 'leads_ok', d.leads_ok, 'start', distribution._start(d.id), 'last_activity_at', d.last_activity_at) order by d.created_at desc, d.id), '[]')) into v from page d;
  return v;
end $$;

create function distribution.admin_bulk_status(p_ids uuid[], p_status text) returns int
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_n int := 0;
begin
  perform distribution._guard();
  if p_status not in ('active', 'paused', 'rejected', 'leads_on', 'leads_off') then raise exception 'Unknown status'; end if;
  if coalesce(cardinality(p_ids), 0) not between 1 and 200 then raise exception 'Choose between 1 and 200 partners'; end if;
  foreach v_id in array p_ids loop
    -- Only someone still waiting can be turned down: a partner with customers is paused instead
    continue when p_status = 'rejected' and not exists (select 1 from distribution.distributors where id = v_id and status in ('applied', 'vetting'));
    if p_status like 'leads%' then update distribution.distributors set leads_ok = p_status = 'leads_on', updated_at = now() where id = v_id;
    else perform distribution.admin_set_status(v_id, p_status); end if;
    v_n := v_n + 1;
  end loop;
  perform sysadmin.log('partner_bulk_status', null, null, jsonb_build_object('status', p_status, 'partners', p_ids));
  return v_n;
end $$;

create function distribution.admin_clear_flag(p_id uuid, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_note text := distribution._plain(p_note);
begin
  perform distribution._guard();
  if v_note = '' then raise exception 'Say why this is fine'; end if;
  update distribution.flags set cleared_at = now(), cleared_by = auth.uid(), cleared_note = v_note where id = p_id and cleared_at is null;
  if not found then raise exception 'This check was already closed'; end if;
  perform sysadmin.log('partner_flag_cleared', null, null, jsonb_build_object('flag', p_id, 'note', v_note));
end $$;

-- Refused ones go one by one. The rest failed because nothing got through, so they go together.
create function distribution.admin_retry_emails() returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  perform distribution._guard();
  update distribution.emails set status = 'queued', batch_id = null, attempts = 0, split = case when attempts >= 11 then 0 else 2 end, next_try_at = now() where status = 'failed' and body is not null;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create function distribution.admin_scale_settings(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform distribution._guard();
  update distribution.autopilot_settings set auto_approve = coalesce((p->>'auto_approve')::boolean, auto_approve), auto_approve_daily = coalesce((p->>'auto_approve_daily')::int, auto_approve_daily),
    min_payout = coalesce((p->>'min_payout')::numeric, min_payout), payout_wait_days = coalesce((p->>'payout_wait_days')::int, payout_wait_days), updated_at = now() where id;
  perform sysadmin.log('partner_settings', null, null, p);
end $$;

-- The draft agreement says so too. A published one is never changed from here.
update distribution.agreement_versions set body = replace(body, 'You pay your own taxes.', 'We send a payout once you are owed at least 25 US dollars, euros or pounds. Less than that waits and is added to the next one. You pay your own taxes.')
  where published_at is null and body not like '%at least 25 US dollars%';

-- ------------------------------------------------------------------ Who may call what
do $$ declare f regprocedure; begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'distribution'::regnamespace and proname <> 'apply' loop
    execute format('revoke all on function %s from public, anon', f);
  end loop;
  for f in select oid::regprocedure from pg_proc where pronamespace = 'distribution'::regnamespace and (proname like '\_%' or proname in ('run_leads_hourly', 'run_reminders_daily', 'run_scale_daily', 'run_emails')) loop
    execute format('revoke all on function %s from authenticated', f);
  end loop;
end $$;
revoke all on function distribution.apply(jsonb) from public;
grant execute on function distribution.portal_team(), distribution.portal_invites(), distribution.portal_join(uuid), distribution.portal_team_change(text, text), distribution.admin_batches(), distribution.admin_batch_start(text, text, int, numeric),
  distribution.admin_batch_file(uuid), distribution.admin_batch_rows(uuid), distribution.admin_batch_finish(uuid, text[]), distribution.admin_inbox(), distribution.admin_partners(jsonb), distribution.admin_bulk_status(uuid[], text),
  distribution.admin_clear_flag(uuid, text), distribution.admin_retry_emails(), distribution.admin_scale_settings(jsonb) to authenticated;
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('distribution-emails', '* * * * *', 'select distribution.run_emails()');
    perform cron.schedule('distribution-scale', '50 3 * * *', 'select distribution.run_scale_daily()');
  end if;
end $$;
notify pgrst, 'reload schema';
