-- 932: Book quality checks (rules, no AI)
--
-- intelligence.book_checks(p_tenant) runs 18 checks on the company's books and returns a score and, per check:
-- status (ok / warn / fail / info), what was found, how many, the money involved, up to 5 examples and where to fix it.
-- The CEO view shows the score and the issues, and warns that the numbers may be off while serious issues remain.
-- analytics.ceo_book_quality(p_tenant) is the API (owner, admin, accountant). The report library gets 'book_quality'.
--
-- Weights: fail = 3, warn = 2, info = 1. Score = weight of passed checks / weight of all checks x 100.

create or replace function intelligence.book_checks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  checks jsonb := '[]'::jsonb; n int; amt numeric; ex jsonb; v numeric; w numeric; base text := accounting.base_currency(p_tenant);
  add_check text;
begin
  -- helper pattern: each block computes n / amt / ex, then appends one object

  -- 1. Invoices sent or paid but never posted to the ledger
  select count(*), coalesce(sum(coalesce(i.base_amount, i.amount)),0),
         coalesce(jsonb_agg(jsonb_build_object('ref', i.invoice_number, 'who', i.customer_name, 'amount', i.amount, 'date', coalesce(i.invoice_date, i.created_at::date))) filter (where true), '[]')
    into n, amt, ex
  from (select * from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent','partial','paid')
          and not exists (select 1 from accounting.journal_entries je where je.tenant_id = p_tenant and je.source_type = 'invoice' and je.source_id = i.id)
        order by coalesce(i.base_amount, i.amount) desc) i;
  checks := checks || jsonb_build_object('key','unposted_invoices','area','Sales','title','Every sent invoice is in the ledger',
    'status', case when n > 0 then 'fail' else 'ok' end, 'count', n, 'impact', round(amt,2),
    'finding', case when n > 0 then n||' sent or paid invoices ('||intelligence.fmt(amt)||' '||base||') have no ledger entry, so sales and profit are understated.' else 'All sent invoices are posted.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/saas/accounting/invoices');

  -- 2. Bills not posted
  select count(*), coalesce(sum(coalesce(b.base_amount, b.amount)),0),
         coalesce(jsonb_agg(jsonb_build_object('ref', coalesce(b.bill_number, b.vendor_ref), 'amount', b.amount, 'date', b.bill_date)) filter (where true), '[]')
    into n, amt, ex
  from (select * from accounting.bills b where b.tenant_id = p_tenant and b.status in ('open','partial','paid')
          and not exists (select 1 from accounting.journal_entries je where je.tenant_id = p_tenant and je.source_type = 'bill' and je.source_id = b.id)
        order by coalesce(b.base_amount, b.amount) desc) b;
  checks := checks || jsonb_build_object('key','unposted_bills','area','Purchases','title','Every approved bill is in the ledger',
    'status', case when n > 0 then 'fail' else 'ok' end, 'count', n, 'impact', round(amt,2),
    'finding', case when n > 0 then n||' bills ('||intelligence.fmt(amt)||' '||base||') have no ledger entry, so costs and what you owe are understated.' else 'All approved bills are posted.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/saas/accounting/bills');

  -- 3. Entries where debits and credits do not match
  select count(*), coalesce(sum(abs(diff)),0), coalesce(jsonb_agg(jsonb_build_object('ref', entry_number, 'date', entry_date, 'difference', round(diff,2))) filter (where true), '[]')
    into n, amt, ex
  from (select je.entry_number, je.entry_date, sum(l.debit) - sum(l.credit) diff
        from accounting.journal_entries je join accounting.journal_lines l on l.entry_id = je.id
        where je.tenant_id = p_tenant group by je.id, je.entry_number, je.entry_date
        having round(sum(l.debit) - sum(l.credit), 2) <> 0 order by abs(sum(l.debit) - sum(l.credit)) desc) q;
  checks := checks || jsonb_build_object('key','unbalanced','area','Ledger','title','Every entry balances',
    'status', case when n > 0 then 'fail' else 'ok' end, 'count', n, 'impact', round(amt,2),
    'finding', case when n > 0 then n||' entries do not balance (debits and credits differ by '||intelligence.fmt(amt)||' in total).' else 'Every entry balances.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/saas/accounting/ledger');

  -- 4. Cash or bank accounts below zero
  select count(*), coalesce(sum(bal),0), coalesce(jsonb_agg(jsonb_build_object('account', name, 'balance', round(bal,2))) filter (where true), '[]')
    into n, amt, ex
  from (select a.name, sum(l.debit - l.credit) bal from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id
        where l.tenant_id = p_tenant and a.is_cash group by a.id, a.name having sum(l.debit - l.credit) < -0.01) q;
  checks := checks || jsonb_build_object('key','negative_cash','area','Cash','title','No cash or bank account is below zero',
    'status', case when n > 0 then 'fail' else 'ok' end, 'count', n, 'impact', round(abs(amt),2),
    'finding', case when n > 0 then n||' cash or bank accounts are below zero ('||intelligence.fmt(amt)||'). Usually money received was not recorded, or a payment was booked to the wrong account.' else 'No cash account is below zero.' end,
    'examples', ex, 'link', '/saas/accounting/banking');

  -- 5. Payroll in the ledger against approved pay runs, last 90 days
  select coalesce(sum(l.debit - l.credit),0) into v
  from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
  where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 90
    and (a.name ilike '%salar%' or a.name ilike '%wage%' or a.name ilike '%payroll%' or a.name ilike '%end of service%' or a.name ilike '%gratuity%');
  select coalesce(sum(coalesce(gross,0) + coalesce(employer_costs,0)),0) into w from hr.pay_runs
  where tenant_id = p_tenant and status in ('approved','paid','posted') and coalesce(pay_date, period_end) > current_date - 90;
  checks := checks || jsonb_build_object('key','payroll_match','area','Payroll','title','Payroll in the books matches approved pay runs',
    'status', case when v = 0 and w = 0 then 'ok' when w = 0 and v > 0 then 'warn' when v = 0 and w > 0 then 'fail'
                   when abs(v - w) / greatest(v, w) > 0.2 then 'warn' else 'ok' end,
    'count', null, 'impact', round(abs(v - w),2),
    'finding', case when v = 0 and w = 0 then 'No payroll in the last 90 days.'
                    when w = 0 then intelligence.fmt(v)||' '||base||' of payroll costs are in the ledger but there are no approved pay runs. Check they were not entered twice or by hand.'
                    when v = 0 then 'Approved pay runs ('||intelligence.fmt(w)||') are not in the ledger yet.'
                    else 'Ledger payroll '||intelligence.fmt(v)||' against approved pay runs '||intelligence.fmt(w)||' over 90 days'||case when abs(v - w) / greatest(v, w) > 0.2 then ': they differ by more than 20%.' else '.' end end,
    'examples', '[]'::jsonb, 'link', '/saas/hr');

  -- 6. A month of payroll far above the others (catch-up or double entry)
  select max(m), percentile_cont(0.5) within group (order by m) into v, w from (
    select date_trunc('month', je.entry_date) mon, sum(l.debit - l.credit) m
    from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 365
      and (a.name ilike '%salar%' or a.name ilike '%wage%' or a.name ilike '%payroll%' or a.name ilike '%end of service%' or a.name ilike '%gratuity%')
    group by 1 having sum(l.debit - l.credit) > 0) q;
  checks := checks || jsonb_build_object('key','payroll_spike','area','Payroll','title','No month of payroll is out of line',
    'status', case when w > 0 and v > w * 3 then 'warn' else 'ok' end, 'count', null, 'impact', round(coalesce(v - w, 0),2),
    'finding', case when w > 0 and v > w * 3 then 'One month''s payroll ('||intelligence.fmt(v)||') is more than 3 times a normal month ('||intelligence.fmt(w)||'). A catch-up or a double entry makes that month look much worse than it was.' else 'Monthly payroll is steady.' end,
    'examples', '[]'::jsonb, 'link', '/saas/accounting/ledger');

  -- 7. Months with costs but no sales
  select count(*), coalesce(jsonb_agg(to_char(mon, 'Mon YYYY') order by mon) filter (where true), '[]') into n, ex from (
    select date_trunc('month', je.entry_date) mon,
           sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end) rev, sum(case when a.type = 'expense' then l.debit - l.credit else 0 end) cost
    from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and je.entry_date > date_trunc('month', current_date) - interval '6 months' and je.entry_date < date_trunc('month', current_date)
    group by 1 having sum(case when a.type = 'expense' then l.debit - l.credit else 0 end) > 0 and sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end) = 0) q;
  checks := checks || jsonb_build_object('key','revenue_gap','area','Sales','title','Every month with costs also has sales',
    'status', case when n > 0 then 'warn' else 'ok' end, 'count', n, 'impact', null,
    'finding', case when n > 0 then n||' recent months have costs but no sales: '||(select string_agg(x, ', ') from jsonb_array_elements_text(ex) x)||'. Were sales recorded somewhere else?' else 'Every recent month with costs also has sales.' end,
    'examples', ex, 'link', '/saas/accounting/invoices');

  -- 8. Sales of stock items with no cost of goods
  select count(*) into n from (
    select date_trunc('month', je.entry_date) mon
    from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and je.entry_date > current_date - 180
    group by 1
    having sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end) > 0
       and sum(case when a.type = 'expense' and (a.name ilike '%cost of goods%' or a.name ilike '%cost of sales%') then l.debit - l.credit else 0 end) = 0) q;
  select count(*) into w from inventory.items where tenant_id = p_tenant and coalesce(stock_value,0) > 0;
  checks := checks || jsonb_build_object('key','cogs_missing','area','Stock','title','Stock sold has a cost of goods',
    'status', case when n > 0 and w > 0 then 'warn' else 'ok' end, 'count', n, 'impact', null,
    'finding', case when n > 0 and w > 0 then n||' months in the last 6 have sales but no cost of goods, while you hold stock. Gross margin is overstated for those months.' else 'Cost of goods is booked where stock is sold.' end,
    'examples', '[]'::jsonb, 'link', '/saas/inventory');

  -- 9. Items with stock below zero
  select count(*), coalesce(jsonb_agg(jsonb_build_object('item', name, 'sku', sku, 'quantity', quantity)) filter (where true), '[]') into n, ex
  from (select name, sku, quantity from inventory.items where tenant_id = p_tenant and quantity < 0 order by quantity limit 50) q;
  checks := checks || jsonb_build_object('key','negative_stock','area','Stock','title','No item has stock below zero',
    'status', case when n > 0 then 'warn' else 'ok' end, 'count', n, 'impact', null,
    'finding', case when n > 0 then n||' items show less than zero in stock: goods were sold before their receipt was recorded, so stock value and cost of goods are off.' else 'No item is below zero.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/saas/inventory');

  -- 10. Possible duplicate invoices
  select count(*), coalesce(sum(extra),0), coalesce(jsonb_agg(jsonb_build_object('who', who, 'amount', amount, 'date', d, 'times', c)) filter (where true), '[]') into n, amt, ex
  from (select coalesce(i.customer_id::text, i.customer_name) k, max(i.customer_name) who, i.amount, coalesce(i.invoice_date, i.created_at::date) d, count(*) c, i.amount * (count(*) - 1) extra
        from accounting.invoices i where i.tenant_id = p_tenant and i.status not in ('void','draft') and i.amount > 0
        group by 1, 3, 4 having count(*) > 1 order by i.amount * (count(*) - 1) desc) q;
  checks := checks || jsonb_build_object('key','duplicate_invoices','area','Sales','title','No invoice looks duplicated',
    'status', case when n > 0 then 'warn' else 'ok' end, 'count', n, 'impact', round(amt,2),
    'finding', case when n > 0 then n||' sets of invoices have the same customer, amount and date ('||intelligence.fmt(amt)||' possibly counted twice). Check before chasing the customer.' else 'No duplicated invoices found.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/saas/accounting/invoices');

  -- 11. Possible duplicate bills
  select count(*), coalesce(sum(extra),0), coalesce(jsonb_agg(jsonb_build_object('amount', amount, 'date', d, 'times', c)) filter (where true), '[]') into n, amt, ex
  from (select b.vendor_id, b.amount, b.bill_date d, count(*) c, b.amount * (count(*) - 1) extra
        from accounting.bills b where b.tenant_id = p_tenant and b.status not in ('void','draft') and b.amount > 0
        group by 1, 2, 3 having count(*) > 1 order by 5 desc) q;
  checks := checks || jsonb_build_object('key','duplicate_bills','area','Purchases','title','No bill looks duplicated',
    'status', case when n > 0 then 'warn' else 'ok' end, 'count', n, 'impact', round(amt,2),
    'finding', case when n > 0 then n||' sets of bills have the same supplier, amount and date ('||intelligence.fmt(amt)||' could be paid twice).' else 'No duplicated bills found.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/saas/accounting/bills');

  -- 12. Invoices paid more than their amount
  select count(*), coalesce(sum(coalesce(amount_paid,0) - amount),0), coalesce(jsonb_agg(jsonb_build_object('ref', invoice_number, 'who', customer_name, 'over', round(coalesce(amount_paid,0) - amount,2))) filter (where true), '[]') into n, amt, ex
  from (select * from accounting.invoices where tenant_id = p_tenant and coalesce(amount_paid,0) > amount + 0.01 order by coalesce(amount_paid,0) - amount desc) q;
  checks := checks || jsonb_build_object('key','overpaid','area','Sales','title','No invoice is paid more than it was billed',
    'status', case when n > 0 then 'warn' else 'ok' end, 'count', n, 'impact', round(amt,2),
    'finding', case when n > 0 then n||' invoices received '||intelligence.fmt(amt)||' more than billed: a payment was matched to the wrong invoice, or a refund or credit is owed.' else 'No overpaid invoices.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/saas/accounting/invoices');

  -- 13. Foreign-currency invoices with no exchange rate
  select count(*), coalesce(jsonb_agg(jsonb_build_object('ref', invoice_number, 'currency', currency, 'amount', amount)) filter (where true), '[]') into n, ex
  from (select * from accounting.invoices where tenant_id = p_tenant and status not in ('void','draft') and currency is not null and currency <> base
          and (exchange_rate is null or base_amount is null) limit 50) q;
  checks := checks || jsonb_build_object('key','missing_fx','area','Sales','title','Foreign-currency invoices have an exchange rate',
    'status', case when n > 0 then 'warn' else 'ok' end, 'count', n, 'impact', null,
    'finding', case when n > 0 then n||' invoices in another currency have no exchange rate, so their value in '||base||' is guessed.' else 'Every foreign-currency invoice has a rate.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/saas/accounting/invoices');

  -- 14. Bank lines waiting more than 30 days
  select count(*), coalesce(sum(abs(amount)),0) into n, amt from accounting.bank_lines
  where tenant_id = p_tenant and status = 'unmatched' and line_date < current_date - 30;
  checks := checks || jsonb_build_object('key','stale_bank','area','Cash','title','Bank lines are matched within 30 days',
    'status', case when n > 0 then 'warn' else 'ok' end, 'count', n, 'impact', round(amt,2),
    'finding', case when n > 0 then n||' bank lines ('||intelligence.fmt(amt)||') have waited more than 30 days to be matched. Cash in the books may not equal cash in the bank.' else 'Bank lines are up to date.' end,
    'examples', '[]'::jsonb, 'link', '/saas/accounting/banking');

  -- 15. Entries dated in the future
  select count(*), coalesce(jsonb_agg(jsonb_build_object('ref', entry_number, 'date', entry_date, 'memo', memo)) filter (where true), '[]') into n, ex
  from (select * from accounting.journal_entries where tenant_id = p_tenant and entry_date > current_date + 7 order by entry_date desc limit 50) q;
  checks := checks || jsonb_build_object('key','future_dated','area','Ledger','title','No entry is dated in the future',
    'status', case when n > 0 then 'warn' else 'ok' end, 'count', n, 'impact', null,
    'finding', case when n > 0 then n||' entries are dated more than a week ahead. They are left out of today''s numbers.' else 'No future-dated entries.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/saas/accounting/ledger');

  -- 16. Entries posted long after their date (back-dating)
  select count(*) into n from accounting.journal_entries where tenant_id = p_tenant and created_at > now() - interval '90 days' and created_at::date > entry_date + 60;
  checks := checks || jsonb_build_object('key','backdated','area','Ledger','title','Entries are posted close to their date',
    'status', case when n > 5 then 'warn' when n > 0 then 'info' else 'ok' end, 'count', n, 'impact', null,
    'finding', case when n > 0 then n||' entries in the last 90 days were posted more than 60 days after their date. Months already reported may have changed.' else 'Entries are posted on time.' end,
    'examples', '[]'::jsonb, 'link', '/saas/accounting/ledger');

  -- 17. Money left in suspense or uncategorised accounts
  select count(*), coalesce(sum(abs(bal)),0), coalesce(jsonb_agg(jsonb_build_object('account', name, 'balance', round(bal,2))) filter (where true), '[]') into n, amt, ex
  from (select a.name, sum(l.debit - l.credit) bal from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id
        where l.tenant_id = p_tenant and (a.name ilike '%suspense%' or a.name ilike '%uncategori%' or a.name ilike '%ask my accountant%' or a.name ilike '%clearing%')
        group by a.id, a.name having abs(sum(l.debit - l.credit)) > 0.01) q;
  checks := checks || jsonb_build_object('key','suspense','area','Ledger','title','Nothing is left in suspense accounts',
    'status', case when n > 0 then 'warn' else 'ok' end, 'count', n, 'impact', round(amt,2),
    'finding', case when n > 0 then intelligence.fmt(amt)||' sits in suspense or clearing accounts. Until it is moved to the right account, sales or costs are off.' else 'Suspense accounts are clear.' end,
    'examples', ex, 'link', '/saas/accounting/ledger');

  -- 18. Draft invoices left for more than 30 days
  select count(*), coalesce(sum(amount),0) into n, amt from accounting.invoices where tenant_id = p_tenant and status = 'draft' and created_at < now() - interval '30 days';
  checks := checks || jsonb_build_object('key','old_drafts','area','Sales','title','No invoice is left as a draft',
    'status', case when n > 0 then 'info' else 'ok' end, 'count', n, 'impact', round(amt,2),
    'finding', case when n > 0 then n||' invoices ('||intelligence.fmt(amt)||') have been drafts for over 30 days. Send them or delete them.' else 'No old drafts.' end,
    'examples', '[]'::jsonb, 'link', '/saas/accounting/invoices');

  -- Score
  select coalesce(round(100.0 * sum(case when c->>'status' = 'ok' then case c->>'key' when 'unposted_invoices' then 3 when 'unposted_bills' then 3 when 'unbalanced' then 3 when 'negative_cash' then 3 when 'payroll_match' then 3 else 2 end else 0 end)
         / nullif(sum(case c->>'key' when 'unposted_invoices' then 3 when 'unposted_bills' then 3 when 'unbalanced' then 3 when 'negative_cash' then 3 when 'payroll_match' then 3 else 2 end), 0)), 0)
    into v from jsonb_array_elements(checks) c;
  return jsonb_build_object(
    'score', v,
    'grade', case when v >= 90 then 'Good' when v >= 70 then 'Fair' else 'Needs work' end,
    'checked', jsonb_array_length(checks),
    'fails', (select count(*) from jsonb_array_elements(checks) c where c->>'status' = 'fail'),
    'warns', (select count(*) from jsonb_array_elements(checks) c where c->>'status' = 'warn'),
    'base', base,
    'checks', (select jsonb_agg(c order by case c->>'status' when 'fail' then 0 when 'warn' then 1 when 'info' then 2 else 3 end, (c->>'impact')::numeric desc nulls last) from jsonb_array_elements(checks) c),
    'checked_at', now());
end $$;

create or replace function analytics.ceo_book_quality(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return intelligence.book_checks(p_tenant);
end $$;

-- Report library: 'book_quality' as a report, first in the list
create or replace function analytics.ceo_report(p_tenant uuid, p_key text, p_param text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r jsonb; q jsonb;
begin
  if p_key = 'book_quality' then
    perform analytics.ceo_role(p_tenant);
    q := intelligence.book_checks(p_tenant);
    return jsonb_build_object('key', p_key, 'title', 'Book quality',
      'summary', 'Score '||(q->>'score')||' / 100 ('||(q->>'grade')||'): '||(q->>'fails')||' serious and '||(q->>'warns')||' other issues across '||(q->>'checked')||' checks.',
      'columns', '[{"key":"status","label":"Result","type":"text"},{"key":"area","label":"Area","type":"text"},{"key":"title","label":"Check","type":"text"},{"key":"finding","label":"What we found","type":"text"},{"key":"impact","label":"Money involved","type":"money"}]'::jsonb,
      'rows', (select jsonb_agg(jsonb_build_object('status', case c->>'status' when 'fail' then 'Fix now' when 'warn' then 'Check' when 'info' then 'Note' else 'OK' end,
                 'area', c->>'area', 'title', c->>'title', 'finding', c->>'finding', 'impact', case when c->>'status' = 'ok' then null else c->'impact' end))
               from jsonb_array_elements(q->'checks') c),
      'insights', (select coalesce(jsonb_agg(c->>'finding'), '[]'::jsonb) from (select c from jsonb_array_elements(q->'checks') c where c->>'status' in ('fail','warn') limit 5) z),
      'base', q->>'base', 'generated_at', now());
  end if;
  r := analytics.ceo_report_base(p_tenant, p_key, p_param);
  return r || jsonb_build_object('insights', analytics.ceo_insights(p_key, r));
end $$;

do $mig$
declare src text;
begin
  src := pg_get_functiondef('analytics.ceo_reports(uuid)'::regprocedure);
  src := replace(src, $a$    'reports', jsonb_build_array(
    jsonb_build_object('key','trade',$a$, $a$    'reports', jsonb_build_array(
    jsonb_build_object('key','book_quality','group','Book quality','title','Can you trust these numbers?',
      'question','18 checks on your books: unposted invoices and bills, unbalanced entries, payroll that does not match, duplicates, stock below zero.','available', has_gl),
    jsonb_build_object('key','trade',$a$);
  if position('book_quality' in src) = 0 then raise exception 'ceo_reports patch did not apply'; end if;
  execute src;
end $mig$;

revoke all on function intelligence.book_checks(uuid) from public, anon, authenticated;
revoke all on function analytics.ceo_book_quality(uuid), analytics.ceo_report(uuid, text, text), analytics.ceo_reports(uuid) from public, anon;
grant execute on function analytics.ceo_book_quality(uuid), analytics.ceo_report(uuid, text, text), analytics.ceo_reports(uuid) to authenticated;

-- 932b/932c (applied): findings with a count of 1 are put in the singular ("1 entry is dated", "1 month has").
create or replace function intelligence.singular(t text)
returns text language plpgsql immutable set search_path = '' as $$
declare r text := t; p text[];
begin
  foreach p slice 1 in array array[
    array['^1 sent or paid invoices \(([^)]*)\) have', '1 sent or paid invoice (\1) has'],
    array['^1 bills \(([^)]*)\) have', '1 bill (\1) has'],
    array['^1 entries do not balance', '1 entry does not balance'],
    array['^1 cash or bank accounts are', '1 cash or bank account is'],
    array['^1 recent months have', '1 recent month has'],
    array['^1 months in the last 6 have', '1 month in the last 6 has'],
    array['^1 items show', '1 item shows'],
    array['^1 sets of (invoices|bills) have', '1 set of \1 has'],
    array['^1 invoices received', '1 invoice received'],
    array['^1 invoices in another currency have', '1 invoice in another currency has'],
    array['^1 bank lines \(([^)]*)\) have', '1 bank line (\1) has'],
    array['^1 entries are dated', '1 entry is dated'],
    array['^1 entries in the last 90 days were', '1 entry in the last 90 days was'],
    array['^1 invoices \(([^)]*)\) have been drafts', '1 invoice (\1) has been a draft']
  ] loop
    r := regexp_replace(r, p[1], p[2]);
  end loop;
  return r;
end $$;
-- book_checks applies it: 'checks', (select jsonb_agg(case when (c->>'count')::int = 1 then jsonb_set(c, '{finding}', to_jsonb(intelligence.singular(c->>'finding'))) else c end order by ...
revoke all on function intelligence.singular(text) from public, anon, authenticated;
