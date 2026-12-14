-- 5970 Recurring revenue health.
--
-- Subscriptions already keep a ledger of every MRR move (billing.events: movement new / expansion / contraction / churn /
-- reactivation, with mrr_before and mrr_after in the company's base currency) and billing.metrics (1144 area) shows ONE month.
-- Subscribe-and-save orders (commerce.shop_subscriptions, 1540) are real billing.subscriptions rows, so they are already in
-- the same ledger. This adds the month-by-month view the owner asks for, reusing those tables and adding none:
--   MRR by month (opening, new, expansion, reactivation, contraction, churn, closing), failed payments, net and gross revenue
--   retention, and the biggest churned subscriptions of the last 90 days.
-- Net revenue retention for a month = MRR at month end from the subscriptions that were paying at month start, divided by their
-- MRR at month start (new customers left out; expansion, contraction, churn and reactivation of those subscriptions counted).
-- Gross revenue retention is the same with expansion capped at what they started with.
-- Failed payments = subscriptions in past_due now, unpaid subscription invoices past their due date (the same join as
-- billing.dunning_list), and how many subscriptions went past_due or recovered in each month.
-- Rules only, no AI. Read only: no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.
-- A company with no subscriptions gets has_subscriptions = false and the card hides itself.

create or replace function analytics.mrr_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_from timestamptz := (date_trunc('month', p_today) - interval '5 months');
  v_months jsonb; v_top jsonb;
  v_mrr numeric; v_prev numeric; v_pct numeric; v_pd int; v_pd_mrr numeric; v_od int; v_od_bal numeric;
  v_last jsonb; v_sentence text; v_subs int;
begin
  select count(*) into v_subs from billing.subscriptions where tenant_id = p_tenant;
  if v_subs = 0 then
    return jsonb_build_object('has_subscriptions', false);
  end if;

  with ms as (
    select g::timestamptz m from generate_series(v_from, date_trunc('month', p_today), interval '1 month') g
  ), per as (
    select ms.m, e.subscription_id sid,
           coalesce(sum(e.mrr_after - e.mrr_before) filter (where e.at < ms.m), 0) o,
           coalesce(sum(e.mrr_after - e.mrr_before), 0) c
      from ms join billing.events e on e.tenant_id = p_tenant and e.at < ms.m + interval '1 month'
     group by ms.m, e.subscription_id
  ), ret as (
    select m, coalesce(sum(o), 0) opening,
           coalesce(sum(c) filter (where o > 0), 0) kept,
           coalesce(sum(least(c, o)) filter (where o > 0), 0) kept_gross,
           coalesce(sum(o) filter (where o > 0), 0) base
      from per group by m
  ), mv as (
    select date_trunc('month', e.at)::timestamptz m,
      coalesce(sum(e.mrr_after - e.mrr_before) filter (where e.movement = 'new'), 0) n,
      coalesce(sum(e.mrr_after - e.mrr_before) filter (where e.movement = 'expansion'), 0) x,
      coalesce(sum(e.mrr_after - e.mrr_before) filter (where e.movement = 'reactivation'), 0) r,
      coalesce(sum(e.mrr_after - e.mrr_before) filter (where e.movement = 'contraction'), 0) k,
      coalesce(sum(e.mrr_after - e.mrr_before) filter (where e.movement = 'churn'), 0) ch,
      count(*) filter (where e.movement = 'new') n_ct,
      count(*) filter (where e.movement = 'churn') ch_ct,
      count(distinct e.subscription_id) filter (where e.kind = 'past_due') failed,
      count(distinct e.subscription_id) filter (where e.kind = 'recovered') recovered
      from billing.events e
     where e.tenant_id = p_tenant and e.at >= v_from and e.at < date_trunc('month', p_today) + interval '1 month'
     group by 1
  )
  select jsonb_agg(jsonb_build_object(
      'month', to_char(ms.m, 'YYYY-MM'),
      'opening', round(coalesce(r.opening, 0), 2),
      'new', round(coalesce(mv.n, 0), 2), 'expansion', round(coalesce(mv.x, 0), 2),
      'reactivation', round(coalesce(mv.r, 0), 2), 'contraction', round(coalesce(mv.k, 0), 2),
      'churn', round(coalesce(mv.ch, 0), 2),
      'closing', round(coalesce(r.opening, 0) + coalesce(mv.n, 0) + coalesce(mv.x, 0) + coalesce(mv.r, 0) + coalesce(mv.k, 0) + coalesce(mv.ch, 0), 2),
      'new_count', coalesce(mv.n_ct, 0), 'churned_count', coalesce(mv.ch_ct, 0),
      'failed_payments', coalesce(mv.failed, 0), 'recovered', coalesce(mv.recovered, 0),
      'nrr_pct', case when r.base > 0 then round(100 * r.kept / r.base, 1) end,
      'grr_pct', case when r.base > 0 then round(100 * r.kept_gross / r.base, 1) end,
      'in_progress', date_trunc('month', p_today) = ms.m) order by ms.m)
    into v_months
    from ms left join ret r on r.m = ms.m left join mv on mv.m = ms.m;

  v_mrr := (v_months-> -1->>'closing')::numeric;
  v_prev := (v_months-> -2->>'closing')::numeric;
  v_last := v_months-> -2;
  v_pct := case when v_prev > 0 then round(100 * (v_mrr - v_prev) / v_prev, 1) end;

  select count(*), coalesce(sum(mrr), 0) into v_pd, v_pd_mrr
    from billing.subscriptions where tenant_id = p_tenant and status = 'past_due';
  select count(*), coalesce(sum(billing.to_base(p_tenant, i.currency, i.amount - i.amount_paid - i.amount_credited)), 0) into v_od, v_od_bal
    from billing.subscription_invoices si
    join accounting.invoices i on i.id = si.invoice_id
   where si.tenant_id = p_tenant and i.tenant_id = p_tenant and i.status in ('sent', 'partial') and i.due_date < p_today;

  select coalesce(jsonb_agg(t.j order by t.lost desc), '[]'::jsonb) into v_top
    from (select e.mrr_before - e.mrr_after lost,
                 jsonb_build_object('subscription_id', s.id, 'number', 'SUB-' || lpad(s.number::text, 4, '0'),
                   'customer_name', c.name, 'lost_mrr', round(e.mrr_before - e.mrr_after, 2), 'date', e.at::date,
                   'reason', s.churn_reason, 'reason_label', case when s.churn_reason is not null then billing.reason_label(s.churn_reason) end) j
            from billing.events e
            join billing.subscriptions s on s.id = e.subscription_id and s.tenant_id = p_tenant
            left join accounting.customers c on c.id = s.customer_id
           where e.tenant_id = p_tenant and e.movement = 'churn' and e.at >= p_today - 90 and e.mrr_before > e.mrr_after
           order by e.mrr_before - e.mrr_after desc, e.at desc limit 5) t;

  v_sentence := format('Recurring revenue is %s a month%s.', to_char(v_mrr, 'FM999,999,999,990'),
      case when v_pct is null then '' when v_pct = 0 then ', unchanged on last month' when v_pct > 0 then format(', up %s%% on last month', v_pct) else format(', down %s%% on last month', -v_pct) end)
    || case when v_last->>'nrr_pct' is not null
         then format(' Last month you kept %s%% of the revenue you started it with (net retention).', v_last->>'nrr_pct') else '' end
    || case when v_pd > 0 then format(' %s subscription%s past due, %s a month at risk.', v_pd, case when v_pd = 1 then ' is' else 's are' end,
         to_char(v_pd_mrr, 'FM999,999,999,990')) else '' end;

  return jsonb_build_object(
    'has_subscriptions', true, 'currency', v_cur, 'today', p_today,
    'mrr', v_mrr, 'arr', round(v_mrr * 12, 2), 'mrr_prev', v_prev, 'mrr_change_pct', v_pct,
    'months', v_months,
    'failed', jsonb_build_object('past_due_subscriptions', v_pd, 'past_due_mrr', round(v_pd_mrr, 2),
      'overdue_invoices', v_od, 'overdue_balance', round(v_od_bal, 2)),
    'top_churned', v_top, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.mrr_health(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.mrr_build(p_tenant, current_date);
end $$;

-- Monthly (1st, 08:14 UTC): tell the owners how the month just closed went.
create or replace function analytics.mrr_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; pm jsonb; n int := 0;
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner' and exists (select 1 from billing.subscriptions s where s.tenant_id = m2.tenant_id)
  loop
    begin
      g := analytics.mrr_build(t.tenant_id, current_date);
      pm := g->'months'-> -2;
      if pm is null or (coalesce((pm->>'opening')::numeric, 0) = 0 and coalesce((pm->>'closing')::numeric, 0) = 0) then
        continue;
      end if;
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      select t.tenant_id, o.user_id,
             format('Recurring revenue for %s: %s', to_char(to_date(pm->>'month', 'YYYY-MM'), 'FMMonth'), to_char((pm->>'closing')::numeric, 'FM999,999,999,990')),
             format('New %s, expansion %s, lost %s. %s', to_char((pm->>'new')::numeric, 'FM999,999,990'),
                    to_char((pm->>'expansion')::numeric + (pm->>'reactivation')::numeric, 'FM999,999,990'),
                    to_char(-((pm->>'churn')::numeric + (pm->>'contraction')::numeric), 'FM999,999,990'), g->>'sentence'),
             '/dashboard/subscriptions#mrr-health', 'mrr:' || (pm->>'month'), 'insights'
        from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
      on conflict do nothing;
      n := n + 1;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.mrr_build(uuid, date), analytics.mrr_notify_all() from public, anon, authenticated;
revoke all on function analytics.mrr_health(uuid) from public, anon;
grant execute on function analytics.mrr_health(uuid) to authenticated;

select cron.schedule('mrr-health-monthly', '14 8 1 * *', 'select analytics.mrr_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'mrr-health-monthly');
