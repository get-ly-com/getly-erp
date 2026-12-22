-- Test for 9230. Everything runs in one transaction and rolls back. Run from the repo root:
--   (echo 'begin;'; cat supabase/migrations/9230_accounting_gaps.sql supabase/tests/9230_accounting_gaps_test.sql; echo 'rollback;') \
--     | docker exec -i <test database container> psql -q -U postgres -v ON_ERROR_STOP=1
create or replace function pg_temp.act_as(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', case when p is null then '' else json_build_object('sub', p, 'role', 'authenticated', 'aal', 'aal2')::text end, true);
  perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
end $$;
create or replace function pg_temp.refused(p_sql text, p_like text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then
    assert sqlerrm like p_like, format('expected %s, got %s', p_like, sqlerrm); return;
  end;
  assert false, 'should be refused: ' || p_sql;
end $$;
-- The live entry for a source as "code:credit-debit" in code order
create or replace function pg_temp.posted(p_source text, p_id uuid) returns text language sql as $$
  select string_agg(a.code || ':' || trim_scale(l.credit - l.debit), ' ' order by a.code, l.credit - l.debit)
  from accounting.journal_entries e join accounting.journal_lines l on l.entry_id = e.id join accounting.accounts a on a.id = l.account_id
  where e.source_type = p_source and e.source_id = p_id and e.reversal_of is null
    and not exists (select 1 from accounting.journal_entries r where r.reversal_of = e.id);
$$;

do $$
declare
  t uuid := gen_random_uuid(); boss uuid := gen_random_uuid(); viewer uuid := gen_random_uuid(); outsider uuid := gen_random_uuid();
  t2 uuid := gen_random_uuid(); foreign_acc uuid;
  sales uuid; a1 uuid; a2 uuid; a3 uuid; disc uuid; deep uuid; prev uuid; exp1 uuid; exp2 uuid; exp3 uuid; bank uuid;
  cat uuid; subcat uuid; cat2 uuid; i1 uuid; i2 uuid; i3 uuid; cust uuid; cust2 uuid; vend uuid;
  old_inv uuid; inv uuid; inv2 uuid; inv3 uuid; inv4 uuid; sch uuid; cn uuid; b1 uuid; b2 uuid; rul uuid; ln uuid; ln2 uuid; rec1 uuid; rec2 uuid;
  j json; x numeric; n int; i int;
begin
  insert into auth.users (id, email) values (boss, 'boss-9100@example.test'), (viewer, 'viewer-9100@example.test'), (outsider, 'out-9100@example.test');
  insert into public.tenants (id, name) values (t, 'Gap test'), (t2, 'Other company');
  insert into public.tenant_members (tenant_id, user_id, role) values (t, boss, 'owner'), (t, viewer, 'viewer'), (t2, outsider, 'owner')
    on conflict do nothing;
  if not exists (select 1 from accounting.accounts where tenant_id = t) then perform accounting.seed_chart(t); end if;
  if not exists (select 1 from accounting.accounts where tenant_id = t2) then perform accounting.seed_chart(t2); end if;
  perform pg_temp.act_as(boss);
  sales := accounting.account_by_code(t, '4000'); bank := accounting.account_by_code(t, '1000');
  foreign_acc := accounting.account_by_code(t2, '4000');

  -- 1 Sub-accounts
  insert into accounting.accounts (tenant_id, code, name, type) values (t, '4010', 'Hardware sales', 'revenue') returning id into a1;
  insert into accounting.accounts (tenant_id, code, name, type) values (t, '4020', 'Service sales', 'revenue') returning id into a2;
  insert into accounting.accounts (tenant_id, code, name, type) values (t, '4011', 'Laptop sales', 'revenue') returning id into a3;
  insert into accounting.accounts (tenant_id, code, name, type) values (t, '4090', 'Discounts given', 'revenue') returning id into disc;
  insert into accounting.accounts (tenant_id, code, name, type) values (t, '6910', 'Fees A', 'expense') returning id into exp1;
  insert into accounting.accounts (tenant_id, code, name, type) values (t, '6920', 'Fees B', 'expense') returning id into exp2;
  insert into accounting.accounts (tenant_id, code, name, type) values (t, '6930', 'Fees C', 'expense') returning id into exp3;
  perform accounting.set_account_parent(t, a1, sales);
  perform accounting.set_account_parent(t, a3, a1);
  perform pg_temp.refused(format('select accounting.set_account_parent(%L, %L, %L)', t, sales, a3), 'An account cannot sit under itself%');
  perform pg_temp.refused(format('select accounting.set_account_parent(%L, %L, %L)', t, a1, a1), 'An account cannot sit under itself%');
  perform pg_temp.refused(format('select accounting.set_account_parent(%L, %L, %L)', t, exp1, sales), 'A sub-account must be the same type%');
  perform pg_temp.refused(format('select accounting.set_account_parent(%L, %L, %L)', t, a2, foreign_acc), 'Parent account not found');
  perform pg_temp.refused(format('select accounting.set_account_parent(%L, %L, null)', t, foreign_acc), 'Account not found');
  prev := a3;
  for i in 1..2 loop
    insert into accounting.accounts (tenant_id, code, name, type, parent_id) values (t, '401' || (i + 1), 'Deep ' || i, 'revenue', prev) returning id into deep;
    prev := deep;
  end loop;
  perform pg_temp.refused(format('insert into accounting.accounts (tenant_id, code, name, type, parent_id) values (%L, ''4019'', ''x'', ''revenue'', %L)', t, deep), '%five levels%');
  perform pg_temp.refused(format('select accounting.set_account_parent(%L, %L, %L)', t, sales, a2), '%five levels%');
  perform pg_temp.act_as(viewer);
  perform pg_temp.refused(format('select accounting.set_account_parent(%L, %L, null)', t, a1), '%');
  perform pg_temp.act_as(outsider);
  perform pg_temp.refused(format('select accounting.set_account_parent(%L, %L, null)', t, a1), '%');
  perform pg_temp.act_as(boss);

  -- 2 Sales accounts
  insert into inventory.categories (tenant_id, name) values (t, 'Hardware') returning id into cat;
  insert into inventory.categories (tenant_id, name, parent_id) values (t, 'Cables', cat) returning id into subcat;
  insert into inventory.categories (tenant_id, name) values (t, 'Unset') returning id into cat2;
  insert into inventory.items (tenant_id, sku, name, price, category_id) values (t, 'G1', 'Laptop', 10, cat) returning id into i1;
  insert into inventory.items (tenant_id, sku, name, price, category_id) values (t, 'G2', 'Cable', 10, subcat) returning id into i2;
  insert into inventory.items (tenant_id, sku, name, price, category_id) values (t, 'G3', 'Thing', 10, cat2) returning id into i3;
  perform inventory.main_location(t);
  perform inventory.adjust_stock(t, i1, 100, 'Opening', 1, true, inventory.main_location(t));
  perform inventory.adjust_stock(t, i2, 100, 'Opening', 1, true, inventory.main_location(t));
  perform inventory.adjust_stock(t, i3, 100, 'Opening', 1, true, inventory.main_location(t));
  insert into accounting.customers (tenant_id, name) values (t, 'Buyer') returning id into cust;
  insert into accounting.customers (tenant_id, name) values (t, 'Buyer two') returning id into cust2;
  insert into accounting.vendors (tenant_id, name) values (t, 'Seller') returning id into vend;

  -- Posted before the set-up: stays as it was even when paid afterwards
  insert into accounting.invoices (tenant_id, customer_id, invoice_date, due_date, line_items) values (t, cust, current_date - 50, current_date - 45,
    jsonb_build_array(jsonb_build_object('description', 'L', 'item_id', i1, 'quantity', 1, 'unit_price', 100))) returning id into old_inv;
  update accounting.invoices set status = 'sent' where id = old_inv;
  assert pg_temp.posted('invoice', old_inv) = '1200:-100 4000:100', 'plain posting: ' || pg_temp.posted('invoice', old_inv);
  assert not exists (select 1 from accounting.invoice_sales_accounts where invoice_id = old_inv), 'nothing kept when nothing is set';

  perform pg_temp.refused(format('select accounting.save_sales_accounts(%L, %L)', t, jsonb_build_array(jsonb_build_object('kind', 'no_product', 'account_id', exp1))), 'Choose an active income%');
  perform pg_temp.refused(format('select accounting.save_sales_accounts(%L, %L)', t, jsonb_build_array(jsonb_build_object('kind', 'no_product', 'account_id', foreign_acc))), 'Choose an active income%');
  perform pg_temp.refused(format('select accounting.save_sales_accounts(%L, %L)', t, jsonb_build_array(jsonb_build_object('kind', 'category', 'category_id', gen_random_uuid(), 'account_id', a1))), 'Product category not found');
  perform accounting.save_sales_accounts(t, jsonb_build_array(
    jsonb_build_object('kind', 'category', 'category_id', cat, 'account_id', a1),
    jsonb_build_object('kind', 'no_product', 'account_id', a2),
    jsonb_build_object('kind', 'discount', 'account_id', disc)));
  perform pg_temp.act_as(viewer);
  perform pg_temp.refused(format('select accounting.save_sales_accounts(%L, ''[]'')', t), '%');
  perform pg_temp.act_as(boss);

  perform accounting.record_payment(t, old_inv, null, bank, current_date, 40, 'part', null);
  assert pg_temp.posted('invoice', old_inv) = '1200:-100 4000:100', 'old invoice moved: ' || pg_temp.posted('invoice', old_inv);
  assert (select count(*) from accounting.journal_entries where source_type = 'invoice' and source_id = old_inv) = 1, 'old invoice was not posted again';

  -- Category, category above, no category set, no product, discount
  insert into accounting.invoices (tenant_id, customer_id, invoice_date, due_date, line_items) values (t, cust, current_date - 40, current_date - 35,
    jsonb_build_array(jsonb_build_object('description', 'L', 'item_id', i1, 'quantity', 2, 'unit_price', 100),
      jsonb_build_object('description', 'C', 'item_id', i2, 'quantity', 1, 'unit_price', 50),
      jsonb_build_object('description', 'T', 'item_id', i3, 'quantity', 1, 'unit_price', 30),
      jsonb_build_object('description', 'Fitting', 'quantity', 1, 'unit_price', 70),
      jsonb_build_object('description', 'Discount', 'quantity', 1, 'unit_price', -35))) returning id into inv;
  assert pg_temp.posted('invoice', inv) is null, 'drafts are not posted';
  update accounting.invoices set status = 'sent' where id = inv;
  assert pg_temp.posted('invoice', inv) = '1200:-315 4000:30 4010:250 4020:70 4090:-35', 'split: ' || pg_temp.posted('invoice', inv);

  -- Changing the set-up, or a product's category, later leaves posted invoices alone
  update inventory.items set category_id = cat2 where id = i1;
  perform accounting.save_sales_accounts(t, jsonb_build_array(jsonb_build_object('kind', 'category', 'category_id', cat, 'account_id', a2)));
  perform accounting.record_payment(t, inv, null, bank, current_date, 15, 'part', null);
  assert (select count(*) from accounting.journal_entries where source_type = 'invoice' and source_id = inv) = 1, 'a paid invoice was not posted again';
  -- Even with the books locked
  insert into accounting.settings (tenant_id, lock_date) values (t, current_date - 1) on conflict (tenant_id) do update set lock_date = excluded.lock_date;
  perform accounting.record_payment(t, inv, null, bank, current_date, 5, 'part', null);
  update accounting.settings set lock_date = null where tenant_id = t;
  update inventory.items set category_id = cat where id = i1;

  -- A credit note is shared like the invoice and adds up to the cent
  cn := accounting.create_credit_note(t, inv, current_date, 100, 'Damaged');
  assert (select sum(l.debit - l.credit) from accounting.journal_entries e join accounting.journal_lines l on l.entry_id = e.id
    join accounting.accounts a on a.id = l.account_id and a.type = 'revenue' where e.source_id = cn) = 100, 'credit adds up';
  assert pg_temp.posted('credit_note', cn) = '1200:100 4000:-9.52 4010:-79.37 4020:-22.22 4090:11.11', 'credit: ' || pg_temp.posted('credit_note', cn);

  -- Foreign currency with awkward cents
  perform accounting.save_sales_accounts(t, jsonb_build_array(jsonb_build_object('kind', 'category', 'category_id', cat, 'account_id', a1),
    jsonb_build_object('kind', 'no_product', 'account_id', a2)));
  insert into accounting.invoices (tenant_id, customer_id, invoice_date, currency, exchange_rate, line_items) values (t, cust, current_date, 'JPY', 0.00713,
    jsonb_build_array(jsonb_build_object('description', 'L', 'item_id', i1, 'quantity', 1, 'unit_price', 3333), jsonb_build_object('description', 'S', 'quantity', 1, 'unit_price', 3334),
      jsonb_build_object('description', 'T', 'item_id', i3, 'quantity', 1, 'unit_price', 3333))) returning id into inv2;
  update accounting.invoices set status = 'sent' where id = inv2;
  assert (select count(*) from accounting.journal_entries e join accounting.journal_lines l on l.entry_id = e.id
    join accounting.accounts a on a.id = l.account_id and a.type = 'revenue' where e.source_id = inv2) = 3, 'three income lines';

  -- With no discount account the discount comes off its own kind of line
  insert into accounting.invoices (tenant_id, customer_id, invoice_date, due_date, line_items) values (t, cust2, current_date, current_date + 10,
    jsonb_build_array(jsonb_build_object('description', 'S', 'quantity', 1, 'unit_price', 120), jsonb_build_object('description', 'Off', 'quantity', 1, 'unit_price', -20))) returning id into inv3;
  update accounting.invoices set status = 'sent' where id = inv3;
  assert pg_temp.posted('invoice', inv3) = '1200:-100 4020:100', 'discount in place: ' || pg_temp.posted('invoice', inv3);
  -- Editing a posted invoice works and keeps the first accounts
  update accounting.invoices set line_items = line_items || jsonb_build_array(jsonb_build_object('description', 'L', 'item_id', i1, 'quantity', 1, 'unit_price', 40)) where id = inv3;
  assert pg_temp.posted('invoice', inv3) = '1200:-140 4010:40 4020:100', 'edit: ' || pg_temp.posted('invoice', inv3);

  -- A revenue schedule defers and earns on the same accounts
  sch := accounting.create_revenue_schedule(t, inv3, date_trunc('month', current_date)::date, 3);
  assert pg_temp.posted('revenue', sch) = '2200:140 4010:-40 4020:-100', 'deferred: ' || pg_temp.posted('revenue', sch);
  perform accounting.cancel_revenue_schedule(t, sch);
  assert (select sum(l.credit - l.debit) from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
    where e.source_type = 'revenue' and e.source_id = sch and l.account_id = a1) = 0, 'earned back on the same account';

  -- Editing the invoice while its schedule runs, and awkward cents, still clear every account
  insert into accounting.invoices (tenant_id, customer_id, invoice_date, line_items) values (t, cust2, current_date,
    jsonb_build_array(jsonb_build_object('description', 'S', 'quantity', 1, 'unit_price', 50), jsonb_build_object('description', 'L', 'item_id', i1, 'quantity', 1, 'unit_price', 50))) returning id into inv4;
  update accounting.invoices set status = 'sent' where id = inv4;
  sch := accounting.create_revenue_schedule(t, inv4, date_trunc('month', current_date)::date, 12);
  for i in 0..10 loop
    perform accounting.recognize_amount(rs, (date_trunc('month', current_date) + make_interval(months => i))::date, 8.33, current_date, 'Part') from accounting.revenue_schedules rs where rs.id = sch;
  end loop;
  update accounting.invoices set line_items = jsonb_build_array(jsonb_build_object('description', 'L', 'item_id', i1, 'quantity', 1, 'unit_price', 100)) where id = inv4;
  perform accounting.cancel_revenue_schedule(t, sch);
  assert not exists (select 1 from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
    where e.source_type = 'revenue' and e.source_id = sch group by l.account_id having sum(l.debit - l.credit) <> 0), 'a finished schedule leaves nothing behind';

  -- A credit on account for an invoice follows it; one with no invoice uses 4000
  j := accounting.ar_credit_note(t, jsonb_build_object('customer_id', cust2, 'invoice_id', inv3, 'amount', 14, 'reason', 'x'));
  assert (select string_agg(a.code || ':' || trim_scale(l.debit), ' ' order by a.code) from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id and a.type = 'revenue'
    where l.entry_id = (select entry_id from accounting.ar_receipts where tenant_id = t order by number desc limit 1)) = '4010:4 4020:10', 'credit on account';
  j := accounting.ar_credit_note(t, jsonb_build_object('customer_id', cust2, 'amount', 9, 'reason', 'y'));
  assert (select string_agg(a.code || ':' || trim_scale(l.debit), ' ' order by a.code) from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id and a.type = 'revenue'
    where l.entry_id = (select entry_id from accounting.ar_receipts where tenant_id = t order by number desc limit 1)) = '4000:9', 'credit with no invoice';

  -- A switched-off account is not used, and saving names it
  update accounting.accounts set is_active = false where id = a2;
  assert accounting.sales_account_for(t, 'no_product') = sales, 'switched off falls back';
  perform pg_temp.refused(format('select accounting.save_sales_accounts(%L, %L)', t, jsonb_build_array(jsonb_build_object('kind', 'no_product', 'account_id', a2))), '4020 Service sales is switched off%');
  update accounting.accounts set is_active = true where id = a2;

  -- Cash basis: three equal income accounts and a third paid
  insert into accounting.customers (tenant_id, name) values (t, 'Cash') returning id into cust;
  insert into accounting.invoices (tenant_id, customer_id, invoice_date, line_items) values (t, cust, current_date + 400,
    jsonb_build_array(jsonb_build_object('description', 'S', 'quantity', 1, 'unit_price', 100), jsonb_build_object('description', 'L', 'item_id', i1, 'quantity', 1, 'unit_price', 100),
      jsonb_build_object('description', 'T', 'item_id', i3, 'quantity', 1, 'unit_price', 100))) returning id into inv4;
  update accounting.invoices set status = 'sent' where id = inv4;
  perform accounting.record_payment(t, inv4, null, bank, current_date + 400, 100, 'third', null);
  assert (accounting.profit_and_loss_cash(t, current_date + 400, current_date + 400)->>'total_revenue')::numeric = 100, 'cash basis adds up to the money received';

  -- Every entry still balances, and parents add up
  assert not exists (select 1 from accounting.journal_lines where tenant_id = t group by entry_id having sum(debit) <> sum(credit)), 'every entry balances';
  select own_balance, total_balance into x, n from accounting.account_tree(t) where id = sales;
  assert (select total_balance from accounting.account_tree(t) where id = sales) =
    (select sum(own_balance) from accounting.account_tree(t) where id in (sales, a1, a3)), 'parent total';
  assert (select total_balance from accounting.account_tree(t) where id = a1) > 0, 'child shows a balance';

  -- A sub-account of cost of sales counts in gross profit, on both bases and in the comparison
  x := (accounting.profit_and_loss(t, current_date - 60, current_date)->>'cost_of_sales')::numeric;
  insert into accounting.accounts (tenant_id, code, name, type, parent_id) values (t, '5010', 'Freight in', 'expense', accounting.account_by_code(t, '5000')) returning id into deep;
  perform accounting.insert_entry(t, current_date, 'Freight', 'manual', null, null, jsonb_build_array(
    jsonb_build_object('account_id', deep, 'debit', 7), jsonb_build_object('account_id', bank, 'credit', 7)));
  j := accounting.profit_and_loss(t, current_date - 60, current_date);
  assert (j->>'cost_of_sales')::numeric = x + 7, 'sub-account of cost of sales: ' || (j->>'cost_of_sales');
  assert (j->>'gross_profit')::numeric = (j->>'total_revenue')::numeric - x - 7, 'gross profit';
  assert (accounting.profit_and_loss_cash(t, current_date - 60, current_date)->>'cost_of_sales')::numeric >= 7, 'cash basis too';

  -- 3 Split bank rules
  perform pg_temp.refused(format('select accounting.save_split_bank_rule(%L, %L)', t, jsonb_build_object('name', 'x', 'match_text', 'x', 'direction', 'any', 'account_id', exp1,
    'splits', jsonb_build_array(jsonb_build_object('account_id', exp2, 'kind', 'percent', 'value', 60), jsonb_build_object('account_id', exp3, 'kind', 'percent', 'value', 41)))), '%more than 100%');
  perform pg_temp.refused(format('select accounting.save_split_bank_rule(%L, %L)', t, jsonb_build_object('name', 'x', 'match_text', 'x', 'direction', 'any', 'account_id', exp1,
    'splits', jsonb_build_array(jsonb_build_object('account_id', foreign_acc, 'kind', 'percent', 'value', 10)))), 'Choose another account%');
  perform pg_temp.refused(format('select accounting.save_split_bank_rule(%L, %L)', t, jsonb_build_object('name', 'x', 'match_text', 'x', 'direction', 'any', 'account_id', exp1,
    'splits', jsonb_build_array(jsonb_build_object('account_id', exp2, 'kind', 'amount', 'value', 'NaN')))), '%');
  assert not exists (select 1 from accounting.bank_rules where tenant_id = t), 'a refused rule leaves nothing behind';
  rul := accounting.save_split_bank_rule(t, jsonb_build_object('name', 'Card fees', 'match_text', 'stripe', 'direction', 'any', 'account_id', exp1,
    'splits', jsonb_build_array(jsonb_build_object('account_id', exp2, 'kind', 'percent', 'value', 33.33), jsonb_build_object('account_id', exp3, 'kind', 'amount', 'value', 5))));
  insert into accounting.bank_lines (tenant_id, account_id, line_date, description, amount, fingerprint, status) values (t, bank, current_date - 20, 'STRIPE fee', -100.01, 'f1', 'unmatched') returning id into ln;
  insert into accounting.bank_lines (tenant_id, account_id, line_date, description, amount, fingerprint, status) values (t, bank, current_date - 19, 'STRIPE small', -4, 'f2', 'unmatched') returning id into ln2;
  assert (select account_label from accounting.bank_rule_matches(t, bank) where line_id = ln) like '6910 Fees A + 2 more', 'label shows the split';
  -- The bank posting agent proposes the split, and leaves the line that is too small
  select c into j from jsonb_array_elements(planning.bank_post_candidates(t)->'items') c where c->>'bank_line_id' = ln::text;
  assert j->>'title' like '%+ 2 more' and j->>'why' like '%6920 Fees B 33.33%6930 Fees C 5%', 'agent shows the split: ' || j::text;
  assert not exists (select 1 from jsonb_array_elements(planning.bank_post_candidates(t)->'items') c where c->>'bank_line_id' = ln2::text), 'agent leaves the small line';
  j := accounting.apply_bank_rules(t, bank);
  assert (j->>'posted')::int = 1 and (j->>'skipped')::int = 1, 'one posted, the small one skipped: ' || j::text;
  assert pg_temp.posted('bank', ln) = '1000:100.01 6910:-61.68 6920:-33.33 6930:-5', 'split posting: ' || pg_temp.posted('bank', ln);
  assert (select status from accounting.bank_lines where id = ln2) = 'unmatched', 'skipped line waits';
  perform accounting.unmatch_bank_line(t, ln);
  assert pg_temp.posted('bank', ln) is null, 'undo reverses the whole split';
  -- Thirds make exactly the whole; money in goes on the other side
  perform accounting.save_split_bank_rule(t, jsonb_build_object('id', rul, 'name', 'Card fees', 'match_text', 'stripe', 'direction', 'any', 'account_id', exp1,
    'splits', jsonb_build_array(jsonb_build_object('account_id', exp2, 'kind', 'percent', 'value', 50), jsonb_build_object('account_id', exp3, 'kind', 'percent', 'value', 50))));
  update accounting.bank_lines set amount = 0.01 where id = ln2;
  perform accounting.apply_bank_rules(t, bank);
  assert pg_temp.posted('bank', ln2) = '1000:-0.01 6920:0.01', 'one cent: ' || pg_temp.posted('bank', ln2);
  -- The old save (pausing a rule, older screens) keeps the split
  perform accounting.save_bank_rule(t, rul, 'Card fees', 'stripe', 'any', null, null, null, exp1, null, 100, false);
  assert (select jsonb_array_length(splits) from accounting.bank_rules where id = rul) = 2, 'pausing keeps the split';

  -- 4 Reconciliation reports
  select sum(l.debit - l.credit) into x from accounting.bank_lines b join accounting.journal_lines l on l.id = b.journal_line_id
    join accounting.journal_entries e on e.id = l.entry_id where b.account_id = bank and e.entry_date <= current_date;
  rec1 := accounting.finish_reconciliation(t, bank, current_date, x);
  update accounting.reconciliations set created_at = created_at + interval '1 minute' where id = rec1;
  j := accounting.reconciliation_report(t, rec1);
  assert (j->>'opening')::numeric = 0 and (j->>'statement_balance')::numeric = x, 'first statement opens at zero: ' || j::text;
  assert (j->>'statement_balance')::numeric + (j->>'uncleared_total')::numeric = (j->>'book_balance')::numeric, 'statement plus uncleared is the books: ' || j::text;
  n := json_array_length(j->'uncleared');
  assert n >= 3, 'payments wait to clear';
  -- Clear one more and finish again: the first report must not change
  update accounting.bank_lines set amount = 40 where false;
  insert into accounting.bank_lines (tenant_id, account_id, line_date, description, amount, fingerprint, status, journal_line_id)
    select t, bank, current_date, 'Paid in', l.debit, 'f3', 'matched', l.id from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
    where l.tenant_id = t and l.account_id = bank and l.debit = 40 limit 1;
  rec2 := accounting.finish_reconciliation(t, bank, current_date, x + 40);
  update accounting.reconciliations set created_at = created_at + interval '2 minutes' where id = rec2;
  assert json_array_length(accounting.reconciliation_report(t, rec1)->'uncleared') = n, 'the first report stays as it was';
  j := accounting.reconciliation_report(t, rec2);
  assert (j->>'opening')::numeric = x and (j->>'money_in')::numeric = 40 and json_array_length(j->'uncleared') = n - 1, 'second report: ' || j::text;
  assert (select count(*) from accounting.reconciliation_history(t, bank)) = 2, 'history';
  assert accounting.reconciliation_report(t2, rec1) is null, 'not through another company';

  -- 5 Ageing detail adds up to the totals
  insert into accounting.bills (tenant_id, vendor_id, bill_number, bill_date, due_date, line_items) values (t, vend, 'B-1', current_date - 100, current_date - 95,
    jsonb_build_array(jsonb_build_object('description', 'x', 'amount', 80, 'account_id', exp1))) returning id into b1;
  insert into accounting.bills (tenant_id, vendor_id, bill_number, bill_date, due_date, line_items) values (t, vend, 'B-2', current_date, current_date + 5,
    jsonb_build_array(jsonb_build_object('description', 'y', 'amount', 20, 'account_id', exp1))) returning id into b2;
  update accounting.bills set status = 'open' where id in (b1, b2);
  assert (accounting.aged_detail(t, 'payable')->>'total')::numeric = (accounting.aged_balances(t, 'payable')->'totals'->>'total')::numeric, 'bills add up';
  assert (accounting.aged_detail(t, 'payable')->>'count')::int = 2 and (accounting.aged_detail(t, 'payable')->'rows'->0->>'days')::int = 95, 'bill rows';
  assert (accounting.aged_detail(t, 'receivable')->>'total')::numeric = (accounting.aged_balances(t, 'receivable')->'totals'->>'total')::numeric, 'invoices add up';
  assert (accounting.aged_detail(t, 'receivable', cust2)->>'count')::int = 2, 'one customer';

  -- Someone from another company sees nothing through the read functions
  perform pg_temp.act_as(outsider);
  set local role authenticated;
  assert (accounting.aged_detail(t, 'payable')->>'count')::int = 0, 'outsider sees no bills';
  assert accounting.reconciliation_report(t, rec1) is null, 'outsider sees no report';
  assert (select count(*) from accounting.account_tree(t)) = 0, 'outsider sees no accounts';
  assert (select count(*) from accounting.sales_accounts) = 0, 'outsider sees no sales accounts';
  perform pg_temp.refused('select accounting.deferred_share_lines(null, null, 1, null)', '%permission denied%');
  perform pg_temp.refused('select 1 from accounting.invoice_sales_accounts', '%permission denied%');
  perform pg_temp.refused(format('select accounting.post_bank_line_by_rule(%L, %L, %L, null)', t, ln, rul), '%permission denied%');
  reset role;
  perform pg_temp.act_as(boss);
  set local role authenticated;
  assert (accounting.aged_detail(t, 'payable')->>'count')::int = 2, 'a member sees the bills';
  assert accounting.reconciliation_report(t, rec1) is not null, 'a member sees the report';
  assert (select count(*) from accounting.account_tree(t)) > 20, 'a member sees the accounts';
  assert (select count(*) from accounting.sales_accounts) > 0, 'a member sees the sales accounts';
  reset role;
  assert (select count(*) from pg_policy where polrelid = 'accounting.sales_accounts'::regclass and not polpermissive) = 1, 'the access rule narrows, never widens';
  raise notice '9230: all checks passed';
end $$;
