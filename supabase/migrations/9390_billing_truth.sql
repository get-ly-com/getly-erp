-- 9390: does each company's plan match what it really pays? Compares the plan with the card subscription, the signed
-- contract and the payments recorded in ErpJoy. It changes nothing: an admin decides. A company can be marked as free by
-- agreement, with a reason and an end date. New serious problems in live companies are sent to the admins each morning.
-- Limit: it uses the payments ErpJoy has recorded; it does not ask Stripe.
-- Undo: supabase/rollback/9390_billing_truth_down.sql

create table platform.billing_agreements (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  reason text not null check (length(btrim(reason)) between 3 and 300),
  until date, set_by uuid, set_at timestamptz not null default now()
);
create table platform.billing_told (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  problem text not null, told_at timestamptz not null default now(), primary key (tenant_id, problem)
);
alter table platform.billing_agreements enable row level security;
alter table platform.billing_told enable row level security;
revoke all on platform.billing_agreements, platform.billing_told from public, anon, authenticated;

create function platform.billing_truth() returns table (tenant_id uuid, company text, env text, plan text, problem text, serious boolean, detail text)
language sql stable security definer set search_path to '' as $$
  with c as (
    select t.id, t.name, t.is_active, platform.env_of(t.id) as env, sysadmin.tenant_plan(t.id) as plan, p.reason as plan_reason,
      s.status, s.paid_through, s.card_last4, s.amount_cents, upper(s.currency) as currency, s.last_error,
      coalesce(s.status in ('active', 'past_due'), false) as subscribed, coalesce(s.status = 'active' and s.paid_through > now(), false) as paying,
      k.monthly, k.currency as k_currency, k.starts_on, k.id is not null as contract,
      a.reason as agreed, a.until, a.tenant_id is not null and (a.until is null or a.until >= current_date) as agreed_now,
      exists (select 1 from platform.invoices i where i.tenant_id = t.id and i.status = 'paid' and i.paid_at > now() - interval '45 days') as invoice_paid,
      (select min(x.updated_at) from sysadmin.plan_charges x where x.tenant_id = t.id and x.status = 'pending') as pending_since
    from public.tenants t
    left join sysadmin.tenant_plans p on p.tenant_id = t.id
    left join sysadmin.plan_subscriptions s on s.tenant_id = t.id
    left join platform.billing_agreements a on a.tenant_id = t.id
    left join lateral (select * from platform.contracts x where x.tenant_id = t.id and x.status = 'active' order by x.starts_on desc nulls last limit 1) k on true
  )
  select c.id, c.name, c.env, c.plan, r.problem, r.serious, r.detail from c cross join lateral (values
    ('pays_but_free', true, c.paying and c.plan = 'free', 'Its card is paid until ' || to_char(c.paid_through, 'DD Mon YYYY') || ', but it is on the free plan, so what it pays for is locked.'),
    ('charged_while_closed', true, c.subscribed and not coalesce(c.is_active, true), 'The company is suspended, but its card subscription is still running.'),
    ('payment_late', true, c.status = 'past_due' or (c.subscribed and coalesce(c.paid_through < now() - interval '1 day', true)), 'Paid until ' || coalesce(to_char(c.paid_through, 'DD Mon YYYY'), 'never') || coalesce('. Last card error: ' || nullif(c.last_error, ''), '') || '.'),
    ('charge_stuck', true, c.pending_since < now() - interval '1 day', 'A card charge from ' || to_char(c.pending_since, 'DD Mon YYYY') || ' never finished, so nobody knows if it was paid.'),
    ('no_card', false, c.subscribed and c.card_last4 is null, 'The subscription is running without a saved card, so the next charge will fail.'),
    ('contract_unpaid', false, c.contract and not c.agreed_now and not c.paying and not c.invoice_paid and c.starts_on < current_date - 45 and c.monthly > 0, 'It has a signed contract, but no payment was recorded in the last 45 days.'),
    ('price_differs', false, c.contract and c.subscribed and c.currency = c.k_currency and abs(c.amount_cents / 100.0 - c.monthly) >= 0.01,
      'The contract says ' || c.monthly || ' ' || c.k_currency || ' a month, but the card is charged ' || round(c.amount_cents / 100.0, 2) || ' ' || c.currency || '.'),
    ('paid_plan_no_payment', false, c.plan <> 'free' and coalesce(c.is_active, true) and not c.subscribed and not c.contract and not c.agreed_now,
      case when c.agreed is not null then 'The agreement to be free ended on ' || to_char(c.until, 'DD Mon YYYY') || '.'
        when c.plan_reason like 'grandfathered%' then 'It was here before the free plan started and has never paid.'
        else 'It is on the paid plan with no subscription, contract or agreement' || coalesce('. Reason given: ' || left(nullif(c.plan_reason, ''), 120), '') || '.' end)
  ) r(problem, serious, applies, detail) where r.applies
$$;

create function public.platform_billing_truth(p_env text default 'live') returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  perform platform.cc_check_env(p_env);
  return jsonb_build_object(
    'checked', (select count(*) from public.tenants t where platform.env_of(t.id) = p_env),
    'problems', coalesce((select jsonb_agg(jsonb_build_object('tenant_id', b.tenant_id, 'company', b.company, 'plan', b.plan, 'problem', b.problem, 'serious', b.serious, 'detail', b.detail) order by b.serious desc, b.company, b.problem)
      from platform.billing_truth() b where b.env = p_env), '[]'),
    'agreements', coalesce((select jsonb_agg(jsonb_build_object('tenant_id', a.tenant_id, 'company', t.name, 'reason', a.reason, 'until', a.until, 'set_at', a.set_at, 'ended', coalesce(a.until < current_date, false)) order by a.until nulls last, t.name)
      from platform.billing_agreements a join public.tenants t on t.id = a.tenant_id where platform.env_of(a.tenant_id) = p_env), '[]'));
end $$;

-- An empty reason ends the agreement
create function public.platform_billing_agree(p_tenant uuid, p_reason text, p_until date default null) returns void language plpgsql security definer set search_path to '' as $$
declare v_admin uuid := sysadmin.require_admin(); v_reason text := btrim(coalesce(p_reason, ''));
begin
  if not exists (select 1 from public.tenants where id = p_tenant) then raise exception 'Company not found'; end if;
  if v_reason = '' then delete from platform.billing_agreements where tenant_id = p_tenant;
  else
    if length(v_reason) not between 3 and 300 then raise exception 'Say why in 3 to 300 letters'; end if;
    if p_until < current_date then raise exception 'Choose a day that has not passed'; end if;
    insert into platform.billing_agreements (tenant_id, reason, until, set_by) values (p_tenant, v_reason, p_until, v_admin)
      on conflict (tenant_id) do update set reason = excluded.reason, until = excluded.until, set_by = excluded.set_by, set_at = now();
  end if;
  perform sysadmin.log('billing_agreement', null, p_tenant, jsonb_build_object('reason', nullif(v_reason, ''), 'until', p_until));
end $$;

create function platform.billing_truth_daily() returns int language plpgsql security definer set search_path to '' as $$
declare v_new int; v_names text;
begin
  create temp table if not exists billing_now (tenant_id uuid, company text, problem text) on commit drop;
  delete from pg_temp.billing_now where true;
  insert into pg_temp.billing_now select b.tenant_id, b.company, b.problem from platform.billing_truth() b where b.env = 'live' and b.serious;
  delete from platform.billing_told o where not exists (select 1 from pg_temp.billing_now n where n.tenant_id = o.tenant_id and n.problem = o.problem);
  select count(*), string_agg(distinct n.company, ', ') into v_new, v_names from pg_temp.billing_now n where not exists (select 1 from platform.billing_told o where o.tenant_id = n.tenant_id and o.problem = n.problem);
  if v_new > 0 then
    insert into platform.billing_told (tenant_id, problem) select n.tenant_id, n.problem from pg_temp.billing_now n on conflict do nothing;
    perform platform.tell_admins('Plans and payments do not match', v_new || case when v_new = 1 then ' new problem: ' else ' new problems: ' end || left(v_names, 500), '/dashboard/platform/money?tab=billing-check',
      'billing-truth:' || to_char(now(), 'YYYY-MM-DD'), false);
  end if;
  return v_new;
end $$;

revoke all on function platform.billing_truth(), platform.billing_truth_daily() from public, anon, authenticated;
revoke all on function public.platform_billing_truth(text), public.platform_billing_agree(uuid, text, date) from public, anon, authenticated;
grant execute on function public.platform_billing_truth(text), public.platform_billing_agree(uuid, text, date) to authenticated;
select cron.schedule('platform-billing-truth', '10 6 * * *', 'select platform.billing_truth_daily()');
