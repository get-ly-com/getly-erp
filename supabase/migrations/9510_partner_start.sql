-- 9510: from a new partner to a paying customer. On top of 9470.
--   * Leads: the partner is emailed, sees the contact details a customer chose to share, and has 2 days to accept.
--     A lead they pass on or ignore goes to someone else, never back to them.
--   * Start checklist: agreement, how to be paid, training, ten businesses to talk to, first demo.
--     Leads go only to partners who agreed. Payouts wait until we know where to send the money.
--   * Deals: each has a next step and a day, the partner is reminded, and a lost deal says why.
-- The agreement starts as a draft. An admin must publish it before any partner can agree, so no leads go out before that.
-- Undo: supabase/rollback/9510_partner_start_down.sql

-- ------------------------------------------------------------------ Tables
create table distribution.agreement_versions (
  id int generated always as identity primary key,
  body text not null check (length(body) between 200 and 60000),
  published_at timestamptz, published_by uuid, saved_at timestamptz not null default now()
);
create unique index agreement_one_draft on distribution.agreement_versions ((true)) where published_at is null;
-- What was agreed, by whom, and the rates that day. Only added to.
create table distribution.agreements (
  id uuid primary key default gen_random_uuid(),
  distributor_id uuid not null references distribution.distributors(id) on delete cascade,
  version int not null references distribution.agreement_versions(id),
  signed_name text not null check (length(signed_name) between 2 and 200), signed_by uuid not null,
  tier text not null, commission_pct numeric(5,2) not null, recurring_pct numeric(5,2) not null,
  signed_at timestamptz not null default now(),
  unique (distributor_id, version)
);
-- The details themselves are in the vault, encrypted
create table distribution.payout_details (
  distributor_id uuid primary key references distribution.distributors(id) on delete cascade,
  method text not null check (method in ('bank', 'wise', 'paypal')),
  account_name text not null check (length(account_name) between 2 and 200),
  hint text not null, secret_id uuid not null, changed_at timestamptz not null default now()
);
-- Only the name of a business and its trade: no personal details of people who have not agreed to anything
create table distribution.prospects (
  id uuid primary key default gen_random_uuid(),
  distributor_id uuid not null references distribution.distributors(id) on delete cascade,
  business text not null check (length(business) between 2 and 200), trade text check (length(trade) <= 100),
  contacted_at timestamptz, deal_id uuid references distribution.deals(id) on delete set null,
  created_at timestamptz not null default now()
);
create unique index prospects_once on distribution.prospects (distributor_id, lower(business));
-- A customer's own choice, apart from the partner_optouts one: name and email for the partner who accepts them
create table distribution.partner_contacts (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  name text check (length(name) <= 120), email text,
  shared_by uuid not null references auth.users(id) on delete cascade, shared_at timestamptz not null default now(),
  withdrawn_at timestamptz, check (withdrawn_at is null or (name is null and email is null))   -- taken back: only the fact is kept
);
create table distribution.emails (
  key text primary key, distributor_id uuid references distribution.distributors(id) on delete cascade, sent_at timestamptz not null default now()
);
alter table distribution.agreement_versions enable row level security;
alter table distribution.agreements enable row level security;
alter table distribution.payout_details enable row level security;
alter table distribution.prospects enable row level security;
alter table distribution.partner_contacts enable row level security;
alter table distribution.emails enable row level security;
revoke all on distribution.agreement_versions, distribution.agreements, distribution.payout_details, distribution.prospects,
  distribution.partner_contacts, distribution.emails from public, anon, authenticated;

alter table distribution.distributors add column trained_at timestamptz;
alter table distribution.leads add column tried uuid[] not null default '{}', add column intro_asked_at timestamptz;
alter table distribution.deals add column next_step text check (length(next_step) <= 200), add column next_on date, add column reminded_for date,
  add column lost_reason text check (lost_reason in ('price', 'missing', 'other_product', 'no_reply', 'not_now', 'other')), add column lost_note text check (length(lost_note) <= 500);
alter table distribution.autopilot_settings alter column rescue_stale_days set default 2;
update distribution.autopilot_settings set rescue_stale_days = 2 where rescue_stale_days = 21;

insert into distribution.agreement_versions (body) values ($terms$DRAFT. Have a solicitor check this before you publish it.

1. Who this is between
This is between the company that runs ErpJoy ("we") and the partner who signs below ("you"). You are an independent business. You are not our employee or agent, and you cannot sign anything for us.

2. What you do
You introduce businesses to ErpJoy, show them how it works and help them start. You do not have to sell a set amount.

3. What you earn
You earn a share of what your customers really pay us, after any discount. Your rates for a customer's first year and for later years are shown in your partner portal, and a copy is kept when you agree. They follow your partner level on the day the customer pays, and your level can go up or down with your sales.

4. When you are paid
Commission on each payment is held for 30 days. If the customer is refunded, the commission on that refund is taken back. If it was already paid to you, or was on its way, it comes off your next payout. You earn nothing on a month a customer does not pay for. You pay your own taxes.

5. We pay for customers, not for recruiting
You are never paid for bringing in other partners.

6. Leads and deals
You have the number of days shown in the portal to accept a lead before it goes to someone else. A deal you register is yours for 90 days. If two partners claim the same customer, we decide using the dates in the portal.

7. Be honest
Say only what ErpJoy really does. Do not promise prices, discounts or features that we have not confirmed in writing. Do not send mass emails or messages to people who have not asked for them.

8. Other people's details
Use a customer's name and email only to help them with ErpJoy. Do not pass them on or add them to a mailing list. Delete them when they ask or when this agreement ends, and tell us at once if they are lost or seen by someone else. Follow the privacy law where you and the customer are.

9. Our name
You may use the ErpJoy name and logo to promote ErpJoy. Do not register names or web addresses that contain ErpJoy.

10. Ending this
Either of us can end this at any time by email. We still pay you for customer payments made before that day. We may stop at once, and hold what is owed while we look into it, if you break points 5, 7 or 8.

11. Law
[Your solicitor adds which country's law applies, limits on liability, and the company's full name, number and address.]
$terms$);

-- ------------------------------------------------------------------ Email
-- Sent once for each key. An email that can't be sent never stops the work around it.
create function distribution._email(p_partner uuid, p_key text, p_subject text, p_body text) returns void
language plpgsql security definer set search_path = '' as $$
declare k text; d record;
begin
  select email, coalesce(nullif(trim(contact_name), ''), company_name) as who into d from distribution.distributors where id = p_partner;
  select decrypted_secret into k from vault.decrypted_secrets where name = 'resend_api_key' limit 1;
  if d.email is null or coalesce(k, '') = '' then return; end if;
  insert into distribution.emails (key, distributor_id) values (p_key, p_partner) on conflict do nothing;
  if not found then return; end if;
  perform net.http_post(url := 'https://api.resend.com/emails',
    body := jsonb_build_object('from', '"ErpJoy Partners" <support@erpjoy.com>', 'to', jsonb_build_array(d.email),
      'subject', left(distribution._line(p_subject), 150),
      'text', 'Hello ' || distribution._line(d.who) || E',\n\n' || p_body || E'\n\nhttps://app.erpjoy.com/partners/portal\n\nThe ErpJoy team\nsupport@erpjoy.com'),
    headers := jsonb_build_object('Authorization', 'Bearer ' || k, 'Content-Type', 'application/json'), timeout_milliseconds := 8000);
exception when others then
  insert into distribution.autopilot_log (action, subject_id, detail) values ('email_error', p_partner, jsonb_build_object('key', p_key, 'error', sqlerrm));
end $$;

-- Names typed by other people, on one line and without anything an email app would turn into a link (evil.com becomes evil. com)
create function distribution._line(p text) returns text language sql immutable set search_path = '' as $$
  select left(btrim(regexp_replace(regexp_replace(regexp_replace(coalesce(p, ''), '[[:cntrl:]]+', ' ', 'g'), '(\w+://|www\.)\S*', '', 'gi'), '\.(?=\w)', '. ', 'g')), 200)
$$;

create or replace function distribution._welcome() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status <> 'active' or new.welcomed_at is not null then return new; end if;
  new.welcomed_at := now();
  return new;
end $$;
-- After the row is saved, so the email can read it
create function distribution._welcome_email() returns trigger
language plpgsql security definer set search_path = '' as $$
declare t record;
begin
  select name, commission_pct, recurring_pct into t from distribution.tiers where code = new.tier;
  perform distribution._email(new.id, 'welcome:' || new.id, 'Welcome to the ErpJoy partner network',
    'You are approved as a ' || t.name || '. You earn ' || t.commission_pct || '% of what each customer pays in their first year'
    || case when t.recurring_pct > 0 then ' and ' || t.recurring_pct || '% after that' else '' end || E'.\n\nSign in to your partner portal with this email address. A short checklist gets you ready:\n'
    || E'1. Read and accept the partner agreement. We send leads only after this.\n2. Say how you want to be paid.\n3. Read the training.\n4. List ten businesses you know.\n5. Book your first demo.\n\nTry to show ErpJoy to someone within 14 days. If you want us to join your first demo, reply to this email.');
  return new;
end $$;
create trigger distribution_welcome_email after insert or update of status on distribution.distributors
  for each row when (new.status = 'active' and new.welcomed_at is not null) execute function distribution._welcome_email();

-- ------------------------------------------------------------------ Leads
create function distribution._agreed(p_partner uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from distribution.agreements where distributor_id = p_partner)
$$;

-- As 6900, but only partners who agreed, and never one who already passed on this lead or let it wait
drop function distribution._best_distributor(char, text);
create function distribution._best_distributor(p_country char(2), p_trade text, p_tried uuid[]) returns uuid
language sql stable security definer set search_path = '' as $$
  with load as (
    select distributor_id, count(*) open_leads from distribution.leads where status in ('routed','accepted') group by distributor_id
  ), wins as (
    select distributor_id, count(*) filter (where stage = 'won')::numeric / greatest(count(*) filter (where stage in ('won','lost')), 1) win_rate
    from distribution.deals group by distributor_id
  )
  select d.id
  from distribution.distributors d
  join distribution.territories t on t.distributor_id = d.id and t.country = p_country and (t.trade is null or t.trade = p_trade)
  join distribution.tiers tr on tr.code = d.tier
  left join load l on l.distributor_id = d.id
  left join wins w on w.distributor_id = d.id
  where d.status = 'active' and coalesce(l.open_leads, 0) < d.capacity and distribution._agreed(d.id) and d.id <> all (p_tried)
  order by t.exclusive desc, tr.rank desc, coalesce(w.win_rate, 0) desc, coalesce(l.open_leads, 0)
  limit 1
$$;

create or replace function distribution._run_leads() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s distribution.autopilot_settings; r record; v_target uuid; v_routed int := 0; v_rescued int := 0; v_by timestamptz;
begin
  select * into s from distribution.autopilot_settings;
  -- 1. Take back what nobody accepted in time
  for r in select id, distributor_id from distribution.leads
    where status = 'routed' and routed_at < now() - make_interval(days => s.rescue_stale_days) for update skip locked loop
    update distribution.leads set status = 'returned', distributor_id = null, tried = array_append(tried, r.distributor_id) where id = r.id;
    insert into distribution.autopilot_log (action, subject_id, detail) values ('lead_rescued', r.id, jsonb_build_object('from', r.distributor_id));
    v_rescued := v_rescued + 1;
  end loop;
  -- 2. Offer new and returned leads, and tell the partner
  if s.route_leads then
    v_by := now() + make_interval(days => s.rescue_stale_days);
    for r in select id, company_name, country, trade, tried from distribution.leads where status in ('new','returned') order by created_at for update skip locked loop
      v_target := distribution._best_distributor(r.country, r.trade, r.tried);
      continue when v_target is null;
      update distribution.leads set distributor_id = v_target, status = 'routed', routed_at = now() where id = r.id;
      insert into distribution.autopilot_log (action, subject_id, detail) values ('lead_routed', r.id, jsonb_build_object('distributor', v_target));
      perform distribution._email(v_target, 'lead:' || r.id || ':' || v_target, 'New lead: ' || r.company_name,
        'We have a lead for you: ' || distribution._line(r.company_name) || ', country ' || r.country || E'.\n\nAccept it in your portal by '
        || to_char(v_by at time zone 'UTC', 'FMDD FMMonth YYYY, HH24:MI') || E' UTC. After that it goes to another partner.');
      v_routed := v_routed + 1;
    end loop;
  end if;
  -- 3. One reminder when half the time has gone
  for r in select id, company_name, distributor_id, routed_at from distribution.leads
    where status = 'routed' and routed_at < now() - make_interval(hours => s.rescue_stale_days * 12) loop
    perform distribution._email(r.distributor_id, 'lead-reminder:' || r.id || ':' || r.distributor_id, 'Still waiting for you: ' || r.company_name,
      distribution._line(r.company_name) || ' is still waiting. Accept it by '
      || to_char((r.routed_at + make_interval(days => s.rescue_stale_days)) at time zone 'UTC', 'FMDD FMMonth YYYY, HH24:MI') || ' UTC, or pass it on if you are busy.');
  end loop;
  return jsonb_build_object('routed', v_routed, 'rescued', v_rescued);
end $$;

-- Deals whose next step is due, and partners who are about to be marked quiet
create function distribution._run_reminders() returns int
language plpgsql security definer set search_path = '' as $$
declare r record; s distribution.autopilot_settings; v_n int := 0;
begin
  select * into s from distribution.autopilot_settings;
  for r in
    with due as (
      update distribution.deals dl set reminded_for = next_on from distribution.distributors d
       where d.id = dl.distributor_id and d.status in ('active','dormant') and dl.stage <> 'lost' and dl.next_step is not null
         and (dl.stage = 'won' or dl.tenant_id is null or not distribution._declined(dl.tenant_id))
         and dl.next_on <= current_date and dl.reminded_for is distinct from dl.next_on
      returning dl.distributor_id, dl.customer_name, dl.next_step)
    select distributor_id, count(*) n, string_agg('- ' || distribution._line(customer_name) || ': ' || distribution._line(next_step), E'\n' order by customer_name) list from due group by distributor_id
  loop
    perform distribution._email(r.distributor_id, 'due:' || current_date || ':' || r.distributor_id,
      case when r.n = 1 then 'A deal needs you today' else r.n || ' deals need you today' end,
      E'Your next steps:\n\n' || r.list || E'\n\nWhen one is done, set the next step and day in your portal.');
    v_n := v_n + 1;
  end loop;
  for r in select id, coalesce(last_activity_at, created_at) as last from distribution.distributors
    where status = 'active' and coalesce(last_activity_at, created_at) < now() - make_interval(days => greatest(s.dormant_days - 7, 1)) loop
    perform distribution._email(r.id, 'quiet:' || r.id || ':' || r.last::date, 'Are you still selling ErpJoy?',
      'We have not seen you in the partner portal for a while. In about a week we will stop sending you new leads. Sign in to stay active. Your customers and commission stay yours either way.');
  end loop;
  return v_n;
end $$;

create function distribution.run_leads_hourly() returns void language plpgsql security definer set search_path = '' as $$
begin
  if (select enabled from distribution.autopilot_settings) then perform distribution._run_leads(); end if;
end $$;
create function distribution.run_reminders_daily() returns void language plpgsql security definer set search_path = '' as $$
begin
  if (select enabled from distribution.autopilot_settings) then perform distribution._run_reminders(); end if;
end $$;
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('distribution-leads', '20 * * * *', 'select distribution.run_leads_hourly()');
    perform cron.schedule('distribution-reminders', '40 3 * * *', 'select distribution.run_reminders_daily()');
  end if;
end $$;

-- ------------------------------------------------------------------ The customer's choice
-- The email is the one they sign in with, so nobody can point a partner at someone else
create function distribution.share_contact(p_tenant uuid, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_email text;
begin
  if auth.uid() is null or not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid()) then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;
  if exists (select 1 from distribution.partner_optouts where tenant_id = p_tenant) then raise exception 'This company chose not to hear from partners'; end if;
  select email into v_email from auth.users where id = auth.uid();
  insert into distribution.partner_contacts (tenant_id, name, email, shared_by) values (p_tenant, left(distribution._line(p_name), 120), v_email, auth.uid())
  on conflict (tenant_id) do update set name = excluded.name, email = excluded.email, shared_by = excluded.shared_by, shared_at = now(), withdrawn_at = null;
end $$;

create function distribution.partner_sharing(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid()) then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;
  return jsonb_build_object('partners', not exists (select 1 from distribution.partner_optouts where tenant_id = p_tenant),
    'contact', (select jsonb_build_object('name', name, 'email', email) from distribution.partner_contacts where tenant_id = p_tenant and withdrawn_at is null),
    'partner', (select d.company_name from distribution.deals dl join distribution.distributors d on d.id = dl.distributor_id where dl.tenant_id = p_tenant and dl.stage <> 'lost' limit 1));
end $$;

create function distribution.stop_sharing_contact(p_tenant uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid()) then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;
  update distribution.partner_contacts set name = null, email = null, withdrawn_at = now() where tenant_id = p_tenant;
end $$;

-- The customer said no to partners, or took their details back
create function distribution._declined(p_tenant uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from distribution.partner_optouts where tenant_id = p_tenant)
    or exists (select 1 from distribution.partner_contacts where tenant_id = p_tenant and withdrawn_at is not null)
$$;

-- Saying no to partners also takes the contact details away, even from a partner who already accepted
create function distribution._optout_contact() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from distribution.partner_contacts where tenant_id = new.tenant_id;
  return new;
end $$;
create trigger distribution_optout_contact after insert on distribution.partner_optouts for each row execute function distribution._optout_contact();

-- ------------------------------------------------------------------ The partner's portal
-- As 6925, and a partner who agreed. Reading the portal needs no agreement; working in it does.
create function distribution._me_agreed() returns uuid language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  if not distribution._agreed(v) then raise exception 'Accept the partner agreement first'; end if;
  return v;
end $$;

-- Every new stage brings its usual next step. After the win it is about getting the customer started.
create function distribution._deal_next() returns trigger language plpgsql set search_path = '' as $$
declare n record;
begin
  if tg_op = 'UPDATE' and new.stage = old.stage then return new; end if;
  select * into n from (values ('registered', 'Contact them and book a demo', 2), ('demo', 'Show ErpJoy, then agree the plan', 5),
    ('proposal', 'Ask for their decision', 5), ('won', 'Help them send their first real invoice', 3)) v(stage, step, days) where v.stage = new.stage;
  new.next_step := n.step; new.next_on := current_date + n.days; new.reminded_for := null;
  return new;
end $$;
create trigger distribution_deal_next before insert or update of stage on distribution.deals for each row execute function distribution._deal_next();

create or replace function distribution.portal_lead(p_lead uuid, p_action text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me_agreed(); l distribution.leads;
begin
  select * into l from distribution.leads where id = p_lead and distributor_id = v and status = 'routed' for update;
  if not found then raise exception 'This lead is no longer yours. Reload the page.'; end if;
  if p_action = 'accept' then
    if exists (select 1 from distribution.deals where tenant_id = l.tenant_id and stage <> 'lost') then raise exception 'This customer already has a partner'; end if;
    update distribution.leads set status = 'accepted' where id = p_lead;
    -- The company is known, so its first payment wins the deal without anyone linking it
    insert into distribution.deals (distributor_id, lead_id, customer_name, country, annual_value, tenant_id, source)
      values (v, p_lead, l.company_name, l.country, l.est_value, l.tenant_id, 'lead');
  elsif p_action = 'return' then
    update distribution.leads set status = 'returned', distributor_id = null, tried = array_append(tried, v) where id = p_lead;
  else raise exception 'Unknown action';
  end if;
  insert into distribution.autopilot_log (action, subject_id, detail)
    values (case p_action when 'accept' then 'lead_accepted' else 'lead_passed' end, p_lead, jsonb_build_object('distributor', v));
  perform distribution._touch(v);
end $$;

-- The customer did not share contact details: ErpJoy introduces them
create function distribution.portal_ask_intro(p_deal uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me_agreed(); l distribution.leads;
begin
  if (select distribution._declined(tenant_id) from distribution.deals where id = p_deal and distributor_id = v) then
    raise exception 'This customer asked not to be contacted by partners'; end if;
  update distribution.leads set intro_asked_at = now() where intro_asked_at is null and status = 'accepted' and distributor_id = v
    and id = (select lead_id from distribution.deals where id = p_deal and distributor_id = v) returning * into l;
  if not found then return; end if;
  begin
    perform platform.tell_admins('A partner needs an introduction',
      distribution._line((select company_name from distribution.distributors where id = v)) || ' accepted the lead ' || distribution._line(l.company_name) || ' and has no contact details. Please introduce them.',
      '/dashboard/platform/distribution', 'partner-intro:' || l.id, false);
  exception when others then
    insert into distribution.autopilot_log (action, subject_id, detail) values ('email_error', l.id, jsonb_build_object('error', sqlerrm));
  end;
  perform distribution._touch(v);
end $$;

-- As 6925, for partners who agreed, and only once for each customer
create or replace function distribution.portal_register_deal(p_customer text, p_country text, p_annual_value numeric)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me_agreed(); v_id uuid; v_c text := upper(trim(coalesce(p_country,'')));
begin
  if length(trim(coalesce(p_customer,''))) not between 2 and 200 then raise exception 'Enter the customer name'; end if;
  if v_c !~ '^[A-Z]{2}$' then raise exception 'Country must be a 2-letter code'; end if;
  if coalesce(p_annual_value, 0) < 0 or p_annual_value > 100000000 then raise exception 'Check the deal value'; end if;
  if exists (select 1 from distribution.deals where country = v_c and lower(customer_name) = lower(trim(p_customer))
      and distributor_id <> v and stage not in ('lost') and (stage = 'won' or protected_until > now())) then
    raise exception 'This customer is already registered by another partner';
  end if;
  if exists (select 1 from distribution.deals where country = v_c and lower(customer_name) = lower(trim(p_customer)) and distributor_id = v and stage <> 'lost') then
    raise exception 'You already have a deal with this customer';
  end if;
  insert into distribution.deals (distributor_id, customer_name, country, annual_value)
    values (v, trim(p_customer), v_c, coalesce(p_annual_value, 0)) returning id into v_id;
  update distribution.prospects set deal_id = v_id, contacted_at = coalesce(contacted_at, now()) where distributor_id = v and lower(business) = lower(trim(p_customer));
  perform distribution._touch(v);
  return v_id;
end $$;

-- As 9470, but a lost deal says why
drop function distribution.portal_deal_stage(uuid, text);
create function distribution.portal_deal_stage(p_deal uuid, p_stage text, p_reason text default null, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me_agreed(); v_was text;
begin
  if p_stage = 'won' then raise exception 'A deal is marked won for you when the customer pays'; end if;
  if p_stage not in ('registered','demo','proposal','lost') then raise exception 'Unknown stage'; end if;
  if p_stage = 'lost' and coalesce(p_reason, '') not in ('price', 'missing', 'other_product', 'no_reply', 'not_now', 'other') then raise exception 'Say why it was lost'; end if;
  select stage into v_was from distribution.deals where id = p_deal and distributor_id = v and stage <> 'won' for update;
  if not found then raise exception 'Deal not found or already won'; end if;
  if v_was = p_stage then return; end if;
  if v_was = 'lost' and exists (select 1 from distribution.deals o join distribution.deals m on m.id = p_deal
      where o.id <> m.id and o.stage <> 'lost' and (o.tenant_id = m.tenant_id
        or (o.country = m.country and lower(o.customer_name) = lower(m.customer_name) and (o.stage = 'won' or o.protected_until > now())))) then
    raise exception 'This customer now has another deal';
  end if;
  update distribution.deals set stage = p_stage, stage_changed_at = now(), closed_at = case when p_stage = 'lost' then now() end,
    lost_reason = case when p_stage = 'lost' then p_reason end, lost_note = case when p_stage = 'lost' then nullif(left(btrim(coalesce(p_note, '')), 500), '') end
  where id = p_deal;
  update distribution.leads l set status = case when p_stage = 'lost' then 'lost' else 'accepted' end
    from distribution.deals d where d.id = p_deal and l.id = d.lead_id and l.status in ('accepted', 'lost');
  perform distribution._touch(v);
end $$;

create function distribution.portal_deal_next(p_deal uuid, p_step text, p_on date) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me_agreed(); v_step text := nullif(left(distribution._line(p_step), 200), '');
begin
  if v_step is not null and (p_on is null or p_on < current_date - 1 or p_on > current_date + 366) then raise exception 'Choose a day in the next year'; end if;
  update distribution.deals set next_step = v_step, next_on = case when v_step is not null then p_on end, reminded_for = null
   where id = p_deal and distributor_id = v and stage <> 'lost';
  if not found then raise exception 'Deal not found'; end if;
  perform distribution._touch(v);
end $$;

create function distribution.portal_agree(p_version int, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me(); v_name text := distribution._line(p_name);
begin
  if p_version is distinct from (select max(id) from distribution.agreement_versions where published_at is not null) then raise exception 'The agreement has changed. Reload the page and read it again.'; end if;
  if length(v_name) < 2 then raise exception 'Type your full name'; end if;
  insert into distribution.agreements (distributor_id, version, signed_name, signed_by, tier, commission_pct, recurring_pct)
  select v, p_version, v_name, auth.uid(), t.name, t.commission_pct, t.recurring_pct from distribution.distributors d join distribution.tiers t on t.code = d.tier where d.id = v
  on conflict do nothing;
  perform distribution._touch(v);
end $$;

create function distribution.portal_payout_details(p_method text, p_name text, p_details text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me_agreed(); v_text text := btrim(coalesce(p_details, '')); v_name text := distribution._line(p_name); v_secret uuid; v_hint text;
begin
  if coalesce(p_method, '') not in ('bank', 'wise', 'paypal') then raise exception 'Choose how you want to be paid'; end if;
  if length(v_name) < 2 then raise exception 'Enter the name on the account'; end if;
  if p_method = 'bank' and length(v_text) not between 8 and 500 then raise exception 'Enter the bank name and account number or IBAN'; end if;
  if p_method <> 'bank' and v_text !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter the email address of your account'; end if;
  v_hint := case when p_method = 'bank' then 'ends in ' || right(regexp_replace(v_text, '[^A-Za-z0-9]', '', 'g'), 4) else left(v_text, 2) || '…' || substring(v_text from '@.*$') end;
  perform 1 from distribution.distributors where id = v for update;
  select secret_id into v_secret from distribution.payout_details where distributor_id = v;
  if v_secret is null then v_secret := vault.create_secret(v_text, 'partner_payout_' || v);
  else perform vault.update_secret(v_secret, v_text); end if;
  insert into distribution.payout_details (distributor_id, method, account_name, hint, secret_id) values (v, p_method, v_name, v_hint, v_secret)
  on conflict (distributor_id) do update set method = excluded.method, account_name = excluded.account_name, hint = excluded.hint, changed_at = now();
  insert into distribution.autopilot_log (action, subject_id) values ('payout_details_changed', v);
  perform distribution._email(v, 'payout-details:' || v || ':' || extract(epoch from clock_timestamp()), 'Your payout details were changed',
    'The details we use to pay your commission were changed just now. If this was not you, reply to this email at once.');
  perform distribution._touch(v);
end $$;
-- The secret goes with the partner
create function distribution._payout_details_gone() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from vault.secrets where id = old.secret_id;
  return old;
end $$;
create trigger distribution_payout_details_gone after delete on distribution.payout_details for each row execute function distribution._payout_details_gone();

create function distribution.portal_trained() returns void language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  update distribution.distributors set trained_at = coalesce(trained_at, now()) where id = v;
  perform distribution._touch(v);
end $$;

-- add: p_value is the business, p_trade its trade. contacted and remove: p_value is the id.
create function distribution.portal_prospect(p_action text, p_value text, p_trade text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me(); v_name text := distribution._line(p_value);
begin
  if p_action = 'add' then
    if length(v_name) < 2 then raise exception 'Enter the name of the business'; end if;
    if v_name like '%@%' then raise exception 'Only the name of the business, not a person''s email'; end if;
    if (select count(*) from distribution.prospects where distributor_id = v) >= 100 then raise exception 'You can list up to 100 businesses'; end if;
    insert into distribution.prospects (distributor_id, business, trade) values (v, v_name, nullif(left(distribution._line(p_trade), 100), '')) on conflict do nothing;
    if not found then raise exception '% is already on your list', v_name; end if;
  elsif p_action = 'contacted' then
    update distribution.prospects set contacted_at = coalesce(contacted_at, now()) where id::text = p_value and distributor_id = v;
  elsif p_action = 'remove' then
    delete from distribution.prospects where id::text = p_value and distributor_id = v;
  else raise exception 'Unknown action';
  end if;
  perform distribution._touch(v);
end $$;

-- The five steps, for one partner
create function distribution._start(p_partner uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'agreed', distribution._agreed(d.id),
    'payout', exists (select 1 from distribution.payout_details where distributor_id = d.id),
    'trained', d.trained_at is not null,
    'listed', (select least(count(*), 10) from distribution.prospects where distributor_id = d.id),
    'demo', exists (select 1 from distribution.deals where distributor_id = d.id and stage in ('demo','proposal','won')),
    'day', greatest(current_date - coalesce(d.welcomed_at, d.created_at)::date, 0))
  from distribution.distributors d where d.id = p_partner
$$;

-- What 9470's portal_overview does not have. The page works without it.
create function distribution.portal_work() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me(); v_days int := (select rescue_stale_days from distribution.autopilot_settings); v_latest int := (select max(id) from distribution.agreement_versions where published_at is not null);
begin
  return jsonb_build_object(
    'start', distribution._start(v),
    'agreement', (select jsonb_build_object('version', a.id, 'body', a.body, 'published_at', a.published_at,
        'signed', (select jsonb_build_object('name', g.signed_name, 'at', g.signed_at) from distribution.agreements g where g.distributor_id = v and g.version = a.id))
      from distribution.agreement_versions a where a.id = v_latest),
    'payout', (select jsonb_build_object('method', method, 'account_name', account_name, 'hint', hint, 'changed_at', changed_at) from distribution.payout_details where distributor_id = v),
    'lead_days', v_days,
    'leads', (select coalesce(jsonb_object_agg(id, routed_at + make_interval(days => v_days)), '{}') from distribution.leads where distributor_id = v and status = 'routed'),
    'deals', (select coalesce(jsonb_object_agg(dl.id, jsonb_build_object('next_step', dl.next_step, 'next_on', dl.next_on, 'lost_reason', dl.lost_reason, 'lost_note', dl.lost_note,
        'lead', dl.lead_id is not null, 'intro_asked', l.intro_asked_at is not null, 'declined', dl.tenant_id is not null and distribution._declined(dl.tenant_id),
        'contact', (select jsonb_build_object('name', c.name, 'email', c.email) from distribution.partner_contacts c
          where c.tenant_id = dl.tenant_id and c.withdrawn_at is null and dl.stage <> 'lost' and distribution._agreed(v)))), '{}')
      from distribution.deals dl left join distribution.leads l on l.id = dl.lead_id and l.distributor_id = v where dl.distributor_id = v),
    'prospects', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'business', business, 'trade', trade, 'contacted', contacted_at is not null, 'deal', deal_id is not null) order by created_at), '[]')
      from distribution.prospects where distributor_id = v));
end $$;

-- ------------------------------------------------------------------ The admin's page
-- As 6900, and an approved partner gets their home country, or no lead would ever reach them
create or replace function distribution.admin_set_status(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform distribution._guard();
  update distribution.distributors set status = p_status, updated_at = now(),
    last_activity_at = case when p_status = 'active' then now() else last_activity_at end
  where id = p_id;
  if not found then raise exception 'Distributor not found'; end if;
  if p_status = 'active' then
    insert into distribution.territories (distributor_id, country) select id, home_country from distribution.distributors
     where id = p_id and not exists (select 1 from distribution.territories where distributor_id = p_id);
  end if;
end $$;

-- As 9470, but a partner's money waits until we know where to send it
create or replace function distribution.admin_build_payouts() returns integer
language plpgsql security definer set search_path = '' as $$
declare r record; v_pid uuid; v_n int := 0;
begin
  perform distribution._guard();
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  for r in select x.distributor_id, x.currency, sum(x.amount) total, array_agg(x.id) ids from (
      select c.id, c.distributor_id, c.currency, c.amount from distribution.commissions c
      where c.status = 'accrued' and (c.invoice is not null or c.adjusts is not null) and c.payout_id is null and c.payable_at <= now() and c.amount <> 0
        and exists (select 1 from distribution.payout_details p where p.distributor_id = c.distributor_id) for update of c) x
    group by x.distributor_id, x.currency having sum(x.amount) > 0 loop
    insert into distribution.payouts (distributor_id, amount, currency) values (r.distributor_id, r.total, r.currency) returning id into v_pid;
    update distribution.commissions set payout_id = v_pid, status = 'approved' where id = any (r.ids);
    v_n := v_n + 1;
  end loop;
  perform sysadmin.log('partner_payouts_built', null, null, jsonb_build_object('payouts', v_n));
  return v_n;
end $$;

-- Only once the payout is locked, so nobody sends an amount that can still change
create function distribution.admin_payout_details(p_payout uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v jsonb; v_partner uuid;
begin
  perform distribution._guard();
  if (select status = 'draft' from distribution.payouts where id = p_payout) then raise exception 'Start the payment first'; end if;
  select p.distributor_id, jsonb_build_object('method', d.method, 'account_name', d.account_name, 'details', s.decrypted_secret, 'changed_at', d.changed_at) into v_partner, v
    from distribution.payouts p join distribution.payout_details d on d.distributor_id = p.distributor_id join vault.decrypted_secrets s on s.id = d.secret_id where p.id = p_payout;
  if v is null then raise exception 'This partner has not said how to pay them'; end if;
  perform sysadmin.log('partner_payout_details_seen', null, null, jsonb_build_object('partner', v_partner, 'payout', p_payout));
  return v;
end $$;

create function distribution.admin_agreement_save(p_body text, p_publish boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_admin uuid := (select auth.uid()); v_body text := btrim(coalesce(p_body, '')); v_id int;
begin
  perform distribution._guard();
  if length(v_body) not between 200 and 60000 then raise exception 'The agreement is too short or too long'; end if;
  if p_publish and (v_body ~* '\mDRAFT\M' or v_body ~ '\[[^\]]*\]') then raise exception 'Take out the word DRAFT and fill in the parts in [square brackets] first'; end if;
  update distribution.agreement_versions set body = v_body, saved_at = now() where published_at is null returning id into v_id;
  if v_id is null then insert into distribution.agreement_versions (body) values (v_body) returning id into v_id; end if;
  if p_publish then
    update distribution.agreement_versions set published_at = now(), published_by = v_admin where id = v_id;
    perform sysadmin.log('partner_agreement_published', null, null, jsonb_build_object('version', v_id));
  end if;
end $$;

-- What admin_overview does not have. The page works without it.
create function distribution.admin_partner_work() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform distribution._guard();
  return jsonb_build_object(
    'start', (select coalesce(jsonb_object_agg(id, distribution._start(id)), '{}') from (select id from distribution.distributors where status in ('active','paused','dormant') limit 500) d),
    'no_payout', (select coalesce(jsonb_agg(distinct d.company_name), '[]') from distribution.commissions c join distribution.distributors d on d.id = c.distributor_id
      where c.status = 'accrued' and c.amount > 0 and c.payable_at <= now() and not exists (select 1 from distribution.payout_details p where p.distributor_id = d.id)),
    'draft', (select body from distribution.agreement_versions where published_at is null),
    'published', (select jsonb_build_object('version', id, 'body', body, 'at', published_at) from distribution.agreement_versions where published_at is not null order by id desc limit 1),
    'deals', (select coalesce(jsonb_object_agg(id, jsonb_build_object('next_step', next_step, 'next_on', next_on, 'lost_reason', lost_reason, 'lost_note', lost_note)), '{}')
      from (select * from distribution.deals order by stage_changed_at desc limit 200) x),
    'leads', (select coalesce(jsonb_agg(to_jsonb(q) order by q.intro_asked_at desc nulls last, q.created_at desc), '[]') from (
      select l.id, l.company_name, l.country, l.trade, l.status, l.created_at, l.intro_asked_at, d.company_name as partner, cardinality(l.tried) as tried,
        exists (select 1 from distribution.partner_contacts c where c.tenant_id = l.tenant_id and c.withdrawn_at is null) as contact, coalesce(distribution._declined(l.tenant_id), false) as declined,
        case when l.status = 'routed' then l.routed_at + make_interval(days => (select rescue_stale_days from distribution.autopilot_settings)) end as accept_by
      from distribution.leads l left join distribution.distributors d on d.id = l.distributor_id
      where l.status in ('new','routed','accepted','returned') order by l.created_at desc limit 200) q));
end $$;

-- ------------------------------------------------------------------ Who may call what
do $$ declare f regprocedure; begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'distribution'::regnamespace and proname <> 'apply' loop
    execute format('revoke all on function %s from public, anon', f);
  end loop;
  for f in select oid::regprocedure from pg_proc where pronamespace = 'distribution'::regnamespace and (proname like '\_%' or proname in ('run_leads_hourly', 'run_reminders_daily')) loop
    execute format('revoke all on function %s from authenticated', f);
  end loop;
end $$;
grant execute on function distribution.share_contact(uuid, text), distribution.partner_sharing(uuid), distribution.stop_sharing_contact(uuid),
  distribution.portal_ask_intro(uuid), distribution.portal_deal_stage(uuid, text, text, text), distribution.portal_deal_next(uuid, text, date), distribution.portal_agree(int, text),
  distribution.portal_payout_details(text, text, text), distribution.portal_trained(), distribution.portal_prospect(text, text, text), distribution.portal_work(),
  distribution.admin_payout_details(uuid), distribution.admin_agreement_save(text, boolean), distribution.admin_partner_work() to authenticated;
notify pgrst, 'reload schema';
