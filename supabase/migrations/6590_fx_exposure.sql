-- 6590 FX exposure (innovation #100).
--
-- Per foreign currency: what customers still owe you (open invoices), what you still owe suppliers (open bills) and what sits in
-- foreign-currency bank accounts, all in that currency. Net = receivables - payables + bank. A net long position loses when the
-- currency falls; a net short position loses when it rises. The card shows the gain or loss in the base currency if each rate moves
-- 5% (down and up), plus the worst case if every currency moves against you.
--
-- Reused, nothing duplicated:
--   accounting.open_items_at          open invoices and bills in their own currency (same source as the FX revaluation preview)
--   accounting.exchange_rates         latest rate on or before today, per currency (no new rate table)
--   accounting.cash_account_currency  which bank accounts hold a foreign currency (1678)
--   accounting.cash_foreign_balances  latest foreign balance entered per bank account (1678)
-- Not reused: planning.fx_exposure_check (1678) is the agent that proposes a review task above a spend limit; it has no shock test
-- and hides currencies below the limit. This is a read-only card and a monthly heads-up, it books nothing.
-- Currencies with open documents or bank balances but no exchange rate are listed separately, never guessed.
-- Rules only, no AI. Owners, admins and accountants (analytics.ceo_role). Functions are prefixed fxe_ except the RPC fx_exposure.

-- Foreign positions per currency at a date, in the foreign currency, with the latest rate. No role check (internal).
create or replace function analytics.fxe_positions(p_tenant uuid, p_as_of date)
returns table (currency text, receivables numeric, payables numeric, bank numeric, rate numeric, rate_date date)
language sql stable security definer set search_path to '' as $$
  with home as (select accounting.base_currency(p_tenant) h),
  docs as (
    select upper(o.currency) cur, k.kind, o.foreign_open
      from (values ('receivable'), ('payable')) k(kind)
      cross join lateral accounting.open_items_at(p_tenant, k.kind, p_as_of) o, home
     where o.currency is not null and upper(o.currency) <> home.h and o.foreign_open > 0
  ), bank as (
    select upper(c.currency) cur, cb.foreign_balance fb
      from accounting.accounts a
      join accounting.cash_account_currency c on c.account_id = a.id and c.tenant_id = p_tenant
      join lateral (select x.foreign_balance from accounting.cash_foreign_balances x
                     where x.tenant_id = p_tenant and x.account_id = a.id and x.as_of <= p_as_of
                     order by x.as_of desc limit 1) cb on true, home
     where a.tenant_id = p_tenant and a.is_cash and upper(c.currency) <> home.h
  ), cur as (select cur from docs union select cur from bank)
  select cur.cur,
    coalesce((select sum(d.foreign_open) from docs d where d.cur = cur.cur and d.kind = 'receivable'), 0),
    coalesce((select sum(d.foreign_open) from docs d where d.cur = cur.cur and d.kind = 'payable'), 0),
    coalesce((select sum(b.fb) from bank b where b.cur = cur.cur), 0),
    r.rate, r.rate_date
  from cur
  left join lateral (select x.rate, x.rate_date from accounting.exchange_rates x
                      where x.tenant_id = p_tenant and upper(x.currency) = cur.cur and x.rate_date <= p_as_of
                      order by x.rate_date desc limit 1) r on true
$$;

-- The whole answer for one company. No role check: callers are fx_exposure (checks) and the monthly job.
create or replace function analytics.fxe_build(p_tenant uuid, p_as_of date default current_date, p_shock_pct numeric default 5)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_home text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_k numeric := p_shock_pct / 100;
  v_rows jsonb; v_norate jsonb; v_worst numeric; v_scale numeric; v_big jsonb; v_sentence text; v_material boolean;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
      'currency', x.currency, 'receivables', round(x.receivables, 2), 'payables', round(x.payables, 2), 'bank', round(x.bank, 2),
      'net', round(x.net, 2), 'direction', case when x.net > 0 then 'long' when x.net < 0 then 'short' else 'flat' end,
      'rate', x.rate, 'rate_date', x.rate_date, 'rate_age_days', p_as_of - x.rate_date,
      'net_home', x.net_home, 'if_down', round(-v_k * x.net_home, 2), 'if_up', round(v_k * x.net_home, 2),
      'worst', round(-v_k * abs(x.net_home), 2)) order by abs(x.net_home) desc), '[]'::jsonb),
    coalesce(sum(-v_k * abs(x.net_home)), 0)
  into v_rows, v_worst
  from (select p.*, p.receivables - p.payables + p.bank net,
               round((p.receivables - p.payables + p.bank) * p.rate, 2) net_home
          from analytics.fxe_positions(p_tenant, p_as_of) p where p.rate is not null) x
  where x.net <> 0;

  select coalesce(jsonb_agg(jsonb_build_object('currency', p.currency, 'receivables', round(p.receivables, 2),
           'payables', round(p.payables, 2), 'bank', round(p.bank, 2)) order by p.currency), '[]'::jsonb) into v_norate
    from analytics.fxe_positions(p_tenant, p_as_of) p
   where p.rate is null and (p.receivables - p.payables + p.bank) <> 0;

  -- scale for "worth a heads-up": all open invoices and bills, every currency, in the base currency
  select coalesce(sum(o.base_open), 0) into v_scale
    from (values ('receivable'), ('payable')) k(kind)
    cross join lateral accounting.open_items_at(p_tenant, k.kind, p_as_of) o
   where o.base_open > 0;

  v_material := v_worst < 0 and (v_scale <= 0 or -v_worst >= 0.02 * v_scale) and -v_worst >= 1;
  v_big := v_rows->0;

  v_sentence := case
    when jsonb_array_length(v_rows) = 0 and jsonb_array_length(v_norate) = 0 then 'No open foreign-currency invoices, bills or bank balances, so nothing is exposed to exchange rates.'
    when jsonb_array_length(v_rows) = 0 then 'Foreign-currency balances exist but have no exchange rate yet, so the exposure cannot be worked out. Add rates first.'
    else format('If every foreign currency moved %s%% against you, you would lose about %s %s. Biggest position: %s, net %s %s %s (%s %s).',
           p_shock_pct::float8::text, to_char(-v_worst, 'FM999,999,999,990'), v_home,
           v_big->>'currency', v_big->>'direction', to_char(abs((v_big->>'net')::numeric), 'FM999,999,999,990'), v_big->>'currency',
           to_char((v_big->>'net_home')::numeric, 'FM999,999,999,990'), v_home) end;

  return jsonb_build_object(
    'home_currency', v_home, 'as_of', p_as_of, 'shock_pct', p_shock_pct,
    'currencies', v_rows, 'no_rate', v_norate,
    'worst_case', round(v_worst, 2), 'material', v_material,
    'open_trade_home', round(v_scale, 2),
    'stale_rates', (select count(*) from jsonb_array_elements(v_rows) r where (r->>'rate_age_days')::int > 7),
    'sentence', v_sentence);
end $$;

-- What the card calls. The shock is a parameter so a manager can try 10%.
create or replace function analytics.fx_exposure(p_tenant uuid, p_shock_pct numeric default 5)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_shock_pct is null or p_shock_pct <= 0 or p_shock_pct > 50 then
    raise exception 'The rate move must be between 0 and 50 percent' using errcode = '22023';
  end if;
  return analytics.fxe_build(p_tenant, current_date, p_shock_pct);
end $$;

-- Monthly: tell the owners once a month when a 5% move would cost a meaningful share of what is open. Never repeats within the month.
create or replace function analytics.fxe_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.invoices i where i.tenant_id = m.tenant_id and i.currency is not null
                      and upper(i.currency) <> coalesce(accounting.base_currency(m.tenant_id), 'USD') and i.status in ('sent', 'partial'))
         or exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id and b.currency is not null
                      and upper(b.currency) <> coalesce(accounting.base_currency(m.tenant_id), 'USD') and b.status in ('open', 'partial'))
         or exists (select 1 from accounting.cash_account_currency c where c.tenant_id = m.tenant_id))
  loop
    begin
      g := analytics.fxe_build(t.tenant_id, current_date, 5);
      if (g->>'material')::boolean then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               'Currency exposure: a 5% move could cost ' || to_char(-(g->>'worst_case')::numeric, 'FM999,999,999,990') || ' ' || (g->>'home_currency'),
               g->>'sentence', '/dashboard/accounting/currencies#fx-exposure', 'fxe:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.fxe_positions(uuid, date), analytics.fxe_build(uuid, date, numeric),
  analytics.fxe_notify_all() from public, anon, authenticated;
revoke all on function analytics.fx_exposure(uuid, numeric) from public, anon;
grant execute on function analytics.fx_exposure(uuid, numeric) to authenticated;

select cron.schedule('fx-exposure-daily', '27 11 * * *', 'select analytics.fxe_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'fx-exposure-daily');
