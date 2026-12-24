-- 9470: partner commission comes only from money a customer really paid.
--   * A deal is won when its company's plan charge is paid (sysadmin.plan_charges). A partner can no longer mark
--     their own deal won, and a company given the paid plan by hand is not a sale.
--   * One commission line for each payment, worked out from what the card really paid after any discount or credit (9500),
--     in the currency paid. A customer who stops paying makes no more lines, so commission stops by itself.
--   * Each line is held for 30 days before it can go in a payout. A refund (9500) lowers or cancels it by itself.
--   * A payout is locked before the money is sent, so its amount can't change on the way. A refund after that comes off the next one.
--   * A deal a partner typed in earns only after an admin links it to the real company.
--   * A tier agreed by hand is kept; the nightly run used to put it back.
--   * Every admin action here needs two-step sign-in, as on the rest of the platform pages.
-- Needs 9500. Rollback: supabase/rollback/9470_partner_money_down.sql (refuses once commission from payments exists)

create or replace function distribution._guard() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  perform sysadmin.require_admin();
end $$;

alter table distribution.distributors add column if not exists tier_locked boolean not null default false;
alter table distribution.deals add column if not exists currency char(3) not null default 'USD';
create unique index if not exists deals_one_per_company on distribution.deals (tenant_id) where tenant_id is not null and stage <> 'lost';

alter table distribution.commissions add column if not exists invoice text, add column if not exists currency char(3) not null default 'USD',
  add column if not exists paid_amount numeric(14,2) not null default 0, add column if not exists rate_pct numeric(5,2) not null default 0,
  add column if not exists payable_at timestamptz not null default now() + interval '30 days', add column if not exists cancelled_reason text,
  add column if not exists refund_cancelled boolean not null default false,
  add column if not exists adjusts uuid references distribution.commissions(id) on delete cascade;   -- the line this one corrects
alter table distribution.commissions drop constraint if exists commissions_amount_check;
alter table distribution.commissions add constraint commissions_amount_check check (amount >= 0 or adjusts is not null);
create index if not exists commissions_adjusts_idx on distribution.commissions (adjusts) where adjusts is not null;
alter table distribution.commissions drop constraint if exists commissions_deal_id_kind_period_key;
create unique index if not exists commissions_invoice_uq on distribution.commissions (invoice);
create index if not exists commissions_distributor_idx on distribution.commissions (distributor_id, period);

-- One paid invoice: win the deal if it is the first payment, then record the commission. Safe to repeat.
-- Returns true when a commission line was made.
create or replace function distribution._credit_charge(p_invoice text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare c sysadmin.plan_charges; dl distribution.deals; v_partner record; v_kind text; v_rate numeric; v_paid numeric;
begin
  select * into c from sysadmin.plan_charges where invoice = p_invoice and status = 'paid' and total_cents > 0;
  if not found then return false; end if;   -- a free month is not a sale
  -- Only payments made after the partner brought the company in
  select * into dl from distribution.deals where tenant_id = c.tenant_id and stage <> 'lost' and registered_at <= c.paid_at for update;
  if not found or exists (select 1 from distribution.commissions where invoice = p_invoice) then return false; end if;
  v_paid := c.total_cents / 100.0;

  if dl.stage <> 'won' then
    update distribution.deals set stage = 'won', stage_changed_at = now(), closed_at = c.paid_at,
      annual_value = coalesce(c.price_cents, c.total_cents) / 100.0 * 12, currency = upper(c.currency) where id = dl.id returning * into dl;
    update distribution.leads set status = 'won' where id = dl.lead_id;
    update distribution.distributors set last_activity_at = now() where id = dl.distributor_id;
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('deal_won_on_payment', dl.id, jsonb_build_object('tenant', c.tenant_id, 'invoice', p_invoice));
  end if;

  if not (select accrue_commissions from distribution.autopilot_settings) then return false; end if;
  select d.status, tr.commission_pct, tr.recurring_pct into v_partner
    from distribution.distributors d join distribution.tiers tr on tr.code = d.tier where d.id = dl.distributor_id;
  v_kind := case when c.paid_at < dl.closed_at + interval '1 year' then 'first_year' else 'recurring' end;
  -- A removed partner gets a zero line, so the payment is not credited to them later by the nightly run
  v_rate := case when v_partner.status in ('terminated','rejected') then 0
    when v_kind = 'first_year' then v_partner.commission_pct else v_partner.recurring_pct end;
  insert into distribution.commissions (distributor_id, deal_id, kind, period, amount, invoice, currency, paid_amount, rate_pct, payable_at)
    values (dl.distributor_id, dl.id, v_kind, c.paid_at::date, round(v_paid * v_rate / 100, 2), p_invoice, upper(c.currency), v_paid, v_rate,
      c.paid_at + interval '30 days')
    on conflict (invoice) do nothing;
  if not found then return false; end if;
  perform distribution._apply_refund(p_invoice);   -- one made before this line was
  return true;
end $$;

-- A payout that comes to nothing is dropped, and its lines wait for the next one
create or replace function distribution._drop_empty_payout(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update distribution.payouts set status = 'cancelled' where id = p_id and status = 'draft' and amount <= 0;
  if found then update distribution.commissions set status = 'accrued', payout_id = null where payout_id = p_id and status = 'approved'; end if;
end $$;

-- A refund takes the partner's share of it back, and gives it again if the bank turns the refund down. Safe to repeat.
-- Commission not sent yet is changed itself. Once it is being sent or is paid the line stays as it was, and the
-- difference waits as a line of its own, plus or minus, for the partner's next payout.
create or replace function distribution._apply_refund(p_invoice text) returns void
language plpgsql security definer set search_path = '' as $$
declare c distribution.commissions; v_total int; v_left int; v_amount numeric; v_diff numeric; v_paid numeric; v_old numeric;
begin
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  select * into c from distribution.commissions where invoice = p_invoice for update;
  if not found or (c.status = 'clawed_back' and not c.refund_cancelled) then return; end if;   -- cancelled by hand stays cancelled
  select total_cents into v_total from sysadmin.plan_charges where invoice = p_invoice;
  v_left := greatest(v_total - coalesce((select sum(amount_cents) from sysadmin.plan_refunds where invoice = p_invoice and status <> 'failed'), 0), 0);
  v_amount := round(v_left / 100.0 * c.rate_pct / 100, 2);

  if c.status = 'paid' or exists (select 1 from distribution.payouts where id = c.payout_id and status in ('approved', 'paid'))
     or exists (select 1 from distribution.commissions where adjusts = c.id and status <> 'accrued') then   -- the last: sending failed after a correction was used
    -- What is owed now, less what was sent and what earlier differences already settled
    select v_amount - c.amount - coalesce(sum(amount) filter (where status <> 'accrued'), 0),
        v_left / 100.0 - c.paid_amount - coalesce(sum(paid_amount) filter (where status <> 'accrued'), 0), coalesce(sum(amount) filter (where status = 'accrued'), 0)
      into v_diff, v_paid, v_old from distribution.commissions where adjusts = c.id;
    if v_diff = v_old then return; end if;
    delete from distribution.commissions where adjusts = c.id and status = 'accrued';
    if v_diff <> 0 then
      insert into distribution.commissions (distributor_id, deal_id, kind, period, amount, currency, paid_amount, rate_pct, payable_at, adjusts, cancelled_reason)
        values (c.distributor_id, c.deal_id, c.kind, c.period, v_diff, c.currency, v_paid, c.rate_pct, now(), c.id,
          case when v_diff < 0 then 'Customer refunded after this was paid out' else 'A refund did not go through' end);
    end if;
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('refund_after_payout', c.id, jsonb_build_object('invoice', p_invoice, 'next_payout', v_diff));
    return;
  end if;

  delete from distribution.commissions where adjusts = c.id;   -- left from a payout that was not sent after all
  if v_left / 100.0 = c.paid_amount then return; end if;
  update distribution.commissions set paid_amount = v_left / 100.0, amount = v_amount, refund_cancelled = v_left = 0,
    status = case when v_left = 0 then 'clawed_back' when c.status = 'clawed_back' then 'accrued' else c.status end,
    payout_id = case when c.status = 'clawed_back' then null else c.payout_id end,
    cancelled_reason = case when v_left < v_total then 'Payment refunded' end where id = c.id;
  if c.status = 'approved' then
    update distribution.payouts set amount = amount - c.amount + v_amount where id = c.payout_id;
    perform distribution._drop_empty_payout(c.payout_id);
  end if;
end $$;

-- Runs inside the refund's own save, so like a payment it is never stopped by a problem here
create or replace function distribution._on_refund() returns trigger
language plpgsql security definer set search_path = '' set lock_timeout = '500ms' as $$
begin
  begin
    perform distribution._apply_refund(new.invoice);
  exception when others then
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('commission_error', new.tenant_id, jsonb_build_object('invoice', new.invoice, 'error', sqlerrm));
  end;
  return new;
end $$;
drop trigger if exists distribution_refund on sysadmin.plan_refunds;
create trigger distribution_refund after insert or update of status on sysadmin.plan_refunds
  for each row execute function distribution._on_refund();

-- Runs inside the billing service's own save, so a problem here is written down and never stops a payment being recorded.
-- That save has 3 seconds in all, and running out of time cannot be caught, so waiting for a lock gives up well before.
create or replace function distribution._on_charge_paid() returns trigger
language plpgsql security definer set search_path = '' set lock_timeout = '500ms' as $$
begin
  if new.status <> 'paid' then return new; end if;
  begin
    perform distribution._credit_charge(new.invoice);
  exception when others then
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('commission_error', new.tenant_id, jsonb_build_object('invoice', new.invoice, 'error', sqlerrm));
  end;
  return new;
end $$;
drop trigger if exists distribution_charge_paid on sysadmin.plan_charges;
create trigger distribution_charge_paid after insert or update of status on sysadmin.plan_charges
  for each row execute function distribution._on_charge_paid();

-- 6945 won a deal on any move to a paid plan, including one given by hand
drop trigger if exists distribution_win_on_paid on sysadmin.tenant_plans;
drop function if exists distribution._win_on_paid();

-- Commission by currency, for one partner or for all: held, ready to pay out, in a payout, paid
create or replace function distribution._money(p_distributor uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(q) order by q.currency), '[]') from (
    select currency, coalesce(sum(amount) filter (where status = 'accrued' and payable_at > now()), 0) held,
      coalesce(sum(amount) filter (where status = 'accrued' and payable_at <= now()), 0) ready,
      coalesce(sum(amount) filter (where status = 'approved'), 0) in_payout, coalesce(sum(amount) filter (where status = 'paid'), 0) paid
    from distribution.commissions where (p_distributor is null or distributor_id = p_distributor) and status <> 'clawed_back' and amount <> 0
    group by currency) q
$$;

-- As 6900, on its own so it can also run more often than once a night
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

create or replace function distribution.run_autopilot(p_force boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s distribution.autopilot_settings;
  v_leads jsonb; v_dormant int := 0; v_tiered int := 0; v_accrued int := 0;
  r record;
begin
  if auth.uid() is not null then perform distribution._guard(); end if;
  select * into s from distribution.autopilot_settings;
  if not s.enabled and not p_force then return jsonb_build_object('skipped', 'autopilot off'); end if;

  v_leads := distribution._run_leads();

  -- 3. Dormant distributors
  with u as (
    update distribution.distributors set status = 'dormant', updated_at = now()
    where status = 'active' and coalesce(last_activity_at, created_at) < now() - make_interval(days => s.dormant_days)
    returning id
  ) select count(*) into v_dormant from u;

  -- 4. Tiers follow money really received in the last 12 months. A tier agreed by hand is left alone, and so is
  -- a partner paid in other currencies: the limits are in US dollars and we keep no exchange rates of our own.
  if s.auto_tier then
    for r in
      select d.id, d.tier,
        (select tr.code from distribution.tiers tr
          where tr.min_annual_revenue <= coalesce(x.rev, 0) and tr.min_active_customers <= coalesce(x.cust, 0)
          order by tr.rank desc limit 1) new_tier
      from distribution.distributors d
      left join lateral (
        select sum(g.paid) rev, count(*) filter (where g.paid > 0) cust, bool_and(g.usd) all_usd from (
          select sum(c.paid_amount) paid, bool_and(c.currency = 'USD') usd from distribution.commissions c
          where c.distributor_id = d.id and c.status <> 'clawed_back' and c.period > current_date - interval '12 months' group by c.deal_id) g
      ) x on true
      where d.status = 'active' and not d.tier_locked and coalesce(x.all_usd, true)
    loop
      if r.new_tier is distinct from r.tier then
        update distribution.distributors set tier = r.new_tier, updated_at = now() where id = r.id;
        insert into distribution.autopilot_log (action, subject_id, detail)
          values ('tier_changed', r.id, jsonb_build_object('from', r.tier, 'to', r.new_tier));
        v_tiered := v_tiered + 1;
      end if;
    end loop;
  end if;

  -- 5. Commission is recorded as each payment or refund arrives. This only catches up on any that failed then.
  for r in select distinct f.invoice from sysadmin.plan_refunds f join distribution.commissions x on x.invoice = f.invoice
    where f.created_at > now() - interval '90 days' loop
    begin
      perform distribution._apply_refund(r.invoice);
    exception when others then
      insert into distribution.autopilot_log (action, detail)
        values ('commission_error', jsonb_build_object('invoice', r.invoice, 'error', sqlerrm));
    end;
  end loop;
  for r in select c.invoice from sysadmin.plan_charges c
    where c.status = 'paid' and c.total_cents > 0 and exists (select 1 from distribution.deals dl where dl.tenant_id = c.tenant_id and dl.stage <> 'lost')
      and not exists (select 1 from distribution.commissions x where x.invoice = c.invoice) order by c.paid_at loop
    begin
      if distribution._credit_charge(r.invoice) then v_accrued := v_accrued + 1; end if;
    exception when others then
      insert into distribution.autopilot_log (action, detail)
        values ('commission_error', jsonb_build_object('invoice', r.invoice, 'error', sqlerrm));
    end;
  end loop;

  insert into distribution.autopilot_log (action, detail) values ('run', jsonb_build_object(
    'dormant', v_dormant, 'tier_changes', v_tiered, 'commissions', v_accrued) || v_leads);
  return jsonb_build_object('dormant', v_dormant, 'tier_changes', v_tiered, 'commissions', v_accrued) || v_leads;
end $$;

-- A draft payout for each partner and currency, from commission whose 30 days are over. Nothing is made while they owe us more than that.
create or replace function distribution.admin_build_payouts() returns integer
language plpgsql security definer set search_path = '' as $$
declare r record; v_pid uuid; v_n int := 0;
begin
  perform sysadmin.require_admin();
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  for r in select distributor_id, currency, array_agg(id) ids, sum(amount) total from (
      select id, distributor_id, currency, amount from distribution.commissions
      where status = 'accrued' and (invoice is not null or adjusts is not null) and payout_id is null and payable_at <= now() and amount <> 0 for update) x
    group by distributor_id, currency having sum(amount) > 0 loop
    insert into distribution.payouts (distributor_id, amount, currency) values (r.distributor_id, r.total, r.currency) returning id into v_pid;
    update distribution.commissions set payout_id = v_pid, status = 'approved' where id = any (r.ids);
    v_n := v_n + 1;
  end loop;
  perform sysadmin.log('partner_payouts_built', null, null, jsonb_build_object('payouts', v_n));
  return v_n;
end $$;

-- Before the money is sent: from here the amount can't change. It must still be the amount the admin was looking at.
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

-- The bank turned it down, or the admin stopped. The lines go back to wait for the next payout, less any refund since.
create or replace function distribution.admin_unlock_payout(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare p distribution.payouts; v_invoices text[]; v text;
begin
  perform sysadmin.require_admin();
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  select * into p from distribution.payouts where id = p_id for update;
  if not found then raise exception 'Payout not found'; end if;
  if p.status <> 'approved' then raise exception 'Only a payout that is being sent can be taken back'; end if;
  update distribution.payouts set status = 'cancelled' where id = p_id;
  select array_agg(invoice) into v_invoices from distribution.commissions where payout_id = p_id and invoice is not null;
  update distribution.commissions set status = 'accrued', payout_id = null where payout_id = p_id and status = 'approved';
  foreach v in array coalesce(v_invoices, '{}') loop perform distribution._apply_refund(v); end loop;
  perform sysadmin.log('partner_payout_not_sent', null, null, jsonb_build_object('payout', p_id, 'partner', p.distributor_id, 'amount', p.amount, 'currency', p.currency));
end $$;

-- Written down after the money has been sent from the bank. Nothing is sent from here.
create or replace function distribution.admin_mark_payout_paid(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare p distribution.payouts;
begin
  perform sysadmin.require_admin();
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  select * into p from distribution.payouts where id = p_id for update;
  if not found then raise exception 'Payout not found'; end if;
  if p.status = 'draft' then raise exception 'Start the payment first'; end if;
  if p.status <> 'approved' then raise exception 'This payout is already %', p.status; end if;
  update distribution.payouts set status = 'paid', paid_at = now() where id = p_id;
  update distribution.commissions set status = 'paid' where payout_id = p_id and status = 'approved';
  perform sysadmin.log('partner_payout_paid', null, null, jsonb_build_object('payout', p_id, 'partner', p.distributor_id, 'amount', p.amount, 'currency', p.currency));
end $$;

-- The customer was refunded, or the payment was disputed
create or replace function distribution.admin_cancel_commission(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare c distribution.commissions; p distribution.payouts; v_reason text := left(trim(coalesce(p_reason, '')), 300);
begin
  perform sysadmin.require_admin();
  if v_reason = '' then raise exception 'Give a reason'; end if;
  perform pg_advisory_xact_lock(hashtext('distribution.payouts'));
  select * into c from distribution.commissions where id = p_id for update;
  if not found then raise exception 'Commission not found'; end if;
  if c.status = 'clawed_back' then raise exception 'This commission is already cancelled'; end if;
  if c.adjusts is not null then raise exception 'This line follows the customer''s refunds and cannot be cancelled'; end if;
  if exists (select 1 from distribution.commissions where adjusts = c.id) then raise exception 'A refund was already taken off for this payment'; end if;
  select * into p from distribution.payouts where id = c.payout_id for update;
  if c.status = 'paid' or p.status in ('approved','paid') then raise exception 'This commission is already in a payout that was approved or sent'; end if;
  update distribution.commissions set status = 'clawed_back', cancelled_reason = v_reason where id = p_id;
  update distribution.payouts set amount = amount - c.amount where id = p.id;
  perform distribution._drop_empty_payout(p.id);
  perform sysadmin.log('partner_commission_cancelled', null, null, jsonb_build_object('commission', p_id, 'amount', c.amount, 'currency', c.currency, 'reason', v_reason));
end $$;

-- Say which real company a partner's typed-in deal is. Payments since the deal was registered are credited at once.
create or replace function distribution.admin_link_deal(p_deal uuid, p_tenant uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare dl distribution.deals; r record;
begin
  perform sysadmin.require_admin();
  select * into dl from distribution.deals where id = p_deal for update;
  if not found then raise exception 'Deal not found'; end if;
  if dl.stage = 'won' and dl.tenant_id is not null then raise exception 'This deal is already won and its company cannot change'; end if;
  if not exists (select 1 from public.tenants where id = p_tenant) then raise exception 'Company not found'; end if;
  if exists (select 1 from distribution.deals where tenant_id = p_tenant and stage <> 'lost' and id <> p_deal) then
    raise exception 'That company is already credited to a partner'; end if;
  -- One a partner marked won before 9470 goes back a step: the first real payment wins it and starts the first year
  update distribution.deals set tenant_id = p_tenant, stage = case when stage = 'won' then 'proposal' else stage end,
    closed_at = case when stage = 'won' then null else closed_at end where id = p_deal;
  delete from distribution.leads where tenant_id = p_tenant and status in ('new','routed','returned');
  for r in select invoice from sysadmin.plan_charges where tenant_id = p_tenant and status = 'paid' order by paid_at loop
    perform distribution._credit_charge(r.invoice);
  end loop;
  perform sysadmin.log('partner_deal_linked', null, p_tenant, jsonb_build_object('deal', p_deal, 'partner', dl.distributor_id));
end $$;

-- A tier agreed with this partner. Null puts them back on the automatic tiers.
create or replace function distribution.admin_set_tier(p_id uuid, p_tier text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_from text;
begin
  perform sysadmin.require_admin();
  if p_tier is not null and not exists (select 1 from distribution.tiers where code = p_tier) then raise exception 'Unknown tier'; end if;
  select tier into v_from from distribution.distributors where id = p_id for update;
  if not found then raise exception 'Distributor not found'; end if;
  update distribution.distributors set tier = coalesce(p_tier, tier), tier_locked = p_tier is not null, updated_at = now() where id = p_id;
  perform sysadmin.log('partner_tier_set', null, null, jsonb_build_object('partner', p_id, 'from', v_from, 'to', coalesce(p_tier, 'automatic')));
end $$;

-- As 6900, and a tier other than the first one counts as agreed by hand
create or replace function distribution.admin_save_distributor(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform distribution._guard();
  if coalesce(trim(p->>'company_name'), '') = '' or coalesce(trim(p->>'email'), '') = '' then
    raise exception 'Company name and email are required';
  end if;
  if length(coalesce(p->>'home_country','')) <> 2 then raise exception 'Home country must be a 2-letter code'; end if;
  insert into distribution.distributors (id, company_name, contact_name, email, phone, website, home_country, tier, status, capacity, notes, tier_locked)
  values (coalesce((p->>'id')::uuid, gen_random_uuid()), trim(p->>'company_name'), p->>'contact_name', lower(trim(p->>'email')),
    p->>'phone', p->>'website', upper(p->>'home_country'), coalesce(p->>'tier','referral'),
    coalesce(p->>'status','applied'), coalesce((p->>'capacity')::int, 25), p->>'notes', coalesce(p->>'tier','referral') <> 'referral')
  on conflict (id) do update set company_name = excluded.company_name, contact_name = excluded.contact_name,
    email = excluded.email, phone = excluded.phone, website = excluded.website, home_country = excluded.home_country,
    tier = excluded.tier,
    tier_locked = distribution.distributors.tier_locked or excluded.tier <> distribution.distributors.tier, status = excluded.status, capacity = excluded.capacity, notes = excluded.notes, updated_at = now()
  returning id into v_id;
  return v_id;
end $$;

-- As 6900, plus deals, commission lines and money by currency. Dollar totals count dollar payments only.
create or replace function distribution.admin_overview() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform distribution._guard();
  return jsonb_build_object(
    'kpis', (select jsonb_build_object(
      'active', count(*) filter (where status = 'active'),
      'applied', count(*) filter (where status in ('applied','vetting')),
      'dormant', count(*) filter (where status = 'dormant'),
      'countries', (select count(distinct t.country) from distribution.territories t
                    join distribution.distributors x on x.id = t.distributor_id and x.status = 'active'),
      'pipeline', (select coalesce(sum(annual_value),0) from distribution.deals where stage not in ('won','lost')),
      'won_12m', (select coalesce(sum(paid_amount),0) from distribution.commissions where currency = 'USD' and status <> 'clawed_back' and period > current_date - interval '12 months'),
      'owed', (select coalesce(sum(amount),0) from distribution.commissions where currency = 'USD' and status in ('accrued','approved')),
      'unrouted', (select count(*) from distribution.leads where status in ('new','returned'))
    ) from distribution.distributors),
    'tiers', (select coalesce(jsonb_agg(to_jsonb(t) order by t.rank), '[]') from distribution.tiers t),
    'settings', (select to_jsonb(s) from distribution.autopilot_settings s),
    'distributors', (select coalesce(jsonb_agg(x order by x->>'status', (x->>'won')::numeric desc), '[]') from (
      select jsonb_build_object('id', d.id, 'company_name', d.company_name, 'email', d.email,
        'home_country', d.home_country, 'tier', d.tier, 'tier_locked', d.tier_locked, 'status', d.status, 'fit_score', d.fit_score,
        'countries', (select coalesce(array_agg(distinct country), '{}') from distribution.territories where distributor_id = d.id),
        'open_leads', (select count(*) from distribution.leads where distributor_id = d.id and status in ('routed','accepted')),
        'won', (select coalesce(sum(paid_amount),0) from distribution.commissions where distributor_id = d.id and currency = 'USD' and status <> 'clawed_back'),
        'last_activity_at', d.last_activity_at) x
      from distribution.distributors d where d.status <> 'rejected' limit 500) q),
    'recruit_targets', (select coalesce(jsonb_agg(jsonb_build_object('country', country, 'leads', n) order by n desc), '[]') from (
      select l.country, count(*) n from distribution.leads l
      where l.status in ('new','returned')
        and not exists (select 1 from distribution.territories t join distribution.distributors d
                        on d.id = t.distributor_id and d.status = 'active' where t.country = l.country)
      group by l.country order by n desc limit 15) r),
    'log', (select coalesce(jsonb_agg(to_jsonb(g) order by g.ran_at desc), '[]') from (
      select ran_at, action, subject_id, detail from distribution.autopilot_log order by id desc limit 30) g),
    'money', distribution._money(null),
    'deals', (select coalesce(jsonb_agg(to_jsonb(q) order by q.stage_changed_at desc), '[]') from (
      select dl.id, dl.customer_name, dl.country, dl.stage, dl.annual_value, dl.currency, dl.source, dl.stage_changed_at,
        dl.tenant_id, t.name as company, d.company_name as partner
      from distribution.deals dl join distribution.distributors d on d.id = dl.distributor_id
      left join public.tenants t on t.id = dl.tenant_id order by dl.stage_changed_at desc limit 200) q),
    'payouts', (select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc, q.id), '[]') from (
      select p.id, d.company_name as partner, p.amount, p.currency, p.status, p.created_at, p.paid_at
      from distribution.payouts p join distribution.distributors d on d.id = p.distributor_id order by p.created_at desc, p.id limit 100) q),
    'commissions', (select coalesce(jsonb_agg(to_jsonb(q) order by q.paid_on desc, q.id), '[]') from (
      select c.id, d.company_name as partner, dl.customer_name as customer, c.period as paid_on, c.paid_amount, c.rate_pct,
        c.amount, c.currency, c.payable_at, c.status, c.cancelled_reason, c.adjusts is not null as correction, p.status as payout_status
      from distribution.commissions c join distribution.distributors d on d.id = c.distributor_id
      join distribution.deals dl on dl.id = c.deal_id left join distribution.payouts p on p.id = c.payout_id
      order by c.period desc, c.id limit 200) q)
  );
end $$;

-- As 6995, and: a quiet partner's link still counts, and a partner is recognised by email before their first portal visit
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

-- As 6925, but only a payment makes a deal won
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

-- As 6925, plus money by currency and each payment
create or replace function distribution.portal_overview() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  perform distribution._touch(v);
  return jsonb_build_object(
    'me', (select jsonb_build_object('company_name', d.company_name, 'status', d.status, 'tier', tr.name,
        'commission_pct', tr.commission_pct, 'recurring_pct', tr.recurring_pct,
        'tier_locked', d.tier_locked,
        'next_tier', (select jsonb_build_object('name', n.name, 'min_annual_revenue', n.min_annual_revenue,
            'min_active_customers', n.min_active_customers)
          from distribution.tiers n where n.rank = tr.rank + 1),
        'won_12m', (select coalesce(sum(paid_amount),0) from distribution.commissions
          where distributor_id = v and currency = 'USD' and status <> 'clawed_back' and period > current_date - interval '12 months'),
        'customers_12m', (select count(*) from (select 1 from distribution.commissions   -- one refunded in full does not count
          where distributor_id = v and status <> 'clawed_back' and period > current_date - interval '12 months' group by deal_id having sum(paid_amount) > 0) q),
        'countries', (select coalesce(array_agg(distinct country), '{}') from distribution.territories where distributor_id = v))
      from distribution.distributors d join distribution.tiers tr on tr.code = d.tier where d.id = v),
    'leads', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'company_name', company_name, 'country', country,
        'trade', trade, 'est_value', est_value, 'status', status, 'routed_at', routed_at) order by routed_at desc), '[]')
      from distribution.leads where distributor_id = v and status in ('routed','accepted')),
    'deals', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'customer_name', customer_name, 'country', country,
        'stage', stage, 'annual_value', annual_value, 'currency', currency, 'protected_until', protected_until) order by stage_changed_at desc), '[]')
      from distribution.deals where distributor_id = v),
    'commissions', (select jsonb_build_object(
        'accrued', coalesce(sum(amount) filter (where status = 'accrued'), 0),
        'approved', coalesce(sum(amount) filter (where status = 'approved'), 0),
        'paid', coalesce(sum(amount) filter (where status = 'paid'), 0))
      from distribution.commissions where distributor_id = v and currency = 'USD'),
    'money', distribution._money(v),
    'payments', (select coalesce(jsonb_agg(to_jsonb(q) order by q.paid_on desc, q.id), '[]') from (
      select c.id, dl.customer_name as customer, c.period as paid_on, c.rate_pct, c.amount, c.currency, c.payable_at, c.status,
        case when c.adjusts is not null then c.cancelled_reason end as note
      from distribution.commissions c join distribution.deals dl on dl.id = c.deal_id
      where c.distributor_id = v and c.amount <> 0 order by c.period desc, c.id limit 100) q),
    'payouts', (select coalesce(jsonb_agg(jsonb_build_object('amount', amount, 'currency', currency, 'status', status,
        'created_at', created_at, 'paid_at', paid_at) order by created_at desc), '[]')
      from distribution.payouts where distributor_id = v)
  );
end $$;

-- Postgres lets everyone call a new function unless told otherwise
do $$ declare f regprocedure; begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'distribution'::regnamespace and proname <> 'apply' loop
    execute format('revoke all on function %s from public, anon', f);
  end loop;
  for f in select oid::regprocedure from pg_proc where pronamespace = 'distribution'::regnamespace and proname like '\_%' loop
    execute format('revoke all on function %s from authenticated', f);
  end loop;
end $$;
grant execute on function distribution.admin_cancel_commission(uuid, text), distribution.admin_link_deal(uuid, uuid),
  distribution.admin_set_tier(uuid, text), distribution.admin_mark_payout_paid(uuid), distribution.admin_lock_payout(uuid, numeric), distribution.admin_unlock_payout(uuid) to authenticated;
notify pgrst, 'reload schema';
