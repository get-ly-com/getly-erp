-- Undo 9510. Refuses once a partner has agreed: the agreements are the record of what we promised them.
do $$ begin
  if exists (select 1 from distribution.agreements) then raise exception 'Partners have signed the agreement. Keep 9510 and fix forward.'; end if;
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname in ('distribution-leads', 'distribution-reminders');
  end if;
end $$;
drop trigger distribution_welcome_email on distribution.distributors;
drop trigger distribution_deal_next on distribution.deals;
drop trigger distribution_optout_contact on distribution.partner_optouts;
delete from distribution.payout_details;
drop table distribution.payout_details, distribution.agreements, distribution.agreement_versions, distribution.prospects, distribution.partner_contacts, distribution.emails;
do $$ declare f regprocedure; begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'distribution'::regnamespace and proname in ('_email', '_line', '_welcome_email', '_agreed', '_best_distributor',
      '_run_reminders', 'run_leads_hourly', 'run_reminders_daily', 'share_contact', 'partner_sharing', 'stop_sharing_contact', '_optout_contact', '_declined', '_me_agreed', '_deal_next', 'portal_ask_intro',
      'portal_deal_stage', 'portal_deal_next', 'portal_agree', 'portal_payout_details', '_payout_details_gone', 'portal_trained', 'portal_prospect', '_start', 'portal_work', 'admin_payout_details',
      'admin_agreement_save', 'admin_partner_work') loop
    execute format('drop function %s', f);
  end loop;
end $$;
alter table distribution.distributors drop column trained_at;
alter table distribution.leads drop column tried, drop column intro_asked_at;
alter table distribution.deals drop column next_step, drop column next_on, drop column reminded_for, drop column lost_reason, drop column lost_note;
alter table distribution.autopilot_settings alter column rescue_stale_days set default 21;
update distribution.autopilot_settings set rescue_stale_days = 21 where rescue_stale_days = 2;

create or replace function distribution._welcome() returns trigger
language plpgsql security definer set search_path = '' as $$
declare k text; v_tier record; v_body text;
begin
  if new.status <> 'active' or new.welcomed_at is not null then return new; end if;
  begin
    select decrypted_secret into k from vault.decrypted_secrets where name = 'resend_api_key' limit 1;
    if coalesce(k, '') = '' then
      insert into distribution.autopilot_log (action, subject_id, detail)
        values ('welcome_email_skipped', new.id, jsonb_build_object('reason', 'no email key'));
      return new;
    end if;
    select name, commission_pct, recurring_pct into v_tier from distribution.tiers where code = new.tier;
    v_body := 'Hello ' || coalesce(nullif(trim(new.contact_name), ''), new.company_name) || E',\n\n'
      || 'Welcome to the ErpJoy partner network. ' || new.company_name || ' is approved as a '
      || v_tier.name || '.' || E'\n\n'
      || 'You earn ' || v_tier.commission_pct || '% of each customer''s first-year fees'
      || case when v_tier.recurring_pct > 0 then ' and ' || v_tier.recurring_pct || '% every year after' else '' end
      || E'. Grow your sales to move up a tier and earn more.\n\n'
      || E'Sign in to your partner portal with this email address:\nhttps://app.erpjoy.com/partners/portal\n\n'
      || E'There you will see the leads we send you, register your own deals (each one is protected for you for 90 days) and track your commission.\n\n'
      || E'The ErpJoy team\nsupport@erpjoy.com';
    perform net.http_post(
      url := 'https://api.resend.com/emails',
      body := jsonb_build_object('from', '"ErpJoy Partners" <support@erpjoy.com>',
        'to', jsonb_build_array(new.email),
        'subject', 'Welcome to the ErpJoy partner network',
        'text', v_body),
      headers := jsonb_build_object('Authorization', 'Bearer ' || k, 'Content-Type', 'application/json'),
      timeout_milliseconds := 8000);
    new.welcomed_at := now();
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('welcome_email_sent', new.id, jsonb_build_object('tier', new.tier));
  exception when others then
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('welcome_email_error', new.id, jsonb_build_object('error', sqlerrm));
  end;
  return new;
end $$;

create or replace function distribution._best_distributor(p_country char(2), p_trade text)
returns uuid language sql stable security definer set search_path = '' as $$
  with load as (
    select distributor_id, count(*) open_leads
    from distribution.leads where status in ('routed','accepted') group by distributor_id
  ), wins as (
    select distributor_id,
      count(*) filter (where stage = 'won')::numeric / greatest(count(*) filter (where stage in ('won','lost')), 1) win_rate
    from distribution.deals group by distributor_id
  )
  select d.id
  from distribution.distributors d
  join distribution.territories t on t.distributor_id = d.id and t.country = p_country
    and (t.trade is null or t.trade = p_trade)
  join distribution.tiers tr on tr.code = d.tier
  left join load l on l.distributor_id = d.id
  left join wins w on w.distributor_id = d.id
  where d.status = 'active' and coalesce(l.open_leads, 0) < d.capacity
  order by t.exclusive desc, tr.rank desc, coalesce(w.win_rate, 0) desc, coalesce(l.open_leads, 0)
  limit 1
$$;

create or replace function distribution._run_leads() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s distribution.autopilot_settings; r record; v_target uuid; v_routed int := 0; v_rescued int := 0;
begin
  select * into s from distribution.autopilot_settings;
  -- 1. Route new and returned leads
  if s.route_leads then
    for r in select id, country, trade from distribution.leads where status in ('new','returned') loop
      v_target := distribution._best_distributor(r.country, r.trade);
      if v_target is not null then
        update distribution.leads set distributor_id = v_target, status = 'routed', routed_at = now() where id = r.id;
        insert into distribution.autopilot_log (action, subject_id, detail)
          values ('lead_routed', r.id, jsonb_build_object('distributor', v_target));
        v_routed := v_routed + 1;
      end if;
    end loop;
  end if;

  -- 2. Rescue stale leads: routed but untouched -> back to the pool for another distributor
  for r in select id, distributor_id from distribution.leads
    where status = 'routed' and routed_at < now() - make_interval(days => s.rescue_stale_days) loop
    update distribution.leads set status = 'returned', distributor_id = null where id = r.id;
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('lead_rescued', r.id, jsonb_build_object('from', r.distributor_id));
    v_rescued := v_rescued + 1;
  end loop;
  return jsonb_build_object('routed', v_routed, 'rescued', v_rescued);
end $$;

create or replace function distribution.portal_lead(p_lead uuid, p_action text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me(); l distribution.leads;
begin
  select * into l from distribution.leads where id = p_lead and distributor_id = v and status = 'routed' for update;
  if not found then raise exception 'Lead not found'; end if;
  if p_action = 'accept' then
    update distribution.leads set status = 'accepted' where id = p_lead;
    insert into distribution.deals (distributor_id, lead_id, customer_name, country, annual_value)
      values (v, p_lead, l.company_name, l.country, l.est_value);
  elsif p_action = 'return' then
    update distribution.leads set status = 'returned', distributor_id = null where id = p_lead;
  else raise exception 'Unknown action';
  end if;
  insert into distribution.autopilot_log (action, subject_id, detail)
    values ('lead_' || p_action || 'ed', p_lead, jsonb_build_object('distributor', v));
  perform distribution._touch(v);
end $$;

create or replace function distribution.portal_register_deal(p_customer text, p_country text, p_annual_value numeric)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me(); v_id uuid; v_c text := upper(trim(coalesce(p_country,'')));
begin
  if length(trim(coalesce(p_customer,''))) < 2 then raise exception 'Enter the customer name'; end if;
  if v_c !~ '^[A-Z]{2}$' then raise exception 'Country must be a 2-letter code'; end if;
  if coalesce(p_annual_value, 0) < 0 or p_annual_value > 100000000 then raise exception 'Check the deal value'; end if;
  if exists (select 1 from distribution.deals where country = v_c and lower(customer_name) = lower(trim(p_customer))
      and distributor_id <> v and stage not in ('lost') and (stage = 'won' or protected_until > now())) then
    raise exception 'This customer is already registered by another partner';
  end if;
  insert into distribution.deals (distributor_id, customer_name, country, annual_value)
    values (v, trim(p_customer), v_c, coalesce(p_annual_value, 0)) returning id into v_id;
  perform distribution._touch(v);
  return v_id;
end $$;

create or replace function distribution.portal_deal_stage(p_deal uuid, p_stage text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  if p_stage = 'won' then raise exception 'A deal is marked won for you when the customer pays'; end if;
  if p_stage not in ('registered','demo','proposal','lost') then raise exception 'Unknown stage'; end if;
  update distribution.deals set stage = p_stage, stage_changed_at = now(),
    closed_at = case when p_stage in ('won','lost') then now() else null end
  where id = p_deal and distributor_id = v and stage <> 'won';
  if not found then raise exception 'Deal not found or already won'; end if;
  update distribution.leads l set status = case when p_stage = 'won' then 'won' when p_stage = 'lost' then 'lost' else l.status end
    from distribution.deals d where d.id = p_deal and l.id = d.lead_id;
  perform distribution._touch(v);
end $$;

create or replace function distribution.admin_set_status(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform distribution._guard();
  update distribution.distributors set status = p_status, updated_at = now(),
    last_activity_at = case when p_status = 'active' then now() else last_activity_at end
  where id = p_id;
  if not found then raise exception 'Distributor not found'; end if;
end $$;

create or replace function distribution.admin_build_payouts() returns integer
language plpgsql security definer set search_path = '' as $$
declare r record; v_pid uuid; v_n int := 0;
begin
  perform sysadmin.require_admin();
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  for r in select distributor_id, currency, array_agg(id) ids, sum(amount) total from (
      select id, distributor_id, currency, amount from distribution.commissions
      where status = 'accrued' and invoice is not null and payout_id is null and payable_at <= now() and amount > 0 for update) x
    group by distributor_id, currency loop
    insert into distribution.payouts (distributor_id, amount, currency) values (r.distributor_id, r.total, r.currency) returning id into v_pid;
    update distribution.commissions set payout_id = v_pid, status = 'approved' where id = any (r.ids);
    v_n := v_n + 1;
  end loop;
  perform sysadmin.log('partner_payouts_built', null, null, jsonb_build_object('payouts', v_n));
  return v_n;
end $$;

revoke all on function distribution._best_distributor(char, text), distribution.portal_deal_stage(uuid, text) from public, anon, authenticated;
grant execute on function distribution.portal_deal_stage(uuid, text) to authenticated;
notify pgrst, 'reload schema';
