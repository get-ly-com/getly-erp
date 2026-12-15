-- 5530 Exit-ready company file: what a buyer, bank or investor would ask for, kept ready all year.
-- Builds on the lender pack (accounting.lender_pack_build: last-12-month figures, ratios, tax), book quality
-- (analytics.ceo_book_quality) and Safe Box (core.safe_box). Adds:
--   1. a readiness score from eight checks, each with a fix link;
--   2. a valuation range with its reasoning: last-12-month EBITDA x a small-firm rule-of-thumb multiple
--      (2.0 / 3.5 / 5.0), adjusted for growth, customer concentration and book quality, plus cash minus debt.
--      Revenue x 0.3 / 0.6 / 1.0 when EBITDA is zero or negative. Clearly a rough guide, not a valuation.
-- Read-only, owner/admin/accountant (analytics.ceo_role). Rules only, no AI.

create or replace function analytics.exit_ready(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  lp jsonb; bq jsonb; sb jsonb; t jsonb; cur text;
  v_lock date; v_month_end date := (date_trunc('month', current_date) - interval '1 day')::date;
  v_top numeric; v_top_name text; v_rev12 numeric; v_growth numeric; v_dso numeric;
  v_contracts int; v_expiring int; v_checks jsonb := '[]'::jsonb; v_adj numeric := 0; v_why jsonb := '[]'::jsonb;
  v_ebitda numeric; v_rev numeric; v_cash numeric; v_debt numeric; lo numeric; mid numeric; hi numeric; v_basis text;
  v_score int;
begin
  lp := accounting.lender_pack_build(p_tenant, null, 24)::jsonb;
  t := lp->'ttm';
  cur := accounting.base_currency(p_tenant);
  begin bq := analytics.ceo_book_quality(p_tenant)::jsonb; exception when others then bq := null; end;
  begin sb := core.safe_box(p_tenant)::jsonb; exception when others then sb := null; end;

  select s.lock_date into v_lock from accounting.settings s where s.tenant_id = p_tenant;
  select (r->>'value')::numeric into v_growth from jsonb_array_elements(lp->'ratios') r where r->>'key' = 'revenue_growth';
  select (r->>'value')::numeric into v_dso from jsonb_array_elements(lp->'ratios') r where r->>'key' = 'dso';

  -- biggest customer's share of the last 12 months' sales
  with s as (
    select coalesce(c.name, i.customer_name, 'Unnamed') nm, sum(coalesce(i.base_amount, i.amount * coalesce(nullif(i.exchange_rate, 0), 1))) amt
      from accounting.invoices i left join accounting.customers c on c.id = i.customer_id
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and coalesce(i.invoice_date, i.created_at::date) > current_date - 365
     group by 1)
  select (select sum(amt) from s), nm, amt into v_rev12, v_top_name, v_top from s order by amt desc limit 1;

  select count(*) filter (where status = 'active'),
         count(*) filter (where status = 'active' and end_date between current_date and current_date + 90 and not coalesce(auto_renew, false))
    into v_contracts, v_expiring
    from revenue.contracts where tenant_id = p_tenant;

  v_checks := jsonb_build_array(
    jsonb_build_object('key', 'books_locked', 'title', 'Books closed and locked up to last month',
      'status', case when v_lock >= v_month_end then 'pass' when v_lock >= v_month_end - 62 then 'warn' else 'fail' end,
      'finding', case when v_lock is null then 'The books have never been locked, so past months can still change.'
                      else 'Locked up to ' || to_char(v_lock, 'FMDD Mon YYYY') || '.' end,
      'link', '/dashboard/accounting/close'),
    jsonb_build_object('key', 'book_quality', 'title', 'Book quality check',
      'status', case when bq is null then 'warn' when (bq->>'fails')::int > 0 then 'fail' when (bq->>'score')::int >= 85 then 'pass' else 'warn' end,
      'finding', case when bq is null then 'Could not run the book quality check.'
                      else 'Score ' || (bq->>'score') || ' (' || (bq->>'grade') || '), ' || (bq->>'fails') || ' failing and ' || (bq->>'warns') || ' to look at.' end,
      'link', '/dashboard/analytics/ceo'),
    jsonb_build_object('key', 'profit', 'title', 'Profitable over the last 12 months',
      'status', case when coalesce((t->>'ebitda')::numeric, 0) > 0 then 'pass' else 'fail' end,
      'finding', 'EBITDA ' || to_char(coalesce((t->>'ebitda')::numeric, 0), 'FM999G999G999G990') || ' ' || cur || ' on sales of '
                 || to_char(coalesce((t->>'revenue')::numeric, 0), 'FM999G999G999G990') || ' ' || cur || '.',
      'link', '/dashboard/accounting/lender-pack'),
    jsonb_build_object('key', 'concentration', 'title', 'No single customer dominates',
      'status', case when coalesce(v_rev12, 0) = 0 then 'warn' when v_top / v_rev12 > 0.3 then 'fail' when v_top / v_rev12 > 0.15 then 'warn' else 'pass' end,
      'finding', case when coalesce(v_rev12, 0) = 0 then 'No sales in the last 12 months.'
                      else coalesce(v_top_name, 'The biggest customer') || ' is ' || round(100 * v_top / v_rev12) || '% of sales. Buyers discount the price above about 15 to 30%.' end,
      'link', '/dashboard/analytics/pricing#price-fit'),
    jsonb_build_object('key', 'collections', 'title', 'Customers pay in reasonable time',
      'status', case when v_dso is null then 'warn' when v_dso <= 60 then 'pass' when v_dso <= 90 then 'warn' else 'fail' end,
      'finding', case when v_dso is null then 'Not enough sales to judge.' else 'Customers take about ' || round(v_dso) || ' days to pay.' end,
      'link', '/dashboard/accounting/invoices'),
    jsonb_build_object('key', 'tax', 'title', 'Tax returns on file',
      'status', case when jsonb_array_length(coalesce(lp->'tax'->'returns', '[]')) > 0 then 'pass' else 'warn' end,
      'finding', jsonb_array_length(coalesce(lp->'tax'->'returns', '[]')) || ' tax returns recorded in the last 24 months.',
      'link', '/dashboard/accounting/tax-deadlines'),
    jsonb_build_object('key', 'contracts', 'title', 'Key contracts on file',
      'status', case when v_contracts = 0 then 'warn' when v_expiring > 0 then 'warn' else 'pass' end,
      'finding', v_contracts || ' active contracts on file' || case when v_expiring > 0 then ', ' || v_expiring || ' ending in the next 90 days.' else '.' end,
      'link', '/dashboard/docs/contracts'),
    jsonb_build_object('key', 'safe_box', 'title', 'No open high-risk security findings',
      'status', case when sb is null then 'warn' when coalesce((sb->>'open_high')::int, 0) > 0 then 'fail' else 'pass' end,
      'finding', case when sb is null then 'Could not run Safe Box.' else coalesce(sb->>'open_high', '0') || ' high-risk findings open in Safe Box.' end,
      'link', '/dashboard/setup/safe-box'));

  select round(100.0 * sum(case c->>'status' when 'pass' then 1 when 'warn' then 0.5 else 0 end) / count(*))
    into v_score from jsonb_array_elements(v_checks) c;

  -- valuation range
  v_ebitda := coalesce((t->>'ebitda')::numeric, 0);
  v_rev := coalesce((t->>'revenue')::numeric, 0);
  v_debt := coalesce((lp->'debt'->>'total')::numeric, 0);
  select coalesce(sum(accounting.account_balance_at(p_tenant, a.code, current_date)), 0) into v_cash
    from accounting.accounts a where a.tenant_id = p_tenant and a.is_cash;

  if v_growth >= 10 then v_adj := v_adj + 0.5; v_why := v_why || to_jsonb('Sales grew ' || round(v_growth) || '% a year: +0.5x');
  elsif v_growth < 0 then v_adj := v_adj - 0.5; v_why := v_why || to_jsonb('Sales fell ' || round(-v_growth) || '%: -0.5x'); end if;
  if coalesce(v_rev12, 0) > 0 and v_top / v_rev12 > 0.3 then
    v_adj := v_adj - 0.75; v_why := v_why || to_jsonb('One customer is ' || round(100 * v_top / v_rev12) || '% of sales: -0.75x');
  end if;
  if bq is not null and ((bq->>'fails')::int > 0 or (bq->>'score')::int < 70) then
    v_adj := v_adj - 0.5; v_why := v_why || to_jsonb('Books need work before a buyer would trust them: -0.5x'::text);
  end if;

  if v_ebitda > 0 then
    v_basis := 'ebitda';
    lo := v_ebitda * greatest(2.0 + v_adj, 0.5); mid := v_ebitda * greatest(3.5 + v_adj, 1); hi := v_ebitda * greatest(5.0 + v_adj, 1.5);
  else
    v_basis := 'revenue';
    lo := v_rev * 0.3; mid := v_rev * 0.6; hi := v_rev * 1.0;
    v_why := v_why || to_jsonb('No profit yet, so the range uses sales x 0.3 to 1.0 instead of profit'::text);
  end if;

  return jsonb_build_object(
    'role', v_role, 'currency', cur, 'as_of', lp->>'as_of', 'score', v_score, 'checks', v_checks,
    'valuation', jsonb_build_object(
      'basis', v_basis, 'ebitda', round(v_ebitda, 2), 'revenue', round(v_rev, 2), 'adjust', v_adj,
      'multiples', case when v_basis = 'ebitda' then jsonb_build_array(greatest(2.0 + v_adj, 0.5), greatest(3.5 + v_adj, 1), greatest(5.0 + v_adj, 1.5))
                        else jsonb_build_array(0.3, 0.6, 1.0) end,
      'cash', round(v_cash, 2), 'debt', round(v_debt, 2),
      'business_low', round(lo, 0), 'business_mid', round(mid, 0), 'business_high', round(hi, 0),
      'equity_low', round(greatest(lo + v_cash - v_debt, 0), 0), 'equity_mid', round(greatest(mid + v_cash - v_debt, 0), 0),
      'equity_high', round(greatest(hi + v_cash - v_debt, 0), 0),
      'why', v_why));
end $$;

revoke all on function analytics.exit_ready(uuid) from public, anon;
grant execute on function analytics.exit_ready(uuid) to authenticated;
