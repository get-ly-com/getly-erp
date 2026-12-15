-- 6790 Deferred revenue release (innovation 120).
--
-- Finds invoices (or invoice lines) that cover more than one month of service but were booked fully as revenue on the
-- invoice date, and shows how much of that should still be deferred today and the monthly release schedule.
-- READ ONLY SUGGESTION: it never posts a journal and never creates a schedule. Rules only, no AI.
--
-- Reuses what already exists:
--   accounting.revenue_schedules / revenue_lines  the existing "Revenue schedules" engine (create_revenue_schedule moves the
--                                                  sale to 2200 Deferred Revenue and run_revenue_recognition releases it monthly).
--                                                  An invoice that has a schedule that is not cancelled is already handled and is skipped.
--                                                  The release schedule here follows the same convention, so what this shows is exactly
--                                                  what the existing screen would do if the user creates the schedule: first month =
--                                                  the month of the service start, equal monthly amounts (last month takes the rounding),
--                                                  a month is earned once the whole month has passed.
--   revenue.contract_invoices                     invoices tied to a revenue contract (IFRS 15 module) are skipped.
--   billing.subscription_invoices                 the service dates of subscription invoices.
--
-- What counts as "covers more than one month" (the rule, in order):
--   1. Service dates. A subscription invoice (billing.subscription_invoices, kind 'period') whose service period
--      (period_start to period_end, end inclusive) is 2 to 60 months long. The whole invoice is covered.
--   2. Description. An invoice line whose description or item name (inventory.items.name) names a term AND a service:
--        term     "annual", "annually", "yearly", "quarterly" (3), "semi-annual / half-yearly / biannual" (6),
--                 "N month(s)", "N-month", "N year(s)", "N yr" (N months 2 to 60, N years 1 to 5)
--        service  subscription, licence, plan, membership, maintenance, support, retainer, hosting, warranty, renewal,
--                 cover, coverage, insurance, access, SaaS, software, rent, rental, package, prepaid, service agreement
--      Both must be present, so "Annual report preparation" or "3 months of consulting" do not match.
--      Left out on purpose: "per month", "billed monthly", "monthly payment" (the invoice is for one month); "within / after /
--      last / past / every / each N months" (a deadline or a look-back, not a term); "payment plan", "instalment plan",
--      "finance plan", "interest free" (a way of paying, not a service period); "annual leave / report / audit / return /
--      accounts / meeting / review / bonus / tax" (something that happens yearly, not a prepaid service).
--      When a line has no service dates, the service is taken to start on the invoice date.
--   Skipped: draft and void invoices, invoices with any credit note applied (the ledger effect is not clear cut),
--   invoices older than 5 years, and anything already fully earned (nothing left to defer).
-- Amounts are revenue excluding tax, in the company's base currency. For a line, the share of the invoice revenue
-- is the line's quantity x price over the sum of all lines.
--
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- How many months of service a piece of text promises (null when it does not look like a prepaid service term)
create or replace function analytics.drr_term_months(p_text text)
returns int language plpgsql immutable set search_path to '' as $$
declare t text; m text[]; n int;
begin
  if p_text is null or btrim(p_text) = '' then return null; end if;
  t := lower(p_text);
  -- priced or billed by the month: this invoice is one month, not the term
  if t ~ '(billed|paid|payable|invoiced|charged) (monthly|per month|each month|every month)|monthly (billing|payment|instal)|per month|/ ?(mo|month)\M' then
    return null;
  end if;
  -- a way of paying, a deadline or a look-back is not a service term
  t := regexp_replace(t, '(payment|instal+ment|finance|financing|repayment|credit|loan)\s+(plan|term|period)s?|interest[- ]free', ' ', 'g');
  t := regexp_replace(t, '\m(annual|yearly)\s+(leave|report|audit|return|accounts|meeting|review|bonus|salary|income|turnover|interest|tax|statement|appraisal|conference)\M', ' ', 'g');
  t := regexp_replace(t, '\m(within|after|before|last|past|previous|prior|every|each|per|any)\s+(\d+\s*[- ]?\s*)?(months?|years?)\M', ' ', 'g');
  t := regexp_replace(t, '\m\d+\s*[- ]?\s*(months?|years?)\s+(ago|late|overdue|old|notice|credit)', ' ', 'g');
  if t !~ '\m(subscriptions?|licen[sc]es?|plans?|memberships?|maintenance|support|retainers?|hosting|warrant(y|ies)|renewals?|cover|coverage|insurance|access|saas|software|rent|rental|package|prepaid|service agreement)\M' then
    return null;
  end if;

  m := regexp_match(t, '\m(\d{1,2})\s*[- ]?\s*(months?|mos?|mths?)\M');
  if m is not null then
    n := m[1]::int;
  else
    m := regexp_match(t, '\m(\d{1,2})\s*[- ]?\s*(years?|yrs?)\M');
    if m is not null then
      n := m[1]::int * 12;
    elsif t ~ '\m(semi[- ]?annual(ly)?|half[- ]?year(ly)?|bi[- ]?annual(ly)?)\M' then
      n := 6;
    elsif t ~ '\mquarterly\M' then
      n := 3;
    elsif t ~ '\m(annual|annually|yearly|twelve[- ]month)\M' then
      n := 12;
    end if;
  end if;
  if n is null or n < 2 or n > 60 then return null; end if;
  return n;
end $$;

-- Invoices and lines that look booked too early. One row per invoice (whole) or per matching line.
-- Amounts in base currency, excluding tax. No role check: callers are deferred_revenue_release (checks) and the daily job.
create or replace function analytics.drr_candidates(p_tenant uuid, p_today date)
returns table (invoice_id uuid, invoice_number text, customer_name text, invoice_date date, line_no int,
               what text, basis text, service_start date, term_months int, revenue numeric)
language sql stable security definer set search_path to '' as $$
  with inv as (
    select i.id, i.invoice_number, i.customer_name, i.invoice_date, i.line_items,
           i.base_amount - round(i.tax_amount * i.exchange_rate, 2) as rev
      from accounting.invoices i
     where i.tenant_id = p_tenant
       and i.status in ('sent', 'partial', 'paid')
       and i.amount_credited = 0
       and i.invoice_date between p_today - interval '5 years' and p_today
       and i.base_amount - round(i.tax_amount * i.exchange_rate, 2) > 0
       and not exists (select 1 from accounting.revenue_schedules s where s.invoice_id = i.id and s.status <> 'cancelled')
       and not exists (select 1 from revenue.contract_invoices c where c.invoice_id = i.id)
  ),
  svc as (
    select distinct on (inv.id)
           inv.id, si.period_start,
           round((si.period_end + 1 - si.period_start) / 30.4375)::int as months
      from inv
      join billing.subscription_invoices si on si.invoice_id = inv.id and si.tenant_id = p_tenant and si.kind = 'period'
     where round((si.period_end + 1 - si.period_start) / 30.4375) between 2 and 60
     order by inv.id, si.period_end - si.period_start desc
  ),
  lines as (
    select inv.id, (l.ord - 1)::int as line_no,
           coalesce(l.elem->>'description', '') as descr,
           coalesce(it.name, '') as item_name,
           case when l.elem->>'quantity' ~ '^-?\d+(\.\d+)?$' then (l.elem->>'quantity')::numeric else 1 end
             * case when l.elem->>'unit_price' ~ '^-?\d+(\.\d+)?$' then (l.elem->>'unit_price')::numeric else 0 end as net
      from inv
      cross join lateral jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end)
           with ordinality as l(elem, ord)
      left join inventory.items it
        on it.tenant_id = p_tenant and l.elem->>'item_id' ~ '^[0-9a-fA-F-]{36}$' and it.id = (l.elem->>'item_id')::uuid
     where not exists (select 1 from svc where svc.id = inv.id)
  ),
  scored as (
    select ln.*, sum(ln.net) over (partition by ln.id) as total_net,
           analytics.drr_term_months(ln.descr || ' ' || ln.item_name) as term
      from lines ln
  )
  select inv.id, inv.invoice_number, inv.customer_name, inv.invoice_date, 0,
         'Whole invoice'::text, 'service_dates'::text, svc.period_start, svc.months, inv.rev
    from svc join inv on inv.id = svc.id
  union all
  select inv.id, inv.invoice_number, inv.customer_name, inv.invoice_date, s.line_no,
         left(nullif(btrim(s.descr), ''), 80), 'description', inv.invoice_date, s.term,
         round(inv.rev * s.net / s.total_net, 2)
    from scored s join inv on inv.id = s.id
   where s.term is not null and s.net > 0 and s.total_net > 0
$$;

-- Each candidate with what is earned and what is still deferred as of p_today.
-- Same month convention as accounting.run_revenue_recognition: first month = month of the service start, equal parts,
-- the last month takes the rounding, a month counts once its last day has passed.
create or replace function analytics.drr_rows(p_tenant uuid, p_today date)
returns table (invoice_id uuid, invoice_number text, customer_name text, invoice_date date, line_no int,
               what text, basis text, service_start date, term_months int, revenue numeric,
               first_month date, last_month date, months_earned int, monthly numeric, earned numeric, deferred numeric)
language sql stable security definer set search_path to '' as $$
  select c.*, x.first_month, (x.first_month + make_interval(months => c.term_months - 1))::date, x.e, x.monthly,
         case when x.e >= c.term_months then c.revenue else x.monthly * x.e end,
         c.revenue - case when x.e >= c.term_months then c.revenue else x.monthly * x.e end
    from analytics.drr_candidates(p_tenant, p_today) c,
    lateral (
      select date_trunc('month', c.service_start)::date as first_month,
             round(c.revenue / c.term_months, 2) as monthly,
             least(c.term_months, greatest(0,
               (extract(year from p_today + 1)::int * 12 + extract(month from p_today + 1)::int)
             - (extract(year from c.service_start)::int * 12 + extract(month from c.service_start)::int)))::int as e
    ) x
   where c.revenue - case when x.e >= c.term_months then c.revenue else x.monthly * x.e end > 0
$$;

-- The whole answer for one company. No role check: callers are deferred_revenue_release (checks) and the daily job.
create or replace function analytics.drr_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_n int; v_inv int; v_booked numeric; v_earned numeric; v_def numeric;
  v_items jsonb; v_sched jsonb; v_later numeric; v_next numeric; v_next_month date; v_sentence text;
begin
  with r as materialized (select * from analytics.drr_rows(p_tenant, p_today)),
  tot as (select count(*) n, count(distinct invoice_id) inv, coalesce(sum(revenue), 0) booked,
                 coalesce(sum(earned), 0) earned, coalesce(sum(deferred), 0) def from r),
  top as (select * from r order by deferred desc, invoice_number, line_no limit 10),
  -- every month still to come, per candidate (first_month + k), the last month takes the rounding
  parts as (
    select (r.first_month + make_interval(months => g.k))::date as mon,
           case when g.k = r.term_months - 1 then r.revenue - r.monthly * (r.term_months - 1) else r.monthly end as amt
      from r cross join lateral generate_series(r.months_earned, r.term_months - 1) g(k)
  ),
  horizon as (select (date_trunc('month', p_today) + interval '12 months')::date as h)
  select tot.n, tot.inv, tot.booked, tot.earned, tot.def,
         coalesce((select jsonb_agg(jsonb_build_object(
           'invoice_id', t.invoice_id, 'invoice_number', t.invoice_number, 'customer', t.customer_name,
           'invoice_date', t.invoice_date, 'what', t.what, 'basis', t.basis, 'service_start', t.service_start,
           'months', t.term_months, 'revenue', t.revenue, 'earned', t.earned, 'deferred', t.deferred,
           'monthly', t.monthly, 'months_earned', t.months_earned,
           'releases_from', (t.first_month + make_interval(months => t.months_earned))::date, 'ends', t.last_month)
           order by t.deferred desc, t.invoice_number, t.line_no) from top t), '[]'::jsonb),
         coalesce((select jsonb_agg(jsonb_build_object('month', m.mon, 'amount', m.amt) order by m.mon)
                     from (select mon, round(sum(amt), 2) amt from parts, horizon where mon < horizon.h group by mon) m), '[]'::jsonb),
         coalesce((select sum(amt) from parts, horizon where mon >= horizon.h), 0)
    into v_n, v_inv, v_booked, v_earned, v_def, v_items, v_sched, v_later
    from tot;

  if v_n = 0 then
    return jsonb_build_object('currency', v_cur, 'today', p_today, 'count', 0, 'invoices', 0, 'deferred', 0,
      'booked', 0, 'earned', 0, 'items', '[]'::jsonb, 'more', 0, 'schedule', '[]'::jsonb, 'later', 0,
      'sentence', 'No invoice looks like it covers more than a month of service and was booked all at once.',
      'link', '/dashboard/accounting/revenue');
  end if;

  v_next_month := (select (x->>'month')::date from jsonb_array_elements(v_sched) x order by (x->>'month')::date limit 1);
  v_next := (select (x->>'amount')::numeric from jsonb_array_elements(v_sched) x order by (x->>'month')::date limit 1);

  v_sentence := format('%s %s covering more than a month of service %s booked fully as revenue on the invoice date. About %s of that should still be deferred today%s.',
    v_inv, case when v_inv = 1 then 'invoice' else 'invoices' end, case when v_inv = 1 then 'was' else 'were' end,
    to_char(v_def, 'FM999,999,999,990') || ' ' || v_cur,
    case when v_next_month is not null then format(', released from %s at about %s %s for the month',
      to_char(v_next_month, 'FMMon YYYY'), to_char(v_next, 'FM999,999,999,990'), v_cur) else '' end);

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'count', v_n, 'invoices', v_inv,
    'booked', round(v_booked, 2), 'earned', round(v_earned, 2), 'deferred', round(v_def, 2),
    'items', v_items, 'more', greatest(v_n - 10, 0),
    'schedule', v_sched, 'later', round(v_later, 2),
    'sentence', v_sentence, 'link', '/dashboard/accounting/revenue');
end $$;

-- What the card calls
create or replace function analytics.deferred_revenue_release(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.drr_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month when something looks booked too early. Never posts anything.
create or replace function analytics.drr_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.invoices i
                    where i.tenant_id = m.tenant_id and i.status in ('sent', 'partial', 'paid')
                      and i.invoice_date >= current_date - interval '5 years')
  loop
    begin
      g := analytics.drr_build(t.tenant_id, current_date);
      if (g->>'deferred')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               (g->>'invoices') || case when (g->>'invoices')::int = 1 then ' invoice may be' else ' invoices may be' end || ' booked too early',
               g->>'sentence', '/dashboard/accounting/close#deferred-revenue', 'drr:' || v_key, 'insights'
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

revoke all on function analytics.drr_term_months(text), analytics.drr_candidates(uuid, date),
  analytics.drr_rows(uuid, date), analytics.drr_build(uuid, date), analytics.drr_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.deferred_revenue_release(uuid) from public, anon;
grant execute on function analytics.deferred_revenue_release(uuid) to authenticated;

select cron.schedule('drr-6790-deferred-revenue-release', '27 12 * * *', 'select analytics.drr_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'drr-6790-deferred-revenue-release');
