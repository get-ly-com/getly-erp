-- Test for 8905. Run with scripts/test-8905.sh; everything rolls back.
create function pg_temp.act_as(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('request.jwt.claim.sub', p::text, true);
end $$;
create function pg_temp.refused(p_sql text, p_like text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then
    assert sqlerrm like p_like, format('expected %s, got %s', p_like, sqlerrm); return;
  end;
  assert false, 'should be refused: ' || p_sql;
end $$;

do $$
declare
  t uuid; boss uuid; rep uuid; viewer uuid; outsider uuid; cust uuid; bank uuid; rate uuid; v_line jsonb; r jsonb; n int;
  item1 uuid; van uuid; tech uuid; vline jsonb;
  a uuid; b uuid; c uuid; d uuid; q uuid; tier uuid; base uuid; st uuid; st2 uuid; emp uuid; run uuid;
  m0 date := date_trunc('month', current_date)::date; mend date := (date_trunc('month', current_date) + interval '1 month - 1 day')::date;
begin
  -- Existing companies earn exactly what they did
  assert not exists ((select * from before_fn except all
    select l.* from (select distinct tenant_id from hr.commission_rules) x cross join lateral hr.commission_lines(x.tenant_id, '2020-01-01', '2030-01-01') l)), 'old lines changed';
  assert (select count(*) from before_fn) = (select count(*) from (select distinct tenant_id from hr.commission_rules) x
    cross join lateral hr.commission_lines(x.tenant_id, '2020-01-01', '2030-01-01') l), 'line count changed';
  raise notice 'PASS existing commission unchanged (% lines)', (select count(*) from before_fn);

  select x.id into t from public.tenants x
   where exists (select 1 from accounting.accounts k where k.tenant_id = x.id and k.code = '1200')
     and not exists (select 1 from accounting.invoices i where i.tenant_id = x.id)
     and not exists (select 1 from crm.targets g where g.tenant_id = x.id) limit 1;
  assert t is not null, 'the test needs a company with accounts and no invoices';
  delete from public.tenant_members where tenant_id = t;
  select u[1], u[2], u[3], u[4] into boss, rep, viewer, outsider from (select array_agg(id) u from (select id from auth.users order by created_at limit 4) z) y;
  insert into public.tenant_members (tenant_id, user_id, role) values (t, boss, 'owner'), (t, rep, 'viewer'), (t, viewer, 'accountant');
  perform pg_temp.act_as(boss);
  insert into accounting.customers (tenant_id, name) values (t, 'Commission Test Ltd') returning id into cust;
  select id into bank from accounting.accounts where tenant_id = t and is_cash and is_active order by code limit 1;
  insert into accounting.tax_rates (tenant_id, name, rate) values (t, 'T8905', 10) returning id into rate;
  v_line := jsonb_build_array(jsonb_build_object('description', 'Work', 'quantity', 1, 'unit_price', 1000, 'tax_rate_id', rate));
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id) values (t, cust, v_line, rep) returning id into a;
  update accounting.invoices set status = 'sent' where id = a;
  base := hr.save_commission_rule(t, null, '{"applies_to":"all","rate_pct":"2"}');

  -- 1 Nothing is earned on invoices until it is turned on
  assert not exists (select 1 from hr.commission_lines(t, m0, mend)), 'off by default';
  -- 2 Paid: nothing until money arrives, then its share before tax; a refund takes it back, a write-off earns nothing
  perform hr.save_commission_invoices(t, 'paid', m0);
  assert not exists (select 1 from hr.commission_lines(t, m0, mend)), 'unpaid earns nothing';
  perform accounting.record_payment(t, a, null, bank, current_date, 550, null);
  assert (select sum(sale) = 500 and sum(commission) = 10 from hr.commission_lines(t, m0, mend)), 'half paid earns half';
  perform accounting.create_refund(t, a, current_date, 220, bank, 'Refund', null);
  assert (select sum(sale) = 300 and sum(commission) = 6 from hr.commission_lines(t, m0, mend)), 'refund takes its share back';
  perform accounting.write_off_invoice(t, a, current_date, (select id from accounting.accounts where tenant_id = t and type = 'expense' order by code limit 1), 'Will not pay');
  assert (select sum(sale) from hr.commission_lines(t, m0, mend)) = 300, 'write-off earns nothing';
  -- 3 Sent: the whole invoice at once, less refunds and write-offs
  perform hr.save_commission_invoices(t, 'sent', m0);
  assert (select sum(sale) from hr.commission_lines(t, m0, mend)) = 300, 'sent, less refund and write-off: ' || (select sum(sale) from hr.commission_lines(t, m0, mend));
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id) values (t, cust, v_line, rep) returning id into b;
  assert (select sum(sale) from hr.commission_lines(t, m0, mend)) = 300, 'draft earns nothing';
  update accounting.invoices set status = 'sent' where id = b;
  assert (select sum(sale) from hr.commission_lines(t, m0, mend)) = 1300, 'sent earns in full';
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id) values (t, cust, v_line, rep) returning id into c;
  update accounting.invoices set status = 'sent' where id = c;
  update accounting.invoices set status = 'void' where id = c;
  assert (select sum(sale) from hr.commission_lines(t, m0, mend)) = 1300, 'void earns nothing';
  raise notice 'PASS earning when paid and when sent';

  -- 4 One sale, one commission: an invoice behind a till order, van sale or booking is left to that line
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id) values (t, cust, v_line, rep) returning id into c;
  update accounting.invoices set status = 'sent' where id = c;
  assert (select sum(sale) from hr.commission_lines(t, m0, mend)) = 2300;
  insert into commerce.orders (tenant_id, number, channel, status, payment_method, customer_name, currency, total, created_by, invoice_id)
    values (t, 990005, 'pos', 'paid', 'register', 'Walk-in', accounting.base_currency(t), 1100, rep, c) returning id into q;
  assert (select count(*) from hr.commission_lines(t, m0, mend) where ref = (select invoice_number from accounting.invoices where id = c)) = 0, 'order invoice left out';
  delete from commerce.orders where id = q;
  insert into inventory.locations (tenant_id, name) values (t, 'T8905 van') returning id into q;
  insert into inventory.vans (tenant_id, name, location_id) values (t, 'T8905', q) returning id into q;
  insert into inventory.van_sales (tenant_id, number, van_id, invoice_id, rep_user_id) values (t, 990005, q, c, rep);
  assert (select count(*) = 1 and min(source) = 'Van sale' from hr.commission_lines(t, m0, mend) where ref = (select invoice_number from accounting.invoices where id = c)), 'van sale paid once';
  delete from inventory.van_sales where invoice_id = c;
  insert into scheduler.staff (tenant_id, user_id, display_name) values (t, rep, 'Rep') on conflict do nothing;
  insert into scheduler.services (tenant_id, name, duration_minutes, price) values (t, 'T8905', 30, 1000) returning id into q;
  insert into scheduler.bookings (tenant_id, service_id, staff_id, starts_at, ends_at, blocked_until, customer_name, location_type, source, invoice_id)
    select t, q, rep, now(), now() + interval '30 min', now() + interval '30 min', 'Walk-in',
           (select location_type from scheduler.services where id = q), 'staff', c returning id into d;
  assert (select count(*) from hr.commission_lines(t, m0, mend) where source like 'Invoice%' and ref = (select invoice_number from accounting.invoices where id = c)) = 0, 'booking invoice left out';
  delete from scheduler.bookings where id = d;
  -- A completed job pays its technician, not the salesperson as well
  insert into field.technicians (tenant_id, user_id, display_name) values (t, viewer, 'Tech') returning id into q;
  insert into field.jobs (tenant_id, number, title, customer_name, technician_id, status, invoice_id) values (t, 990005, 'Job', 'Walk-in', q, 'completed', c) returning id into d;
  assert (select count(*) = 1 and min(source) = 'Field job' from hr.commission_lines(t, m0, mend) where source = 'Field job' or ref = (select invoice_number from accounting.invoices where id = c)), 'job paid once';
  delete from field.jobs where id = d;
  update accounting.invoices set status = 'void' where id = c;
  raise notice 'PASS one sale, one commission';

  -- 5 Rates that need a share of the target. Paid + forecast this month: 300 + 1,000
  tier := hr.save_commission_rule(t, null, '{"applies_to":"all","rate_pct":"3","min_target_pct":"100"}');
  assert (select sum(commission) from hr.commission_lines(t, m0, mend)) = 26, 'no target, base rate';
  insert into crm.targets (tenant_id, user_id, month, amount) values (t, rep, m0, 2000);
  assert hr.commission_target_pct(t, rep, current_date) = 65, 'share: ' || hr.commission_target_pct(t, rep, current_date);
  assert (select sum(commission) from hr.commission_lines(t, m0, mend)) = 26, 'not reached, base rate';
  r := hr.commission_outlook(t, rep);
  assert (r->>'earned')::numeric = 26 and (r->>'rate')::numeric = 2 and (r->>'next_pct')::numeric = 100 and (r->>'next_rate')::numeric = 3
     and (r->>'next_needs')::numeric = 700, 'outlook: ' || r::text;
  update crm.targets set amount = 1300 where tenant_id = t;
  assert (select sum(commission) from hr.commission_lines(t, m0, mend)) = 39, 'reached, all of the month at 3%';
  assert hr.commission_outlook(t, rep)->>'next_pct' is null, 'nothing higher left';
  -- A rule for the person still beats one for everyone, target or not; a wider rule never beats a narrower one
  q := hr.save_commission_rule(t, null, jsonb_build_object('user_id', rep, 'applies_to', 'invoices', 'rate_pct', '1'));
  assert (select sum(commission) from hr.commission_lines(t, m0, mend)) = 13, 'person first';
  delete from hr.commission_rules where id = q;
  -- Editing from a screen that does not know target shares keeps it; clearing it works
  perform hr.save_commission_rule(t, tier, '{"applies_to":"all","rate_pct":"4"}');
  assert (select min_target_pct = 100 and rate_pct = 4 from hr.commission_rules where id = tier), 'share kept';
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"applies_to":"all","rate_pct":"4","min_target_pct":"0"}'), 'Enter a share%');
  perform pg_temp.refused(format('select hr.save_commission_rule(%L, null, %L)', t, '{"rate_pct":"4"}'), 'Choose what%');
  perform hr.save_commission_rule(t, tier, '{"applies_to":"all","rate_pct":"3","min_target_pct":"100"}');
  raise notice 'PASS target rates';

  -- A month that is not over cannot be locked in, and neither can part of one while a rule depends on the monthly target
  if mend > current_date then
    perform pg_temp.refused(format('select hr.approve_commissions(%L, %L, %L, null)', t, m0, mend), 'This period is not over yet%');
  end if;
  perform pg_temp.refused(format('select hr.approve_commissions(%L, %L, %L, null)', t, m0 - 10, m0 - 5), '%Pick whole months%');
  -- So move everything so far to the month before last
  m0 := (m0 - interval '1 month')::date;
  set local session_replication_role = replica;
  update accounting.invoices set invoice_date = m0 - 10 where tenant_id = t;
  update accounting.payments set payment_date = m0 - 10 where tenant_id = t;
  update accounting.credit_notes set credit_date = m0 - 10 where tenant_id = t;
  update crm.targets set month = (m0 - interval '1 month')::date where tenant_id = t;
  update hr.commission_invoice_basis set from_date = (m0 - interval '1 month')::date where tenant_id = t;
  set local session_replication_role = origin;
  mend := m0 - 1; m0 := date_trunc('month', mend)::date;

  -- 6 Lock in; a period that overlaps is refused, and so is changing the basis inside it
  assert (hr.approve_commissions(t, m0, mend, null)->>'statements')::int = 1, 'one statement';
  select id into st from hr.commission_statements where tenant_id = t;
  assert (select amount from hr.commission_statements where id = st) = 39;
  perform pg_temp.refused(format('select hr.approve_commissions(%L, %L, %L, null)', t, (m0 - interval '1 month')::date, mend), '%already have a statement%');
  perform pg_temp.refused(format('select hr.save_commission_invoices(%L, %L, %L)', t, 'paid', mend), 'Commission is already locked in%');
  perform pg_temp.refused(format('select hr.save_commission_invoices(%L, %L, %L)', t, 'monthly', mend + 1), 'Choose when%');
  -- Changing over next month: this month's invoice was paid for when sent, so its later payment earns nothing more
  perform hr.save_commission_invoices(t, 'paid', mend + 1);
  perform accounting.record_payment(t, b, null, bank, current_date, 1100, null);
  update accounting.payments set payment_date = mend + 5 where invoice_id = b;
  assert not exists (select 1 from hr.commission_lines(t, mend + 1, mend + 30)), 'not paid twice after changing over';
  assert (select sum(commission) from hr.commission_lines(t, m0, mend)) = 39, 'this month stays as it was';
  assert (analytics.cmc_build(t)->>'status') = 'clean', 'commission check agrees: ' || (analytics.cmc_build(t)->>'sentence');
  raise notice 'PASS locking in and changing over';

  -- 7 Through payroll
  perform pg_temp.refused(format('select hr.commission_pay_run(%L, array[%L]::uuid[], current_date)', t, st), 'Payroll cannot pay%');
  insert into hr.settings (tenant_id) values (t) on conflict do nothing;
  insert into hr.employees (tenant_id, employee_number, first_name, user_id, start_date) values (t, 990005, 'Rep', rep, '2024-01-01') returning id into emp;
  run := (hr.commission_pay_run(t, array[st], current_date)->>'run_id')::uuid;
  assert (select additions = 39 and employee_id = emp from hr.pay_lines where run_id = run), 'on the pay run';
  assert (select status = 'payable' and pay_run_id = run from hr.commission_statements where id = st), 'waiting on the run';
  perform pg_temp.refused(format('select hr.commission_pay_run(%L, array[%L]::uuid[], current_date)', t, st), 'Some of these%');
  -- The month's normal pay run can still be made
  perform hr.create_pay_run(t, current_date, current_date);
  perform pg_temp.refused(format('select hr.create_pay_run(%L, current_date, current_date)', t), 'There''s already a pay run%');
  perform pg_temp.refused(format('select hr.mark_commission_paid(%L, %L, null)', t, st), 'This statement is in a pay run%');
  perform hr.approve_commissions(t, m0, mend, null);
  assert (select count(*) = 1 from hr.commission_statements where tenant_id = t and pay_run_id = run), 're-locking leaves it alone';
  perform hr.delete_pay_run(t, run);
  assert (select status = 'payable' and pay_run_id is null from hr.commission_statements where id = st), 'deleted draft lets it go';
  run := (hr.commission_pay_run(t, array[st], current_date)->>'run_id')::uuid;
  update hr.pay_runs set status = 'approved' where id = run;
  -- Paid with the run even if the login was unlinked from the employee meanwhile
  update hr.employees set user_id = null where id = emp;
  update hr.pay_runs set status = 'paid', paid_on = current_date where id = run;
  update hr.employees set user_id = rep where id = emp;
  assert (select status = 'paid' and paid_on = current_date from hr.commission_statements where id = st), 'paid with the run';
  update hr.pay_runs set status = 'void' where id = run;
  assert (select status = 'payable' and pay_run_id is null and paid_on is null from hr.commission_statements where id = st), 'void puts it back';
  -- Taken off the run before it was paid
  run := (hr.commission_pay_run(t, array[st], current_date)->>'run_id')::uuid;
  delete from hr.pay_lines where run_id = run;
  update hr.pay_runs set status = 'approved' where id = run;
  update hr.pay_runs set status = 'paid' where id = run;
  assert (select status = 'payable' and pay_run_id is null from hr.commission_statements where id = st), 'not on the run, not paid';
  update hr.employees set employment_type = 'contractor' where id = emp;
  perform pg_temp.refused(format('select hr.commission_pay_run(%L, array[%L]::uuid[], current_date)', t, st), 'Payroll cannot pay%');
  update hr.employees set employment_type = 'full_time' where id = emp;
  raise notice 'PASS payroll';

  -- 8 Changes after locking in are put right on the next statement, once
  perform hr.mark_commission_paid(t, st, null);
  assert not exists (select 1 from hr.commission_catch_up(t, mend + 1, (mend + interval '1 month')::date - 3)), 'nothing to put right';
  delete from hr.commission_rules where id = tier;
  perform accounting.create_refund(t, b, mend + 5, 220, bank, 'Refund', null);
  assert (select count(*) = 1 and sum(sale) = -200 and sum(commission) = -6 from hr.commission_catch_up(t, mend + 1, (mend + interval '1 month')::date - 3)), 'refund at the locked-in rate';
  assert (hr.commission_report(t, mend + 1, (mend + interval '1 month')::date - 3)::jsonb->'staff'->0->>'commission')::numeric = -6, 'shown before locking in';
  perform hr.approve_commissions(t, mend + 1, (mend + interval '1 month')::date - 3, null);
  select id into st2 from hr.commission_statements where tenant_id = t and period_from = mend + 1;
  assert (select amount = 0 and carried = -6 and (select sum((e->>'commission')::numeric) from jsonb_array_elements(lines) e) = 0 from hr.commission_statements where id = st2), 'less than nothing is carried over';
  perform pg_temp.refused(format('select hr.commission_pay_run(%L, array[%L]::uuid[], current_date)', t, st2), 'Some of these%');
  -- Only the 3% rule that was deleted shows (1% of the 300 left on the first invoice), not the refund
  assert (select (x->>'over')::numeric = 3 and (x->>'under')::numeric = 0 and (x->>'refunded_or_gone')::numeric = 0 and (x->>'statements_not_adding_up')::int = 0
            from (select analytics.cmc_build(t)->'totals' x) q), 'check: ' || (analytics.cmc_build(t)->>'sentence');
  -- Locking in again changes nothing
  perform hr.approve_commissions(t, mend + 1, (mend + interval '1 month')::date - 3, null);
  assert (select amount = 0 and carried = -6 from hr.commission_statements where id = st2), 'same again';
  -- Another statement takes the balance over, whichever month it is for
  update hr.commission_invoice_basis set from_date = from_date - 200 where tenant_id = t and basis = 'sent';
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id, invoice_date) values (t, cust, v_line, rep, m0 - 5) returning id into d;
  update accounting.invoices set status = 'sent' where id = d;
  perform hr.approve_commissions(t, m0 - 20, m0 - 1, null);
  assert (select amount = 14 and carried = 6 from hr.commission_statements where tenant_id = t and period_from = m0 - 20), 'takes the balance over';
  assert (select sum(carried) from hr.commission_statements where tenant_id = t) = 0, 'nothing left open';
  -- Another salesperson: taken back from the first, given to the second
  update accounting.invoices set salesperson_id = viewer where id = b;
  assert (select count(*) = 1 and sum(sale) = -800 and sum(commission) = -24 from hr.commission_catch_up(t, m0 - 60, m0 - 40)), 'taken back once';
  assert (hr.approve_commissions(t, m0, mend, null)->>'statements')::int = 1, 'only the new person';
  assert (select amount from hr.commission_statements where tenant_id = t and user_id = viewer) = 16, 'given to the second';
  assert (select amount = 39 and status = 'paid' from hr.commission_statements where id = st), 'paid statement untouched';
  update accounting.invoices set salesperson_id = rep where id = b;
  assert not exists (select 1 from hr.commission_catch_up(t, m0 - 60, m0 - 40) x where x.user_id = rep), 'put back, nothing to take';
  -- One person's clash does not stop the others
  r := hr.approve_commissions(t, m0 - 40, m0 - 15, null)::jsonb;
  assert (r->>'statements')::int = 1 and jsonb_array_length(r->'skipped') = 0, 'only the second person has something: ' || r::text;
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id, invoice_date) values (t, cust, v_line, viewer, m0 - 5) returning id into d;
  update accounting.invoices set status = 'sent' where id = d;
  r := hr.approve_commissions(t, m0 - 14, m0 - 1, null)::jsonb;
  assert (r->>'statements')::int = 1 and jsonb_array_length(r->'skipped') = 1, 'one locked in, one skipped: ' || r::text;
  raise notice 'PASS put right later';

  -- Harder cases, for someone with no sales so far, in years of their own
  perform pg_temp.refused(format('select hr.approve_commissions(%L, %L, %L, null)', t, current_date, current_date), 'This period is not over yet%');
  insert into hr.commission_invoice_basis (tenant_id, from_date, basis) values (t, '2020-12-01', 'paid');
  -- Voided after locking in and paid again: adds up to nothing, but has to be on a statement
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id, invoice_date) values (t, cust, v_line, boss, '2021-01-05') returning id into d;
  update accounting.invoices set status = 'sent' where id = d;
  perform accounting.record_payment(t, d, null, bank, '2021-01-10', 1100, null);
  perform hr.approve_commissions(t, '2021-01-01', '2021-01-31', array[boss]);
  assert (select amount from hr.commission_statements where tenant_id = t and user_id = boss) = 20, 'January';
  update accounting.payments set payment_date = '2021-02-10' where invoice_id = d;
  perform hr.approve_commissions(t, '2021-02-01', '2021-02-28', array[boss]);
  assert (select amount = 0 and carried = 0 from hr.commission_statements where tenant_id = t and user_id = boss and period_from = '2021-02-01'), 'nothing to pay, but settled';
  assert not exists (select 1 from hr.commission_catch_up(t, '2021-03-01', '2021-03-31') x where x.user_id = boss), 'not taken back twice';
  -- A refund that drops the month below its target still takes back the 3% that was paid
  perform hr.save_commission_rule(t, null, jsonb_build_object('user_id', boss, 'applies_to', 'all', 'rate_pct', '3', 'min_target_pct', '100'));
  insert into crm.targets (tenant_id, user_id, month, amount) values (t, boss, '2021-03-01', 1000);
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id, invoice_date) values (t, cust, v_line, boss, '2021-03-05') returning id into d;
  update accounting.invoices set status = 'sent' where id = d;
  perform accounting.record_payment(t, d, null, bank, '2021-03-10', 1100, null);
  perform hr.approve_commissions(t, '2021-03-01', '2021-03-31', array[boss]);
  assert (select amount from hr.commission_statements where tenant_id = t and user_id = boss and period_from = '2021-03-01') = 30, 'March at 3%';
  perform accounting.create_refund(t, d, '2021-04-10', 1100, bank, 'Refund', null);
  assert hr.commission_target_pct(t, boss, '2021-03-01') < 100, 'share has dropped';
  assert (select sum(commission) from hr.commission_lines(t, '2021-04-01', '2021-04-30') l where l.user_id = boss) = -30, 'all of it is taken back';
  perform hr.approve_commissions(t, '2021-04-01', '2021-04-30', array[boss]);
  assert (select amount = 0 and carried = -30 from hr.commission_statements where tenant_id = t and user_id = boss and period_from = '2021-04-01'), 'April carried';
  -- A late payment on it earns at the rate it had, although nothing is left of the sale
  update accounting.payments set amount = 2200 where invoice_id = d;
  assert (select sale = 1000 and commission = 30 from hr.commission_catch_up(t, '2021-05-01', '2021-05-31') x where x.user_id = boss and x.source = 'Correction'), 'late payment at 3%';
  update accounting.payments set amount = 1100 where invoice_id = d;
  -- Paid before the day invoices started to earn
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id, invoice_date) values (t, cust, v_line, boss, '2020-12-02') returning id into d;
  update accounting.invoices set status = 'sent' where id = d;
  perform accounting.record_payment(t, d, null, bank, '2020-11-29', 1100, null);
  perform hr.approve_commissions(t, '2020-11-01', '2020-11-30', array[boss]);
  assert (select sales from hr.commission_statements where tenant_id = t and user_id = boss and period_from = '2020-11-01') = 1000, 'November holds it';
  assert not exists (select 1 from hr.commission_catch_up(t, '2021-05-01', '2021-05-31') x where x.user_id = boss and x.source = 'Correction'), 'not taken back';
  -- The rest of a month that was started before the target rule was made
  insert into hr.commission_statements (tenant_id, user_id, period_from, period_to, sales, amount) values (t, boss, '2021-06-01', '2021-06-07', 0, 0);
  perform hr.approve_commissions(t, '2021-06-08', '2021-06-30', array[boss]);
  perform pg_temp.refused(format('select hr.approve_commissions(%L, %L, %L, null)', t, '2021-06-09', '2021-06-30'), '%Pick whole months%');
  raise notice 'PASS harder cases';

  perform pg_temp.act_as(rep);
  assert (hr.commission_report(t, m0, mend)::jsonb->'staff'->0->>'target_pct')::numeric = 84, 'sees own share';
  perform pg_temp.act_as(boss);

  -- Van sales and field jobs wait for the money too, but only on invoices dated in a "paid" period. 2022, away from the rest.
  delete from crm.targets where tenant_id = t;
  delete from hr.commission_rules where tenant_id = t;
  perform hr.save_commission_rule(t, null, '{"applies_to":"all","rate_pct":"2"}');
  insert into inventory.items (tenant_id, name, sku) values (t, 'T8905 filter', 'T8905') returning id into item1;
  perform hr.save_commission_rule(t, null, jsonb_build_object('applies_to', 'item', 'item_id', item1, 'rate_pct', '10'));
  select id into van from inventory.vans where tenant_id = t and name = 'T8905';
  select location_id into q from inventory.vans where id = van;
  perform inventory.move_stock_at(t, item1, q, 5, 50, 'Test stock', null, null, null);
  select id into tech from field.technicians where tenant_id = t and user_id = viewer;
  delete from hr.commission_invoice_basis where tenant_id = t;
  insert into hr.commission_invoice_basis (tenant_id, from_date, basis) values (t, '2022-01-01', 'sent'), (t, '2022-02-01', 'paid'), (t, '2022-08-01', 'off');
  vline := jsonb_build_array(jsonb_build_object('description', 'Filter', 'quantity', 2, 'unit_price', 100, 'tax_rate_id', rate, 'item_id', item1, 'location_id', q),
                             jsonb_build_object('description', 'Hose', 'quantity', 1, 'unit_price', 800, 'tax_rate_id', rate));
  -- "sent" and "off": on the invoice date, as before; a foreign currency is converted
  insert into accounting.invoices (tenant_id, customer_id, line_items, invoice_date) values (t, cust, vline, '2022-01-10') returning id into d;
  update accounting.invoices set status = 'sent' where id = d;
  insert into inventory.van_sales (tenant_id, number, van_id, invoice_id, rep_user_id) values (t, 990010, van, d, boss);
  assert (select count(*) = 2 and sum(sale) = 1000 and sum(commission) = 36 and min(source) = 'Van sale' from hr.commission_lines(t, '2022-01-01', '2022-01-31')), 'sent: van earns unpaid';
  update accounting.invoices set invoice_date = '2022-08-10', currency = 'XAF', exchange_rate = 2 where id = d;
  assert (select sum(sale) = 2000 and sum(commission) = 72 and min(source) = 'Van sale' from hr.commission_lines(t, '2022-08-01', '2022-08-31')), 'off: van earns unpaid, converted';
  -- "paid": nothing until the money is there, then each product at its own rate, converted
  update accounting.invoices set invoice_date = '2022-02-10' where id = d;
  assert not exists (select 1 from hr.commission_lines(t, '2022-02-01', '2022-07-31')), 'paid: unpaid van sale earns nothing';
  perform accounting.record_payment(t, d, null, bank, '2022-02-20', 550, null, 2);
  assert (select count(*) = 2 and sum(sale) = 1000 and sum(commission) = 36 and min(source) = 'Van sale payment' and min(kind) = 'products'
            from hr.commission_lines(t, '2022-02-01', '2022-02-28')), 'half paid earns half';
  perform hr.approve_commissions(t, '2022-02-01', '2022-02-28', array[boss]);
  assert not exists (select 1 from hr.commission_catch_up(t, '2022-03-01', '2022-03-31')  x where x.user_id = boss and x.ref = (select invoice_number from accounting.invoices where id = d)), 'nothing to put right';
  -- A refund takes each product back at the rate it earned, even after the rule changed
  update hr.commission_rules set rate_pct = 1 where tenant_id = t and item_id = item1;
  perform accounting.create_refund(t, d, '2022-03-10', 550, bank, 'Refund', 2);
  assert (select count(*) = 2 and sum(sale) = -1000 and sum(commission) = -36 and min(source) = 'Van sale refund' from hr.commission_lines(t, '2022-03-01', '2022-03-31')), 'refund per product';
  update hr.commission_rules set rate_pct = 10 where tenant_id = t and item_id = item1;
  -- A payment that turns out not to be there is taken back once
  update accounting.payments set voided_at = now() where invoice_id = d;
  assert (select count(*) = 2 and sum(sale) = -1000 and sum(commission) = -36 and min(source) = 'Van sale correction'
            from hr.commission_catch_up(t, '2022-04-01', '2022-04-30') x where x.user_id = boss and x.source like 'Van sale%'), 'voided payment taken back per product';
  update accounting.payments set voided_at = null where invoice_id = d;
  -- What is locked in later at another rate leaves that refund as it was
  perform hr.approve_commissions(t, '2022-03-01', '2022-03-31', array[boss]);
  update hr.commission_rules set rate_pct = 1 where tenant_id = t and item_id = item1;
  perform accounting.record_payment(t, d, null, bank, '2022-04-20', 550, null, 2);
  perform hr.approve_commissions(t, '2022-04-01', '2022-04-30', array[boss]);
  assert (select sum(commission) = 18 from hr.commission_lines(t, '2022-04-01', '2022-04-30') l where l.user_id = boss), 'April at the new rate';
  assert (select sum(commission) = -36 from hr.commission_lines(t, '2022-03-01', '2022-03-31') l where l.user_id = boss), 'March refund unchanged';
  update hr.commission_rules set rate_pct = 10 where tenant_id = t and item_id = item1;
  -- A field job the same way, for its technician, and its invoice pays nobody else
  insert into accounting.invoices (tenant_id, customer_id, line_items, invoice_date, salesperson_id, currency, exchange_rate) values (t, cust, v_line, '2022-05-10', rep, 'XAF', 3) returning id into d;
  update accounting.invoices set status = 'sent' where id = d;
  insert into field.jobs (tenant_id, number, title, customer_name, technician_id, status, invoice_id) values (t, 990011, 'Boiler', 'Walk-in', tech, 'completed', d);
  assert not exists (select 1 from hr.commission_lines(t, '2022-05-01', '2022-05-31')), 'unpaid job earns nothing';
  perform accounting.record_payment(t, d, null, bank, '2022-05-20', 1100, null, 3);
  assert (select count(*) = 1 and sum(sale) = 3000 and sum(commission) = 60 and min(source) = 'Field job payment' and min(kind) = 'field' and bool_and(l.user_id = viewer)
            from hr.commission_lines(t, '2022-05-01', '2022-05-31') l), 'paid job, converted, technician only';
  -- Another technician after locking in: taken back from the first, given to the second
  perform hr.approve_commissions(t, '2022-05-01', '2022-05-31', array[viewer]);
  perform hr.approve_commissions(t, '2022-04-01', '2022-04-30', array[viewer]);
  insert into field.technicians (tenant_id, user_id, display_name) values (t, rep, 'Second') returning id into q;
  update field.jobs set technician_id = q where tenant_id = t and number = 990011;
  assert (select sum(sale) = -3000 and sum(commission) = -60 from hr.commission_catch_up(t, '2022-06-01', '2022-06-30') x where x.user_id = viewer and x.source = 'Field job correction'), 'taken back from the first';
  assert (select sum(commission) = 60 from hr.commission_lines(t, '2022-05-01', '2022-05-31') l where l.user_id = rep), 'given to the second';
  update accounting.invoices set invoice_date = '2022-08-20' where id = d;
  assert (select count(*) = 1 and sum(sale) = 3000 and min(source) = 'Field job' from hr.commission_lines(t, '2022-08-20', '2022-08-31')), 'off: job on its invoice date, converted';
  insert into hr.commission_invoice_basis (tenant_id, from_date, basis) values (t, m0, 'sent');
  raise notice 'PASS van and field sales wait for payment';

  -- 9 Who can do what
  perform pg_temp.act_as(rep);
  set local role authenticated;
  r := hr.commission_report(t, m0, mend)::jsonb;
  assert not (r->>'is_manager')::boolean and not (r->>'can_pay')::boolean and jsonb_array_length(r->'staff') = 1 and jsonb_array_length(r->'rules') = 0, 'own only';
  perform pg_temp.refused(format('select * from hr.commission_catch_up(%L, %L, %L)', t, m0, mend), '%permission denied%');
  assert hr.commission_outlook(t) is not null and hr.commission_outlook(t, boss) is null, 'own outlook only';
  perform pg_temp.refused(format('select hr.save_commission_invoices(%L, %L, %L)', t, 'off', mend + 1), 'Only owners%');
  perform pg_temp.refused(format('select hr.commission_pay_run(%L, array[%L]::uuid[], current_date)', t, st), 'Only owners%');
  perform pg_temp.refused(format('select * from hr.commission_lines(%L, %L, %L)', t, m0, mend), '%permission denied%');
  perform pg_temp.refused(format('select * from hr.commission_invoice_sales(%L, %L, %L)', t, m0, mend), '%permission denied%');
  perform pg_temp.refused(format('select hr.commission_target_pct(%L, %L, %L)', t, rep, m0), '%permission denied%');
  perform pg_temp.refused('select * from hr.commission_invoice_basis', '%permission denied%');
  perform pg_temp.refused(format('select hr.commission_basis(%L, %L)', t, m0), '%permission denied%');
  perform pg_temp.act_as(outsider);
  perform pg_temp.refused(format('select hr.commission_outlook(%L)', t), '%not in this company%');
  perform pg_temp.refused(format('select hr.save_commission_invoices(%L, %L, %L)', t, 'off', mend + 1), 'Only owners%');
  reset role;
  raise notice 'PASS access';
end $$;
