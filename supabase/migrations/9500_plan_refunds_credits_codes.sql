-- 9500: refunds, credits and discount codes for what companies pay ErpJoy by card (6828 to 6831).
--   * Every card charge now keeps its price, discount, credit and total. The database works them out, not the service.
--   * Credit is a list of rows that is only added to. Credit used by a charge is reserved when the invoice is made, and
--     given back if that invoice is cancelled.
--   * One discount code at a time per company, and each code once per company.
--   * A refund is written down first and sent by the integration-service. It can never be more than what was paid by card.
--     It asks for a two-step code from the last 10 minutes (9400).
-- Going live: this first, then the integration-service, then the app. The older service keeps working in between, but charges
-- the full price and keeps no amounts, so make no codes or credit before the new one runs.
-- Undo: supabase/rollback/9500_plan_refunds_credits_codes_down.sql

-- ------------------------------------------------------------------ Tables
create table sysadmin.plan_codes (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[A-Z0-9-]{4,30}$'),
  percent int check (percent between 1 and 100),
  amount_cents int check (amount_cents between 100 and 100000000),
  currency text check (currency ~ '^[a-z]{3}$'),
  payments int check (payments between 1 and 36),            -- how many payments it lowers; empty means every payment
  last_day date,
  max_companies int check (max_companies between 1 and 100000),
  only_tenant uuid references public.tenants(id) on delete cascade,
  note text check (length(note) <= 300),
  active boolean not null default true,
  created_by uuid, created_at timestamptz not null default now(),
  check ((percent is null) <> (amount_cents is null)),
  check ((amount_cents is null) = (currency is null)),
  check (percent is distinct from 100 or payments is not null)   -- free for ever is an agreement (9390), not a code
);
create table sysadmin.plan_code_uses (
  id uuid primary key default gen_random_uuid(),
  code_id uuid not null references sysadmin.plan_codes(id),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  payments_left int check (payments_left >= 0),
  used_by uuid, used_at timestamptz not null default now(), ended_at timestamptz,
  unique (code_id, tenant_id)
);
create unique index plan_code_uses_one on sysadmin.plan_code_uses (tenant_id) where ended_at is null and (payments_left is null or payments_left > 0);
create table sysadmin.plan_code_tries (tenant_id uuid not null references public.tenants(id) on delete cascade, at timestamptz not null default now());
create index plan_code_tries_at on sysadmin.plan_code_tries (tenant_id, at);

alter table sysadmin.plan_charges
  add column price_cents int, add column discount_cents int not null default 0, add column credit_cents int not null default 0,
  add column total_cents int, add column currency text, add column code_use uuid references sysadmin.plan_code_uses(id),
  add column created_at timestamptz not null default now(), add column paid_at timestamptz;
alter table sysadmin.plan_charges drop constraint plan_charges_status_check;
alter table sysadmin.plan_charges add constraint plan_charges_status_check check (status in ('pending', 'paid', 'failed', 'void'));
create index plan_charges_tenant on sysadmin.plan_charges (tenant_id, created_at desc);

create table sysadmin.plan_credits (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  currency text not null check (currency ~ '^[a-z]{3}$'),
  amount_cents int not null check (amount_cents <> 0),
  kind text not null check (kind in ('given', 'taken_back', 'used', 'returned')),
  invoice text, reason text, created_by uuid, created_at timestamptz not null default now(),
  request uuid unique,   -- one per open dialog, so a lost answer and a second try give credit once
  check ((kind in ('given', 'returned')) = (amount_cents > 0))
);
create index plan_credits_tenant on sysadmin.plan_credits (tenant_id, currency);

create table sysadmin.plan_refunds (
  id uuid primary key default gen_random_uuid(),
  invoice text not null references sysadmin.plan_charges(invoice) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  amount_cents int not null check (amount_cents > 0),
  currency text not null,
  reason text not null check (length(reason) between 3 and 300),
  stopped_plan boolean not null default false,
  status text not null default 'waiting' check (status in ('waiting', 'sent', 'done', 'failed')),   -- waiting: Stripe has not been asked yet
  stripe_refund text unique, error text,
  created_by uuid not null, created_at timestamptz not null default now(), checked_at timestamptz, done_at timestamptz
);
create index plan_refunds_invoice on sysadmin.plan_refunds (invoice);
create index plan_refunds_open on sysadmin.plan_refunds (status) where status in ('waiting', 'sent');

alter table sysadmin.plan_codes enable row level security;
alter table sysadmin.plan_code_uses enable row level security;
alter table sysadmin.plan_code_tries enable row level security;
alter table sysadmin.plan_credits enable row level security;
alter table sysadmin.plan_refunds enable row level security;
revoke all on sysadmin.plan_codes, sysadmin.plan_code_uses, sysadmin.plan_code_tries, sysadmin.plan_credits, sysadmin.plan_refunds from public, anon, authenticated;

-- ------------------------------------------------------------------ What the next payment will be
-- Stripe refuses smaller card payments than about this
create function sysadmin.plan_min_charge(p_currency text) returns int language sql immutable set search_path = '' as $$
  select coalesce((jsonb_build_object('aed', 200, 'ars', 200000, 'bdt', 10000, 'cop', 400000, 'czk', 1500, 'dkk', 250, 'egp', 5000, 'hkd', 400, 'idr', 1500000, 'ils', 250,
    'inr', 6000, 'kes', 10000, 'lkr', 25000, 'mad', 700, 'mxn', 1000, 'myr', 250, 'ngn', 150000, 'nok', 700, 'php', 4000, 'pkr', 20000, 'pln', 250, 'qar', 250, 'ron', 300,
    'sar', 250, 'sek', 700, 'thb', 2000, 'try', 5000, 'uah', 3000, 'zar', 1200) ->> p_currency)::int, 100);
$$;

-- p_but: leave out what this invoice has reserved
create function sysadmin.plan_credit_left(p_tenant uuid, p_currency text, p_but text default null) returns int language sql stable security definer set search_path = '' as $$
  select coalesce(sum(c.amount_cents), 0)::int from sysadmin.plan_credits c
   where c.tenant_id = p_tenant and c.currency = p_currency and (p_but is null or c.invoice is distinct from p_but);
$$;

create function sysadmin.plan_money(p_cents int, p_currency text) returns text language sql immutable set search_path = '' as $$
  select to_char(p_cents / 100.0, 'FM999,999,990.00') || ' ' || upper(p_currency);
$$;

-- Price, less the discount, less credit. What is left is nothing, or enough for Stripe to accept.
create function sysadmin.plan_next(p_tenant uuid, p_but text default null) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s sysadmin.plan_subscriptions; v_use uuid; v_off int := 0; v_credit int; v_rest int; v_min int; c record;
begin
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant;
  if s.amount_cents is null or s.currency is null then return null; end if;
  v_min := sysadmin.plan_min_charge(s.currency);
  select u.id, u.payments_left, k.percent, k.amount_cents into c from sysadmin.plan_code_uses u join sysadmin.plan_codes k on k.id = u.code_id
   where u.tenant_id = p_tenant and u.ended_at is null and (u.payments_left is null or u.payments_left > 0) and (k.currency is null or k.currency = s.currency);
  if found then
    v_use := c.id;
    v_off := least(s.amount_cents, coalesce(c.amount_cents, round(s.amount_cents * c.percent / 100.0)::int));
    -- Too little left to charge: free if the code ends by itself, else the least Stripe takes, so no code is free for ever
    if s.amount_cents - v_off < v_min then v_off := case when c.payments_left is not null then s.amount_cents else greatest(s.amount_cents - v_min, 0) end; end if;
  end if;
  v_rest := s.amount_cents - v_off;
  v_credit := least(greatest(sysadmin.plan_credit_left(p_tenant, s.currency, p_but), 0), v_rest);
  if v_credit > 0 and v_rest - v_credit between 1 and v_min - 1 then v_credit := greatest(v_rest - v_min, 0); end if;
  return jsonb_build_object('price_cents', s.amount_cents, 'discount_cents', v_off, 'credit_cents', v_credit, 'total_cents', v_rest - v_credit,
    'currency', s.currency, 'code_use', v_use);
end $$;

-- What an existing charge was made for, in the same shape
create function sysadmin.plan_charge_lines(c sysadmin.plan_charges) returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object('price_cents', c.price_cents, 'discount_cents', c.discount_cents, 'credit_cents', c.credit_cents, 'total_cents', c.total_cents,
    'currency', c.currency, 'code_use', c.code_use);
$$;

-- An invoice that is not paid yet keeps its credit reserved; leave that out when working out the next payment
create function sysadmin.plan_open_invoice(p_tenant uuid) returns text language sql stable security definer set search_path = '' as $$
  select c.invoice from sysadmin.plan_subscriptions s join sysadmin.plan_charges c on c.invoice = s.last_invoice
   where s.tenant_id = p_tenant and c.status in ('pending', 'failed');
$$;

create function sysadmin.plan_tell_company(p_tenant uuid, p_title text, p_body text, p_key text) returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  select p_tenant, m.user_id, p_title, p_body, '/dashboard/setup/plan', p_key, 'platform' from public.tenant_members m where m.tenant_id = p_tenant and m.role = 'owner'
  on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
exception when others then raise warning 'plan_tell_company: %', sqlerrm;   -- a message must never undo the money part
end $$;

-- ------------------------------------------------------------------ For the integration-service only
create or replace function integrations.plan_billing_info(p_tenant uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('tenant_id', t.id, 'name', t.name,
    'email', (select u.email from public.tenant_members m join auth.users u on u.id = m.user_id
              where m.tenant_id = t.id and m.role = 'owner' order by m.created_at limit 1),
    'customer', s.stripe_customer, 'status', s.status, 'amount_cents', s.amount_cents, 'currency', s.currency,
    'card_last4', s.card_last4, 'paid_through', s.paid_through, 'quoted_at', s.quoted_at,
    'last_invoice', s.last_invoice,
    'last_invoice_credited', exists (select 1 from sysadmin.plan_charges c where c.invoice = s.last_invoice and c.status = 'paid'),
    'last_invoice_void', exists (select 1 from sysadmin.plan_charges c where c.invoice = s.last_invoice and c.status = 'void'),
    'last_total_cents', (select c.total_cents from sysadmin.plan_charges c where c.invoice = s.last_invoice),
    -- Made for the same price, discount and credit as today, so it may still be paid
    'last_invoice_current', coalesce((select sysadmin.plan_charge_lines(c) = sysadmin.plan_next(t.id, c.invoice) from sysadmin.plan_charges c where c.invoice = s.last_invoice), false),
    'charges', (select count(*) from sysadmin.plan_charges c where c.tenant_id = t.id))
  from public.tenants t left join sysadmin.plan_subscriptions s on s.tenant_id = t.id
  where t.id = p_tenant;
$$;

-- Works out one payment, reserves the credit and ties both to the new, still empty invoice
create function integrations.plan_billing_prepare(p_tenant uuid, p_invoice text, p_url text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare s sysadmin.plan_subscriptions; c sysadmin.plan_charges; n jsonb;
begin
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant for update;
  if not found then raise exception 'No subscription for this company'; end if;
  if coalesce(p_invoice, '') = '' then raise exception 'An invoice is needed'; end if;
  select * into c from sysadmin.plan_charges where invoice = p_invoice;
  if found then
    if c.tenant_id <> p_tenant then raise exception 'That invoice belongs to another company'; end if;
    if c.status <> 'pending' or c.total_cents is null then raise exception 'That invoice was already used'; end if;
    return sysadmin.plan_charge_lines(c);
  end if;
  if s.status is null or s.status not in ('quoted', 'active', 'past_due') or (s.status = 'active' and s.paid_through > now()) then raise exception 'No payment is due'; end if;
  if sysadmin.plan_open_invoice(p_tenant) is not null then raise exception 'An earlier payment is still open'; end if;
  n := sysadmin.plan_next(p_tenant);
  if n is null then raise exception 'There is no price yet'; end if;
  insert into sysadmin.plan_charges (invoice, tenant_id, status, price_cents, discount_cents, credit_cents, total_cents, currency, code_use)
  values (p_invoice, p_tenant, 'pending', (n ->> 'price_cents')::int, (n ->> 'discount_cents')::int, (n ->> 'credit_cents')::int, (n ->> 'total_cents')::int, n ->> 'currency', (n ->> 'code_use')::uuid);
  if (n ->> 'credit_cents')::int > 0 then
    insert into sysadmin.plan_credits (tenant_id, currency, amount_cents, kind, invoice) values (p_tenant, n ->> 'currency', -(n ->> 'credit_cents')::int, 'used', p_invoice);
  end if;
  update sysadmin.plan_subscriptions set last_invoice = p_invoice, last_invoice_url = coalesce(p_url, last_invoice_url), updated_at = now() where tenant_id = p_tenant;
  return n;
end $$;

-- An invoice that will not be paid any more: its credit comes back
create function integrations.plan_billing_void(p_tenant uuid, p_invoice text) returns void language plpgsql security definer set search_path = '' as $$
declare c sysadmin.plan_charges;
begin
  perform 1 from sysadmin.plan_subscriptions where tenant_id = p_tenant for update;
  update sysadmin.plan_charges set status = 'void', updated_at = now() where invoice = p_invoice and tenant_id = p_tenant and status in ('pending', 'failed') returning * into c;
  if c.credit_cents > 0 then
    insert into sysadmin.plan_credits (tenant_id, currency, amount_cents, kind, invoice) values (p_tenant, c.currency, c.credit_cents, 'returned', p_invoice);
  end if;
end $$;

-- Unpaid invoices of companies whose plan has ended: to cancel at Stripe
create function integrations.plan_billing_to_void() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('tenant_id', c.tenant_id, 'invoice', c.invoice)), '[]'::jsonb)
    from sysadmin.plan_charges c join sysadmin.plan_subscriptions s on s.tenant_id = c.tenant_id
   where c.status in ('pending', 'failed') and s.status = 'cancelled';
$$;

-- A first payment that was cut off before its result was saved: the service asks Stripe whether it was paid
create function integrations.plan_billing_unsure() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('tenant_id', c.tenant_id, 'invoice', c.invoice)), '[]'::jsonb)
    from sysadmin.plan_charges c join sysadmin.plan_subscriptions s on s.tenant_id = c.tenant_id
   where c.status = 'pending' and s.status = 'quoted' and c.created_at between now() - interval '7 days' and now() - interval '5 minutes';
$$;

create or replace function integrations.plan_billing_record(p_tenant uuid, p_status text, p_invoice text, p_url text, p_error text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s sysadmin.plan_subscriptions%rowtype; c sysadmin.plan_charges; v_done text;
begin
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant for update;
  if not found then raise exception 'No subscription for this company'; end if;
  if p_invoice is not null then
    select * into c from sysadmin.plan_charges where invoice = p_invoice;
    v_done := c.status;
    if c.tenant_id <> p_tenant then raise exception 'That invoice belongs to another company'; end if;
  end if;

  if p_status = 'pending' then   -- only the service from before 9500
    if p_invoice is null then raise exception 'An invoice is needed'; end if;
    insert into sysadmin.plan_charges (invoice, tenant_id, status) values (p_invoice, p_tenant, 'pending')
    on conflict (invoice) do nothing;
    update sysadmin.plan_subscriptions set last_invoice = p_invoice, last_invoice_url = coalesce(p_url, last_invoice_url), updated_at = now()
     where tenant_id = p_tenant;
  elsif p_status = 'paid' then
    if p_invoice is null then raise exception 'An invoice is needed'; end if;
    if v_done is distinct from 'paid' then   -- otherwise already credited: never a second month for one payment
      insert into sysadmin.plan_charges (invoice, tenant_id, status, paid_at) values (p_invoice, p_tenant, 'paid', now())
      on conflict (invoice) do update set status = 'paid', error = null, paid_at = now(), updated_at = now();
      if v_done = 'void' and c.credit_cents > 0 then   -- paid after all, so the credit that came back was used
        insert into sysadmin.plan_credits (tenant_id, currency, amount_cents, kind, invoice) values (p_tenant, c.currency, -c.credit_cents, 'used', p_invoice);
      end if;
      update sysadmin.plan_code_uses set payments_left = greatest(payments_left - 1, 0) where id = c.code_use and payments_left is not null;
      if s.status in ('quoted', 'active', 'past_due') then
        update sysadmin.plan_subscriptions
           set status = 'active', failed_count = 0, last_error = null, last_charged_at = now(),
               last_invoice = p_invoice, last_invoice_url = coalesce(p_url, last_invoice_url),
               paid_through = greatest(coalesce(paid_through, now()), now()) + interval '1 month', updated_at = now()
         where tenant_id = p_tenant;
        insert into sysadmin.tenant_plans (tenant_id, plan, reason, set_by, set_at)
        values (p_tenant, 'paid', 'card subscription', null, now())
        on conflict (tenant_id) do update set plan = 'paid', reason = 'card subscription', set_by = null, set_at = now();
      else   -- the plan was stopped while the card was being charged: it stays stopped, and an admin decides about the money
        perform platform.tell_admins('A stopped plan was paid', (select name from public.tenants where id = p_tenant) || ' paid after its plan was stopped. The plan stays stopped, so refund the payment or start the plan again.',
          '/dashboard/platform/money?tab=payments', 'plan-paid-stopped:' || p_invoice, true);
      end if;
    end if;
  elsif p_status = 'failed' then
    if coalesce(v_done, '') not in ('paid', 'void') then   -- otherwise it was paid after all, or cancelled
      if p_invoice is not null then
        insert into sysadmin.plan_charges (invoice, tenant_id, status, error) values (p_invoice, p_tenant, 'failed', left(p_error, 300))
        on conflict (invoice) do update set status = 'failed', error = excluded.error, updated_at = now();
      end if;
      update sysadmin.plan_subscriptions
         set status = case when s.status in ('active', 'past_due') then 'past_due' else s.status end,
             failed_count = failed_count + 1, last_error = left(coalesce(p_error, 'The card was declined'), 300),
             last_charged_at = now(), last_invoice = coalesce(p_invoice, last_invoice), last_invoice_url = coalesce(p_url, last_invoice_url),
             updated_at = now()
       where tenant_id = p_tenant;
    end if;
  else
    raise exception 'Unknown charge status %', p_status;
  end if;
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant;
  return jsonb_build_object('status', s.status, 'paid_through', s.paid_through, 'plan', sysadmin.tenant_plan(p_tenant), 'last_invoice', s.last_invoice);
end;
$$;

-- Refunds to send, sent ones Stripe has not finished yet, and for 30 days the finished ones: a bank can still turn a refund down
create function integrations.plan_refunds_due() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'tenant_id', r.tenant_id, 'invoice', r.invoice, 'amount_cents', r.amount_cents, 'currency', r.currency,
      'status', r.status, 'stripe_refund', r.stripe_refund) order by r.created_at), '[]'::jsonb)
    from sysadmin.plan_refunds r where r.status = 'waiting' or (r.status = 'sent' and coalesce(r.checked_at, '-infinity') < now() - interval '1 hour')
      or (r.status = 'done' and r.done_at > now() - interval '30 days' and r.checked_at < now() - interval '1 day');
$$;

create function integrations.plan_refund_record(p_refund uuid, p_status text, p_stripe text, p_error text) returns void language plpgsql security definer set search_path = '' as $$
declare r sysadmin.plan_refunds; v_new text; v_what text;
begin
  if p_status not in ('waiting', 'sent', 'done', 'failed') then raise exception 'Unknown refund status %', p_status; end if;   -- waiting: that try did not work, the next one may
  select * into r from sysadmin.plan_refunds where id = p_refund for update;
  if r.id is null or (r.status = 'failed' and (p_status not in ('sent', 'done') or p_stripe is null)) then return; end if;   -- failed is final, unless Stripe has the refund after all
  v_new := case when p_status = 'waiting' or (r.status = 'done' and p_status = 'sent') then r.status else p_status end;
  update sysadmin.plan_refunds set status = v_new, stripe_refund = coalesce(p_stripe, stripe_refund), checked_at = now(),
         error = case when v_new = 'failed' or (p_status = 'waiting' and v_new <> 'done') then left(coalesce(p_error, 'Stripe refused it'), 300) end,
         done_at = case when v_new = 'done' then coalesce(done_at, now()) end
   where id = p_refund;
  if v_new = r.status then return; end if;
  v_what := sysadmin.plan_money(r.amount_cents, r.currency);
  if v_new = 'done' then
    perform sysadmin.plan_tell_company(r.tenant_id, 'Refund of ' || v_what, 'We refunded ' || v_what || ' to your card. Banks usually show it within 5 to 10 days.', 'plan-refund:' || r.id);
  elsif v_new = 'failed' then
    perform platform.tell_admins('A refund did not go through', v_what || ' to ' || (select name from public.tenants where id = r.tenant_id) || ' was not refunded: ' || coalesce(p_error, 'Stripe refused it'),
      '/dashboard/platform/money?tab=payments', 'plan-refund-failed:' || r.id, true);
    if r.status = 'done' then   -- the company was told it was refunded
      perform sysadmin.plan_tell_company(r.tenant_id, 'Your refund of ' || v_what || ' did not arrive', 'Your bank turned the refund down. We are looking into it and will contact you.', 'plan-refund-back:' || r.id);
    end if;
  end if;
end $$;

-- ------------------------------------------------------------------ The admin panel (Money)
create function public.platform_plan_payments(p_env text default 'live') returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform sysadmin.require_admin();
  perform platform.cc_check_env(p_env);
  return jsonb_build_object(
    'companies', coalesce((select jsonb_agg(jsonb_build_object('tenant_id', s.tenant_id, 'company', t.name, 'status', s.status, 'amount_cents', s.amount_cents, 'currency', s.currency,
        'paid_through', s.paid_through, 'credit_cents', greatest(sysadmin.plan_credit_left(s.tenant_id, s.currency), 0), 'next', sysadmin.plan_next(s.tenant_id, sysadmin.plan_open_invoice(s.tenant_id)) - 'code_use',
        'code', (select k.code from sysadmin.plan_code_uses u join sysadmin.plan_codes k on k.id = u.code_id where u.tenant_id = s.tenant_id and u.ended_at is null and (u.payments_left is null or u.payments_left > 0)),
        'payments_left', (select u.payments_left from sysadmin.plan_code_uses u where u.tenant_id = s.tenant_id and u.ended_at is null and u.payments_left > 0)) order by t.name)
      from sysadmin.plan_subscriptions s join public.tenants t on t.id = s.tenant_id where s.amount_cents is not null and platform.env_of(s.tenant_id) = p_env), '[]'::jsonb),
    'charges', coalesce((select jsonb_agg(x.j order by x.created_at desc) from (
      select c.created_at, sysadmin.plan_charge_lines(c) - 'code_use' || jsonb_build_object('invoice', c.invoice, 'tenant_id', c.tenant_id, 'company', t.name, 'status', c.status, 'error', c.error,
          'at', coalesce(c.paid_at, c.updated_at),
          'refundable_cents', case when c.status = 'paid' then greatest(coalesce(c.total_cents, 0) - coalesce((select sum(r.amount_cents) from sysadmin.plan_refunds r where r.invoice = c.invoice and r.status <> 'failed'), 0), 0) else 0 end,
          'refunds', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'amount_cents', r.amount_cents, 'status', r.status, 'reason', r.reason, 'error', r.error, 'stopped_plan', r.stopped_plan,
              'by', (select u.email from auth.users u where u.id = r.created_by), 'at', r.created_at) order by r.created_at) from sysadmin.plan_refunds r where r.invoice = c.invoice), '[]'::jsonb)) as j
        from sysadmin.plan_charges c join public.tenants t on t.id = c.tenant_id where c.status <> 'void' and platform.env_of(c.tenant_id) = p_env order by c.created_at desc limit 200) x), '[]'::jsonb),
    'credits', coalesce((select jsonb_agg(x.j order by x.id desc) from (
      select c.id, jsonb_build_object('id', c.id, 'company', t.name, 'amount_cents', c.amount_cents, 'currency', c.currency, 'kind', c.kind, 'reason', c.reason,
          'by', (select u.email from auth.users u where u.id = c.created_by), 'at', c.created_at) as j
        from sysadmin.plan_credits c join public.tenants t on t.id = c.tenant_id where platform.env_of(c.tenant_id) = p_env order by c.id desc limit 100) x), '[]'::jsonb));
end $$;

create function sysadmin.plan_reason(p_reason text) returns text language plpgsql immutable set search_path = '' as $$
begin
  if length(btrim(coalesce(p_reason, ''))) not between 3 and 300 then raise exception 'Say why in 3 to 300 letters'; end if;
  return btrim(p_reason);
end $$;

-- p_request: one id per open dialog. After a lost answer the second try finds the first one, instead of refunding twice.
create function public.platform_plan_refund(p_invoice text, p_amount_cents int, p_reason text, p_stop_plan boolean, p_request uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_admin uuid := sysadmin.require_admin(); v_reason text := sysadmin.plan_reason(p_reason); c sysadmin.plan_charges; v_left int; v_id uuid; v_what text;
begin
  perform sysadmin.require_new_code();
  select * into c from sysadmin.plan_charges where invoice = p_invoice;
  if c.invoice is null then raise exception 'Payment not found'; end if;
  -- The company first, then the charge, like the charging functions. Two refunds at once wait for each other.
  perform 1 from sysadmin.plan_subscriptions where tenant_id = c.tenant_id for update;
  select * into c from sysadmin.plan_charges where invoice = p_invoice for update;
  if p_request is null then raise exception 'Open the refund again'; end if;
  select r.amount_cents into v_left from sysadmin.plan_refunds r where r.id = p_request;
  if found then
    if v_left is distinct from p_amount_cents then raise exception 'This refund was already started. Close this window and look at the payment.'; end if;
    return p_request;
  end if;
  if c.status <> 'paid' then raise exception 'Only a paid payment can be refunded'; end if;
  v_left := coalesce(c.total_cents, 0) - coalesce((select sum(r.amount_cents) from sysadmin.plan_refunds r where r.invoice = c.invoice and r.status <> 'failed'), 0);
  if v_left <= 0 then raise exception 'There is nothing left to refund on this payment'; end if;
  if p_amount_cents is null or p_amount_cents not between 1 and v_left then raise exception 'You can refund up to %', sysadmin.plan_money(v_left, c.currency); end if;
  insert into sysadmin.plan_refunds (id, invoice, tenant_id, amount_cents, currency, reason, stopped_plan, created_by)
  values (p_request, c.invoice, c.tenant_id, p_amount_cents, c.currency, v_reason, coalesce(p_stop_plan, false), v_admin) returning id into v_id;
  if p_stop_plan then
    -- The paid time ends too, or it would come back when the company starts again
    update sysadmin.plan_subscriptions set status = 'cancelled', paid_through = least(paid_through, now()), updated_at = now() where tenant_id = c.tenant_id;
    update sysadmin.tenant_plans set plan = 'free', reason = 'card subscription refunded', set_by = v_admin, set_at = now() where tenant_id = c.tenant_id and reason = 'card subscription';
  end if;
  v_what := sysadmin.plan_money(p_amount_cents, c.currency);
  perform sysadmin.log('plan_refund', null, c.tenant_id, jsonb_build_object('invoice', c.invoice, 'amount', v_what, 'reason', v_reason, 'stopped_plan', coalesce(p_stop_plan, false)));
  perform platform.tell_admins('Refund started', v_what || ' to ' || (select name from public.tenants where id = c.tenant_id) || ': ' || v_reason, '/dashboard/platform/money?tab=payments', 'plan-refund:' || v_id, false);
  return v_id;
end $$;

-- More than nothing gives credit, less than nothing takes it back
create function public.platform_plan_credit(p_tenant uuid, p_amount_cents int, p_reason text, p_request uuid) returns int language plpgsql security definer set search_path = '' as $$
declare v_admin uuid := sysadmin.require_admin(); v_reason text := sysadmin.plan_reason(p_reason); s sysadmin.plan_subscriptions; v_left int; v_id bigint; v_what text;
begin
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant for update;
  if s.amount_cents is null then raise exception 'Give this company a price first'; end if;
  if coalesce(p_amount_cents, 0) = 0 then raise exception 'Enter an amount'; end if;
  v_left := greatest(sysadmin.plan_credit_left(p_tenant, s.currency), 0);
  if p_request is null then raise exception 'Open the credit again'; end if;
  if exists (select 1 from sysadmin.plan_credits where request = p_request) then   -- the first try went through after all
    if not exists (select 1 from sysadmin.plan_credits where request = p_request and tenant_id = p_tenant and amount_cents = p_amount_cents) then raise exception 'This credit was already saved. Close this window and look at the list.'; end if;
    return v_left;
  end if;
  if p_amount_cents < 0 and v_left + p_amount_cents < 0 then raise exception 'There is only % credit to take back', sysadmin.plan_money(v_left, s.currency); end if;
  if p_amount_cents > 0 and v_left::bigint + p_amount_cents > s.amount_cents::bigint * 12 then raise exception 'Credit can be at most 12 months of the price: % in all', sysadmin.plan_money((least(s.amount_cents::bigint * 12, 2000000000))::int, s.currency); end if;
  insert into sysadmin.plan_credits (tenant_id, currency, amount_cents, kind, reason, created_by, request)
  values (p_tenant, s.currency, p_amount_cents, case when p_amount_cents > 0 then 'given' else 'taken_back' end, v_reason, v_admin, p_request) returning id into v_id;
  v_what := sysadmin.plan_money(abs(p_amount_cents), s.currency);
  perform sysadmin.log(case when p_amount_cents > 0 then 'plan_credit_given' else 'plan_credit_taken_back' end, null, p_tenant, jsonb_build_object('amount', v_what, 'reason', v_reason));
  if p_amount_cents > 0 then
    perform sysadmin.plan_tell_company(p_tenant, 'You got ' || v_what || ' credit', 'We take it off your next ErpJoy payment.', 'plan-credit:' || v_id);
  end if;
  return v_left + p_amount_cents;
end $$;

create function public.platform_plan_codes() returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform sysadmin.require_admin();
  return coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'code', k.code, 'percent', k.percent, 'amount_cents', k.amount_cents, 'currency', k.currency, 'payments', k.payments,
      'last_day', k.last_day, 'max_companies', k.max_companies, 'only_tenant', k.only_tenant, 'only_company', (select t.name from public.tenants t where t.id = k.only_tenant), 'note', k.note, 'active', k.active,
      'used', (select count(*) from sysadmin.plan_code_uses u where u.code_id = k.id), 'created_at', k.created_at) order by k.active desc, k.created_at desc) from sysadmin.plan_codes k), '[]'::jsonb);
end $$;

-- What a code is worth can't change after it is made, so nobody's discount changes behind their back
create function public.platform_plan_code_save(p_id uuid, p jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_admin uuid := sysadmin.require_admin(); v_code text := upper(btrim(coalesce(p ->> 'code', ''))); v_id uuid := p_id; v_cur text := nullif(lower(btrim(coalesce(p ->> 'currency', ''))), '');
  v_note text := nullif(btrim(coalesce(p ->> 'note', '')), ''); v_day date := nullif(p ->> 'last_day', '')::date; v_max int := nullif(p ->> 'max_companies', '')::int;
  v_percent int := nullif(p ->> 'percent', '')::int; v_amount int := nullif(p ->> 'amount_cents', '')::int; v_payments int := nullif(p ->> 'payments', '')::int; v_only uuid := nullif(p ->> 'only_tenant', '')::uuid;
begin
  if length(v_note) > 300 then raise exception 'The note can be 300 letters at most'; end if;
  if v_max not between 1 and 100000 then raise exception 'Enter how many companies may use it, from 1 to 100,000'; end if;
  if p_id is not null then
    update sysadmin.plan_codes set note = v_note, last_day = v_day, max_companies = v_max, active = coalesce((p ->> 'active')::boolean, active) where id = p_id returning code into v_code;
    if v_code is null then raise exception 'Code not found'; end if;
  else
    if v_code !~ '^[A-Z0-9-]{4,30}$' then raise exception 'A code has 4 to 30 letters, numbers or dashes'; end if;
    if exists (select 1 from sysadmin.plan_codes where code = v_code) then raise exception 'There already is a code %', v_code; end if;
    if (v_percent is null) = (v_amount is null) then raise exception 'Enter a percentage or an amount'; end if;
    if v_percent not between 1 and 100 then raise exception 'Enter a percentage from 1 to 100'; end if;
    if v_payments not between 1 and 36 then raise exception 'Enter how many payments, from 1 to 36'; end if;
    if v_percent = 100 and v_payments is null then raise exception 'Say how many payments are free. For always, use Free by agreement in the billing check.'; end if;
    if v_amount is not null and (v_amount not between 100 and 100000000 or coalesce(v_cur, '') !~ '^[a-z]{3}$') then raise exception 'Enter an amount of at least 1.00 and its currency'; end if;
    if v_day < current_date then raise exception 'Choose a day that has not passed'; end if;
    if v_only is not null and not exists (select 1 from public.tenants where id = v_only) then raise exception 'Company not found'; end if;
    insert into sysadmin.plan_codes (code, percent, amount_cents, currency, payments, last_day, max_companies, only_tenant, note, created_by)
    values (v_code, v_percent, v_amount, case when v_amount is not null then v_cur end, v_payments, v_day, v_max, v_only, v_note, v_admin) returning id into v_id;
  end if;
  perform sysadmin.log(case when p_id is null then 'plan_code_made' else 'plan_code_changed' end, null, v_only, jsonb_build_object('code', v_code) || (p - 'code'));
  return v_id;
end $$;

create function public.platform_plan_discount_end(p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
declare v_code text;
begin
  perform sysadmin.require_admin();
  perform 1 from sysadmin.plan_subscriptions where tenant_id = p_tenant for update;
  update sysadmin.plan_code_uses u set ended_at = now() from sysadmin.plan_codes k
   where k.id = u.code_id and u.tenant_id = p_tenant and u.ended_at is null and (u.payments_left is null or u.payments_left > 0) returning k.code into v_code;
  if v_code is null then raise exception 'This company has no discount'; end if;
  perform sysadmin.log('plan_discount_ended', null, p_tenant, jsonb_build_object('code', v_code));
end $$;

create or replace function public.platform_set_quote(p_tenant uuid, p_amount_cents integer, p_currency text, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_cur text := lower(trim(coalesce(p_currency, ''))); s sysadmin.plan_subscriptions; v_credit int;
begin
  perform sysadmin.require_admin();
  if not exists (select 1 from public.tenants where id = p_tenant) then raise exception 'Company not found'; end if;
  if p_amount_cents is null or p_amount_cents < 100 then raise exception 'Enter a monthly price of at least 1.00'; end if;
  if v_cur !~ '^[a-z]{3}$' then raise exception 'Enter a 3-letter currency code, such as USD or AED'; end if;
  if v_cur = any (array['bif','clp','djf','gnf','jpy','kmf','krw','mga','pyg','rwf','ugx','vnd','vuv','xaf','xof','xpf','isk','huf','twd',
                        'bhd','jod','kwd','omr','tnd']) then
    raise exception 'Use a currency with 2 decimals, such as USD, EUR, GBP, AED or SAR';
  end if;
  -- 9500: credit and fixed discounts are in one currency, so they can't follow the price into another
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant for update;
  if s.currency <> v_cur then
    v_credit := sysadmin.plan_credit_left(p_tenant, s.currency, sysadmin.plan_open_invoice(p_tenant));
    if v_credit > 0 then raise exception 'This company has % credit. Take it back, or wait until its open payment is finished, before you change the currency.', sysadmin.plan_money(v_credit, s.currency); end if;
    update sysadmin.plan_code_uses u set ended_at = now() from sysadmin.plan_codes k
     where k.id = u.code_id and u.tenant_id = p_tenant and u.ended_at is null and k.currency <> v_cur;
  end if;
  insert into sysadmin.plan_subscriptions (tenant_id, status, amount_cents, currency, quoted_at, quoted_by, quote_note)
  values (p_tenant, 'quoted', p_amount_cents, v_cur, now(), auth.uid(), nullif(trim(coalesce(p_note, '')), ''))
  on conflict (tenant_id) do update
    set status = case when sysadmin.plan_subscriptions.status in ('active', 'past_due') then sysadmin.plan_subscriptions.status else 'quoted' end,
        amount_cents = excluded.amount_cents, currency = excluded.currency,
        quoted_at = now(), quoted_by = auth.uid(), quote_note = excluded.quote_note, updated_at = now();
  perform sysadmin.log('plan_quote_set', null, p_tenant, jsonb_build_object('amount_cents', p_amount_cents, 'currency', v_cur));
  return public.platform_upgrade_requests();
end;
$$;

-- ------------------------------------------------------------------ The company's own page
create or replace function public.my_upgrade(p_tenant uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s sysadmin.plan_subscriptions%rowtype;
begin
  perform accounting.require_manager(p_tenant);
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant;
  return jsonb_build_object(
    'plan', sysadmin.tenant_plan(p_tenant),
    'status', s.status,
    'note', s.note,
    'requested_at', s.requested_at,
    'amount_cents', s.amount_cents,
    'currency', s.currency,
    'quoted_at', s.quoted_at,
    'quote_note', s.quote_note,
    'card_brand', s.card_brand,
    'card_last4', s.card_last4,
    'paid_through', s.paid_through,
    'last_charged_at', s.last_charged_at,
    'last_invoice_url', s.last_invoice_url,
    'last_error', s.last_error,
    'next', sysadmin.plan_next(p_tenant, sysadmin.plan_open_invoice(p_tenant)) - 'code_use',
    'credit_cents', greatest(sysadmin.plan_credit_left(p_tenant, s.currency, sysadmin.plan_open_invoice(p_tenant)), 0),
    'discount', (select jsonb_build_object('code', k.code, 'percent', k.percent, 'amount_cents', k.amount_cents, 'currency', k.currency, 'payments_left', u.payments_left)
      from sysadmin.plan_code_uses u join sysadmin.plan_codes k on k.id = u.code_id where u.tenant_id = p_tenant and u.ended_at is null and (u.payments_left is null or u.payments_left > 0)),
    'refunds', coalesce((select jsonb_agg(x.j order by x.created_at desc) from (select r.created_at, jsonb_build_object('id', r.id, 'amount_cents', r.amount_cents, 'currency', r.currency, 'done', r.status = 'done', 'at', coalesce(r.done_at, r.created_at)) as j
      from sysadmin.plan_refunds r where r.tenant_id = p_tenant and r.status <> 'failed' order by r.created_at desc limit 12) x), '[]'::jsonb));
end;
$$;

-- Gives back what is wrong instead of failing, so the wrong try is kept and counted
create function public.plan_code_use(p_tenant uuid, p_code text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_code text := upper(btrim(coalesce(p_code, ''))); k sysadmin.plan_codes; s sysadmin.plan_subscriptions;
begin
  perform accounting.require_manager(p_tenant);
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant for update;
  if s.amount_cents is null or s.status not in ('quoted', 'active', 'past_due') then return jsonb_build_object('problem', 'You can use a code as soon as you have your price.'); end if;
  if (select count(*) from sysadmin.plan_code_tries where tenant_id = p_tenant and at > now() - interval '1 hour') >= 10 then
    return jsonb_build_object('problem', 'Too many tries. Try again in an hour.');
  end if;
  if exists (select 1 from sysadmin.plan_code_uses where tenant_id = p_tenant and ended_at is null and (payments_left is null or payments_left > 0)) then
    return jsonb_build_object('problem', 'You already have a discount. You can use another code when it ends.');
  end if;
  select * into k from sysadmin.plan_codes where code = v_code for update;   -- two companies taking the last place wait for each other
  if k.id is null or not k.active or k.last_day < current_date or (k.only_tenant is not null and k.only_tenant <> p_tenant)
     or (k.max_companies is not null and (select count(*) from sysadmin.plan_code_uses u where u.code_id = k.id) >= k.max_companies) then
    insert into sysadmin.plan_code_tries (tenant_id) values (p_tenant);
    return jsonb_build_object('problem', 'That code doesn’t work. Check the spelling, or it may have ended.');
  end if;
  if exists (select 1 from sysadmin.plan_code_uses where code_id = k.id and tenant_id = p_tenant) then return jsonb_build_object('problem', 'You already used this code.'); end if;
  if k.currency <> s.currency then return jsonb_build_object('problem', 'That code is for prices in ' || upper(k.currency) || '.'); end if;
  insert into sysadmin.plan_code_uses (code_id, tenant_id, payments_left, used_by) values (k.id, p_tenant, k.payments, (select auth.uid()));
  delete from sysadmin.plan_code_tries where tenant_id = p_tenant;
  return jsonb_build_object('problem', null);
end $$;

-- ------------------------------------------------------------------ Who may call what
do $$ declare f text; begin
  foreach f in array array['sysadmin.plan_min_charge(text)', 'sysadmin.plan_credit_left(uuid, text, text)', 'sysadmin.plan_money(int, text)', 'sysadmin.plan_next(uuid, text)',
      'sysadmin.plan_charge_lines(sysadmin.plan_charges)', 'sysadmin.plan_open_invoice(uuid)', 'sysadmin.plan_tell_company(uuid, text, text, text)', 'sysadmin.plan_reason(text)',
      'integrations.plan_billing_info(uuid)', 'integrations.plan_billing_prepare(uuid, text, text)', 'integrations.plan_billing_void(uuid, text)', 'integrations.plan_billing_to_void()', 'integrations.plan_billing_unsure()',
      'integrations.plan_billing_record(uuid, text, text, text, text)', 'integrations.plan_refunds_due()', 'integrations.plan_refund_record(uuid, text, text, text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['platform_plan_payments(text)', 'platform_plan_refund(text, int, text, boolean, uuid)', 'platform_plan_credit(uuid, int, text, uuid)', 'platform_set_quote(uuid, int, text, text)', 'platform_plan_codes()',
      'platform_plan_code_save(uuid, jsonb)', 'platform_plan_discount_end(uuid)', 'my_upgrade(uuid)', 'plan_code_use(uuid, text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

insert into sysadmin.admin_actions (action, area, changes) values ('platform_plan_payments', 'money', false), ('platform_plan_codes', 'money', false),
  ('platform_plan_refund', 'money', true), ('platform_plan_credit', 'money', true), ('platform_plan_code_save', 'money', true), ('platform_plan_discount_end', 'money', true);

insert into sysadmin.server_key_functions (service, fn)
select 'billing', f from unnest(array['integrations.plan_billing_prepare', 'integrations.plan_billing_void', 'integrations.plan_billing_to_void', 'integrations.plan_billing_unsure', 'integrations.plan_refunds_due', 'integrations.plan_refund_record']) f
where not exists (select 1 from sysadmin.server_key_functions k where k.service = 'billing' and k.fn = f);
