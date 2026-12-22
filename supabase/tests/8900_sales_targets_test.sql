-- Test for 8900. Everything runs in one transaction and rolls back. Run from the repo root:
--   (echo 'begin;'; cat supabase/migrations/8900_sales_targets.sql supabase/tests/8900_sales_targets_test.sql; echo 'rollback;') \
--     | docker exec -i supabase_db_getly-localtest psql -q -U postgres -v ON_ERROR_STOP=1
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
create temp table ctx (t uuid, boss uuid, rep uuid, viewer uuid, outsider uuid, cust uuid, bank uuid, rate uuid);
grant select on ctx to authenticated;

do $$
declare
  c ctx; r jsonb; p jsonb; a uuid; b uuid; d uuid; e uuid; f uuid; q uuid; deal uuid; deal2 uuid; st uuid; n int; before_je int;
  y int := extract(year from current_date)::int; m int := extract(month from current_date)::int; v_line jsonb;
begin
  -- A company with a chart of accounts and no sales, given three people of its own; the transaction rolls back
  select x.id into c.t from public.tenants x
   where exists (select 1 from accounting.accounts k where k.tenant_id = x.id and k.code = '1200')
     and not exists (select 1 from accounting.invoices i where i.tenant_id = x.id)
     and not exists (select 1 from crm.targets g where g.tenant_id = x.id) limit 1;
  assert c.t is not null, 'the test needs a company with accounts and no invoices';
  delete from public.tenant_members where tenant_id = c.t;
  select u[1], u[2], u[3], u[4] into c.boss, c.rep, c.viewer, c.outsider
    from (select array_agg(id) u from (select id from auth.users order by created_at limit 4) z) y;
  insert into public.tenant_members (tenant_id, user_id, role) values (c.t, c.boss, 'owner'), (c.t, c.rep, 'admin'), (c.t, c.viewer, 'viewer');
  perform pg_temp.act_as(c.boss);
  insert into accounting.customers (tenant_id, name) values (c.t, 'Target Test Ltd') returning id into c.cust;
  select id into c.bank from accounting.accounts where tenant_id = c.t and is_cash and is_active order by code limit 1;
  insert into accounting.tax_rates (tenant_id, name, rate) values (c.t, 'T8900', 10) returning id into c.rate;
  insert into ctx values (c.*);
  v_line := jsonb_build_array(jsonb_build_object('description', 'Work', 'quantity', 1, 'unit_price', 1000, 'tax_rate_id', c.rate));

  -- 1 Saving an invoice yourself credits you
  set local role authenticated;
  insert into accounting.invoices (tenant_id, customer_id, line_items) values (c.t, c.cust, v_line) returning id into a;
  reset role;
  assert (select salesperson_id from accounting.invoices where id = a) = c.boss, 'creator is credited';
  -- 2 ... unless you name someone; outsiders are refused
  set local role authenticated;
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id) values (c.t, c.cust, v_line, c.rep) returning id into b;
  reset role;
  assert (select salesperson_id from accounting.invoices where id = b) = c.rep, 'named person is credited';
  perform pg_temp.refused(format('update accounting.invoices set salesperson_id = %L where id = %L', c.outsider, a), '%someone in this company%');
  -- 3 An automatic invoice credits nobody
  insert into accounting.invoices (tenant_id, customer_id, line_items) values (c.t, c.cust, v_line) returning id into d;
  assert (select salesperson_id from accounting.invoices where id = d) is null, 'automatic invoice stays blank';
  -- An accountant may credit a blank invoice or give away their own, not take someone else's
  update public.tenant_members set role = 'accountant' where tenant_id = c.t and user_id = c.viewer;
  perform pg_temp.act_as(c.viewer);
  set local role authenticated;
  perform pg_temp.refused(format('update accounting.invoices set salesperson_id = %L where id = %L', c.viewer, b), 'Only an owner or admin%');
  perform pg_temp.refused(format('update accounting.invoices set salesperson_id = null where id = %L', b), 'Only an owner or admin%');
  update accounting.invoices set salesperson_id = c.viewer where id = d;
  update accounting.invoices set salesperson_id = null where id = d;
  reset role;
  assert (select salesperson_id from accounting.invoices where id = d) is null, 'their own credit can be given up';
  update public.tenant_members set role = 'viewer' where tenant_id = c.t and user_id = c.viewer;
  perform pg_temp.act_as(c.boss);
  -- A deleted draft of someone who left can come back; saving one for them by hand cannot
  perform set_config('core.recycle_restore', 'on', true);
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id) values (c.t, c.cust, v_line, c.outsider) returning id into e;
  set local role authenticated;
  perform pg_temp.refused(format('insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id) values (%L, %L, %L, %L)', c.t, c.cust, v_line, c.outsider), '%someone in this company%');
  reset role;
  perform set_config('core.recycle_restore', '', true);
  delete from accounting.invoices where id = e;
  raise notice 'PASS credit rules';

  -- 4 Drafts count as nothing; sent counts as forecast before tax
  r := crm.sales_targets_year(c.t, y);
  assert r->'actuals' = '[]'::jsonb, 'drafts are not counted: ' || (r->'actuals')::text;
  update accounting.invoices set status = 'sent' where id in (a, b, d);
  -- Part paid: 550 of 1,100 is half, so 500 paid and 500 forecast
  perform accounting.record_payment(c.t, b, null, c.bank, current_date, 550, null);
  r := crm.sales_targets_year(c.t, y);
  select x into p from jsonb_array_elements(r->'actuals') x where x->>'user_id' = c.rep::text;
  assert (p->>'paid')::numeric = 500 and (p->>'forecast')::numeric = 500 and (p->>'month')::int = m, 'part paid: ' || p::text;
  assert (r->'unassigned'->>'count')::int = 1 and (r->'unassigned'->>'amount')::numeric = 1000, 'unassigned listed: ' || (r->'unassigned')::text;
  raise notice 'PASS part paid, before tax';

  -- 5 Changing the salesperson on a sent, part-paid invoice moves the credit and leaves the ledger alone
  select count(*) into before_je from accounting.journal_entries where tenant_id = c.t;
  update accounting.invoices set salesperson_id = c.viewer where id = b;
  assert (select count(*) from accounting.journal_entries where tenant_id = c.t) = before_je, 'ledger untouched';
  assert (select status from accounting.invoices where id = b) = 'partial', 'status untouched';
  r := crm.sales_targets_year(c.t, y);
  assert not exists (select 1 from jsonb_array_elements(r->'actuals') x where x->>'user_id' = c.rep::text), 'credit left the first person';
  assert exists (select 1 from jsonb_array_elements(r->'actuals') x where x->>'user_id' = c.viewer::text and (x->>'paid')::numeric = 500), 'and reached the second';
  update accounting.invoices set salesperson_id = c.rep where id = b;
  raise notice 'PASS changed salesperson';

  -- 6 A refund takes the money back out of paid, and is not owed again
  perform accounting.create_refund(c.t, b, current_date, 220, c.bank, 'Refund', null);
  r := crm.sales_targets_year(c.t, y);
  select x into p from jsonb_array_elements(r->'actuals') x where x->>'user_id' = c.rep::text;
  assert (p->>'paid')::numeric = 300 and (p->>'forecast')::numeric = 500, 'refunded: ' || p::text;
  -- 7 A write-off is neither paid nor forecast
  perform accounting.write_off_invoice(c.t, b, current_date, (select id from accounting.accounts where tenant_id = c.t and type = 'expense' order by code limit 1), 'Will not pay');
  r := crm.sales_targets_year(c.t, y);
  select x into p from jsonb_array_elements(r->'actuals') x where x->>'user_id' = c.rep::text;
  assert (p->>'paid')::numeric = 300 and (p->>'forecast')::numeric = 0, 'written off: ' || p::text;
  -- 8 Void counts as nothing; another currency is turned into the main one
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id) values (c.t, c.cust, v_line, c.rep) returning id into e;
  update accounting.invoices set status = 'sent' where id = e;
  update accounting.invoices set status = 'void' where id = e;
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id, currency, exchange_rate)
    values (c.t, c.cust, v_line, c.rep, case when accounting.base_currency(c.t) = 'JPY' then 'CHF' else 'JPY' end, 2) returning id into f;
  update accounting.invoices set status = 'sent' where id = f;
  r := crm.sales_targets_year(c.t, y);
  select x into p from jsonb_array_elements(r->'actuals') x where x->>'user_id' = c.rep::text;
  assert (p->>'paid')::numeric = 300 and (p->>'forecast')::numeric = 2000, 'void and currency: ' || p::text;
  raise notice 'PASS refund, write-off, void, currency';

  -- 9 A quote's invoice credits the deal owner, not whoever accepted it
  select s.id into st from crm.stages s where s.tenant_id = c.t and s.kind = 'open' and s.probability > 0 order by s.probability limit 1;
  if st is null then
    insert into crm.pipelines (tenant_id, name) values (c.t, 'T8900') returning id into st;
    insert into crm.stages (tenant_id, pipeline_id, name, position, probability, kind) values (c.t, st, 'Won', 2, 100, 'won');
    insert into crm.stages (tenant_id, pipeline_id, name, position, probability) values (c.t, st, 'Quote', 1, 50) returning id into st;
  end if;
  insert into crm.companies (tenant_id, name) values (c.t, 'Target Test Co') returning id into q;
  insert into crm.deals (tenant_id, title, value, stage_id, owner_id, company_id) values (c.t, 'Quoted', 700, st, c.viewer, q) returning id into deal;
  q := crm.save_quote(c.t, null, deal, null, q, current_date, null, 30,
        '[{"description":"Work","quantity":1,"unit_price":700}]'::jsonb, null);
  perform crm.set_quote_status(c.t, q, 'sent');
  a := crm.accept_quote(c.t, q);
  assert (select salesperson_id from accounting.invoices where id = a) = c.viewer, 'deal owner is credited';
  -- ... and a till sale credits the person who rang it up
  insert into commerce.orders (tenant_id, number, channel, status, payment_method, customer_name, currency, total, created_by)
    values (c.t, 990001, 'pos', 'paid', 'register', 'Walk-in', accounting.base_currency(c.t), 1100, c.viewer) returning id into q;
  update commerce.orders set invoice_id = d where id = q;
  assert (select salesperson_id from accounting.invoices where id = d) = c.viewer, 'cashier is credited';
  -- ... and a van sale credits its rep
  insert into accounting.invoices (tenant_id, customer_id, line_items) values (c.t, c.cust, v_line) returning id into e;
  insert into inventory.locations (tenant_id, name) values (c.t, 'T8900 van') returning id into q;
  insert into inventory.vans (tenant_id, name, location_id) values (c.t, 'T8900', q) returning id into q;
  insert into inventory.van_sales (tenant_id, number, van_id, invoice_id, rep_user_id) values (c.t, 990001, q, e, c.viewer);
  assert (select salesperson_id from accounting.invoices where id = e) = c.viewer, 'van rep is credited';
  raise notice 'PASS quote, till and van credit';

  -- 10 Saving targets: only the people sent change, months only inside the year
  insert into crm.targets (tenant_id, user_id, month, amount) values (c.t, c.boss, make_date(y, 1, 1), 5), (c.t, c.rep, make_date(y - 1, 12, 1), 7);
  perform crm.save_sales_targets(c.t, y, jsonb_build_array(
    jsonb_build_object('user_id', c.rep, 'months', (select jsonb_agg(case when g = m then 10000 end order by g) from generate_series(1, 12) g)),
    jsonb_build_object('user_id', null, 'months', (select jsonb_agg(100.555 order by g) from generate_series(1, 12) g))));
  select count(*) into n from crm.targets where tenant_id = c.t;
  assert n = 15, format('2 kept + 1 + 12, got %s', n);
  assert (select sum(amount) from crm.targets where tenant_id = c.t and user_id is null) = 1206.72, 'rounded to cents';
  perform pg_temp.refused(format('select crm.save_sales_targets(%L, %s, %L)', c.t, y, jsonb_build_array(jsonb_build_object('user_id', c.outsider, 'months', '[1,null,null,null,null,null,null,null,null,null,null,null]'::jsonb))), '%outside this company%');
  perform pg_temp.refused(format('select crm.save_sales_targets(%L, %s, %L)', c.t, y, '[{"user_id":null,"months":[-5,null,null,null,null,null,null,null,null,null,null,null]}]'), 'Enter targets%');
  perform pg_temp.refused(format('select crm.save_sales_targets(%L, %s, %L)', c.t, y, '[{"user_id":null,"months":[1]}]'), '%12 months%');
  perform crm.save_target_settings(c.t, 'quarter', 80, 50);
  assert crm.sales_targets_year(c.t, y)->'settings'->>'default_period' = 'quarter', 'settings kept';
  perform pg_temp.refused(format('select crm.save_target_settings(%L, %L, 50, 80)', c.t, 'month'), '%must be lower%');
  raise notice 'PASS saving targets and settings';

  -- 11 The plan: 10,000 target, 300 paid + 2,000 owed, 1,000 draft, so deals must bring 6,700
  insert into accounting.invoices (tenant_id, customer_id, line_items, salesperson_id) values (c.t, c.cust, v_line, c.rep);
  insert into crm.deals (tenant_id, title, value, stage_id, owner_id) values (c.t, 'Big', 5000, st, c.rep), (c.t, 'Middle', 1500, st, c.rep), (c.t, 'Small', 900, st, c.rep), (c.t, 'Spare', 100, st, c.rep);
  p := crm.target_plan(c.t, c.rep);
  assert (p->>'gap')::numeric = 7700 and (p->>'send_total')::numeric = 1000 and (p->>'collect_total')::numeric = 2000, 'gap: ' || p::text;
  assert jsonb_array_length(p->'close') = 3 and (p->>'close_total')::numeric = 7400 and (p->>'missing')::numeric = 0, 'only the deals needed: ' || (p->'close')::text;
  assert (p->>'pct_if_done')::numeric = 107, 'finish: ' || (p->>'pct_if_done');
  update crm.deals set owner_id = null where tenant_id = c.t and title = 'Big';
  p := crm.target_plan(c.t, c.rep);
  assert (p->>'missing')::numeric = 4200, 'says what is still missing: ' || p::text;
  assert crm.target_plan(c.t, c.viewer)->>'target' is null, 'no target, no plan';
  raise notice 'PASS plan';

  -- 12 Who sees what
  perform pg_temp.act_as(c.viewer);
  set local role authenticated;
  r := crm.sales_targets_year(c.t, y);
  assert r->>'scope' = 'own' and jsonb_array_length(r->'people') = 1 and jsonb_array_length(r->'targets') = 0, 'viewer sees only themselves: ' || r::text;
  assert not (r->>'can_edit')::boolean and (r->'unassigned'->>'count')::int = 0, 'viewer cannot edit or see unassigned';
  perform pg_temp.refused(format('select crm.target_plan(%L, %L)', c.t, c.rep), '%only see your own%');
  perform pg_temp.refused(format('select crm.save_sales_targets(%L, %s, %L)', c.t, y, '[]'), '%');
  perform pg_temp.refused(format('select crm.save_target_settings(%L, %L, 90, 60)', c.t, 'month'), '%');
  perform pg_temp.refused('select * from crm.target_settings', '%permission denied%');
  perform pg_temp.refused(format('select * from crm.st8900_invoices(%L, current_date, current_date)', c.t), '%permission denied%');
  -- A company rule that keeps someone out keeps them out here too
  reset role;
  insert into access.policy (tenant_id, ip_allow) values (c.t, '{10.1.1.1}')
    on conflict (tenant_id) do update set ip_allow = excluded.ip_allow;
  perform set_config('request.headers', '{"x-forwarded-for":"203.0.113.9"}', true);
  set local role authenticated;
  perform pg_temp.refused(format('select crm.sales_targets_year(%L, %s)', c.t, y), 'You do not have access%');
  perform pg_temp.refused(format('select crm.target_plan(%L)', c.t), 'You do not have access%');
  perform set_config('request.headers', '', true);
  perform pg_temp.act_as(c.outsider);
  perform pg_temp.refused(format('select crm.sales_targets_year(%L, %s)', c.t, y), '%not in this company%');
  perform pg_temp.refused(format('select crm.target_plan(%L)', c.t), '%not in this company%');
  reset role;
  raise notice 'PASS access';
end $$;
