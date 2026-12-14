-- 5950 VAT Reclaim Finder.
--
-- VAT proof (5340) shows whether the VAT boxes agree with the ledger. It cannot show input VAT that never got into the
-- boxes, or that the tax office may refuse. This finds it, bill by bill, in companies that charge VAT:
--   untaxed     a bill line is coded to a normally taxable account (stock, supplies, services, equipment...) with no tax code.
--               Missed VAT = line net x the company's usual rate. "likely" when the same bill, or the supplier's other bills in
--               the last 12 months, carry VAT; otherwise "check" (the supplier may not charge VAT).
--   no_number   the bill carries VAT but the supplier has no tax number on file. Tax offices usually refuse input VAT without
--               it: the VAT on the bill is the claim at risk.
--   mismatch    the VAT on the bill is not what its lines give at their own tax rates (more than rounding apart).
--               Less than the lines say = VAT missed; more = a claim the tax office may reverse (at risk).
--   receipt     an expense with a receipt attached. Expenses are booked gross to the expense account and never touch the VAT
--               account (checked: no expense entry posts to 2100), so the VAT inside is estimated at the usual rate
--               (gross x rate / (100 + rate)). An estimate, listed separately as such.
-- Built on the same data as the VAT return (accounting.vat_return_lines, 067) and VAT proof (5340): bills posted to the ledger,
-- tax rates, einvoice categories. Value is in the company's base currency. Rules only, no AI. Read only, no new tables.
-- A company counts as VAT registered when it has an active tax rate above 0 and has booked VAT on an invoice or bill in
-- the last 12 months. Owners, admins and accountants only (analytics.ceo_role).

-- Accounts that normally carry no VAT (pay, finance, tax, insurance, depreciation, gifts, fines...). Lines coded here are not flagged.
create or replace function analytics.vr_not_taxable(p_name text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_name ~* '(salar|wage|payroll|staff cost|employee|end of service|bonus|pension|social security|insurance|interest|bank (charge|fee)|loan|mortgage|finance cost|depreciat|amorti[sz]|impairment|bad debt|provision|income tax|corporate tax|vat|tax payable|taxes|zakat|donation|charit|fine|penalt|dividend|drawings|exchange (gain|loss)|gain or loss|write-?off|deposit|prepaid|petty cash|rent\M.*(residential|staff accommodation)|accommodation allowance|stamp duty|licen[sc]e fee|government fee|visa)', false)
$$;

-- Asset accounts that are normally bought with VAT (equipment, stock...)
create or replace function analytics.vr_taxable_asset(p_name text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_name ~* '(stock|inventory|equipment|furniture|vehicle|computer|software|machinery|fixtures|fittings|fixed asset|leasehold|tools)', false)
$$;

-- The rate the company usually pays on purchases: most used on bills in the last 12 months, else its only active rate above 0
create or replace function analytics.vr_rate(p_tenant uuid, p_today date default current_date)
returns numeric language plpgsql stable security definer set search_path to '' as $$
declare v numeric;
begin
  select q.rate into v from (
    select t.rate, count(*) n
      from accounting.bills b
      cross join lateral jsonb_array_elements(b.line_items) l
      join accounting.tax_rates t on t.id = nullif(l->>'tax_rate_id', '')::uuid and t.tenant_id = p_tenant and t.rate > 0 and t.rate <= 50
     where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date >= p_today - 365
       and jsonb_typeof(b.line_items) = 'array'
     group by t.rate order by n desc, t.rate desc limit 1) q;
  if v is null then
    select case when count(*) = 1 then max(r.rate) end into v
      from accounting.tax_rates r where r.tenant_id = p_tenant and r.is_active and r.rate > 0 and r.rate <= 50;
  end if;
  return v;
end $$;

create or replace function analytics.vr_registered(p_tenant uuid, p_today date default current_date)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (select 1 from accounting.tax_rates r where r.tenant_id = p_tenant and r.is_active and r.rate > 0)
     and exists (select 1 from accounting.journal_lines jl
                   join accounting.journal_entries e on e.id = jl.entry_id
                   join accounting.accounts a on a.id = jl.account_id
                  where jl.tenant_id = p_tenant and a.tenant_id = p_tenant and a.code = '2100'
                    and e.tenant_id = p_tenant and e.source_type in ('invoice', 'bill')
                    and e.entry_date >= p_today - 365 and (jl.credit <> 0 or jl.debit <> 0))
$$;

-- Every finding in a date range, one row per bill and rule (money in base currency)
create or replace function analytics.vr_scan(p_tenant uuid, p_from date, p_to date, p_rate numeric)
returns table (kind text, doc_type text, doc_id uuid, doc_number text, doc_date date, party text, gross numeric,
               missed numeric, at_risk numeric, confidence text, detail text, link text)
language plpgsql stable security definer set search_path to '' as $$
begin
  -- 1. lines coded to a taxable account with no tax code
  if p_rate is not null then
    return query
    select 'untaxed'::text, 'bill'::text, b.id, coalesce(nullif(b.vendor_ref, ''), b.bill_number), b.bill_date, v.name,
           round(b.amount * b.exchange_rate, 2),
           round(sum(round(coalesce((l->>'amount')::numeric, 0), 2)) * p_rate / 100 * b.exchange_rate, 2),
           0::numeric,
           case when b.tax_amount > 0 or exists (
                  select 1 from accounting.bills h where h.tenant_id = p_tenant and h.vendor_id = b.vendor_id and h.id <> b.id
                    and h.tax_amount > 0 and h.status in ('open', 'partial', 'paid') and h.bill_date >= b.bill_date - 365 and h.bill_date <= b.bill_date)
                then 'likely' else 'check' end,
           count(*) || ' line' || case when count(*) = 1 then '' else 's' end || ' coded to ' ||
             (array_agg(a.name order by coalesce((l->>'amount')::numeric, 0) desc))[1] || ' with no tax code',
           '/dashboard/accounting/bills?open=' || b.id
      from accounting.bills b
      join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = p_tenant
      cross join lateral jsonb_array_elements(b.line_items) l
      join accounting.accounts a on a.id = nullif(l->>'account_id', '')::uuid and a.tenant_id = p_tenant
     where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date between p_from and p_to
       and jsonb_typeof(b.line_items) = 'array'
       and nullif(l->>'tax_rate_id', '') is null
       and coalesce((l->>'amount')::numeric, 0) > 0
       and ((a.type = 'expense' and not analytics.vr_not_taxable(a.name)) or (a.type = 'asset' and analytics.vr_taxable_asset(a.name)))
     group by b.id, b.bill_number, b.vendor_ref, b.bill_date, v.name, b.amount, b.exchange_rate, b.tax_amount, b.vendor_id;
  end if;

  -- 2. VAT on the bill but the supplier has no tax number on file
  return query
  select 'no_number'::text, 'bill'::text, b.id, coalesce(nullif(b.vendor_ref, ''), b.bill_number), b.bill_date, v.name,
         round(b.amount * b.exchange_rate, 2), 0::numeric, round(b.tax_amount * b.exchange_rate, 2), 'likely'::text,
         'VAT claimed but ' || v.name || ' has no tax number on file',
         '/dashboard/accounting/bills?open=' || b.id
    from accounting.bills b
    join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = p_tenant
   where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date between p_from and p_to
     and b.tax_amount > 0 and nullif(btrim(coalesce(v.tax_number, '')), '') is null;

  -- 3. VAT on the bill is not rate x net of its lines
  return query
  with c as (
    select b.id, b.bill_number, b.vendor_ref, b.bill_date, b.vendor_id, b.amount, b.tax_amount, b.exchange_rate,
           sum(round(round(coalesce((l->>'amount')::numeric, 0), 2) * coalesce(t.rate, 0) / 100, 2)) expected,
           count(*) n
      from accounting.bills b
      cross join lateral jsonb_array_elements(b.line_items) l
      left join accounting.tax_rates t on t.id = nullif(l->>'tax_rate_id', '')::uuid and t.tenant_id = p_tenant
     where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date between p_from and p_to
       and jsonb_typeof(b.line_items) = 'array'
     group by b.id)
  select 'mismatch'::text, 'bill'::text, c.id, coalesce(nullif(c.vendor_ref, ''), c.bill_number), c.bill_date, v.name,
         round(c.amount * c.exchange_rate, 2),
         case when c.tax_amount < c.expected then round((c.expected - c.tax_amount) * c.exchange_rate, 2) else 0 end,
         case when c.tax_amount > c.expected and nullif(btrim(coalesce(v.tax_number, '')), '') is not null
              then round((c.tax_amount - c.expected) * c.exchange_rate, 2) else 0 end,
         'likely'::text,
         'VAT on the bill is ' || to_char(c.tax_amount, 'FM999,999,999,990.00') || ' but its lines give ' || to_char(c.expected, 'FM999,999,999,990.00'),
         '/dashboard/accounting/bills?open=' || c.id
    from c
    join accounting.vendors v on v.id = c.vendor_id and v.tenant_id = p_tenant
   where abs(c.tax_amount - c.expected) > greatest(0.02, 0.01 * c.n)
     -- a bill that is already a "no tax number" finding carries its whole VAT there; do not count the excess twice
     and not (c.tax_amount > c.expected and nullif(btrim(coalesce(v.tax_number, '')), '') is null);

  -- 4. expenses with a receipt: booked gross, the VAT inside never claimed (estimate)
  if p_rate is not null then
    return query
    select 'receipt'::text, 'expense'::text, x.id, left(coalesce(nullif(x.description, ''), nullif(x.category, ''), 'Expense'), 60),
           x.expense_date, null::text, round(x.amount, 2),
           round(x.amount * p_rate / (100 + p_rate), 2), 0::numeric, 'estimate'::text,
           'Receipt on file, booked with no VAT',
           '/dashboard/accounting/bill-inbox'
      from accounting.expenses x
      left join accounting.accounts a on a.id = x.account_id and a.tenant_id = p_tenant
     where x.tenant_id = p_tenant and x.expense_date between p_from and p_to and x.amount > 0
       and exists (select 1 from accounting.bill_captures c where c.tenant_id = p_tenant and c.expense_id = x.id and c.status <> 'rejected')
       and (x.account_id is null or (a.type = 'expense'))
       and not analytics.vr_not_taxable(coalesce(a.name, x.category, x.description, ''))
       and not analytics.vr_not_taxable(coalesce(x.category, ''));
  end if;
end $$;

-- The whole answer for one company. No role check: callers are vat_reclaim (checks) and the daily job.
create or replace function analytics.vr_build(p_tenant uuid, p_months int default 3, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_months int := least(greatest(coalesce(p_months, 3), 1), 12);
  v_from date := (date_trunc('month', p_today) - make_interval(months => v_months - 1))::date;
  v_rate numeric; v_cur text;
  v_likely numeric; v_check numeric; v_est numeric; v_risk numeric; v_n int;
  v_kinds jsonb; v_items jsonb; v_rows jsonb; v_months_rows jsonb; v_sentence text;
begin
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  if not analytics.vr_registered(p_tenant, p_today) then
    return jsonb_build_object('registered', false, 'currency', v_cur);
  end if;
  v_rate := analytics.vr_rate(p_tenant, p_today);

  -- scan once, then read the rows back as a table
  select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) into v_rows from analytics.vr_scan(p_tenant, v_from, p_today, v_rate) s;

  select coalesce(sum(missed) filter (where confidence = 'likely'), 0), coalesce(sum(missed) filter (where confidence = 'check'), 0),
         coalesce(sum(missed) filter (where confidence = 'estimate'), 0), coalesce(sum(at_risk), 0), count(*)::int
    into v_likely, v_check, v_est, v_risk, v_n from jsonb_to_recordset(v_rows) as r(kind text, doc_type text, doc_id uuid, doc_number text, doc_date date, party text, gross numeric, missed numeric, at_risk numeric, confidence text, detail text, link text);

  select coalesce(jsonb_agg(jsonb_build_object('kind', k.kind, 'count', k.n, 'missed', k.missed, 'at_risk', k.at_risk) order by k.missed + k.at_risk desc), '[]'::jsonb)
    into v_kinds
    from (select kind, count(*) n, round(sum(missed), 2) missed, round(sum(at_risk), 2) at_risk
            from jsonb_to_recordset(v_rows) as r(kind text, doc_type text, doc_id uuid, doc_number text, doc_date date, party text, gross numeric, missed numeric, at_risk numeric, confidence text, detail text, link text) group by kind) k;

  select coalesce(jsonb_agg(jsonb_build_object('kind', i.kind, 'doc_type', i.doc_type, 'id', i.doc_id, 'number', i.doc_number,
           'date', i.doc_date, 'party', i.party, 'gross', i.gross, 'missed', i.missed, 'at_risk', i.at_risk,
           'confidence', i.confidence, 'detail', i.detail, 'link', i.link) order by i.missed + i.at_risk desc, i.doc_date desc), '[]'::jsonb)
    into v_items
    from (select * from jsonb_to_recordset(v_rows) as r(kind text, doc_type text, doc_id uuid, doc_number text, doc_date date, party text, gross numeric, missed numeric, at_risk numeric, confidence text, detail text, link text) order by missed + at_risk desc, doc_date desc limit 10) i;

  select coalesce(jsonb_agg(jsonb_build_object('month', m.d::date, 'missed', coalesce(s.missed, 0), 'at_risk', coalesce(s.at_risk, 0), 'count', coalesce(s.n, 0)) order by m.d), '[]'::jsonb)
    into v_months_rows
    from generate_series(v_from, date_trunc('month', p_today)::date, interval '1 month') m(d)
    left join (select date_trunc('month', doc_date)::date mo, round(sum(missed), 2) missed, round(sum(at_risk), 2) at_risk, count(*) n
                 from jsonb_to_recordset(v_rows) as r(kind text, doc_type text, doc_id uuid, doc_number text, doc_date date, party text, gross numeric, missed numeric, at_risk numeric, confidence text, detail text, link text) group by 1) s on s.mo = m.d::date;

  v_sentence := case
    when v_n = 0 then 'No bills or receipts in this period look like missed or shaky input VAT.'
    else format('%s to look at: about %s of input VAT that looks missed%s%s.', v_n,
           to_char(round(v_likely + v_check + v_est), 'FM999,999,999,990'),
           case when v_est > 0 then ' (' || to_char(round(v_est), 'FM999,999,999,990') || ' of it estimated from receipts)' else '' end,
           case when v_risk > 0 then ' and ' || to_char(round(v_risk), 'FM999,999,999,990') || ' of claimed VAT that may be refused' else '' end) end;

  return jsonb_build_object(
    'registered', true, 'currency', v_cur, 'rate', v_rate, 'from', v_from, 'to', p_today, 'months', v_months,
    'findings', v_n, 'missed_likely', round(v_likely, 2), 'missed_check', round(v_check, 2), 'missed_estimate', round(v_est, 2),
    'at_risk', round(v_risk, 2), 'total_at_stake', round(v_likely + v_check + v_est + v_risk, 2),
    'by_kind', v_kinds, 'by_month', v_months_rows, 'items', v_items, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.vat_reclaim(p_tenant uuid, p_months int default 3)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.vr_build(p_tenant, p_months, current_date);
end $$;

-- Daily: tell the owners once a month when the likely missed VAT plus VAT at risk is worth a look
create or replace function analytics.vat_reclaim_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM'); v_sum numeric;
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from accounting.bills b where b.tenant_id = m2.tenant_id and b.bill_date >= current_date - 100)
  loop
    begin
      g := analytics.vr_build(t.tenant_id, 3, current_date);
      if (g->>'registered')::boolean is true then
        v_sum := (g->>'missed_likely')::numeric + (g->>'at_risk')::numeric;
        if v_sum >= 50 then
          insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
          select t.tenant_id, o.user_id, 'Input VAT you may be missing', g->>'sentence',
                 '/dashboard/accounting/tax-returns#vat-reclaim', 'vatreclaim:' || v_key, 'insights'
            from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
          on conflict do nothing;
          n := n + 1;
        end if;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.vr_not_taxable(text), analytics.vr_taxable_asset(text), analytics.vr_rate(uuid, date),
  analytics.vr_registered(uuid, date), analytics.vr_scan(uuid, date, date, numeric), analytics.vr_build(uuid, int, date),
  analytics.vat_reclaim_notify_all() from public, anon, authenticated;
revoke all on function analytics.vat_reclaim(uuid, int) from public, anon;
grant execute on function analytics.vat_reclaim(uuid, int) to authenticated;

select cron.schedule('vat-reclaim-daily', '10 8 * * *', 'select analytics.vat_reclaim_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'vat-reclaim-daily');
