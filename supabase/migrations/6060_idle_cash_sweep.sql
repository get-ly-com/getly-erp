-- 6060 Idle cash sweep.
--
-- "How much of our cash is sitting idle, which accounts hold it, and what could it earn on deposit?"
--
--   idle cash = lowest point of the 13-week cash forecast
--               - safety buffer (one month of fixed costs, or the minimum cash from Finance if that is larger)
--               - tax owed
--               - dividends declared but not paid                         (never below zero, rounded down to 10)
--
-- This is the same pool as "Safe to take out this month" on the Owner pay planner (5790): same forecast, same buffer rule,
-- same tax and dividend deductions, same rounding. Idle cash is the money that can be moved to a deposit; owner pay is the
-- money the owner can take out. They are never both spendable: take pay out of it and the idle figure falls the same day.
-- The extra amount the Debt payoff planner (5850) puts on a loan is capped by the same forecast low point, so when the
-- company owes money at a higher rate than a deposit pays, the card says paying the loan down beats a deposit.
--
-- Reused, not rebuilt:
--   accounting.cash_forecast_13w_detail (1646)   opening cash, the lowest week and the minimum cash. It needs the caller to belong
--                                                to the company, so the weekly job runs each company as its first owner.
--   treasury.settings                            min_cash is read; two new nullable columns hold the owner's own deposit rate and
--                                                buffer (idle_deposit_rate, idle_buffer_months). Nothing else in the table changes.
--   treasury.facilities                          debts, only to compare their rate with the deposit rate.
--   planning.idle_cash_check (1678)              the Brain agent that proposes a to-do for spare cash (cash less minimum cash less
--                                                90 days of outflows). It is left alone. This is the card: it uses the forecast's
--                                                lowest point, names the accounts and the interest, and has its own weekly note.
--   analytics.ceo_role                           owners, admins and accountants. Only owners and admins may change the rate and buffer.
--
-- Deposit rate, in this order:
--   1. the rate the owner saved on the card (treasury.settings.idle_deposit_rate)                             source 'saved'
--   2. today's US 3-month Treasury yield from the Treasury market feed, passed in by the page, but only when
--      the company's currency is USD (a US yield says nothing about a deposit in another currency)             source 'market'
--   3. the named default below (3.00% a year), which the owner can overwrite                                    source 'default'
-- Interest = the amount that can really be moved x rate, for a year, before tax. The amount that can be moved is the idle cash
-- that sits in current accounts: till, petty cash and float accounts cannot be swept, and accounts that already earn interest
-- (savings, deposit, money market...) need no sweep. The idle cash is placed on the biggest current accounts first.
-- The forecast covers 13 weeks, so money put on a fixed-term deposit longer than that should be checked against later bills.
-- Rules only, no AI. No money is moved. Read only apart from the two settings the owner types.

alter table treasury.settings add column if not exists idle_deposit_rate numeric(6,3)
  check (idle_deposit_rate is null or (idle_deposit_rate >= 0 and idle_deposit_rate <= 50));
alter table treasury.settings add column if not exists idle_buffer_months numeric(4,1)
  check (idle_buffer_months is null or (idle_buffer_months >= 0 and idle_buffer_months <= 12));

-- What kind of cash account this is: 'till' cannot be swept, 'earning' already earns, 'current' can be swept
create or replace function analytics.ic_class(p_name text)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_name ~* '(petty|\mtills?\M|float|register|cash on hand|cash in hand|cash drawer|undeposited)' then 'till'
    when p_name ~* '(saving|deposit|money market|\mterm\M|\mfixed\M|treasury|t-bill|certificate|interest.?bearing|high.?yield)' then 'earning'
    else 'current' end
$$;

-- Average monthly fixed costs over the last 3 closed months (same sorting of expense accounts as the break-even clock and owner pay)
create or replace function analytics.ic_fixed_monthly(p_tenant uuid, p_today date)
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

-- Ledger balance (credit side positive) of liability accounts whose name matches
create or replace function analytics.ic_liability(p_tenant uuid, p_today date, p_pattern text, p_not text)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(sum(jl.credit - jl.debit), 0)
    from accounting.journal_lines jl
    join accounting.journal_entries e on e.id = jl.entry_id
    join accounting.accounts a on a.id = jl.account_id
   where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date <= p_today
     and a.type = 'liability' and a.name ~* p_pattern and (p_not is null or a.name !~* p_not)
$$;

-- Cash and bank accounts with today's balance, the kind of account, and how much of the idle cash sits on each one
create or replace function analytics.ic_accounts(p_tenant uuid, p_today date, p_idle numeric)
returns jsonb language sql stable security definer set search_path to '' as $$
  with b as (
    select a.code, a.name, analytics.ic_class(a.name) cls,
           coalesce((select sum(jl.debit - jl.credit)
                       from accounting.journal_lines jl join accounting.journal_entries e on e.id = jl.entry_id
                      where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and jl.account_id = a.id and e.entry_date <= p_today), 0) bal
      from accounting.accounts a where a.tenant_id = p_tenant and a.is_cash
  ), r as (
    select b.*, case when b.cls = 'current' and b.bal > 0 then b.bal else 0 end avail
      from b where b.bal <> 0
  ), s as (
    select r.*, coalesce(sum(r.avail) over (order by r.avail desc, r.code rows between unbounded preceding and 1 preceding), 0) before_me from r
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'code', s.code, 'name', s.name, 'kind', s.cls, 'balance', round(s.bal, 2),
           'idle_here', round(greatest(least(s.avail, p_idle - s.before_me), 0), 2))
         order by s.avail desc, s.bal desc, s.code), '[]'::jsonb)
    from s
$$;

-- The whole answer for one company. No role check: callers are idle_cash_sweep (checks) and the weekly job.
-- p_fc is the 13-week forecast, passed in so the caller decides who it runs as.
create or replace function analytics.ic_build(p_tenant uuid, p_today date, p_fc jsonb, p_market_rate numeric default null, p_sofr numeric default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_default_rate constant numeric := 3.0;      -- deposit rate used when nothing else is known, % a year
  c_default_buffer constant numeric := 1;      -- safety buffer: this many months of fixed costs
  c_round_to constant numeric := 10;           -- idle cash is rounded down to a multiple of this
  v_cur text; v_open numeric; v_min numeric; v_low numeric; v_low_start date; v_low_week int;
  v_set record; v_buf_months numeric; v_buf_src text; v_fixed numeric; v_buffer numeric; v_basis text;
  v_tax numeric; v_div numeric; v_raw numeric; v_idle numeric; v_moveable numeric; v_rate numeric; v_rate_src text;
  v_accts jsonb; v_year numeric; v_month numeric; v_debt jsonb; v_status text; v_sentence text; v_notes jsonb := '[]'::jsonb;
  v_reasons jsonb;
begin
  v_cur := coalesce(p_fc->>'currency', accounting.base_currency(p_tenant), 'USD');
  v_open := coalesce((p_fc->>'opening_cash')::numeric, 0);
  v_min := greatest(coalesce((p_fc->>'min_cash')::numeric, 0), 0);
  v_low := (p_fc->'lowest'->>'low')::numeric;
  v_low_start := (p_fc->'lowest'->>'start')::date;
  v_low_week := (p_fc->'lowest'->>'week')::int;

  select s.idle_deposit_rate, s.idle_buffer_months into v_set from treasury.settings s where s.tenant_id = p_tenant;
  v_buf_months := coalesce(v_set.idle_buffer_months, c_default_buffer);
  v_buf_src := case when v_set.idle_buffer_months is not null then 'saved' else 'default' end;

  v_fixed := analytics.ic_fixed_monthly(p_tenant, p_today);
  v_buffer := greatest(round(v_fixed * v_buf_months, 2), v_min);
  v_basis := case when v_buffer = 0 then 'none'
                  when v_min > round(v_fixed * v_buf_months, 2) then 'min_cash' else 'fixed_costs' end;
  v_tax := greatest(analytics.ic_liability(p_tenant, p_today, 'tax payable', 'deferred'), 0);
  v_div := greatest(analytics.ic_liability(p_tenant, p_today, 'dividends? payable', null), 0);

  v_raw := coalesce(v_low, 0) - v_buffer - v_tax - v_div;
  v_idle := greatest(floor(v_raw / c_round_to) * c_round_to, 0);

  -- the deposit rate
  if v_set.idle_deposit_rate is not null then v_rate := v_set.idle_deposit_rate; v_rate_src := 'saved';
  elsif p_market_rate is not null and p_market_rate > 0 and p_market_rate <= 50 and v_cur = 'USD' then v_rate := p_market_rate; v_rate_src := 'market';
  else v_rate := c_default_rate; v_rate_src := 'default'; end if;

  v_accts := analytics.ic_accounts(p_tenant, p_today, v_idle);
  select coalesce(sum((x->>'idle_here')::numeric), 0) into v_moveable from jsonb_array_elements(v_accts) x where x->>'kind' = 'current';
  v_year := round(v_moveable * v_rate / 100, 2);
  v_month := round(v_year / 12, 2);

  -- the costliest debt, to compare with the deposit rate (floating loans need today's SOFR)
  select jsonb_build_object('name', q.lender || ' ' || q.kind, 'rate', round(q.eff, 2), 'drawn', q.drawn,
           'yearly_interest', round(least(v_idle, q.drawn) * q.eff / 100, 2))
    into v_debt
    from (select f.lender, case f.kind when 'term_loan' then 'term loan' when 'revolver' then 'credit line' when 'overdraft' then 'overdraft'
                                       when 'note' then 'note' else 'lease' end kind,
                 f.drawn, case when f.rate_type = 'floating' then p_sofr + f.rate else f.rate end eff
            from treasury.facilities f
           where f.tenant_id = p_tenant and f.drawn > 0 and (f.rate_type <> 'floating' or p_sofr is not null)
           order by case when f.rate_type = 'floating' then p_sofr + f.rate else f.rate end desc nulls last, f.drawn limit 1) q
   where q.eff > v_rate;

  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_reasons
    from (select w->'why' x from jsonb_array_elements(coalesce(p_fc->'weeks', '[]'::jsonb)) w where (w->>'week')::int = v_low_week) q;
  v_reasons := coalesce(v_reasons->0, '[]'::jsonb);

  if v_low is null or (v_open = 0 and jsonb_array_length(coalesce(p_fc->'items', '[]'::jsonb)) = 0) then
    v_status := 'no_forecast';
    v_sentence := 'There is no cash on the books and nothing forecast yet, so idle cash cannot be worked out.';
  elsif v_idle > 0 then
    v_status := 'idle';
    v_sentence := format('%s %s is idle: cash is lowest around %s (%s) and that still leaves a buffer of %s%s%s. %s',
      to_char(v_idle, 'FM999,999,999,990'), v_cur, to_char(v_low_start, 'FMDD Mon'), to_char(v_low, 'FM999,999,999,990'),
      to_char(v_buffer, 'FM999,999,999,990'),
      case when v_tax > 0 then ', ' || to_char(v_tax, 'FM999,999,999,990') || ' of tax set aside' else '' end,
      case when v_div > 0 then ' and ' || to_char(v_div, 'FM999,999,999,990') || ' of declared dividends' else '' end,
      case when v_moveable > 0 then format('At %s%% a year, %s of it in current accounts would earn about %s a year.',
             trim(trailing '.' from trim(trailing '0' from to_char(v_rate, 'FM990.000'))), to_char(v_moveable, 'FM999,999,999,990'), to_char(v_year, 'FM999,999,999,990'))
           else 'None of it sits in a current account that can be moved, so there is nothing to sweep.' end);
  else
    v_status := 'none';
    v_sentence := format('No cash is idle. Cash is lowest around %s (%s) and the buffer of %s%s%s leaves nothing spare.',
      to_char(v_low_start, 'FMDD Mon'), to_char(v_low, 'FM999,999,999,990'), to_char(v_buffer, 'FM999,999,999,990'),
      case when v_tax > 0 then ', ' || to_char(v_tax, 'FM999,999,999,990') || ' of tax' else '' end,
      case when v_div > 0 then ' and ' || to_char(v_div, 'FM999,999,999,990') || ' of declared dividends' else '' end);
  end if;

  if v_status = 'idle' then
    if v_debt is not null then
      v_notes := v_notes || to_jsonb(format('You owe %s at %s%%, more than the deposit rate. Paying it down earns more than a deposit.',
        v_debt->>'name', v_debt->>'rate'));
    end if;
    if v_rate_src = 'default' then
      v_notes := v_notes || to_jsonb(format('No deposit rate is saved, so %s%% a year is assumed. Type the rate your bank offers to get a real figure.',
        trim(trailing '.' from trim(trailing '0' from to_char(c_default_rate, 'FM990.000')))));
    elsif v_rate_src = 'market' then
      v_notes := v_notes || to_jsonb('The rate is today''s US 3-month Treasury yield, used as a stand-in. Type the rate your bank offers to get a real figure.'::text);
    end if;
    v_notes := v_notes || to_jsonb('The forecast covers 13 weeks. Check later bills before locking money in a longer fixed term. Interest is before tax.'::text);
  end if;
  if v_buffer = 0 and v_status <> 'no_forecast' then
    v_notes := v_notes || to_jsonb('No fixed costs are booked in the last 3 closed months and no minimum cash is set, so there is no buffer.'::text);
  end if;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'status', v_status, 'sentence', v_sentence,
    'idle', v_idle, 'before_rounding', round(v_raw, 2), 'moveable', round(v_moveable, 2),
    'opening_cash', round(v_open, 2),
    'lowest', jsonb_build_object('amount', v_low, 'week', v_low_week, 'start', v_low_start, 'reasons', v_reasons),
    'buffer', jsonb_build_object('amount', v_buffer, 'basis', v_basis, 'fixed_monthly', round(v_fixed, 2), 'months', v_buf_months,
                                 'months_source', v_buf_src, 'min_cash', v_min),
    'tax_owed', round(v_tax, 2), 'dividends_payable', round(v_div, 2),
    'rate', jsonb_build_object('percent', v_rate, 'source', v_rate_src, 'default', c_default_rate),
    'interest', jsonb_build_object('yearly', v_year, 'monthly', v_month),
    'accounts', v_accts, 'debt_alternative', v_debt, 'notes', v_notes);
end $$;

-- What the card calls. p_market_rate: today's US 3-month Treasury yield in percent from the Treasury page, if known.
-- p_sofr: today's SOFR in percent, to price floating-rate loans, if known.
create or replace function analytics.idle_cash_sweep(p_tenant uuid, p_market_rate numeric default null, p_sofr numeric default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_market_rate is not null and (p_market_rate < 0 or p_market_rate > 50) then raise exception 'The market rate looks wrong'; end if;
  if p_sofr is not null and (p_sofr < -5 or p_sofr > 50) then raise exception 'SOFR looks wrong'; end if;
  return analytics.ic_build(p_tenant, current_date, accounting.cash_forecast_13w_detail(p_tenant, current_date), p_market_rate, p_sofr);
end $$;

-- The owner types the deposit rate the bank offers and how many months of fixed costs to keep. Null puts back the default.
create or replace function analytics.idle_cash_set(p_tenant uuid, p_rate numeric default null, p_buffer_months numeric default null)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  if analytics.ceo_role(p_tenant) not in ('owner', 'admin') then
    raise exception 'Only the owner or an admin can change the deposit rate' using errcode = '42501';
  end if;
  if p_rate is not null and (p_rate < 0 or p_rate > 50) then raise exception 'Enter a deposit rate between 0 and 50 percent'; end if;
  if p_buffer_months is not null and (p_buffer_months < 0 or p_buffer_months > 12) then raise exception 'Enter a buffer of 0 to 12 months'; end if;
  insert into treasury.settings (tenant_id, idle_deposit_rate, idle_buffer_months)
    values (p_tenant, round(p_rate, 3), round(p_buffer_months, 1))
  on conflict (tenant_id) do update
    set idle_deposit_rate = excluded.idle_deposit_rate, idle_buffer_months = excluded.idle_buffer_months, updated_at = now();
end $$;

-- Weekly: tell each owner when 1,000 or more could be moved to a deposit (the same floor the idle_cash Brain agent uses), once a week.
-- The forecast needs a company member, so each company runs as its first owner.
create or replace function analytics.idle_cash_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  c_floor constant numeric := 1000;
  t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
  v_old_claims text := current_setting('request.jwt.claims', true);
  v_old_sub text := current_setting('request.jwt.claim.sub', true);
begin
  for t in
    select m.tenant_id, (array_agg(m.user_id order by m.user_id))[1] as run_as
      from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.accounts a where a.tenant_id = m.tenant_id and a.is_cash)
       and exists (select 1 from accounting.journal_entries e where e.tenant_id = m.tenant_id and e.entry_date >= current_date - 40)
     group by m.tenant_id
  loop
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', t.run_as, 'role', 'authenticated')::text, true);
      perform set_config('request.jwt.claim.sub', t.run_as::text, true);
      g := analytics.ic_build(t.tenant_id, current_date, accounting.cash_forecast_13w_detail(t.tenant_id, current_date));
      if g->>'status' = 'idle' and (g->>'moveable')::numeric >= c_floor then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               to_char((g->>'moveable')::numeric, 'FM999,999,999,990') || ' ' || (g->>'currency') || ' of cash could earn about '
                 || to_char((g->'interest'->>'yearly')::numeric, 'FM999,999,999,990') || ' a year',
               g->>'sentence', '/dashboard/finance/treasury#idle-cash', 'idlecash:week:' || v_key, 'insights'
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

revoke all on function analytics.ic_class(text), analytics.ic_fixed_monthly(uuid, date), analytics.ic_liability(uuid, date, text, text),
  analytics.ic_accounts(uuid, date, numeric), analytics.ic_build(uuid, date, jsonb, numeric, numeric),
  analytics.idle_cash_notify_all() from public, anon, authenticated;
revoke all on function analytics.idle_cash_sweep(uuid, numeric, numeric), analytics.idle_cash_set(uuid, numeric, numeric) from public, anon;
grant execute on function analytics.idle_cash_sweep(uuid, numeric, numeric), analytics.idle_cash_set(uuid, numeric, numeric) to authenticated;

-- Mondays at 08:42 UTC
select cron.schedule('idle-cash-weekly', '42 8 * * 1', 'select analytics.idle_cash_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'idle-cash-weekly');
