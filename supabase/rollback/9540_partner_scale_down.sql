-- Undo 9540. Refuses once a batch was started or staff were added: those are records and people's access.
do $$ begin
  if exists (select 1 from distribution.payout_batches) or exists (select 1 from distribution.staff) then raise exception 'The new partner tools are in use. Keep 9540 and fix forward.'; end if;
  if exists (select 1 from distribution.emails where status in ('queued', 'sending')) then raise exception 'Emails are still waiting. Let them go out first.'; end if;
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname in ('distribution-emails', 'distribution-scale');
  end if;
end $$;
-- One that never went would look as if it had
delete from distribution.emails where status = 'failed';
create or replace function distribution._email(p_partner uuid, p_key text, p_subject text, p_body text) returns void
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

create or replace function distribution._welcome_email() returns trigger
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

create or replace function distribution._best_distributor(p_country char(2), p_trade text, p_tried uuid[]) returns uuid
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

create or replace function distribution.portal_agree(p_version int, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me(); v_name text := distribution._plain(p_name);
begin
  if p_version is distinct from (select max(id) from distribution.agreement_versions where published_at is not null) then raise exception 'The agreement has changed. Reload the page and read it again.'; end if;
  if length(v_name) < 2 then raise exception 'Type your full name'; end if;
  insert into distribution.agreements (distributor_id, version, signed_name, signed_by, tier, commission_pct, recurring_pct)
  select v, p_version, v_name, auth.uid(), t.name, t.commission_pct, t.recurring_pct from distribution.distributors d join distribution.tiers t on t.code = d.tier where d.id = v
  on conflict do nothing;
  perform distribution._touch(v);
end $$;

create or replace function distribution.portal_payout_details(p_method text, p_name text, p_details text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me_agreed(); v_text text := btrim(coalesce(p_details, '')); v_name text := distribution._plain(p_name); v_secret uuid; v_hint text;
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

create or replace function distribution.admin_lock_payout(p_id uuid, p_amount numeric) returns void
language plpgsql security definer set search_path = '' as $$
declare p distribution.payouts;
begin
  perform sysadmin.require_admin();
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  select * into p from distribution.payouts where id = p_id for update;
  if not found then raise exception 'Payout not found'; end if;
  if p.status <> 'draft' then raise exception 'This payout is already %', case p.status when 'approved' then 'being sent' else p.status end; end if;
  if p.amount is distinct from p_amount then raise exception 'This payout changed to % %. Nothing was locked. Reload the page.', p.amount, p.currency; end if;
  update distribution.payouts set status = 'approved' where id = p_id;
  perform sysadmin.log('partner_payout_locked', null, null, jsonb_build_object('payout', p_id, 'partner', p.distributor_id, 'amount', p.amount, 'currency', p.currency));
end $$;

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
  if d.user_id = auth.uid() or exists (select 1 from auth.users where id = auth.uid() and lower(email) = lower(d.email)) then return false; end if;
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

create or replace function distribution.apply(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_country text := upper(trim(coalesce(p->>'country', '')));
  v_email text := lower(trim(coalesce(p->>'email', '')));
  v_name text := trim(coalesce(p->>'company_name', ''));
  v_staff int := least(greatest(coalesce((p->>'sales_staff')::int, 0), 0), 10000);
  v_clients int := least(greatest(coalesce((p->>'current_clients')::int, 0), 0), 1000000);
  v_trades text[] := coalesce(array(select jsonb_array_elements_text(coalesce(p->'trades','[]'::jsonb)) limit 20), '{}');
  v_score int; v_open boolean; v_id uuid; v_status text;
  v_ip text := coalesce(current_setting('request.headers', true)::jsonb->>'x-forwarded-for', 'none');
  v_ip_hash text := encode(extensions.digest(v_ip, 'sha256'), 'hex');
  v_n int;
begin
  if length(v_name) < 2 or length(v_name) > 200 then raise exception 'Please enter your company name'; end if;
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Please enter a valid email'; end if;
  if v_country !~ '^[A-Z]{2}$' then raise exception 'Please choose your country'; end if;

  insert into distribution.apply_throttle (ip_hash, n) values (v_ip_hash, 1)
  on conflict (day, ip_hash) do update set n = distribution.apply_throttle.n + 1 returning n into v_n;
  if v_n > 5 then raise exception 'Too many applications today. Please try again tomorrow.'; end if;

  if exists (select 1 from distribution.distributors where lower(email) = v_email) then
    return jsonb_build_object('status', 'already_applied');
  end if;

  v_score := least(100,
      least(v_staff, 20) * 2
    + least(v_clients / 10, 30)
    + case when coalesce(p->>'website','') ~* '^https?://' then 10 else 0 end
    + case when coalesce(p->>'erp_experience','') in ('yes','true') then 15 else 0 end
    + least(coalesce(array_length(v_trades, 1), 0) * 3, 15));

  v_open := not exists (select 1 from distribution.territories t join distribution.distributors d
    on d.id = t.distributor_id and d.status = 'active' where t.country = v_country);
  v_status := case when v_score >= 50 and v_open then 'active' else 'vetting' end;

  insert into distribution.distributors (company_name, contact_name, email, phone, website, home_country,
    trades, status, fit_score, last_activity_at, notes)
  values (v_name, left(p->>'contact_name', 200), v_email, left(p->>'phone', 50), left(p->>'website', 300), v_country,
    v_trades, v_status, v_score, now(), left(p->>'pitch', 2000))
  returning id into v_id;

  if v_status = 'active' then
    insert into distribution.territories (distributor_id, country) values (v_id, v_country);
  end if;
  insert into distribution.autopilot_log (action, subject_id, detail)
    values ('application', v_id, jsonb_build_object('country', v_country, 'score', v_score, 'status', v_status));

  return jsonb_build_object('status', case when v_status = 'active' then 'approved' else 'in_review' end);
end $$;

create or replace function distribution._me() returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_email text;
begin
  if auth.uid() is null then raise exception 'Please sign in' using errcode = '42501'; end if;
  select id into v_id from distribution.distributors
    where user_id = auth.uid() and status in ('active','paused','dormant');
  if v_id is not null then return v_id; end if;

  select lower(email) into v_email from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if v_email is null then raise exception 'Not a distributor account' using errcode = '42501'; end if;
  update distribution.distributors set user_id = auth.uid(), updated_at = now()
    where lower(email) = v_email and user_id is null and status in ('active','paused','dormant')
    returning id into v_id;
  if v_id is null then raise exception 'Not a distributor account' using errcode = '42501'; end if;
  return v_id;
end $$;

create or replace function distribution._touch(p_id uuid) returns void
language sql security definer set search_path = '' as $$
  update distribution.distributors set last_activity_at = now(),
    status = case when status = 'dormant' then 'active' else status end
  where id = p_id;
$$;

create or replace function distribution.portal_work() returns jsonb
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
          where c.tenant_id = dl.tenant_id and dl.stage <> 'lost' and distribution._agreed(v)))), '{}')
      from distribution.deals dl left join distribution.leads l on l.id = dl.lead_id and l.distributor_id = v where dl.distributor_id = v),
    'prospects', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'business', business, 'trade', trade, 'contacted', contacted_at is not null, 'deal', deal_id is not null) order by created_at), '[]')
      from distribution.prospects where distributor_id = v));
end $$;

create or replace function distribution.admin_payout_details(p_payout uuid) returns jsonb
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

do $$ declare f regprocedure; begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'distribution'::regnamespace and proname in ('_print', '_short', '_queue_email', '_send_emails', '_host', '_visitor', '_me_owner', 'portal_team', 'portal_invites', 'portal_join', 'portal_team_change', '_held', '_run_checks', '_run_nudges', 'run_scale_daily', 'run_emails', '_batch_ready', '_payout_ref', 'admin_batches', 'admin_batch_start', 'admin_batch_file', 'admin_batch_rows', 'admin_batch_finish', 'admin_inbox', 'admin_partners', 'admin_bulk_status', 'admin_clear_flag', 'admin_retry_emails', 'admin_scale_settings') loop
    execute format('drop function %s', f);
  end loop;
end $$;
alter table distribution.payouts drop column batch_id, drop column account, drop column shown_at;
drop table distribution.payout_batches, distribution.flags, distribution.staff;
drop index distribution.emails_waiting_idx, distribution.emails_failed_idx, distribution.leads_open_idx, distribution.deals_customer_idx, distribution.commissions_ready_idx,
  distribution.commissions_payout_idx, distribution.payouts_distributor_idx, distribution.payouts_draft_idx, distribution.distributors_user_idx, distribution.distributors_ip_idx, distribution.autopilot_log_ran_idx, distribution.autopilot_log_payout_idx;
alter table distribution.payout_details drop column fingerprint;
alter table distribution.emails drop column status, drop column to_email, drop column subject, drop column body, drop column queued_at, drop column batch_id, drop column request_id,
  drop column split, drop column priority, drop column attempts, drop column next_try_at, drop column error;
alter table distribution.leads drop column checked_at;
alter table distribution.autopilot_settings drop column auto_approve, drop column auto_approve_daily, drop column min_payout, drop column payout_wait_days;
alter table distribution.distributors drop column kind, drop column review_reasons, drop column ip_hash, drop column leads_ok, drop column missed_leads, drop column last_lead_at, drop column win_rate;
notify pgrst, 'reload schema';
