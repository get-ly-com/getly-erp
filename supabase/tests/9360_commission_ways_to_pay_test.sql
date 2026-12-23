-- Test for 9360. Run with scripts/test-9360.sh; everything rolls back.
create or replace function pg_temp.act_as(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('request.jwt.claim.sub', p::text, true);
end $$;
create or replace function pg_temp.refused(p_sql text, p_like text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then
    assert sqlerrm like p_like, format('expected %s, got %s', p_like, sqlerrm); return;
  end;
  assert false, 'should be refused: ' || p_sql;
end $$;
-- What a person earns in a period, as "sales/commission"
create or replace function pg_temp.earned(t uuid, u uuid, f date, e date) returns text language sql as $$
  select coalesce(round(sum(sale), 2), 0) || '/' || coalesce(round(sum(commission), 2), 0) from hr.commission_lines(t, f, e) where user_id = u $$;
-- A sent invoice on a day, paid in full on the same day when asked
create or replace function pg_temp.bill(t uuid, c uuid, u uuid, d date, l jsonb, bank uuid default null) returns uuid language plpgsql as $$
declare i uuid;
begin
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id, invoice_date) values (t, c, l, u, d) returning id into i;
  -- One transaction gives every row the same time; the first order is told by it
  update accounting.invoices set status = 'sent', created_at = clock_timestamp() where id = i;
  if bank is not null then perform accounting.record_payment(t, i, null, bank, d, (select amount from accounting.invoices where id = i), null); end if;
  return i;
end $$;

do $$
declare
  t uuid; boss uuid; rep uuid; rep2 uuid; cust uuid; cust2 uuid; cust3 uuid; bank uuid; item uuid; nocost uuid; r jsonb; q uuid; a uuid; b uuid; c uuid; v uuid; rule uuid; rule2 uuid; st uuid;
  work jsonb := '[{"description":"Work","quantity":1,"unit_price":1000}]'; got text; j jsonb;
begin
  assert not exists ((select * from before_9360 except all
    select l.user_id, l.source, l.ref, l.happened_on, l.item, l.kind, l.sale, l.rate_pct, l.commission
      from (select distinct tenant_id from hr.commission_rules) x cross join lateral hr.commission_lines(x.tenant_id, '2020-01-01', '2030-01-01') l)), 'old lines changed';
  assert (select count(*) from before_9360) = (select count(*) from (select distinct tenant_id from hr.commission_rules) x
    cross join lateral hr.commission_lines(x.tenant_id, '2020-01-01', '2030-01-01') l), 'line count changed';
  assert (select count(*) from before_9360) > 0, 'nothing to compare';
  raise notice 'PASS existing commission unchanged (% lines)', (select count(*) from before_9360);

  select x.id into t from public.tenants x
   where exists (select 1 from accounting.accounts k where k.tenant_id = x.id and k.code = '1200')
     and not exists (select 1 from accounting.invoices i where i.tenant_id = x.id) and not exists (select 1 from hr.commission_rules g where g.tenant_id = x.id) limit 1;
  assert t is not null, 'the test needs a company with accounts and no invoices';
  delete from public.tenant_members where tenant_id = t;
  select u[1], u[2], u[3] into boss, rep, rep2 from (select array_agg(id) u from (select id from auth.users order by created_at limit 3) z) y;
  insert into public.tenant_members (tenant_id, user_id, role) values (t, boss, 'owner'), (t, rep, 'viewer'), (t, rep2, 'viewer');
  perform pg_temp.act_as(boss);
  insert into accounting.customers (tenant_id, name) values (t, 'First Ltd') returning id into cust;
  insert into accounting.customers (tenant_id, name) values (t, 'Second Ltd') returning id into cust2;
  insert into accounting.customers (tenant_id, name) values (t, 'Third Ltd') returning id into cust3;
  select id into bank from accounting.accounts where tenant_id = t and is_cash and is_active order by code limit 1;
  insert into hr.commission_invoice_basis (tenant_id, from_date, basis) values (t, '2022-01-01', 'sent'), (t, '2022-06-01', 'paid');

  -- 1 Ladder: each part of the month's sales at its own rate, whatever the order of the sales
  rule := hr.save_commission_rule(t, null, '{"applies_to":"invoices","pays":"ladder","steps":[{"from":"0","rate":"2"},{"from":"1500","rate":"5"},{"from":"3000","rate":"10"}]}');
  a := pg_temp.bill(t, cust, rep, '2022-01-05', work);
  assert pg_temp.earned(t, rep, '2022-01-01', '2022-01-31') = '1000.00/20.00', 'first step';
  perform pg_temp.bill(t, cust, rep, '2022-01-20', work);
  got := pg_temp.earned(t, rep, '2022-01-01', '2022-01-31');
  assert got = '2000.00/55.00', '1,500 at 2% and 500 at 5%: ' || got;
  perform pg_temp.bill(t, cust, rep, '2022-01-21', work); perform pg_temp.bill(t, cust, rep, '2022-01-22', work);
  got := pg_temp.earned(t, rep, '2022-01-01', '2022-01-31');
  assert got = '4000.00/205.00', 'all three steps: ' || got;
  -- Part of a month still uses the whole month's total; another month and another person start again
  got := pg_temp.earned(t, rep, '2022-01-01', '2022-01-10');
  assert got = '1000.00/51.25', 'part of the month: ' || got;
  perform pg_temp.bill(t, cust, rep, '2022-02-03', work); perform pg_temp.bill(t, cust, rep2, '2022-01-03', work);
  assert pg_temp.earned(t, rep, '2022-02-01', '2022-02-28') = '1000.00/20.00', 'new month starts again';
  assert pg_temp.earned(t, rep2, '2022-01-01', '2022-01-31') = '1000.00/20.00', 'each person has their own ladder';
  assert (select bool_and(l.how = 'ladder') from hr.commission_lines(t, '2022-01-01', '2022-01-31') l), 'says it is a ladder';
  -- Lock in: whole months only; a later refund goes back at the rate it was paid
  perform pg_temp.refused(format('select hr.approve_commissions(%L, %L, %L, null)', t, '2022-01-01', '2022-01-10'), '%Pick whole months%');
  perform hr.approve_commissions(t, '2022-01-01', '2022-01-31', array[rep]);
  assert (select amount = 205 and lines->0->>'how' = 'ladder' from hr.commission_statements where tenant_id = t and user_id = rep), 'locked in';
  assert not exists (select 1 from hr.commission_catch_up(t, '2022-02-01', '2022-02-28')), 'nothing to put right';
  assert (analytics.cmc_build(t)->'totals'->>'under')::numeric = 0, 'check agrees';
  perform accounting.record_payment(t, a, null, bank, '2022-02-10', 1000, null);
  perform accounting.create_refund(t, a, '2022-02-11', 1000, bank, 'Back', null);
  got := (select sum(x.sale) || '/' || sum(x.commission) from hr.commission_catch_up(t, '2022-02-01', '2022-02-28') x);
  assert got = '-1000.00/-51.25', 'refund at the locked-in rate: ' || got;
  raise notice 'PASS ladder';

  -- 2 Fixed amounts: per invoice; paid in parts, it comes in parts; a refund takes its share back
  delete from hr.commission_statements where tenant_id = t; delete from hr.commission_rules where tenant_id = t;
  rule := hr.save_commission_rule(t, null, '{"applies_to":"invoices","pays":"fixed","fixed_amount":"25"}');
  got := pg_temp.earned(t, rep, '2022-02-01', '2022-02-28');
  assert got = '1000.00/25.00', 'per invoice: ' || got;
  b := pg_temp.bill(t, cust, rep, '2022-06-05', work);
  assert pg_temp.earned(t, rep, '2022-06-01', '2022-06-30') = '0/0', 'unpaid earns nothing';
  perform accounting.record_payment(t, b, null, bank, '2022-06-10', 400, null);
  assert pg_temp.earned(t, rep, '2022-06-01', '2022-06-30') = '400.00/10.00', 'part paid';
  perform accounting.record_payment(t, b, null, bank, '2022-07-10', 600, null);
  assert pg_temp.earned(t, rep, '2022-07-01', '2022-07-31') = '600.00/15.00', 'the rest';
  perform hr.approve_commissions(t, '2022-06-01', '2022-06-30', array[rep]);
  perform hr.approve_commissions(t, '2022-07-01', '2022-07-31', array[rep]);
  perform accounting.create_refund(t, b, '2022-08-02', 200, bank, 'Back', null);
  assert pg_temp.earned(t, rep, '2022-08-01', '2022-08-31') = '-200.00/-5.00', 'refund takes its share: ' || pg_temp.earned(t, rep, '2022-08-01', '2022-08-31');
  -- A sale that turns up in a locked-in month is paid by the same rule
  c := pg_temp.bill(t, cust, rep, '2022-07-15', work, bank);
  assert (select x.commission = 25 from hr.commission_catch_up(t, '2022-08-01', '2022-08-31') x), 'late sale at the fixed amount';
  -- Per unit on a product, less what came back, and only the product it names
  insert into inventory.items (tenant_id, name, sku, price) values (t, 'T9360 costed', 'T9360-A', 100) returning id into item;
  insert into inventory.items (tenant_id, name, sku, price) values (t, 'T9360 no cost', 'T9360-B', 100) returning id into nocost;
  update inventory.items set avg_cost = 60 where id = item;
  rule2 := hr.save_commission_rule(t, null, jsonb_build_object('applies_to', 'item', 'item_id', item, 'pays', 'fixed', 'fixed_amount', '3'));
  insert into commerce.orders (tenant_id, number, channel, status, payment_method, customer_name, currency, total, created_by, paid_at)
    values (t, 993601, 'pos', 'paid', 'register', 'Walk-in', accounting.base_currency(t), 600, rep2, '2022-03-05') returning id into q;
  insert into commerce.order_lines (tenant_id, order_id, position, item_id, name, quantity, unit_price, net, tax, total, returned)
    values (t, q, 1, item, 'Costed', 5, 100, 500, 0, 500, 1), (t, q, 2, nocost, 'No cost', 1, 100, 100, 0, 100, 0);
  got := pg_temp.earned(t, rep2, '2022-03-01', '2022-03-31');
  assert got = '500.00/12.00', '4 kept x 3: ' || got;
  raise notice 'PASS fixed amounts';

  -- 3 Profit: sale less cost. No cost recorded earns nothing and says so; a loss earns nothing
  delete from hr.commission_statements where tenant_id = t; delete from hr.commission_rules where tenant_id = t;
  rule := hr.save_commission_rule(t, null, '{"applies_to":"all","pays":"profit","rate_pct":"10"}');
  got := pg_temp.earned(t, rep2, '2022-03-01', '2022-03-31');
  assert got = '500.00/16.00', '4 x (100 - 60) at 10%: ' || got;
  assert (select count(*) = 1 from hr.commission_lines(t, '2022-03-01', '2022-03-31') l where l.how = 'no_cost' and l.commission = 0 and l.item = 'No cost'), 'no cost says so';
  update inventory.items set avg_cost = 150 where id = item;
  assert pg_temp.earned(t, rep2, '2022-03-01', '2022-03-31') = '500.00/0.00', 'a loss earns nothing';
  update inventory.items set avg_cost = 60 where id = item;
  -- An invoice: products with a cost, less a discount line; work without a cost is left out
  insert into inventory.locations (tenant_id, name) values (t, 'T9360') returning id into v;
  perform inventory.move_stock_at(t, item, v, 100, 5000, 'Opening', null, null, null);
  a := pg_temp.bill(t, cust, rep, '2022-04-05', jsonb_build_array(
    jsonb_build_object('description', 'Costed', 'item_id', item, 'location_id', v, 'quantity', 10, 'unit_price', 100),
    jsonb_build_object('description', 'Work', 'quantity', 1, 'unit_price', 300), jsonb_build_object('description', 'Discount', 'quantity', 1, 'unit_price', -50)));
  got := pg_temp.earned(t, rep, '2022-04-01', '2022-04-30');
  assert got = '1250.00/45.00', '(1,000 - 500 - 50) at 10%: ' || got || ' cost ' || (select -sum(cost) from inventory.movements where invoice_id = a);
  -- The cost is the one in the books for that invoice, not today's
  update inventory.items set avg_cost = 90 where id = item;
  assert pg_temp.earned(t, rep, '2022-04-01', '2022-04-30') = '1250.00/45.00', 'cost at the time of sale';
  -- Half paid earns half the profit
  b := pg_temp.bill(t, cust, rep, '2022-06-15', jsonb_build_array(jsonb_build_object('description', 'Costed', 'item_id', item, 'location_id', v, 'quantity', 2, 'unit_price', 100)));
  perform accounting.record_payment(t, b, null, bank, '2022-09-16', 100, null);
  got := pg_temp.earned(t, rep, '2022-09-01', '2022-09-30');
  assert got = '100.00/' || round((100 - (select -sum(cost) / 2 from inventory.movements where invoice_id = b)) * 0.1, 2), 'half paid: ' || got;
  raise notice 'PASS profit';

  -- 4 First-order bonus: once per customer, when the first invoice is paid in full, on top of the normal commission
  delete from hr.commission_rules where tenant_id = t;
  rule := hr.save_commission_rule(t, null, '{"applies_to":"invoices","rate_pct":"1"}');
  rule2 := hr.save_commission_rule(t, null, '{"applies_to":"first_order","pays":"fixed","fixed_amount":"50"}');
  assert not exists (select 1 from hr.commission_lines(t, '2020-01-01', '2030-01-01') l where l.kind = 'first_order'), 'not for months before the rule';
  update hr.commission_rules set bonus_from = '2022-06-01' where id = rule2;
  a := pg_temp.bill(t, cust2, rep, '2022-10-03', work);
  perform accounting.record_payment(t, a, null, bank, '2022-10-20', 400, null);
  assert not exists (select 1 from hr.commission_lines(t, '2022-10-01', '2022-10-31') l where l.kind = 'first_order'), 'part paid is not enough';
  perform accounting.record_payment(t, a, null, bank, '2022-10-25', 600, null);
  assert (select count(*) = 1 and sum(l.commission) = 50 and sum(l.sale) = 0 and min(l.item) = 'Second Ltd' and min(l.happened_on) = '2022-10-25' and bool_and(l.user_id = rep)
            from hr.commission_lines(t, '2022-10-01', '2022-10-31') l where l.kind = 'first_order'), 'bonus once';
  b := pg_temp.bill(t, cust2, rep, '2022-10-26', work, bank);
  assert (select count(*) = 1 from hr.commission_lines(t, '2022-10-01', '2022-10-31') l where l.kind = 'first_order'), 'the second one paid earns no bonus';
  assert pg_temp.earned(t, rep, '2022-10-01', '2022-10-31') = '2000.00/70.00', 'on top, without counting the sale twice';
  -- A general rule never pays the bonus, and a rule for the person beats the one for everyone
  q := hr.save_commission_rule(t, null, jsonb_build_object('user_id', rep, 'applies_to', 'first_order', 'pays', 'fixed', 'fixed_amount', '80'));
  update hr.commission_rules set bonus_from = '2022-06-01' where id = q;
  assert (select sum(l.commission) = 80 from hr.commission_lines(t, '2022-10-01', '2022-10-31') l where l.kind = 'first_order'), 'person first';
  delete from hr.commission_rules where id = q;
  -- Locked in, then the customer gets the money back: taken back once, even after the rule is gone; nothing if only the rule goes
  perform hr.approve_commissions(t, '2022-10-01', '2022-10-31', array[rep]);
  assert (select amount = 70 from hr.commission_statements where tenant_id = t and user_id = rep and period_from = '2022-10-01'), 'locked in with the bonus';
  update hr.commission_rules set active = false where id = rule2;
  assert not exists (select 1 from hr.commission_catch_up(t, '2022-11-01', '2022-11-30')), 'turning the rule off takes nothing back';
  j := analytics.cmc_build(t);
  assert (j->'totals'->>'over')::numeric = 0, 'the check does not call the bonus wrong: ' || (j->>'sentence');
  perform accounting.create_refund(t, a, '2022-11-05', 1000, bank, 'Back', null);
  assert (select count(*) = 1 and sum(x.commission) = -50 and sum(x.sale) = 0 from hr.commission_catch_up(t, '2022-11-01', '2022-11-30') x where x.kind = 'first_order'), 'bonus taken back';
  perform hr.approve_commissions(t, '2022-11-01', '2022-11-30', array[rep]);
  assert not exists (select 1 from hr.commission_catch_up(t, '2022-12-01', '2022-12-31') x where x.kind = 'first_order'), 'only once';
  -- Written off is not paid
  update hr.commission_rules set active = true where id = rule2;
  a := pg_temp.bill(t, cust3, rep2, '2022-12-03', work);
  perform accounting.record_payment(t, a, null, bank, '2022-12-04', 100, null);
  perform accounting.write_off_invoice(t, a, '2022-12-05', (select id from accounting.accounts where tenant_id = t and type = 'expense' order by code limit 1), 'Will not pay');
  assert not exists (select 1 from hr.commission_lines(t, '2022-12-01', '2022-12-31') l where l.kind = 'first_order'), 'written off earns no bonus';
  raise notice 'PASS first-order bonus';

  -- 5 With sales targets: a better ladder once the target is reached; the hint only speaks about plain rates
  delete from hr.commission_statements where tenant_id = t; delete from hr.commission_rules where tenant_id = t;
  perform hr.save_commission_rule(t, null, '{"applies_to":"invoices","rate_pct":"1"}');
  perform hr.save_commission_rule(t, null, '{"applies_to":"invoices","pays":"fixed","fixed_amount":"40","min_target_pct":"100"}');
  assert pg_temp.earned(t, rep, '2022-02-01', '2022-02-28') = '1000.00/10.00', 'no target yet: ' || pg_temp.earned(t, rep, '2022-02-01', '2022-02-28');
  insert into crm.targets (tenant_id, user_id, month, amount) values (t, rep, '2022-02-01', 900);
  assert pg_temp.earned(t, rep, '2022-02-01', '2022-02-28') = '1000.00/40.00', 'target reached';
  insert into crm.targets (tenant_id, user_id, month, amount) values (t, rep, date_trunc('month', current_date)::date, 900);
  assert hr.commission_outlook(t, rep)->>'next_rate' is null, 'no percentage hint for a fixed amount';
  raise notice 'PASS with sales targets';

  -- 5b What a review found: each of these paid someone wrongly
  delete from hr.commission_statements where tenant_id = t; delete from hr.commission_rules where tenant_id = t;
  set local session_replication_role = replica;
  delete from accounting.payments where tenant_id = t; delete from accounting.credit_notes where tenant_id = t; delete from accounting.invoices where tenant_id = t;
  delete from commerce.order_lines where tenant_id = t; delete from commerce.orders where tenant_id = t; delete from crm.targets where tenant_id = t; delete from inventory.movements where tenant_id = t and invoice_id is not null;
  update hr.commission_invoice_basis set from_date = '2021-12-01' where tenant_id = t and basis = 'sent';
  set local session_replication_role = origin;
  -- A ladder refund in a later month takes back what that sale earned, locked in or not, in one period or two
  rule := hr.save_commission_rule(t, null, '{"applies_to":"invoices","pays":"ladder","steps":[{"from":"0","rate":"2"},{"from":"1000","rate":"10"}]}');
  a := pg_temp.bill(t, cust, rep, '2022-07-05', '[{"description":"Work","quantity":1,"unit_price":10000}]', bank);
  assert pg_temp.earned(t, rep, '2022-07-01', '2022-07-31') = '10000.00/920.00', 'ladder on 10,000';
  perform accounting.create_refund(t, a, '2022-08-10', 10000, bank, 'Back', null);
  assert pg_temp.earned(t, rep, '2022-07-01', '2022-09-30') = '0.00/0.00', 'refunded in full earns nothing: ' || pg_temp.earned(t, rep, '2022-07-01', '2022-09-30');
  assert pg_temp.earned(t, rep, '2022-08-01', '2022-08-31') = '-10000.00/-920.00', 'the month of the refund on its own: ' || pg_temp.earned(t, rep, '2022-08-01', '2022-08-31');
  -- A refund does not lower the ladder of the month it happens in
  b := pg_temp.bill(t, cust, rep, '2022-08-05', '[{"description":"Work","quantity":1,"unit_price":2000}]', bank);
  assert pg_temp.earned(t, rep, '2022-08-01', '2022-08-31') = '-8000.00/-800.00', 'August sales at August''s ladder: ' || pg_temp.earned(t, rep, '2022-08-01', '2022-08-31');
  -- Same month: the refunded sale is out of the ladder altogether
  c := pg_temp.bill(t, cust, rep, '2022-08-06', '[{"description":"Work","quantity":1,"unit_price":5000}]', bank);
  perform accounting.create_refund(t, c, '2022-08-20', 5000, bank, 'Back', null);
  assert pg_temp.earned(t, rep, '2022-08-01', '2022-08-31') = '-8000.00/-800.00', 'as if it never was: ' || pg_temp.earned(t, rep, '2022-08-01', '2022-08-31');
  -- A sale that turns up in a locked-in month earns what it adds
  a := pg_temp.bill(t, cust, rep2, '2022-09-05', work, bank);
  perform hr.approve_commissions(t, '2022-09-01', '2022-09-30', array[rep2]);
  assert (select amount = 20 from hr.commission_statements where tenant_id = t and user_id = rep2), 'locked in 20';
  a := pg_temp.bill(t, cust, rep2, '2022-09-06', work, bank);
  got := (select x.sale || '/' || x.commission from hr.commission_catch_up(t, '2022-10-01', '2022-10-31') x where x.user_id = rep2);
  assert got = '1000.00/100.00', 'the month comes to 120, 20 was paid: ' || got;
  perform hr.approve_commissions(t, '2022-10-01', '2022-10-31', array[rep2]);
  assert not exists (select 1 from hr.commission_catch_up(t, '2022-11-01', '2022-11-30') x where x.user_id = rep2), 'put right once';
  raise notice 'PASS ladder refunds and late sales';

  -- A fixed amount per invoice stays one amount when the invoice is changed after locking in
  delete from hr.commission_statements where tenant_id = t; delete from hr.commission_rules where tenant_id = t;
  rule := hr.save_commission_rule(t, null, '{"applies_to":"invoices","pays":"fixed","fixed_amount":"25"}');
  a := pg_temp.bill(t, cust, rep, '2022-02-05', work);
  perform hr.approve_commissions(t, '2022-02-01', '2022-02-28', array[rep]);
  update accounting.invoices set line_items = '[{"description":"Work","quantity":1,"unit_price":3000}]' where id = a;
  assert (select coalesce(sum(x.commission), 0) = 0 from hr.commission_catch_up(t, '2022-03-01', '2022-03-31') x), 'one invoice, one amount';
  update accounting.invoices set status = 'void' where id = a;
  assert (select sum(x.commission) = -25 from hr.commission_catch_up(t, '2022-03-01', '2022-03-31') x), 'voided: all of it back';
  -- A free booking earns its fixed amount
  insert into scheduler.staff (tenant_id, user_id, display_name) values (t, rep2, 'Rep 2') on conflict do nothing;
  insert into scheduler.services (tenant_id, name, duration_minutes, price) values (t, 'T9360 free', 30, 0) returning id into q;
  insert into scheduler.bookings (tenant_id, service_id, staff_id, starts_at, ends_at, blocked_until, customer_name, location_type, source)
    select t, q, rep2, '2022-03-10 10:00+00', '2022-03-10 10:30+00', '2022-03-10 10:30+00', 'Someone', (select location_type from scheduler.services where id = q), 'staff';
  perform hr.save_commission_rule(t, null, '{"applies_to":"services","pays":"fixed","fixed_amount":"10"}');
  assert pg_temp.earned(t, rep2, '2022-03-01', '2022-03-31') = '0/10.00' or pg_temp.earned(t, rep2, '2022-03-01', '2022-03-31') = '0.00/10.00', 'free booking: ' || pg_temp.earned(t, rep2, '2022-03-01', '2022-03-31');
  raise notice 'PASS fixed amounts after changes, and free bookings';

  -- Profit: an order in another currency is converted before the cost comes off, or has no known profit; goods given away cost money
  delete from hr.commission_statements where tenant_id = t; delete from hr.commission_rules where tenant_id = t;
  perform hr.save_commission_rule(t, null, '{"applies_to":"all","pays":"profit","rate_pct":"10"}');
  update inventory.items set avg_cost = 60 where id = item;
  insert into commerce.orders (tenant_id, number, channel, status, payment_method, customer_name, currency, total, created_by, paid_at)
    values (t, 993602, 'pos', 'paid', 'register', 'Walk-in', 'XAF', 10000, rep2, '2022-03-20') returning id into q;
  insert into commerce.order_lines (tenant_id, order_id, position, item_id, name, quantity, unit_price, net, tax, total, returned) values (t, q, 1, item, 'Costed', 1, 10000, 10000, 0, 10000, 0);
  assert (select l.commission = 0 and l.how = 'no_cost' from hr.commission_lines(t, '2022-03-20', '2022-03-20') l where l.source = 'Shop order'), 'no rate, no guess';
  insert into accounting.invoices (tenant_id, customer_id, line_items, invoice_date, currency, exchange_rate) values (t, cust, '[{"description":"Costed","quantity":1,"unit_price":10000}]', '2022-03-20', 'XAF', 0.01) returning id into a;
  update accounting.invoices set status = 'sent' where id = a;
  update commerce.orders set invoice_id = a where id = q;
  assert (select l.commission = 4 from hr.commission_lines(t, '2022-03-20', '2022-03-20') l where l.source = 'Shop order'), '10,000 at 0.01 less 60, at 10%';
  insert into inventory.locations (tenant_id, name) values (t, 'T9360 van') returning id into q;
  insert into inventory.vans (tenant_id, name, location_id) values (t, 'T9360', q) returning id into v;
  perform inventory.move_stock_at(t, item, q, 100, 6000, 'Opening', null, null, null);
  a := pg_temp.bill(t, cust, null, '2022-03-25', jsonb_build_array(jsonb_build_object('description', 'Costed', 'item_id', item, 'location_id', q, 'quantity', 10, 'unit_price', 100),
    jsonb_build_object('description', 'Free: Costed', 'item_id', item, 'location_id', q, 'quantity', 2, 'unit_price', 0)));
  insert into inventory.van_sales (tenant_id, number, van_id, invoice_id, rep_user_id) values (t, 993601, v, a, rep2);
  got := (select string_agg(l.commission::text, ',') from hr.commission_lines(t, '2022-03-25', '2022-03-25') l);
  assert got = round((1000 - (select -sum(cost) from inventory.movements where invoice_id = a)) * 0.1, 2)::text, 'free goods lower the profit: ' || coalesce(got, 'nothing');
  raise notice 'PASS profit in another currency and with free goods';

  -- Bonus: starts when the rule becomes a bonus or is switched on, never before
  delete from hr.commission_statements where tenant_id = t; delete from hr.commission_rules where tenant_id = t;
  rule := hr.save_commission_rule(t, null, '{"applies_to":"invoices","rate_pct":"1"}');
  update hr.commission_rules set created_at = '2021-01-01' where id = rule;
  a := pg_temp.bill(t, cust2, rep, '2022-11-03', work, bank);
  perform hr.approve_commissions(t, '2022-11-01', '2022-11-30', array[rep]);
  perform hr.save_commission_rule(t, rule, '{"applies_to":"first_order","pays":"fixed","fixed_amount":"50"}');
  assert not exists (select 1 from hr.commission_catch_up(t, '2022-12-01', '2022-12-31') x where x.kind = 'first_order'), 'turned into a bonus: nothing for the past';
  update hr.commission_rules set bonus_from = '2022-01-01' where id = rule;
  perform hr.save_commission_rule(t, rule, '{"applies_to":"first_order","pays":"fixed","fixed_amount":"60"}');
  assert (select bonus_from = '2022-01-01' from hr.commission_rules where id = rule), 'a new amount keeps the start';
  perform hr.save_commission_rule(t, rule, '{"applies_to":"first_order","pays":"fixed","fixed_amount":"60","active":false}');
  perform hr.save_commission_rule(t, rule, '{"applies_to":"first_order","pays":"fixed","fixed_amount":"60","active":true}');
  assert (select bonus_from = '2022-01-01' from hr.commission_rules where id = rule), 'off and on within a month changes nothing';
  perform hr.save_commission_rule(t, rule, '{"applies_to":"first_order","pays":"fixed","fixed_amount":"60","active":false}');
  update hr.commission_rules set bonus_off = date_trunc('month', current_date)::date - 1 where id = rule;
  perform hr.save_commission_rule(t, rule, '{"applies_to":"first_order","pays":"fixed","fixed_amount":"60","active":false}');
  perform hr.save_commission_rule(t, rule, '{"applies_to":"first_order","pays":"fixed","fixed_amount":"60","active":true}');
  assert (select bonus_from = date_trunc('month', current_date)::date from hr.commission_rules where id = rule), 'switched on again a month later: from this month';
  -- Covering fewer people keeps the start, covering more does not
  update hr.commission_rules set bonus_from = '2022-01-01' where id = rule;
  perform hr.save_commission_rule(t, rule, jsonb_build_object('applies_to', 'first_order', 'pays', 'fixed', 'fixed_amount', '60', 'user_id', rep));
  assert (select bonus_from = '2022-01-01' from hr.commission_rules where id = rule), 'fewer people: same start';
  perform hr.save_commission_rule(t, rule, '{"applies_to":"first_order","pays":"fixed","fixed_amount":"60"}');
  assert (select bonus_from = date_trunc('month', current_date)::date from hr.commission_rules where id = rule), 'more people: from this month';
  -- Which invoice is the first
  delete from hr.commission_statements where tenant_id = t;
  update hr.commission_rules set bonus_from = '2022-01-01' where id = rule;
  a := pg_temp.bill(t, cust3, rep, '2022-12-01', work);
  perform accounting.create_credit_note(t, a, '2022-12-02', 1000, 'Wrong');
  b := pg_temp.bill(t, cust3, rep, '2022-12-03', work, bank);
  assert (select count(*) = 1 from hr.commission_lines(t, '2022-12-01', '2022-12-31') l where l.kind = 'first_order'), 'credited and sent again: the paid one counts';
  -- An older one that is paid with an earlier date after locking in does not move the bonus
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id, invoice_date) values (t, cust3, work, rep2, '2022-11-20') returning id into c;
  perform hr.approve_commissions(t, '2022-12-01', '2022-12-31', array[rep]);
  update accounting.invoices set status = 'sent' where id = c;
  perform accounting.record_payment(t, c, null, bank, '2022-11-25', 1000, null);
  assert not exists (select 1 from hr.commission_catch_up(t, '2023-01-01', '2023-01-31') x where x.kind = 'first_order')
     and not exists (select 1 from hr.commission_lines(t, '2022-11-01', '2022-11-30') l where l.kind = 'first_order' and l.item = 'Third Ltd'), 'a locked-in bonus stays where it is';
  -- Nobody is new at the till
  insert into accounting.customers (tenant_id, name) values (t, 'Walk-in customer') returning id into q;
  a := pg_temp.bill(t, q, rep, '2023-02-03', work, bank);
  assert not exists (select 1 from hr.commission_lines(t, '2023-02-01', '2023-02-28') l where l.kind = 'first_order'), 'walk-in is nobody''s first order';
  -- On a field job it goes to the technician, who earns on the sale
  insert into accounting.customers (tenant_id, name) values (t, 'Fourth Ltd') returning id into q;
  a := pg_temp.bill(t, q, rep, '2023-03-03', work, bank);
  insert into field.technicians (tenant_id, user_id, display_name) values (t, rep2, 'Tech') returning id into v;
  insert into field.jobs (tenant_id, number, title, customer_name, technician_id, status, invoice_id) values (t, 993601, 'Job', 'Fourth Ltd', v, 'completed', a);
  assert (select count(*) = 1 and bool_and(l.user_id = rep2) from hr.commission_lines(t, '2023-03-01', '2023-03-31') l where l.kind = 'first_order'), 'the technician gets it';
  raise notice 'PASS when a bonus starts and who gets it';

  -- 5c What a second review found: rules changed halfway, and refunds over more than one month
  delete from hr.commission_statements where tenant_id = t; delete from hr.commission_rules where tenant_id = t;
  rule := hr.save_commission_rule(t, null, '{"applies_to":"invoices","rate_pct":"1"}');
  a := pg_temp.bill(t, cust, rep, '2023-07-05', work); b := pg_temp.bill(t, cust, rep, '2023-07-05', work);
  perform accounting.record_payment(t, a, null, bank, '2023-07-10', 400, null);
  perform hr.approve_commissions(t, '2023-07-01', '2023-07-31', array[rep]);
  -- As it was locked in before 9360
  update hr.commission_statements x set lines = (select jsonb_agg(e - 'units' - 'how') from jsonb_array_elements(x.lines) e) where x.tenant_id = t;
  perform hr.save_commission_rule(t, rule, '{"applies_to":"invoices","pays":"fixed","fixed_amount":"25"}');
  perform accounting.record_payment(t, a, null, bank, '2023-08-10', 600, null);
  perform hr.approve_commissions(t, '2023-08-01', '2023-08-31', array[rep]);
  assert (select sum(x.amount) = 19 from hr.commission_statements x where x.tenant_id = t), '4 and 15';
  assert not exists (select 1 from hr.commission_catch_up(t, '2023-09-01', '2023-09-30')), 'an old statement is not paid again';
  update accounting.invoices set salesperson_id = rep2 where id = a;
  assert (select sum(x.commission) = -19 from hr.commission_catch_up(t, '2023-09-01', '2023-09-30') x where x.user_id = rep), 'half percentage, half fixed: exactly what was paid goes back';
  -- Paid, changed, paid again, refunded: nothing left
  delete from hr.commission_statements where tenant_id = t;
  a := pg_temp.bill(t, cust, rep, '2023-10-05', work, bank);
  perform hr.approve_commissions(t, '2023-10-01', '2023-10-31', array[rep]);
  update accounting.invoices set line_items = '[{"description":"Work","quantity":1,"unit_price":3000}]' where id = a;
  perform accounting.record_payment(t, a, null, bank, '2023-11-10', 2000, null);
  perform hr.approve_commissions(t, '2023-11-01', '2023-11-30', array[rep]);
  perform accounting.create_refund(t, a, '2023-12-10', 3000, bank, 'Back', null);
  got := (select sum(x.commission) from (select l.commission from hr.commission_lines(t, '2023-12-01', '2023-12-31') l where l.user_id = rep
    union all select u.commission from hr.commission_catch_up(t, '2023-12-01', '2023-12-31') u where u.user_id = rep) x);
  assert got::numeric = -25, 'one amount paid, one amount back: ' || got;
  raise notice 'PASS rules changed halfway through a sale';

  delete from hr.commission_statements where tenant_id = t; delete from hr.commission_rules where tenant_id = t;
  rule := hr.save_commission_rule(t, null, '{"applies_to":"invoices","pays":"ladder","steps":[{"from":"0","rate":"2"},{"from":"1000","rate":"10"}]}');
  -- A refund of money from a locked-in month and from this month
  a := pg_temp.bill(t, cust, rep, '2024-01-05', '[{"description":"Work","quantity":1,"unit_price":2000}]');
  perform accounting.record_payment(t, a, null, bank, '2024-01-10', 1000, null);
  perform hr.approve_commissions(t, '2024-01-01', '2024-01-31', array[rep]);
  perform accounting.record_payment(t, a, null, bank, '2024-02-10', 1000, null);
  b := pg_temp.bill(t, cust, rep, '2024-02-05', '[{"description":"Work","quantity":1,"unit_price":9000}]', bank);
  perform accounting.create_refund(t, a, '2024-02-20', 2000, bank, 'Back', null);
  got := pg_temp.earned(t, rep, '2024-02-01', '2024-02-29');
  assert abs(split_part(got, '/', 2)::numeric - 800) <= 0.02, '820 for the other sale, 20 back: ' || got;
  -- More money for a locked-in sale, dated in the locked-in month, earns what it adds, once
  delete from hr.commission_statements where tenant_id = t;
  a := pg_temp.bill(t, cust, rep, '2024-03-05', '[{"description":"Work","quantity":1,"unit_price":3000}]');
  perform accounting.record_payment(t, a, null, bank, '2024-03-10', 1000, null);
  perform hr.approve_commissions(t, '2024-03-01', '2024-03-31', array[rep]);
  perform accounting.record_payment(t, a, null, bank, '2024-03-20', 1000, null);
  got := (select x.sale || '/' || x.commission from hr.commission_catch_up(t, '2024-04-01', '2024-04-30') x where x.user_id = rep);
  assert got = '1000.00/100.00', 'the month comes to 120, 20 was paid: ' || got;
  perform hr.approve_commissions(t, '2024-04-01', '2024-04-30', array[rep]);
  assert not exists (select 1 from hr.commission_catch_up(t, '2024-05-01', '2024-05-31') x where x.user_id = rep), 'once';
  perform accounting.record_payment(t, a, null, bank, '2024-03-25', 1000, null);
  got := (select x.sale || '/' || x.commission from hr.commission_catch_up(t, '2024-05-01', '2024-05-31') x where x.user_id = rep);
  assert got = '1000.00/100.00', 'and again for the rest: ' || got;
  -- Two refunds in different months, nothing locked in
  delete from hr.commission_statements where tenant_id = t;
  a := pg_temp.bill(t, cust, rep, '2024-06-05', '[{"description":"Work","quantity":1,"unit_price":2000}]');
  perform accounting.record_payment(t, a, null, bank, '2024-06-10', 1000, null);
  perform accounting.record_payment(t, a, null, bank, '2024-07-10', 1000, null);
  b := pg_temp.bill(t, cust, rep, '2024-07-05', '[{"description":"Work","quantity":1,"unit_price":9000}]', bank);
  perform accounting.create_refund(t, a, '2024-07-20', 500, bank, 'Some back', null);
  perform accounting.create_refund(t, a, '2024-08-20', 1500, bank, 'The rest back', null);
  got := pg_temp.earned(t, rep, '2024-06-01', '2024-08-31');
  assert abs(split_part(got, '/', 2)::numeric - 824.21) <= 0.03, 'only the other sale is left: ' || got;
  -- The same, locked in month by month
  perform hr.approve_commissions(t, '2024-06-01', '2024-06-30', array[rep]);
  perform hr.approve_commissions(t, '2024-07-01', '2024-07-31', array[rep]);
  got := pg_temp.earned(t, rep, '2024-08-01', '2024-08-31');
  assert abs(split_part(got, '/', 2)::numeric + 65.79) <= 0.03, 'what was left of it: ' || got;
  raise notice 'PASS ladder over more than one month';

  -- A bonus that came with a correction stays when the rule changes
  delete from hr.commission_statements where tenant_id = t; delete from hr.commission_rules where tenant_id = t;
  rule := hr.save_commission_rule(t, null, '{"applies_to":"first_order","pays":"fixed","fixed_amount":"50"}');
  update hr.commission_rules set bonus_from = '2024-01-01' where id = rule;
  insert into hr.commission_statements (tenant_id, user_id, period_from, period_to, sales, amount, lines) values (t, rep, '2024-09-01', '2024-09-30', 0, 0, '[]');
  insert into accounting.customers (tenant_id, name) values (t, 'Fifth Ltd') returning id into q;
  a := pg_temp.bill(t, q, rep, '2024-09-05', work, bank);
  perform hr.approve_commissions(t, '2024-10-01', '2024-10-31', array[rep]);
  assert (select sum(x.amount) = 50 from hr.commission_statements x where x.tenant_id = t), 'the late bonus is paid';
  perform hr.save_commission_rule(t, rule, '{"applies_to":"services","rate_pct":"1"}');
  assert not exists (select 1 from hr.commission_catch_up(t, '2024-11-01', '2024-11-30') x where x.user_id = rep), 'and stays';
  raise notice 'PASS late bonus stays';

  -- 6 What the form refuses, and an older screen that knows none of this
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"all","pays":"points","rate_pct":"1"}'), 'Choose how%');
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"all","pays":"fixed","fixed_amount":"0"}'), 'Enter an amount%');
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"all","pays":"fixed"}'), 'Enter an amount%');
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"all","pays":"ladder","steps":[{"from":"0","rate":"2"}]}'), 'A ladder needs%');
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"all","pays":"ladder","steps":"x"}'), 'A ladder needs%');
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"all","pays":"ladder","steps":[{"from":"5","rate":"2"},{"from":"9","rate":"3"}]}'), 'The first step%');
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"all","pays":"ladder","steps":[{"from":"0","rate":"2"},{"from":"0","rate":"3"}]}'), 'Each step%');
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"all","pays":"ladder","steps":[{"from":"0","rate":"2"},{"from":"10","rate":"101"}]}'), 'Each step needs a rate%');
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"first_order","rate_pct":"5","pays":"percent"}'), 'A first-order bonus%');
  rule := hr.save_commission_rule(t, null, '{"applies_to":"all","pays":"ladder","steps":[{"from":"0","rate":"2"},{"from":"10","rate":"3"}]}');
  perform hr.save_commission_rule(t, rule, '{"applies_to":"all","rate_pct":"0","active":false}');
  assert (select pays = 'ladder' and jsonb_array_length(steps) = 2 and not active from hr.commission_rules where id = rule), 'an older screen keeps the ladder';
  perform hr.save_commission_rule(t, rule, '{"applies_to":"all","pays":"percent","rate_pct":"4"}');
  assert (select pays = 'percent' and steps is null and fixed_amount is null and rate_pct = 4 from hr.commission_rules where id = rule), 'back to a percentage';
  perform pg_temp.bill(t, cust, rep, '2022-02-03', work);
  r := hr.commission_report(t, '2022-02-01', '2022-02-28')::jsonb;
  assert (r->>'ways_to_pay')::boolean and r->'rules'->0 ? 'pays' and r->'rules'->0 ? 'steps' and r->'rules'->0 ? 'fixed_amount' and r->'staff'->0->'lines'->0 ? 'how', 'report has it';
  raise notice 'PASS form';

  -- 7 Who can do what
  perform pg_temp.act_as(rep);
  set local role authenticated;
  r := hr.commission_report(t, '2022-02-01', '2022-02-28')::jsonb;
  assert not (r->>'is_manager')::boolean and jsonb_array_length(r->'staff') = 1 and jsonb_array_length(r->'rules') = 0, 'own only';
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"all","pays":"fixed","fixed_amount":"5"}'), 'Only owners%');
  for got in select p.oid::regprocedure::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'hr' and p.proname in ('commission_lines', 'commission_sales', 'commission_catch_up', 'commission_invoice_sales', 'commission_rule_for', 'commission_bonuses', 'commission_cost', 'commission_invoice_profit', 'commission_ladder_pct', 'commission_worked', 'commission_locked', 'commission_item_cost')
  loop
    assert not has_function_privilege('authenticated', got, 'execute') and not has_function_privilege('anon', got, 'execute'), 'open to all: ' || got;
  end loop;
  reset role;
  raise notice 'PASS access of new functions';
end $$;
