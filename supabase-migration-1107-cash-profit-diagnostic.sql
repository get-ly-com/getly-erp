-- 1107: Cash and Profit Diagnostic. One report, worked out from the company's own books by fixed rules (no AI, no
-- outside data): how much cash is stuck in late customers, early supplier payments and slow stock, how much profit
-- leaks through credit notes and write-offs, how risky the customer mix is, and a 100-day plan to get it back.
-- Every finding carries a money figure in the base currency and the rule that produced it.
--
-- API: analytics.cash_diagnostic(p_tenant) -> jsonb (owner, admin, accountant; same gate as the CEO view)
-- intelligence.cash_diagnostic_core(p_tenant, p_today) does the work and is not callable by users.

create or replace function intelligence.cash_diagnostic_core(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  y0 date := p_today - 365;
  sales numeric; ar numeric; terms numeric; dso numeric; paid_days numeric;
  b_cur numeric; b30 numeric; b60 numeric; b90 numeric; b90p numeric;
  purchases numeric; ap numeric; bill_terms numeric; dpo numeric; early numeric;
  stock numeric; slow numeric; dio numeric;
  credits numeric; writeoffs numeric;
  top_share numeric; top_name text; top5 numeric;
  late_cash numeric := 0; ap_cash numeric := 0; stock_cash numeric := 0; leak numeric := 0; bad_risk numeric := 0;
  findings jsonb := '[]'::jsonb; late_list jsonb; slow_list jsonb; plan jsonb := '[]'::jsonb;
begin
  -- Customers: sales in the last 12 months, what is still owed, agreed terms
  with inv as (
    select i.*, coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1)) b,
           coalesce(i.invoice_date, i.created_at::date) d
    from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')),
  o as (select inv.*, case when amount > 0 then b * greatest(amount - coalesce(amount_paid, 0) - coalesce(amount_credited, 0), 0) / amount else 0 end open_b from inv)
  select coalesce(sum(b) filter (where d > y0), 0),
         coalesce(sum(open_b), 0),
         avg(greatest(due_date - d, 0)) filter (where due_date is not null and d > y0),
         sum((paid_at::date - d) * b) filter (where status = 'paid' and paid_at is not null and d > y0) / nullif(sum(b) filter (where status = 'paid' and paid_at is not null and d > y0), 0),
         coalesce(sum(open_b) filter (where coalesce(due_date, d) >= p_today), 0),
         coalesce(sum(open_b) filter (where p_today - coalesce(due_date, d) between 1 and 30), 0),
         coalesce(sum(open_b) filter (where p_today - coalesce(due_date, d) between 31 and 60), 0),
         coalesce(sum(open_b) filter (where p_today - coalesce(due_date, d) between 61 and 90), 0),
         coalesce(sum(open_b) filter (where p_today - coalesce(due_date, d) > 90), 0)
    into sales, ar, terms, paid_days, b_cur, b30, b60, b90, b90p
  from o;
  terms := round(coalesce(terms, 30));
  dso := case when sales > 0 then round(ar / sales * 365) end;

  select coalesce(jsonb_agg(x order by (x->>'overdue')::numeric desc), '[]'::jsonb) into late_list from (
    select jsonb_build_object('customer', coalesce(customer_name, 'Unnamed customer'), 'overdue', round(sum(open_b), 2),
             'invoices', count(*), 'oldest_days', max(p_today - coalesce(due_date, d))) x
    from (select i.customer_name, i.due_date, coalesce(i.invoice_date, i.created_at::date) d,
                 case when i.amount > 0 then coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))
                   * greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0) / i.amount else 0 end open_b
          from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent', 'partial')) q
    where open_b > 0 and coalesce(due_date, d) < p_today
    group by coalesce(customer_name, 'Unnamed customer') order by sum(open_b) desc limit 5) z;

  -- Customer mix: share of the biggest customer and of the top five
  with c as (select coalesce(customer_name, 'Unnamed customer') n, sum(coalesce(nullif(base_amount, 0), amount * coalesce(nullif(exchange_rate, 0), 1))) s
             from accounting.invoices where tenant_id = p_tenant and status in ('sent', 'partial', 'paid') and coalesce(invoice_date, created_at::date) > y0 group by 1)
  select (select n from c order by s desc limit 1), (select max(s) from c) / nullif(sales, 0) * 100,
         (select sum(s) from (select s from c order by s desc limit 5) t) / nullif(sales, 0) * 100
    into top_name, top_share, top5;

  -- Suppliers: purchases, what is owed, agreed terms, and bills paid before they were due
  with bl as (select b.*, coalesce(nullif(b.base_amount, 0), b.amount * coalesce(nullif(b.exchange_rate, 0), 1)) bb from accounting.bills b
              where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid'))
  select coalesce(sum(bb) filter (where bill_date > y0), 0),
         coalesce(sum(case when amount > 0 then bb * greatest(amount - coalesce(amount_paid, 0), 0) / amount else 0 end), 0),
         avg(greatest(due_date - bill_date, 0)) filter (where due_date is not null and bill_date > y0)
    into purchases, ap, bill_terms from bl;
  bill_terms := round(coalesce(bill_terms, 30));
  dpo := case when purchases > 0 then round(ap / purchases * 365) end;
  select coalesce(sum(p.base_amount * greatest(b.due_date - p.payment_date, 0)), 0) / 365 into early
  from accounting.payments p join accounting.bills b on b.id = p.bill_id
  where p.tenant_id = p_tenant and p.voided_at is null and p.payment_date > y0 and b.due_date is not null and p.payment_date < b.due_date;

  -- Stock: value on hand, and stock not sold in 180 days
  select coalesce(sum(greatest(coalesce(stock_value, quantity * coalesce(avg_cost, 0)), 0)), 0) into stock from inventory.items where tenant_id = p_tenant;
  with sold as (select distinct (x->>'item_id')::uuid item_id
                from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
                where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) > p_today - 180
                  and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'),
       s as (select it.name, greatest(coalesce(it.stock_value, it.quantity * coalesce(it.avg_cost, 0)), 0) v
             from inventory.items it where it.tenant_id = p_tenant and it.quantity > 0 and it.id not in (select item_id from sold))
  select coalesce(sum(v), 0), coalesce((select jsonb_agg(jsonb_build_object('item', name, 'value', round(v, 2)) order by v desc)
                                         from (select * from s where v > 0 order by v desc limit 5) t), '[]'::jsonb)
    into slow, slow_list from s;
  dio := case when purchases > 0 then round(stock / purchases * 365) end;

  -- Profit leaks: credit notes and written-off balances in the last 12 months
  select coalesce(sum(coalesce(nullif(base_amount, 0), amount)), 0) into credits from accounting.credit_notes
   where tenant_id = p_tenant and voided_at is null and credit_date > y0;
  select coalesce(sum(coalesce(base_amount, amount)), 0) into writeoffs from accounting.payments
   where tenant_id = p_tenant and voided_at is null and is_write_off and payment_date > y0;

  -- Findings, each with its money figure and the rule behind it
  if b30 + b60 + b90 + b90p > 0 then
    late_cash := round(b30 + b60 + b90 + b90p, 2);
    findings := findings || jsonb_build_object('key', 'late_customers', 'area', 'Cash', 'title', 'Customers pay later than agreed',
      'money', late_cash, 'kind', 'cash',
      'detail', format('%s is past its due date (%s within 30 days, %s at 31 to 90 days, %s over 90). Your usual terms are %s days. Collecting it brings this cash in now.', round(late_cash, 2), round(b30, 2), round(b60 + b90, 2), round(b90p, 2), terms),
      'list', late_list,
      'actions', jsonb_build_array('Call the customers below this week, biggest first', 'Turn on reminders before and after the due date', 'Add a Pay now link to every invoice', 'Ask for a deposit or shorter terms from repeat late payers'));
  end if;
  if b90p > 0 then
    bad_risk := round(b90p * 0.5, 2);
    findings := findings || jsonb_build_object('key', 'very_late', 'area', 'Cash', 'title', 'Money more than 90 days late',
      'money', round(b90p, 2), 'kind', 'risk',
      'detail', format('%s is over 90 days past due. Debts this old are often never paid: plan on losing about half (%s) unless you act now.', round(b90p, 2), bad_risk),
      'actions', jsonb_build_array('Send a final notice with a payment plan offer', 'Stop new work on credit for these customers', 'Decide by day 30 which ones go to collection or get written off'));
  end if;
  ap_cash := round(early, 2);
  if ap_cash > 0 then
    findings := findings || jsonb_build_object('key', 'early_bills', 'area', 'Cash', 'title', 'Suppliers are paid earlier than needed',
      'money', ap_cash, 'kind', 'cash',
      'detail', format('In the last 12 months some bills were paid before their due date. Paying each on its due date would have kept about %s more cash in the business all year round. Supplier terms average %s days.', ap_cash, bill_terms),
      'actions', jsonb_build_array('Schedule bill payments for the due date', 'Ask your biggest suppliers for 45 or 60 day terms', 'Take early-payment discounts only when they beat your cost of money'));
  end if;
  if slow > 0 then
    stock_cash := round(slow * 0.5, 2);
    findings := findings || jsonb_build_object('key', 'slow_stock', 'area', 'Cash', 'title', 'Stock that has not sold in 6 months',
      'money', round(slow, 2), 'kind', 'cash',
      'detail', format('%s of stock has had no sale in 180 days. Clearing it at half its cost would turn about %s back into cash and free the space.', round(slow, 2), stock_cash),
      'list', slow_list,
      'actions', jsonb_build_array('Mark down or bundle the items below', 'Stop reordering them', 'Lower reorder levels on slow lines'));
  end if;
  leak := round(credits + writeoffs, 2);
  if leak > 0 then
    findings := findings || jsonb_build_object('key', 'profit_leak', 'area', 'Profit', 'title', 'Profit lost to credit notes and write-offs',
      'money', leak, 'kind', 'profit',
      'detail', format('In 12 months you gave back %s in credit notes and wrote off %s (%s%% of sales). Each one is profit that was earned and lost.', round(credits, 2), round(writeoffs, 2), round(leak / nullif(sales, 0) * 100, 1)),
      'actions', jsonb_build_array('Give each credit note a reason and review the top reasons monthly', 'Fix the cause behind the most common reason (Root cause analysis)', 'Require approval for credit notes above a set amount'));
  end if;
  if top_share >= 25 then
    findings := findings || jsonb_build_object('key', 'concentration', 'area', 'Risk', 'title', 'Too much depends on one customer',
      'money', round(top_share / 100 * sales, 2), 'kind', 'risk',
      'detail', format('%s brings %s%% of your sales (top five: %s%%). Losing them would cut sales by that much.', top_name, round(top_share), round(top5)),
      'actions', jsonb_build_array('Agree a longer contract with this customer', 'Set a target for new customers each month', 'Keep their terms and credit limit under watch'));
  end if;

  -- 100-day plan: the first two actions of each finding, biggest money first
  select coalesce(jsonb_agg(jsonb_build_object('step', a.v, 'finding', f->>'title', 'by_day', case when a.n = 1 then 30 else 60 end) order by (f->>'money')::numeric desc, a.n), '[]'::jsonb)
    into plan
  from jsonb_array_elements(findings) f, jsonb_array_elements_text(f->'actions') with ordinality a(v, n) where a.n <= 2;

  return jsonb_build_object(
    'base', base, 'as_of', p_today,
    'headline', jsonb_build_object('cash', round(late_cash + ap_cash + stock_cash, 2), 'profit', leak, 'at_risk', round(b90p, 2)),
    'metrics', jsonb_build_object('sales_12m', round(sales, 2), 'owed_to_you', round(ar, 2), 'dso', dso, 'terms', terms, 'actual_pay_days', round(paid_days),
      'owed_by_you', round(ap, 2), 'dpo', dpo, 'supplier_terms', bill_terms, 'purchases_12m', round(purchases, 2),
      'stock', round(stock, 2), 'dio', dio, 'cash_cycle', case when dso is not null then dso + coalesce(dio, 0) - coalesce(dpo, 0) end,
      'top_customer_share', round(top_share, 1), 'top5_share', round(top5, 1)),
    'ageing', jsonb_build_object('current', round(b_cur, 2), 'd1_30', round(b30, 2), 'd31_60', round(b60, 2), 'd61_90', round(b90, 2), 'd90_plus', round(b90p, 2)),
    'findings', findings, 'plan', plan,
    'enough_data', sales > 0);
end $$;
revoke all on function intelligence.cash_diagnostic_core(uuid, date) from public, anon, authenticated;

create or replace function analytics.cash_diagnostic(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return intelligence.cash_diagnostic_core(p_tenant, current_date);
end $$;
revoke all on function analytics.cash_diagnostic(uuid) from public, anon;
grant execute on function analytics.cash_diagnostic(uuid) to authenticated;

notify pgrst, 'reload schema';
