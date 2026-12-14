-- 5980 Bank Balance Guard.
--
-- Cash weather (5430) and the 13-week forecast (1646) look at the company's cash as one number. A company can be fine in total
-- and still have one bank account that goes overdrawn on a Friday because the payroll account is thin. This looks at each bank
-- account on its own:
--   * the balance today (journal balance of the cash account, the same figure the forecast opens with),
--   * what is coming out of it and into it over the next 13 weeks,
--   * the first day it goes below zero, and the first day it goes past its overdraft limit,
--   * and a suggested transfer from an account that can spare the cash, only as much as that account can spare.
--
-- It does not make a second forecast. It reads accounting.cash_forecast_13w_detail (1646), the same items and dates that Cash
-- weather uses, and files each item under the bank account it will use:
--   set      the document names the account: a scheduled pay run (hr.pay_runs.paid_from), a bill in a draft or approved
--            payment run (accounting.ap_payment_runs.bank_account_id), a lease (leases.pay_account_id)
--   history  the account last used for the same supplier (bills), the same customer (invoices) or the last pay run (estimated payroll)
--   default  anything else (recurring documents, adjustments, a supplier or customer never paid before) goes to the main account:
--            the active bank account that received the most payments in the last 180 days. The card says how much was a default.
-- The accounts add up to the forecast's opening cash, and the dates are the forecast's dates, so the two never disagree.
--
-- Overdraft limit: accounts have none today, so a small table keeps one per account (default 0, set from the Bank page).
-- A transfer is only suggested out of an account whose own lowest projected balance, less one average week of its own spending,
-- is still above zero; and never from a petty cash account. Rules only, no AI.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create table if not exists accounting.bank_overdraft_limits (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  account_id uuid not null references accounting.accounts(id) on delete cascade,
  limit_amount numeric not null default 0 check (limit_amount >= 0),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  primary key (account_id)
);
alter table accounting.bank_overdraft_limits enable row level security;
revoke all on accounting.bank_overdraft_limits from public, anon, authenticated;

-- Which bank account each forecast item will move through
create or replace function analytics.bg_assign(p_tenant uuid, p_fc jsonb, p_primary uuid)
returns table (acct uuid, on_date date, amount numeric, kind text, src text, how text, label text)
language sql stable security definer set search_path to '' as $$
  with it as (
    select (x->>'on')::date on_date, (x->>'amount')::numeric amount, x->>'kind' kind, x->>'label' label,
           nullif(x->>'ref', '')::uuid ref
      from jsonb_array_elements(coalesce(p_fc->'items', '[]'::jsonb)) x
     where (x->>'amount')::numeric <> 0),
  pick as (
    select it.*,
      case it.kind
        when 'payroll' then coalesce(pr.paid_from, lastpay.paid_from)
        when 'bill' then coalesce(run.bank_account_id, vend.account_id)
        when 'invoice' then cust.account_id
        when 'lease' then lease.pay_account_id end cand,
      case it.kind
        when 'payroll' then case when pr.paid_from is not null then 'set' when lastpay.paid_from is not null then 'history' end
        when 'bill' then case when run.bank_account_id is not null then 'set' when vend.account_id is not null then 'history' end
        when 'invoice' then case when cust.account_id is not null then 'history' end
        when 'lease' then case when lease.pay_account_id is not null then 'set' end end how0,
      case when run.bank_account_id is not null then 'payment_run' else it.kind end src
    from it
    left join hr.pay_runs pr on it.kind = 'payroll' and pr.id = it.ref and pr.tenant_id = p_tenant
    left join lateral (
      select r.paid_from from hr.pay_runs r
       where it.kind = 'payroll' and r.tenant_id = p_tenant and r.paid_from is not null and r.status in ('approved', 'paid')
       order by coalesce(r.paid_on, r.pay_date, r.period_end) desc limit 1) lastpay on true
    left join lateral (
      select r.bank_account_id from accounting.ap_payment_run_lines l
        join accounting.ap_payment_runs r on r.id = l.run_id and r.tenant_id = p_tenant
       where it.kind = 'bill' and l.tenant_id = p_tenant and l.bill_id = it.ref and l.payment_id is null
         and r.status in ('draft', 'approved')
       order by r.pay_date limit 1) run on true
    left join lateral (
      select p.account_id from accounting.bills b
        join accounting.bills b2 on b2.vendor_id = b.vendor_id and b2.tenant_id = p_tenant
        join accounting.payments p on p.bill_id = b2.id and p.tenant_id = p_tenant and p.voided_at is null and not coalesce(p.is_write_off, false)
       where it.kind = 'bill' and b.id = it.ref and b.tenant_id = p_tenant
       order by p.payment_date desc, p.created_at desc limit 1) vend on true
    left join lateral (
      select p.account_id from accounting.invoices i
        join accounting.invoices i2 on i2.customer_id = i.customer_id and i2.tenant_id = p_tenant
        join accounting.payments p on p.invoice_id = i2.id and p.tenant_id = p_tenant and p.voided_at is null and not coalesce(p.is_write_off, false)
       where it.kind = 'invoice' and i.id = it.ref and i.tenant_id = p_tenant
       order by p.payment_date desc, p.created_at desc limit 1) cust on true
    left join lateral (
      select ls.pay_account_id from accounting.lease_periods lp
        join accounting.leases ls on ls.id = lp.lease_id and ls.tenant_id = p_tenant
       where it.kind = 'lease' and lp.id = it.ref and lp.tenant_id = p_tenant limit 1) lease on true)
  select coalesce(c.id, p_primary), k.on_date, k.amount, k.kind, k.src,
         case when c.id is null then 'default' else k.how0 end, k.label
    from pick k
    left join accounting.accounts c on c.id = k.cand and c.tenant_id = p_tenant and c.is_cash
$$;

-- The whole answer for one company. No role check: callers are bank_guard (checks) and the daily job.
create or replace function analytics.bg_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  fc jsonb; v_cur text; v_primary uuid; v_accts jsonb; v_final jsonb;
  v_spare jsonb := '{}'::jsonb; v_cover jsonb := '{}'::jsonb; v_transfers jsonb := '[]'::jsonb;
  rs record; rd record; v_need numeric; v_take numeric; v_left numeric; v_unc numeric := 0;
  v_first record; v_headline text; v_n_short int; v_n_over int;
begin
  fc := accounting.cash_forecast_13w_detail(p_tenant, p_today);
  v_cur := coalesce(fc->>'currency', accounting.base_currency(p_tenant), 'USD');

  -- the main account: the active bank account that took the most payments in the last 180 days, then the biggest balance
  select a.id into v_primary
    from accounting.accounts a
   where a.tenant_id = p_tenant and a.is_cash and a.is_active
     and not exists (select 1 from accounting.petty_cash_boxes b where b.account_id = a.id and b.tenant_id = p_tenant)
   order by (select count(*) from accounting.payments p where p.account_id = a.id and p.tenant_id = p_tenant
                and p.voided_at is null and p.payment_date >= p_today - 180) desc,
            (select coalesce(sum(l.debit - l.credit), 0) from accounting.journal_lines l
               join accounting.journal_entries e on e.id = l.entry_id
              where l.tenant_id = p_tenant and l.account_id = a.id and e.entry_date <= p_today) desc,
            a.code
   limit 1;

  with cash as (
    select a.id, a.code, a.name, a.is_active,
           exists (select 1 from accounting.petty_cash_boxes b where b.account_id = a.id and b.tenant_id = p_tenant) petty,
           coalesce((select sum(l.debit - l.credit) from accounting.journal_lines l
                       join accounting.journal_entries e on e.id = l.entry_id
                      where l.tenant_id = p_tenant and l.account_id = a.id and e.entry_date <= p_today), 0) bal,
           coalesce(o.limit_amount, 0) lim
      from accounting.accounts a
      left join accounting.bank_overdraft_limits o on o.account_id = a.id and o.tenant_id = p_tenant
     where a.tenant_id = p_tenant and a.is_cash),
  asg as (select * from analytics.bg_assign(p_tenant, fc, v_primary)),
  daily as (select acct, on_date, sum(amount) net from asg group by acct, on_date),
  path as (
    select d.acct, d.on_date, c.bal + sum(d.net) over (partition by d.acct order by d.on_date) b
      from daily d join cash c on c.id = d.acct),
  st as (
    select c.id, least(c.bal, coalesce(min(p.b), c.bal)) low,
           case when c.bal < 0 then p_today else min(p.on_date) filter (where p.b < 0) end bz,
           case when c.bal < -c.lim then p_today else min(p.on_date) filter (where p.b < -c.lim) end ol
      from cash c left join path p on p.acct = c.id group by c.id, c.bal, c.lim),
  tot as (
    select a.acct, coalesce(sum(a.amount) filter (where a.amount > 0), 0) in_total,
           coalesce(-sum(a.amount) filter (where a.amount < 0), 0) out_total,
           coalesce(sum(a.amount) filter (where a.amount > 0 and a.on_date < p_today + 30), 0) in_30,
           coalesce(-sum(a.amount) filter (where a.amount < 0 and a.on_date < p_today + 30), 0) out_30,
           coalesce(-sum(a.amount) filter (where a.amount < 0 and a.how = 'default'), 0) out_default,
           coalesce(sum(a.amount) filter (where a.amount > 0 and a.how = 'default'), 0) in_default,
           coalesce((select jsonb_object_agg(k.src, round(k.v, 2)) from
                       (select src, -sum(amount) v from asg a2 where a2.acct = a.acct and a2.amount < 0 group by src) k), '{}'::jsonb) by_src
      from asg a group by a.acct)
  select jsonb_agg(jsonb_build_object(
      'id', c.id, 'code', c.code, 'name', c.name, 'active', c.is_active, 'petty', c.petty, 'is_main', c.id = v_primary,
      'balance', round(c.bal, 2), 'overdraft_limit', round(c.lim, 2),
      'in_total', round(coalesce(t.in_total, 0), 2), 'out_total', round(coalesce(t.out_total, 0), 2),
      'in_30d', round(coalesce(t.in_30, 0), 2), 'out_30d', round(coalesce(t.out_30, 0), 2),
      'assumed_in', round(coalesce(t.in_default, 0), 2), 'assumed_out', round(coalesce(t.out_default, 0), 2),
      'out_by_kind', coalesce(t.by_src, '{}'::jsonb),
      'low', round(s.low, 2),
      'low_on', case when s.low < c.bal then (select p.on_date from path p where p.acct = c.id order by p.b, p.on_date limit 1) end,
      'below_zero_on', s.bz, 'over_limit_on', s.ol,
      'status', case when s.ol is not null then 'short' when s.bz is not null then 'overdraft' else 'ok' end,
      'spare', case when c.petty or s.low < 0 then 0
                    else round(greatest(least(s.low, c.bal) - coalesce(t.out_total, 0) / 13, 0), 2) end,
      'weeks', (select jsonb_agg(round(c.bal + coalesce((select sum(dd.net) from daily dd where dd.acct = c.id
                                  and dd.on_date <= p_today + g * 7 - 1), 0), 2) order by g) from generate_series(1, 13) g),
      'next_out', coalesce((select jsonb_agg(jsonb_build_object('on', x.on_date, 'label', x.label, 'amount', round(-x.amount, 2), 'kind', x.src, 'how', x.how)
                                order by x.on_date, x.amount)
                              from (select * from asg a3 where a3.acct = c.id and a3.amount < 0 order by a3.on_date, a3.amount limit 4) x), '[]'::jsonb))
      order by (s.bz is null), s.bz, c.code)
    into v_accts
    from cash c join st s on s.id = c.id left join tot t on t.acct = c.id
   where c.bal <> 0 or t.acct is not null;

  v_accts := coalesce(v_accts, '[]'::jsonb);

  -- spare cash per account that may give
  select coalesce(jsonb_object_agg(x->>'id', (x->>'spare')::numeric), '{}'::jsonb) into v_spare
    from jsonb_array_elements(v_accts) x where (x->>'spare')::numeric > 0;

  -- accounts that go below zero, earliest first, are topped up from the account with the most to spare
  for rs in
    select x->>'id' id, x->>'name' name, (x->>'low')::numeric low, (x->>'below_zero_on')::date bz
      from jsonb_array_elements(v_accts) x
     where (x->>'low')::numeric < 0 and not (x->>'petty')::boolean
     order by (x->>'below_zero_on')::date, (x->>'low')::numeric
  loop
    v_need := round(-rs.low, 2);
    v_left := v_need;
    for rd in
      select x.key id, x.value::numeric spare, (select y->>'name' from jsonb_array_elements(v_accts) y where y->>'id' = x.key) name
        from jsonb_each_text(v_spare) x
       where x.key <> rs.id and x.value::numeric >= 0.01
       order by x.value::numeric desc, x.key
    loop
      exit when v_left <= 0;
      v_take := round(least(v_left, rd.spare), 2);
      continue when v_take < 0.01;
      v_transfers := v_transfers || jsonb_build_object(
        'from_id', rd.id, 'from_name', rd.name, 'to_id', rs.id, 'to_name', rs.name, 'amount', v_take,
        'by', greatest(p_today, rs.bz - 1), 'from_spare_left', round(rd.spare - v_take, 2));
      v_spare := jsonb_set(v_spare, array[rd.id], to_jsonb(round(rd.spare - v_take, 2)));
      v_left := round(v_left - v_take, 2);
    end loop;
    v_cover := v_cover || jsonb_build_object(rs.id, round(v_need - v_left, 2));
    v_unc := v_unc + v_left;
  end loop;

  select coalesce(jsonb_agg(x || jsonb_build_object(
           'covered', coalesce((v_cover->>(x->>'id'))::numeric, 0),
           'low_after', case when (x->>'low')::numeric < 0 then round((x->>'low')::numeric + coalesce((v_cover->>(x->>'id'))::numeric, 0), 2) end,
           'short_left', case when (x->>'low')::numeric < 0 then round(-(x->>'low')::numeric - coalesce((v_cover->>(x->>'id'))::numeric, 0), 2) end,
           'spare_after', coalesce((v_spare->>(x->>'id'))::numeric, 0))
         order by ord), '[]'::jsonb)
    into v_final from jsonb_array_elements(v_accts) with ordinality t(x, ord);

  select count(*) filter (where x->>'status' = 'short'), count(*) filter (where x->>'status' <> 'ok')
    into v_n_over, v_n_short from jsonb_array_elements(v_final) x where not (x->>'petty')::boolean;

  select x->>'name' as name, (x->>'status') as status, (x->>'below_zero_on')::date as bz, (x->>'over_limit_on')::date as ol,
         (x->>'overdraft_limit')::numeric as lim
    into v_first
    from jsonb_array_elements(v_final) x
   where x->>'status' <> 'ok' and not (x->>'petty')::boolean
   order by coalesce((x->>'over_limit_on')::date, (x->>'below_zero_on')::date) limit 1;

  v_headline := case
    when v_n_short = 0 then 'No bank account is forecast to go below zero in the next 13 weeks.'
    when v_first.status = 'short' and v_first.lim > 0 then format('The %s account goes past its overdraft limit on %s.', v_first.name, to_char(v_first.ol, 'FMDD Mon'))
    when v_first.status = 'short' then format('The %s account goes below zero on %s.', v_first.name, to_char(v_first.bz, 'FMDD Mon'))
    else format('The %s account goes into its overdraft on %s.', v_first.name, to_char(v_first.bz, 'FMDD Mon')) end
    || case when v_n_short > 1 then format(' %s other account%s also run short.', v_n_short - 1, case when v_n_short = 2 then '' else 's' end) else '' end
    || case when jsonb_array_length(v_transfers) > 0 and v_unc <= 0 then ' Moving cash between your accounts covers it.'
            when jsonb_array_length(v_transfers) > 0 then ' Moving cash between your accounts covers part of it.'
            when v_n_short > 0 then ' No other account has cash to spare.' else '' end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'start', fc->>'start', 'end', fc->>'end',
    'opening_cash', round((fc->>'opening_cash')::numeric, 2),
    'accounts_total', round((select coalesce(sum((x->>'balance')::numeric), 0) from jsonb_array_elements(v_final) x), 2),
    'company_low', fc->'lowest', 'company_min_cash', round(coalesce((fc->>'min_cash')::numeric, 0), 2),
    'company_short', coalesce((fc->'lowest'->>'low')::numeric, 0) < 0,
    'accounts', v_final, 'transfers', v_transfers, 'uncovered', round(v_unc, 2),
    'short_count', v_n_short, 'headline', v_headline,
    'basis', 'Same items and dates as the 13-week cash forecast (and Cash weather), filed under the bank account each one will use. '
             || 'Items that name no account are counted on the main account.');
end $$;

-- What the card calls
create or replace function analytics.bank_guard(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.bg_build(p_tenant, current_date);
end $$;

-- The overdraft limit of one account (0 = none)
create or replace function analytics.bank_guard_set_limit(p_tenant uuid, p_account uuid, p_limit numeric)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_limit is null or p_limit < 0 then raise exception 'The overdraft limit must be zero or more'; end if;
  if not exists (select 1 from accounting.accounts a where a.id = p_account and a.tenant_id = p_tenant and a.is_cash) then
    raise exception 'Not a bank account of this company';
  end if;
  insert into accounting.bank_overdraft_limits (tenant_id, account_id, limit_amount, updated_by, updated_at)
  values (p_tenant, p_account, round(p_limit, 2), (select auth.uid()), now())
  on conflict (account_id) do update set limit_amount = excluded.limit_amount, updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('account_id', p_account, 'limit', round(p_limit, 2));
end $$;

-- Daily: tell the owners once per account and day when an account will run short within 14 days
create or replace function analytics.bank_guard_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; a jsonb; n int := 0; v_tr text; v_day date; v_body text; v_status text;
begin
  for t in
    select m.tenant_id, (array_agg(m.user_id order by m.user_id))[1] actor
      from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.accounts c where c.tenant_id = m.tenant_id and c.is_cash)
       and exists (select 1 from accounting.journal_entries e where e.tenant_id = m.tenant_id and e.entry_date >= current_date - 40)
     group by m.tenant_id
  loop
    begin
      -- the forecast checks the caller is a member of the company: act as one owner for this company only
      perform set_config('request.jwt.claims', json_build_object('sub', t.actor, 'role', 'authenticated', 'aal', 'aal2')::text, true);
      perform set_config('request.jwt.claim.sub', t.actor::text, true);
      g := analytics.bg_build(t.tenant_id, current_date);
      perform set_config('request.jwt.claims', '', true);
      perform set_config('request.jwt.claim.sub', '', true);

      for a in select x from jsonb_array_elements(g->'accounts') x
                where x->>'status' <> 'ok' and not (x->>'petty')::boolean loop
        v_status := a->>'status';
        v_day := coalesce((a->>'over_limit_on')::date, (a->>'below_zero_on')::date);
        continue when v_day is null or v_day > current_date + 14;
        select string_agg(format('Move %s from %s by %s.', to_char((x->>'amount')::numeric, 'FM999,999,999,990'), x->>'from_name',
                                 to_char((x->>'by')::date, 'FMDD Mon')), ' ')
          into v_tr from jsonb_array_elements(g->'transfers') x where x->>'to_id' = a->>'id';
        v_body := format('%s is forecast to %s on %s (lowest %s %s).', a->>'name',
                         case when v_status = 'short' and (a->>'overdraft_limit')::numeric > 0 then 'go past its overdraft limit' when v_status = 'short' then 'go below zero' else 'go into its overdraft' end,
                         to_char(v_day, 'FMDD Mon'), to_char((a->>'low')::numeric, 'FM999,999,999,990'), g->>'currency')
                  || coalesce(' ' || v_tr, ' No other account has cash to spare.');
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Bank account running short: ' || (a->>'name'), v_body,
               '/dashboard/accounting/banking#bank-guard', 'bankguard:' || (a->>'id') || ':' || v_day, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  return n;
end $$;

revoke all on function analytics.bg_assign(uuid, jsonb, uuid), analytics.bg_build(uuid, date),
  analytics.bank_guard_notify_all() from public, anon, authenticated;
revoke all on function analytics.bank_guard(uuid), analytics.bank_guard_set_limit(uuid, uuid, numeric) from public, anon;
grant execute on function analytics.bank_guard(uuid), analytics.bank_guard_set_limit(uuid, uuid, numeric) to authenticated;

select cron.schedule('bank-guard-daily', '16 8 * * *', 'select analytics.bank_guard_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'bank-guard-daily');
