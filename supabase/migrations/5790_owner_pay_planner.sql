-- 5790 Owner pay planner.
--
-- "How much can I take out of the business this month without breaking the cash forecast?"
--
--   safe to take now = lowest point of the 13-week cash forecast
--                      - safety buffer
--                      - tax owed
--                      - dividends already declared but not paid          (never below zero)
--
-- Reused, not rebuilt:
--   accounting.cash_forecast_13w_detail (1646)  the lowest point of the next 13 weeks. The opening cash is today's
--                                               balance, so money already taken out this month is already in it.
--   treasury.settings.min_cash                  the company's minimum cash from Finance.
-- Safety buffer (the named constants below): one month of fixed costs (the average of the last 3 closed months, with
--   the same fixed / variable / ignored sorting of expense accounts as the break-even clock 5690, copied here so this
--   migration does not depend on it), or the minimum cash set in Finance if that is larger.
-- Tax owed: ledger balance of the liability accounts called "... Tax Payable" (VAT, income tax, withholding), not deferred
--   tax. The forecast does not contain these unless a bill exists, so they are taken off here.
-- Declared dividends not yet paid: the "Dividends Payable" liability. Same reason.
-- History: net debits on equity accounts that are owner drawings, dividends or distributions, by month, last 12 months.
-- Owner only (not admins or accountants): this is the owner's own pay. Rules only, no AI. Read only, no new tables.

-- Equity accounts that hold what the owner takes out
create or replace function analytics.op_is_draw(p_type text, p_name text)
returns boolean language sql immutable set search_path to '' as $$
  select p_type = 'equity' and p_name ~* '(drawing|\mdraws?\M|dividend|distribution|owner.?s? (pay|withdraw))'
$$;

-- Average monthly fixed costs over the last 3 closed months (months that have any)
create or replace function analytics.op_fixed_monthly(p_tenant uuid, p_today date)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(avg(m.amt), 0) from (
    select date_trunc('month', e.entry_date) mth, sum(jl.debit - jl.credit) amt
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant
       and e.entry_date >= (date_trunc('month', p_today) - interval '3 months')::date
       and e.entry_date < date_trunc('month', p_today)::date
       and e.source_type <> 'closing' and a.type = 'expense'
       and not (a.name ~* '(depreciat|amorti[sz]|impairment|bad debt|expected credit|loss provision|provisions? expense|exchange gain|exchange loss|gain or loss|hedge|income tax|cash over)')
       and left(a.code, 1) <> '5'
       and not (a.name ~* '(cost of (goods|sales|revenue)|\mcogs\M|purchases|\mmaterials?\M|ingredients|food cost|\mcommission|processing fees|marketplace fees|courier|delivery|freight|customs duty|packaging|subcontract|freelanc|direct labour|parts used|reagents|medical supplies|lab fees|\mseed\M|\mfeed\M|shrink|spoilage|expired stock|markdown|returns and exchanges|warranty|stock adjust|write-?downs?|trade discounts|fabric|paper and ink|livestock|grower payments|site materials)')
     group by 1 having sum(jl.debit - jl.credit) > 0) m
$$;

-- What the owner took out, by month (last 12 months, empty months included) and the latest entries
create or replace function analytics.op_history(p_tenant uuid, p_today date)
returns jsonb language sql stable security definer set search_path to '' as $$
  with m as (
    select (date_trunc('month', p_today) - make_interval(months => g))::date mth from generate_series(0, 11) g
  ), t as (
    select date_trunc('month', e.entry_date)::date mth, sum(jl.debit - jl.credit) amt
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant
       and e.entry_date >= (date_trunc('month', p_today) - interval '11 months')::date and e.entry_date <= p_today
       and e.source_type <> 'closing' and analytics.op_is_draw(a.type, a.name)
     group by 1
  ), r as (
    select e.entry_date, a.name, e.memo, sum(jl.debit - jl.credit) amt
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date <= p_today
       and e.source_type <> 'closing' and analytics.op_is_draw(a.type, a.name)
     group by e.id, e.entry_date, a.name, e.memo
    having sum(jl.debit - jl.credit) <> 0
     order by e.entry_date desc, e.entry_number desc limit 6)
  select jsonb_build_object(
    'months', (select jsonb_agg(jsonb_build_object('month', m.mth, 'amount', round(coalesce(t.amt, 0), 2)) order by m.mth)
                 from m left join t on t.mth = m.mth),
    'recent', coalesce((select jsonb_agg(jsonb_build_object('on', r.entry_date, 'account', r.name, 'memo', r.memo,
                                                             'amount', round(r.amt, 2)) order by r.entry_date desc) from r), '[]'::jsonb))
$$;

-- Ledger balance (credit side positive) of liability accounts whose name matches
create or replace function analytics.op_liability(p_tenant uuid, p_today date, p_pattern text, p_not text)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(sum(jl.credit - jl.debit), 0)
    from accounting.journal_lines jl
    join accounting.journal_entries e on e.id = jl.entry_id
    join accounting.accounts a on a.id = jl.account_id
   where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date <= p_today
     and a.type = 'liability' and a.name ~* p_pattern and (p_not is null or a.name !~* p_not)
$$;

-- The whole answer for one company. No role check: callers are owner_pay_plan (checks) and the daily job.
-- The forecast itself needs the caller to belong to the company.
create or replace function analytics.op_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_buffer_months constant numeric := 1;        -- safety buffer: this many months of fixed costs
  c_round_to constant numeric := 10;            -- the safe amount is rounded down to a multiple of this
  fc jsonb; v_cur text; v_open numeric; v_min numeric; v_fixed numeric; v_buffer numeric; v_basis text;
  v_low numeric; v_low_start date; v_low_week int; v_reasons jsonb;
  v_tax numeric; v_div numeric; v_raw numeric; v_safe numeric; v_hist jsonb;
  v_drawn_month numeric; v_drawn_12 numeric; v_months_with int; v_status text; v_sentence text; v_notes jsonb := '[]'::jsonb;
begin
  fc := accounting.cash_forecast_13w_detail(p_tenant, p_today);
  v_cur := coalesce(fc->>'currency', accounting.base_currency(p_tenant), 'USD');
  v_open := coalesce((fc->>'opening_cash')::numeric, 0);
  v_min := greatest(coalesce((fc->>'min_cash')::numeric, 0), 0);
  v_low := (fc->'lowest'->>'low')::numeric;
  v_low_start := (fc->'lowest'->>'start')::date;
  v_low_week := (fc->'lowest'->>'week')::int;

  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_reasons
    from (select w->'why' x from jsonb_array_elements(coalesce(fc->'weeks', '[]'::jsonb)) w
           where (w->>'week')::int = v_low_week) q;
  v_reasons := coalesce(v_reasons->0, '[]'::jsonb);

  v_fixed := analytics.op_fixed_monthly(p_tenant, p_today);
  v_buffer := greatest(round(v_fixed * c_buffer_months, 2), v_min);
  v_basis := case when v_buffer = 0 then 'none'
                  when v_min > round(v_fixed * c_buffer_months, 2) then 'min_cash' else 'fixed_costs' end;

  v_tax := greatest(analytics.op_liability(p_tenant, p_today, 'tax payable', 'deferred'), 0);
  v_div := greatest(analytics.op_liability(p_tenant, p_today, 'dividends? payable', null), 0);
  v_hist := analytics.op_history(p_tenant, p_today);
  select coalesce((x->>'amount')::numeric, 0) into v_drawn_month
    from jsonb_array_elements(v_hist->'months') x where (x->>'month')::date = date_trunc('month', p_today)::date;
  select coalesce(sum((x->>'amount')::numeric), 0), count(*) filter (where (x->>'amount')::numeric > 0) into v_drawn_12, v_months_with
    from jsonb_array_elements(v_hist->'months') x;

  v_raw := coalesce(v_low, 0) - v_buffer - v_tax - v_div;
  v_safe := greatest(floor(v_raw / c_round_to) * c_round_to, 0);

  if v_low is null or (v_open = 0 and jsonb_array_length(coalesce(fc->'items', '[]'::jsonb)) = 0) then
    v_status := 'no_forecast';
    v_sentence := 'There is no cash on the books and nothing forecast yet, so a safe amount cannot be worked out.';
  elsif v_safe > 0 then
    v_status := 'ok';
    v_sentence := format('You can safely take %s %s this month. Cash is lowest around %s (%s), and that still leaves a buffer of %s%s%s.',
      to_char(v_safe, 'FM999,999,999,990'), v_cur, to_char(v_low_start, 'FMDD Mon'), to_char(v_low, 'FM999,999,999,990'),
      to_char(v_buffer, 'FM999,999,999,990'),
      case when v_tax > 0 then ', ' || to_char(v_tax, 'FM999,999,999,990') || ' of tax set aside' else '' end,
      case when v_div > 0 then ' and ' || to_char(v_div, 'FM999,999,999,990') || ' of declared dividends' else '' end);
  else
    v_status := 'nothing';
    v_sentence := format('Nothing is safe to take this month. Cash is lowest around %s (%s) and the buffer%s%s takes up %s.',
      to_char(v_low_start, 'FMDD Mon'), to_char(v_low, 'FM999,999,999,990'),
      case when v_tax > 0 then ', tax' else '' end, case when v_div > 0 then ' and declared dividends' else '' end,
      to_char(v_buffer + v_tax + v_div, 'FM999,999,999,990'));
  end if;

  if v_status <> 'no_forecast' then
    if v_drawn_month > 0 and v_status = 'nothing' then
      v_notes := v_notes || to_jsonb(format('%s has already been taken out this month. The lowest point above already counts it.', to_char(v_drawn_month, 'FM999,999,999,990')));
    end if;
  end if;
  if v_buffer = 0 then
    v_notes := v_notes || to_jsonb('No fixed costs are booked in the last 3 closed months and no minimum cash is set, so there is no buffer.'::text);
  end if;
  if v_open > 0 and (fc->'notes') is not null then
    v_notes := v_notes || coalesce(fc->'notes', '[]'::jsonb);
  end if;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'status', v_status, 'sentence', v_sentence,
    'safe_now', v_safe, 'before_rounding', round(v_raw, 2),
    'opening_cash', round(v_open, 2),
    'lowest', jsonb_build_object('amount', v_low, 'week', v_low_week, 'start', v_low_start, 'reasons', coalesce(v_reasons, '[]'::jsonb)),
    'buffer', jsonb_build_object('amount', v_buffer, 'basis', v_basis, 'fixed_monthly', round(v_fixed, 2), 'months', c_buffer_months, 'min_cash', v_min),
    'tax_owed', round(v_tax, 2), 'dividends_payable', round(v_div, 2),
    'drawn_this_month', round(v_drawn_month, 2), 'drawn_12_months', round(v_drawn_12, 2),
    'avg_per_month', round(v_drawn_12 / 12, 2), 'months_with_draws', v_months_with,
    'history', v_hist->'months', 'recent', v_hist->'recent', 'notes', v_notes);
end $$;

-- What the card calls: the owner only
create or replace function analytics.owner_pay_plan(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if access.base_role(p_tenant, (select auth.uid())) is distinct from 'owner' then
    raise exception 'Only the owner can see the owner pay planner' using errcode = '42501';
  end if;
  perform analytics.ceo_role(p_tenant);
  return analytics.op_build(p_tenant, current_date);
end $$;

-- Daily: once a month tell each owner what is safe to take, and once if cash is already below the safe line
-- while money has been taken out this month. The forecast needs a company member, so each company runs as its first owner.
create or replace function analytics.owner_pay_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
  v_old_claims text := current_setting('request.jwt.claims', true);
  v_old_sub text := current_setting('request.jwt.claim.sub', true);
begin
  for t in
    select m.tenant_id, (array_agg(m.user_id order by m.user_id))[1] as run_as
      from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.journal_entries e where e.tenant_id = m.tenant_id and e.entry_date >= current_date - 40)
     group by m.tenant_id
  loop
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', t.run_as, 'role', 'authenticated')::text, true);
      perform set_config('request.jwt.claim.sub', t.run_as::text, true);
      g := analytics.op_build(t.tenant_id, current_date);
      if g->>'status' = 'ok' then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Safe to take out this month: ' || to_char((g->>'safe_now')::numeric, 'FM999,999,999,990') || ' ' || (g->>'currency'),
               g->>'sentence', '/dashboard/analytics/ceo#owner-pay', 'ownerpay:month:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      elsif g->>'status' = 'nothing' and (g->>'drawn_this_month')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Cash is below the safe line after owner pay', g->>'sentence',
               '/dashboard/analytics/ceo#owner-pay', 'ownerpay:over:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  perform set_config('request.jwt.claims', coalesce(v_old_claims, ''), true);
  perform set_config('request.jwt.claim.sub', coalesce(v_old_sub, ''), true);
  return n;
end $$;

revoke all on function analytics.op_is_draw(text, text), analytics.op_fixed_monthly(uuid, date), analytics.op_history(uuid, date),
  analytics.op_liability(uuid, date, text, text), analytics.op_build(uuid, date),
  analytics.owner_pay_notify_all() from public, anon, authenticated;
revoke all on function analytics.owner_pay_plan(uuid) from public, anon;
grant execute on function analytics.owner_pay_plan(uuid) to authenticated;

select cron.schedule('owner-pay-daily', '45 6 * * *', 'select analytics.owner_pay_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'owner-pay-daily');
