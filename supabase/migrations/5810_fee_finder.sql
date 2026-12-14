-- 5810 Fee finder.
--
-- What the company pays just to move money: bank charges, card and gateway fees, and exchange-rate differences, by provider
-- and month, as a share of the money that moved, and where the company's own numbers show a cheaper route.
-- Rules only, no AI, read only: no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.
--
-- Where each number comes from (nothing is invented, all of it already exists):
--   bank      accounting.bank_lines (imported or fed statement lines, ignored lines left out). A negative line whose description
--             reads like a bank charge (analytics.ff_class: "bank charges", "monthly account fee", "SWIFT charges", "wire fee"...)
--             is a fee. Provider = the bank account it sits on. Money moved = the other lines on that account, in and out.
--   gateway   commerce.payout_lines (gateway statements imported by the payout page, 1516): fee against gross. Provider = the
--             gateway that took the card payment for the order (commerce.card_payments, the 100 gateways of 1552-1553), payment
--             type = how the order was paid (commerce.orders.payment_method). Fees booked straight to a card or gateway fee
--             account in the ledger are added as their own provider (money moved unknown, so no % for them). Entries posted by
--             the payout page (commerce.payout_postings) are skipped so nothing counts twice.
--   fx        realised exchange gain or loss accounts in the ledger (unrealised and revaluation accounts are left out, they are
--             not paid) plus bank lines that read like an exchange fee or margin. Money moved = foreign-currency payments
--             (accounting.payments with a rate other than 1, voided and write-offs left out), in base currency.
-- Fees booked in the ledger with no known money moved count in the totals but not in any %. A ledger line that sits in the same entry as a bank fee line is counted once, as the bank line.
--
-- Cheaper route: within one payment type (gateways) or among bank accounts, a provider that takes at least 0.25 points more
-- of every payment than the cheapest provider (0.05 points and twice as much for banks), each with 10+ lines in the window,
-- gets a suggestion with what the same volume would have cost at the cheaper rate. Exchange differences of 1% or more of
-- foreign payments get a note (no saving is guessed). The window is the current month and the 5 before it.

-- Is this statement line a fee? 'bank', 'fx' or null
create or replace function analytics.ff_class(p_desc text)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_desc ~* '(\m(fx|forex)\M|foreign (exchange|currency)|currency (conversion|exchange)|(exchange|conversion) rate)'
     and p_desc ~* '\m(fees?|charges?|margin|commission|mark-?up|spread)\M' then 'fx'
    when p_desc ~* '\m(bank|account|wire|swift|transfer|card|merchant|atm|overdraft|monthly|annual|maintenance|transaction|cheque|check|payment|cash handling|statement|sms|international|telegraphic|remittance|rtgs|chaps|sepa|ach)\s+((service|processing|handling|maintenance|transaction)\s+)?(fees?|charges?)\M' then 'bank'
    when p_desc ~* '\m(bank|wire|swift|transfer)\s+commission\M' then 'bank'
    when p_desc ~* '\mvat on (bank\s+)?(fees?|charges?)\M' then 'bank'
    when p_desc ~* '\m(bank chgs?|chgs?)\M' then 'bank'
    else null end
$$;

-- One row per month, kind, provider and payment type: what was paid (cost, positive) and the money that moved
create or replace function analytics.ff_rows(p_tenant uuid, p_from date, p_to date)
returns table (m date, kind text, provider text, ptype text, fee numeric, moved numeric, n int)
language sql stable security definer set search_path to '' as $$
  with bl as (
    select date_trunc('month', b.line_date)::date mo, a.name prov, b.amount, analytics.ff_class(b.description) cls
      from accounting.bank_lines b
      join accounting.accounts a on a.id = b.account_id and a.tenant_id = b.tenant_id
     where b.tenant_id = p_tenant and b.line_date between p_from and p_to and b.status <> 'ignored'),
  fee_entries as (
    select jl.entry_id from accounting.bank_lines b
      join accounting.journal_lines jl on jl.id = b.journal_line_id and jl.tenant_id = p_tenant
     where b.tenant_id = p_tenant and b.line_date between p_from - 45 and p_to + 45
       and b.amount < 0 and analytics.ff_class(b.description) is not null),
  bank as (
    select mo m, 'bank'::text kind, prov provider, 'bank_transfers'::text ptype,
           coalesce(sum(-amount) filter (where cls = 'bank' and amount < 0), 0) fee,
           coalesce(sum(abs(amount)) filter (where cls is null), 0) moved,
           count(*)::int n
      from bl group by mo, prov),
  fxb as (select mo, sum(-amount) fee, count(*)::int n from bl where cls = 'fx' and amount < 0 group by mo),
  fxl as (
    select date_trunc('month', e.entry_date)::date mo, sum(jl.debit - jl.credit) fee, count(*)::int n
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant
       and e.entry_date between p_from and p_to and e.source_type not in ('closing', 'fx_revaluation', 'cta')
       and a.type in ('expense', 'revenue')
       and a.name ~* '(exchange (gain|loss)|exchange differences?|foreign exchange|\mfx\M (gain|loss))'
       and a.name !~* '(unrealis|unrealiz|revaluation|translation)'
       and not exists (select 1 from fee_entries f where f.entry_id = e.id)
     group by 1),
  fxm as (
    select date_trunc('month', p.payment_date)::date mo, sum(p.base_amount) mv
      from accounting.payments p
     where p.tenant_id = p_tenant and p.payment_date between p_from and p_to
       and p.voided_at is null and p.exchange_rate <> 1 and not p.is_write_off
     group by 1),
  fx as (
    select coalesce(l.mo, b.mo, v.mo) m, 'fx'::text kind, 'Exchange differences and FX fees'::text provider,
           'foreign_payments'::text ptype, coalesce(l.fee, 0) + coalesce(b.fee, 0) fee, coalesce(v.mv, 0) moved,
           coalesce(l.n, 0) + coalesce(b.n, 0) n
      from fxl l full join fxb b on b.mo = l.mo full join fxm v on v.mo = coalesce(l.mo, b.mo)),
  gw as (
    select date_trunc('month', pl.paid_on)::date m, 'gateway'::text kind,
           coalesce(cp.provider, 'Payment gateway') provider, coalesce(o.payment_method, 'card_online') ptype,
           sum(pl.fee) fee, sum(pl.gross) moved, count(*)::int n
      from commerce.payout_lines pl
      left join commerce.orders o on o.id = pl.order_id and o.tenant_id = pl.tenant_id
      left join lateral (select c.provider from commerce.card_payments c
                          where c.order_id = pl.order_id and c.tenant_id = pl.tenant_id and c.status = 'approved'
                          order by c.created_at desc limit 1) cp on true
     where pl.tenant_id = p_tenant and pl.paid_on between p_from and p_to and pl.gross > 0
     group by 1, 3, 4),
  gl as (
    select date_trunc('month', e.entry_date)::date m, 'gateway'::text kind, a.name provider, 'ledger'::text ptype,
           sum(jl.debit - jl.credit) fee, null::numeric moved, count(*)::int n
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant
       and e.entry_date between p_from and p_to and e.source_type <> 'closing' and a.type = 'expense'
       and a.name ~* '(card processing|payment gateway|gateway fee|merchant (fee|service)|payment processing|processing fees|paypal|stripe)'
       and not exists (select 1 from fee_entries f where f.entry_id = e.id)
       and not exists (select 1 from commerce.payout_postings pp
                        where pp.tenant_id = p_tenant and (pp.entry_id = e.id or pp.entry_id = e.reversal_of))
     group by 1, 3, 4)
  select m, kind, provider, ptype, fee, moved, n from bank
  union all select m, kind, provider, ptype, fee, moved, n from fx where fee <> 0 or moved > 0
  union all select m, kind, provider, ptype, fee, moved, n from gw
  union all select m, kind, provider, ptype, fee, moved, n from gl where fee <> 0
$$;

-- The whole answer for one company. No role check: callers are fee_finder (checks) and the daily job.
create or replace function analytics.ff_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_min_lines constant int := 10;
  c_gap_pp constant numeric := 0.25;
  c_bank_gap_pp constant numeric := 0.05;
  c_fx_alert_pct constant numeric := 1.0;
  v_from date := (date_trunc('month', p_today) - interval '5 months')::date;
  v_days int := greatest(p_today - (date_trunc('month', p_today) - interval '5 months')::date + 1, 1);
  v_cur text; v_rows jsonb; v_prov jsonb; v_kinds jsonb; v_months jsonb; v_sug jsonb;
  v_total numeric; v_save numeric; v_sentence text; v_fx jsonb; v_top jsonb;
begin
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) into v_rows from analytics.ff_rows(p_tenant, v_from, p_today) r;

  select coalesce(jsonb_agg(to_jsonb(q) order by q.fee desc), '[]'::jsonb) into v_prov from (
    select x.kind, x.provider, x.ptype, round(sum(x.fee), 2) fee, round(sum(x.moved), 2) moved, sum(x.n)::int n,
           case when sum(x.moved) > 0 then round(100 * sum(x.fee) / sum(x.moved), 2) end pct
      from jsonb_to_recordset(v_rows) as x(m date, kind text, provider text, ptype text, fee numeric, moved numeric, n int)
     group by x.kind, x.provider, x.ptype
    having sum(x.fee) <> 0 or sum(x.moved) > 0) q;

  select coalesce(jsonb_object_agg(k.kind, jsonb_build_object('fee', k.fee, 'moved', k.moved, 'pct', k.pct, 'lines', k.n)), '{}'::jsonb)
    into v_kinds from (
    select x.kind, round(sum(x.fee), 2) fee, round(sum(x.moved), 2) moved, sum(x.n)::int n,
           case when sum(x.moved) > 0 then round(100 * sum(x.fee) filter (where x.pct is not null) / sum(x.moved), 2) end pct
      from jsonb_to_recordset(v_prov) as x(kind text, provider text, ptype text, fee numeric, moved numeric, n int, pct numeric)
     group by x.kind) k;

  select coalesce(jsonb_agg(to_jsonb(q) order by q.month), '[]'::jsonb) into v_months from (
    select g.d::date as month,
           round(coalesce(sum(r.fee) filter (where r.kind = 'bank'), 0), 2) as bank,
           round(coalesce(sum(r.fee) filter (where r.kind = 'gateway'), 0), 2) as gateway,
           round(coalesce(sum(r.fee) filter (where r.kind = 'fx'), 0), 2) as fx,
           round(coalesce(sum(r.fee), 0), 2) as total
      from generate_series(v_from::timestamp, date_trunc('month', p_today), interval '1 month') g(d)
      left join jsonb_to_recordset(v_rows) as r(m date, kind text, provider text, ptype text, fee numeric, moved numeric, n int)
        on r.m = g.d::date
     group by g.d) q;

  -- cheaper routes: same kind and payment type, same window, enough lines on both sides
  select coalesce(jsonb_agg(s.j order by s.save_p desc), '[]'::jsonb) into v_sug from (
    with p as (select * from jsonb_to_recordset(v_prov) as x(kind text, provider text, ptype text, fee numeric, moved numeric, n int, pct numeric)),
    ok as (select * from p where kind in ('gateway', 'bank') and pct is not null and n >= c_min_lines and moved > 0),
    best as (select distinct on (kind, ptype) kind, ptype, provider bprov, pct bpct from ok order by kind, ptype, pct, moved desc)
    select o.kind, o.ptype, round((o.pct - b.bpct) / 100 * o.moved, 2) save_p,
           jsonb_build_object(
             'kind', o.kind, 'payment_type', o.ptype, 'from_provider', o.provider, 'to_provider', b.bprov,
             'from_pct', o.pct, 'to_pct', b.bpct, 'moved', o.moved,
             'saving_window', round((o.pct - b.bpct) / 100 * o.moved, 2),
             'saving_year', round((o.pct - b.bpct) / 100 * o.moved * 365 / v_days, 2),
             'text', case when o.kind = 'gateway'
               then format('%s through %s cost %s%% of the money moved. Through %s the same payments cost %s%%. At that rate the same volume would have cost about %s less (about %s a year).',
                    initcap(replace(o.ptype, '_', ' ')), o.provider, o.pct, b.bprov, b.bpct,
                    to_char((o.pct - b.bpct) / 100 * o.moved, 'FM999,999,999,990'),
                    to_char((o.pct - b.bpct) / 100 * o.moved * 365 / v_days, 'FM999,999,999,990'))
               else format('%s charges %s%% of what moves through it. %s charges %s%%. Paying and receiving through %s would have cost about %s less (about %s a year).',
                    o.provider, o.pct, b.bprov, b.bpct, b.bprov,
                    to_char((o.pct - b.bpct) / 100 * o.moved, 'FM999,999,999,990'),
                    to_char((o.pct - b.bpct) / 100 * o.moved * 365 / v_days, 'FM999,999,999,990')) end) j
      from ok o join best b on b.kind = o.kind and b.ptype = o.ptype and b.bprov <> o.provider
     where o.pct - b.bpct >= case when o.kind = 'bank' then c_bank_gap_pp else c_gap_pp end
       and (o.kind = 'gateway' or o.pct >= 2 * b.bpct)) s;

  v_fx := v_kinds->'fx';
  if v_fx is not null and (v_fx->>'moved')::numeric > 0 and (v_fx->>'pct')::numeric >= c_fx_alert_pct then
    v_sug := v_sug || jsonb_build_array(jsonb_build_object(
      'kind', 'fx', 'payment_type', 'foreign_payments', 'from_provider', 'Exchange differences and FX fees', 'to_provider', null,
      'from_pct', (v_fx->>'pct')::numeric, 'to_pct', null, 'moved', (v_fx->>'moved')::numeric, 'saving_window', null, 'saving_year', null,
      'text', format('Foreign-currency payments lost %s%% of their value to exchange differences and FX fees (%s on %s). Ask your bank for a better rate on these, or hold a balance in the currency you pay and get paid in.',
        v_fx->>'pct', to_char((v_fx->>'fee')::numeric, 'FM999,999,999,990'), to_char((v_fx->>'moved')::numeric, 'FM999,999,999,990'))));
  end if;

  select coalesce(sum((x->>'fee')::numeric), 0) into v_total from jsonb_each(v_kinds) e(k, x);
  select coalesce(sum((s->>'saving_year')::numeric), 0) into v_save from jsonb_array_elements(v_sug) s where s->>'saving_year' is not null;
  select p into v_top from jsonb_array_elements(v_prov) p where p->>'pct' is not null and (p->>'n')::int >= c_min_lines
    order by (p->>'pct')::numeric desc limit 1;

  v_sentence := case
    when v_total <= 0 and jsonb_array_length(v_prov) = 0 then 'No bank charges, gateway fees or exchange costs found in the last 6 months.'
    else format('Fees on moving money came to %s over the last 6 months (gateways %s, banks %s, exchange %s).',
           to_char(v_total, 'FM999,999,999,990'),
           to_char(coalesce((v_kinds->'gateway'->>'fee')::numeric, 0), 'FM999,999,999,990'),
           to_char(coalesce((v_kinds->'bank'->>'fee')::numeric, 0), 'FM999,999,999,990'),
           to_char(coalesce((v_kinds->'fx'->>'fee')::numeric, 0), 'FM999,999,999,990'))
      || case when v_top is not null then format(' Dearest route: %s at %s%% of money moved.', v_top->>'provider', v_top->>'pct') else '' end
      || case when v_save > 0 then format(' Cheaper routes in your own numbers could save about %s a year.', to_char(v_save, 'FM999,999,999,990')) else '' end
  end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'from', v_from, 'has_data', jsonb_array_length(v_prov) > 0,
    'total_fees', round(v_total, 2), 'months', v_months, 'kinds', v_kinds,
    'providers', (select coalesce(jsonb_agg(p), '[]'::jsonb) from (select p from jsonb_array_elements(v_prov) p limit 12) t),
    'suggestions', (select coalesce(jsonb_agg(s), '[]'::jsonb) from (select s from jsonb_array_elements(v_sug) s limit 5) t),
    'saving_year', round(v_save, 2), 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.fee_finder(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ff_build(p_tenant, current_date);
end $$;

-- Daily: once a month, tell the owners when their own numbers show a cheaper route
create or replace function analytics.fee_finder_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and (exists (select 1 from commerce.payout_lines pl where pl.tenant_id = m2.tenant_id and pl.paid_on >= current_date - 190)
         or exists (select 1 from accounting.bank_lines b where b.tenant_id = m2.tenant_id and b.line_date >= current_date - 190))
  loop
    begin
      g := analytics.ff_build(t.tenant_id, current_date);
      if (g->>'saving_year')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'A cheaper way to move your money', g->>'sentence',
               '/dashboard/accounting/banking#fee-finder', 'fee-finder:' || v_key, 'insights'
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

revoke all on function analytics.ff_class(text), analytics.ff_rows(uuid, date, date), analytics.ff_build(uuid, date),
  analytics.fee_finder_notify_all() from public, anon, authenticated;
revoke all on function analytics.fee_finder(uuid) from public, anon;
grant execute on function analytics.fee_finder(uuid) to authenticated;

select cron.schedule('fee-finder-daily', '32 7 * * *', 'select analytics.fee_finder_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'fee-finder-daily');
