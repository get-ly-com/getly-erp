-- Test for 9160 to 9162. Everything runs in one transaction and rolls back. Run from the repo root:
--   (echo 'begin;'; cat supabase/migrations/916[0-2]_*.sql supabase/tests/9160_9162_purchasing_gaps_test.sql; echo 'rollback;') \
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
-- The test database has no email key; pretend it is connected. Nothing is sent: the queue is only read here.
create or replace function accounting.email_connected() returns boolean language sql stable security definer set search_path to '' as $$ select true $$;

do $$
declare
  t uuid; boss uuid := gen_random_uuid(); owner2 uuid := gen_random_uuid(); admin1 uuid := gen_random_uuid(); staff uuid := gen_random_uuid();
  viewer uuid := gen_random_uuid(); outsider uuid := gen_random_uuid();
  exp uuid; vend uuid; vend2 uuid; other uuid; po uuid; po2 uuid; rfq uuid; it uuid; tok text; r jsonb; d jsonb; b text; f uuid; e accounting.receipt_emails; o accounting.purchase_orders;
  sig text := 'data:image/png;base64,iVBORw0KGgo=';
begin
  select z.id into t from public.tenants z where exists (select 1 from accounting.accounts k where k.tenant_id = z.id and k.code = '1400')
    and not coalesce(demo.is_demo_tenant(z.id), false) order by z.created_at limit 1;
  assert t is not null, 'the test needs a company with accounts';
  insert into auth.users (id, email) select u, u || '@test.local' from unnest(array[boss, owner2, admin1, staff, viewer, outsider]) u;
  delete from public.tenant_members where tenant_id = t;
  insert into public.tenant_members (tenant_id, user_id, role) values (t, boss, 'owner'), (t, admin1, 'admin'), (t, staff, 'accountant'), (t, viewer, 'viewer');
  select id into exp from accounting.accounts where tenant_id = t and type = 'expense' and not is_cash limit 1;
  insert into accounting.vendors (tenant_id, name, email) values (t, 'Acme Paper', 'sales@acme.test') returning id into vend;
  insert into accounting.vendors (tenant_id, name) values (t, 'Beta Supplies') returning id into vend2;
  insert into accounting.vendors (tenant_id, name, email) values (t, 'Not asked', 'x@y.test') returning id into other;

  -- 9160: discount, shipping, details ------------------------------------------------------------------------------------
  perform pg_temp.act_as(staff);
  po := accounting.save_purchase_order_full(t, null, vend, current_date, null, null, null, jsonb_build_array(
      jsonb_build_object('description', 'Paper', 'account_id', exp, 'quantity', '10', 'unit_price', '1', 'list_price', '20', 'discount_pct', '12.5'),
      jsonb_build_object('description', 'Ink', 'account_id', exp, 'quantity', '2', 'unit_price', '30'),
      jsonb_build_object('description', 'Shipping', 'account_id', exp, 'quantity', '5', 'unit_price', '15', 'kind', 'shipping')),
    'Ring first', '{"ship_to":" 1 Dock Road ","payment_terms":"30 days","incoterm":"dap","incoterm_place":"Leeds","terms":"No substitutes","tags":["Office","office"," Urgent ",""]}');
  select * into o from accounting.purchase_orders where id = po;
  assert o.amount = 250, 'net 175 + 60 + shipping 15, whatever price the browser sent: ' || o.amount;
  assert o.line_items->0->>'unit_price' = '17.5' and o.line_items->2->>'quantity' = '1', 'server works out the net price and one shipping fee';
  assert o.ship_to = '1 Dock Road' and o.incoterm = 'DAP' and o.tags = array['Office', 'Urgent'], 'details trimmed, tags once: ' || o.tags::text;
  d := accounting.document_purchase_order(t, po);
  assert (d->>'discount')::numeric = 25 and (d->>'shipping')::numeric = 15 and (d->>'subtotal')::numeric = 250 and (d->>'tax')::numeric = 0, 'document totals: ' || d::text;
  assert (d->'lines'->0->>'list_price')::numeric = 20 and (d->'lines'->2->>'shipping')::boolean and d->'lines'->1->>'discount_pct' is null, 'document lines';
  assert (accounting.order_form_options(t)->'tags') = '["Office", "Urgent"]'::jsonb, 'tags offered again';
  -- Editing without details clears them; the old save keeps them
  perform accounting.save_purchase_order(t, po, vend, current_date, null, null, null, o.line_items, 'Ring first');
  assert (select ship_to from accounting.purchase_orders where id = po) = '1 Dock Road', 'the old save leaves the details alone';
  perform pg_temp.refused(format('select accounting.save_purchase_order_full(%L, null, %L, current_date, null, null, null, %L, null, null)', t, vend,
    jsonb_build_array(jsonb_build_object('description', 'x', 'account_id', exp, 'quantity', '1', 'list_price', '5', 'discount_pct', '101'))), 'A discount must be%');
  perform pg_temp.refused(format('select accounting.save_purchase_order_full(%L, null, %L, current_date, null, null, null, %L, null, null)', t, vend,
    jsonb_build_array(jsonb_build_object('description', 'x', 'account_id', exp, 'quantity', '1', 'unit_price', '5', 'discount_pct', '10'))), 'Enter the price before%');
  perform pg_temp.refused(format('select accounting.save_purchase_order_full(%L, null, %L, current_date, null, null, null, %L, null, ''{"incoterm":"ABC"}'')', t, vend, o.line_items), 'Choose delivery terms%');
  perform pg_temp.refused(format('select accounting.save_purchase_order_full(%L, null, %L, current_date, null, null, null, null, null, null)', t, vend), 'Add at least one line%');
  -- A discounted stock line bought by the case
  insert into inventory.items (tenant_id, sku, name, price) values (t, 'PG1', 'Gloves', 10) returning id into it;
  insert into inventory.item_units (tenant_id, item_id, name, factor) values (t, it, 'Case', 12);
  po2 := accounting.save_purchase_order_full(t, null, vend, current_date, null, null, null, jsonb_build_array(
    jsonb_build_object('description', 'Gloves', 'item_id', it, 'uom', 'Case', 'quantity', '2', 'list_price', '120', 'discount_pct', '10')), null, null);
  d := accounting.document_purchase_order(t, po2);
  assert (d->>'total')::numeric = 216 and (d->'lines'->0->>'quantity')::numeric = 24 and (d->'lines'->0->>'list_price')::numeric = 10 and (d->>'discount')::numeric = 24, 'cases: ' || d::text;
  delete from accounting.purchase_orders where id = po2;
  perform pg_temp.act_as(viewer);
  perform pg_temp.refused(format('select accounting.save_purchase_order_full(%L, null, %L, current_date, null, null, null, %L, null, null)', t, vend, o.line_items), 'Your role can only view%');
  perform pg_temp.act_as(outsider);
  perform pg_temp.refused(format('select accounting.order_form_options(%L)', t), 'Not found');
  perform pg_temp.refused(format('select accounting.document_purchase_order(%L, %L)', t, po), 'Not found');
  -- Custom fields
  perform pg_temp.act_as(boss);
  f := core.record_field_save(t, '{"entity":"purchase_order","label":"Project code","kind":"text"}');
  perform core.record_field_values_save(t, 'purchase_order', po::text, jsonb_build_object(f::text, 'P-7'));
  assert core.record_field_values_get(t, 'purchase_order', po::text)->>f::text = 'P-7', 'custom field on an order';

  -- 9161: limits -----------------------------------------------------------------------------------------------------------
  -- No limits: one admin is enough, the old function still works, and nobody approves their own
  perform pg_temp.act_as(admin1);
  perform accounting.submit_purchase_order(t, po);
  perform pg_temp.refused(format('select accounting.decide_purchase_order(%L, %L, true, null)', t, po), 'Someone else must approve%');
  perform pg_temp.act_as(boss);
  perform accounting.decide_purchase_order(t, po, false, 'Too dear');
  assert (select status || decision_note || approval_round from accounting.purchase_orders where id = po) = 'rejectedToo dear1', 'rejected';
  perform pg_temp.act_as(staff);
  perform accounting.save_purchase_order(t, po, vend, current_date, null, null, null, o.line_items, null);
  perform accounting.submit_purchase_order(t, po);
  perform pg_temp.refused(format('select accounting.decide_purchase_order(%L, %L, true, null)', t, po), 'Only owners and admins%');
  perform pg_temp.refused(format('select procure.save_order_limits(%L, ''[]'')', t), 'Only owners and admins%');
  perform pg_temp.act_as(boss);
  perform pg_temp.refused(format('select procure.save_order_limits(%L, ''[{"min_amount":"5","approver":"manager"},{"min_amount":"5.00","approver":"owner"}]'')', t), 'Use each amount once');
  perform pg_temp.refused(format('select procure.save_order_limits(%L, ''[{"min_amount":"-5","approver":"manager"}]'')', t), 'Each limit needs%');
  -- 250 falls under the 200 limit: only the owner, with a signature
  perform procure.save_order_limits(t, '[{"min_amount":"200","approver":"owner","needs_signature":true},{"min_amount":"1000","approver":"both"}]');
  assert jsonb_array_length(procure.order_limits(t)) = 2, 'limits read back';
  perform pg_temp.act_as(admin1);
  perform procure.save_order_limits(t, '[{"min_amount":"1000.00","approver":"both"},{"min_amount":"200","approver":"owner","needs_signature":true}]');
  perform pg_temp.refused(format('select procure.save_order_limits(%L, ''[]'')', t), 'Only the owner can change%');
  assert jsonb_array_length(procure.order_limits(t)) = 2, 'an admin can''t remove the limit that stops them';
  assert accounting.order_approval_state(t, po)->>'block' = 'Only the owner can approve this order', 'the screen is told why';
  perform pg_temp.refused(format('select accounting.decide_purchase_order_signed(%L, %L, true, null, ''Ann Admin'', %L)', t, po, sig), 'Only the owner%');
  perform pg_temp.act_as(boss);
  perform pg_temp.refused(format('select accounting.decide_purchase_order(%L, %L, true, null)', t, po), 'This order needs a signature%');
  perform pg_temp.refused(format('select accounting.decide_purchase_order_signed(%L, %L, true, null, ''Bo Boss'', ''<script>'')', t, po), 'That signature%');
  perform pg_temp.refused(format('select accounting.decide_purchase_order_signed(%L, %L, true, null, '' '', %L)', t, po, sig), 'Enter the full name%');
  r := accounting.decide_purchase_order_signed(t, po, true, 'Fine', 'Bo Boss', sig);
  assert r->>'status' = 'approved', 'approved';
  r := accounting.order_approval_state(t, po);
  assert jsonb_array_length(r->'approvals') = 1 and r->'approvals'->0->>'name' = 'Bo Boss' and r->'approvals'->0->>'signature' = sig, 'only this round is shown: ' || r::text;
  -- Over 1000 in the company's money (600 x 2): two people, one of them an owner
  perform pg_temp.act_as(staff);
  po2 := accounting.save_purchase_order_full(t, null, vend, current_date, null, case when accounting.base_currency(t) = 'EUR' then 'USD' else 'EUR' end, 2,
    jsonb_build_array(jsonb_build_object('description', 'Desk', 'account_id', exp, 'quantity', '1', 'unit_price', '600')), null, null);
  perform accounting.submit_purchase_order(t, po2);
  -- The rate typed on the order can't bring it under a limit
  select * into o from accounting.purchase_orders where id = po2;
  o.exchange_rate := 0.0001;
  assert (accounting.po_rule(o)).approver = 'both', 'no rate of our own: the highest limit';
  insert into accounting.exchange_rates (tenant_id, currency, rate_date, rate) values (t, o.currency, current_date, 2);
  assert (accounting.po_rule(o)).approver = 'both', 'our own rate counts when the typed one is lower';
  update accounting.exchange_rates set rate = 0.5 where tenant_id = t and currency = o.currency;
  assert (accounting.po_rule(o)).approver = 'owner', '300 falls under the owner limit';
  o.exchange_rate := 2;
  assert (accounting.po_rule(o)).approver = 'both', 'the typed rate counts when it is higher';
  select * into o from accounting.purchase_orders where id = po;
  perform pg_temp.act_as(boss);
  r := accounting.decide_purchase_order_signed(t, po2, true, null);
  assert r->>'status' = 'pending' and r->>'need' = 'manager', 'the owner first, then someone else: ' || r::text;
  perform pg_temp.refused(format('select accounting.decide_purchase_order_signed(%L, %L, true, null)', t, po2), 'You already approved%');
  -- Rejecting sends it back; approvals from the first round don't count next time
  perform pg_temp.act_as(admin1);
  perform accounting.decide_purchase_order_signed(t, po2, false, 'Wait');
  perform pg_temp.act_as(staff);
  perform accounting.save_purchase_order_full(t, po2, vend, current_date, null, case when accounting.base_currency(t) = 'EUR' then 'USD' else 'EUR' end, 2,
    jsonb_build_array(jsonb_build_object('description', 'Desk', 'account_id', exp, 'quantity', '1', 'unit_price', '600')), null, null);
  perform accounting.submit_purchase_order(t, po2);
  perform pg_temp.act_as(admin1);
  r := accounting.decide_purchase_order_signed(t, po2, true, null);
  assert r->>'status' = 'pending' and r->>'need' = 'owner', 'an admin first, then the owner: ' || r::text;
  perform pg_temp.act_as(boss);
  assert accounting.decide_purchase_order_signed(t, po2, true, null)->>'status' = 'approved', 'the second approval finishes it';
  perform pg_temp.refused(format('select accounting.decide_purchase_order_signed(%L, %L, true, null)', t, po2), 'Only pending orders%');
  -- A sole owner is never locked out, even for their own order
  delete from public.tenant_members where tenant_id = t and user_id = admin1;
  po2 := accounting.save_purchase_order(t, null, vend, current_date, null, null, null,
    jsonb_build_array(jsonb_build_object('description', 'Van', 'account_id', exp, 'quantity', '1', 'unit_price', '5000')), null);
  perform accounting.submit_purchase_order(t, po2);
  assert accounting.decide_purchase_order_signed(t, po2, true, null)->>'status' = 'approved', 'one person company';
  -- An owner's own order waits for the other owner on owner-only limits
  insert into public.tenant_members (tenant_id, user_id, role) values (t, owner2, 'owner');
  po2 := accounting.save_purchase_order(t, null, vend, current_date, null, null, null,
    jsonb_build_array(jsonb_build_object('description', 'Chair', 'account_id', exp, 'quantity', '1', 'unit_price', '300')), null);
  perform accounting.submit_purchase_order(t, po2);
  perform pg_temp.refused(format('select accounting.decide_purchase_order_signed(%L, %L, true, null, ''Bo Boss'', %L)', t, po2, sig), 'Someone else must approve%');

  -- 9162: supplier emails ----------------------------------------------------------------------------------------------------
  perform pg_temp.act_as(staff);
  perform pg_temp.refused(format('select accounting.supplier_email_compose(%L, ''purchase_order'', %L)', t, po2), 'Get the order approved%');
  r := accounting.supplier_email_compose(t, 'purchase_order', po);
  assert r->'recipients'->0->>'to' = 'sales@acme.test' and r->>'blocked' is null and r->>'body' like '%private link%', 'preview: ' || r::text;
  assert not exists (select 1 from procure.po_acks where po_id = po), 'a preview makes no link';
  assert accounting.supplier_email_send(t, 'purchase_order', po, jsonb_build_array(jsonb_build_object('vendor_id', vend)), null)->>'queued' = '1', 'queued';
  select * into e from accounting.receipt_emails where order_id = po;
  assert e.status = 'queued' and e.to_address = 'sales@acme.test' and e.body like '%10 x 20 less 12.5\% = 175.00%' and e.body like '%Shipping: %15.00%'
    and e.body like '%/supplier/po/%', 'the order email: ' || e.body;
  assert accounting.short_doc_text(e.id, 'Us') like '%/supplier/po/%', 'short emails carry the link too';
  tok := substring(e.details->>'link' from '/supplier/po/(.+)$');
  perform pg_temp.act_as(null);
  assert procure.portal_po(tok)->>'incoterm' = 'DAP Leeds' and procure.portal_po(tok)->>'po_number' = o.po_number, 'the link opens the order';
  perform pg_temp.act_as(staff);
  perform pg_temp.refused(format('select accounting.supplier_email_send(%L, ''purchase_order'', %L, %L)', t, po, jsonb_build_array(jsonb_build_object('vendor_id', other))), 'That supplier is not%');
  perform accounting.supplier_email_send(t, 'purchase_order', po, jsonb_build_array(jsonb_build_object('vendor_id', vend)));
  perform accounting.supplier_email_send(t, 'purchase_order', po, jsonb_build_array(jsonb_build_object('vendor_id', vend)));
  perform pg_temp.refused(format('select accounting.supplier_email_send(%L, ''purchase_order'', %L, %L)', t, po, jsonb_build_array(jsonb_build_object('vendor_id', vend))), 'This was just sent%');

  insert into procure.rfqs (tenant_id, number, title, status, due_date) values (t, 990001, 'Office paper', 'open', current_date + 7) returning id into rfq;
  insert into procure.rfq_lines (tenant_id, rfq_id, line_no, description, account_id, quantity) values (t, rfq, 1, 'A4 paper', exp, 40);
  insert into procure.rfq_vendors (tenant_id, rfq_id, vendor_id) values (t, rfq, vend), (t, rfq, vend2);
  perform pg_temp.refused(format('select accounting.supplier_email_send(%L, ''rfq'', %L, %L)', t, rfq, jsonb_build_array(jsonb_build_object('vendor_id', vend), jsonb_build_object('vendor_id', vend2))), 'Add an email address for Beta%');
  assert not exists (select 1 from accounting.receipt_emails where rfq_id = rfq), 'all or none';
  assert accounting.supplier_email_send(t, 'rfq', rfq, jsonb_build_array(jsonb_build_object('vendor_id', vend), jsonb_build_object('vendor_id', vend2, 'to', 'Hi@Beta.test')), 'Hello there')->>'queued' = '2', 'both queued';
  assert (select count(distinct details->>'link') from accounting.receipt_emails where rfq_id = rfq) = 2, 'each supplier has their own link';
  select body into b from accounting.receipt_emails where rfq_id = rfq and to_address = 'hi@beta.test';
  assert b like 'Dear Beta Supplies,%Hello there%A4 paper: 40%', 'the request email: ' || b;
  perform pg_temp.act_as(null);
  assert (select procure.portal_rfq(substring(details->>'link' from '/supplier/(.+)$'))->>'title' from accounting.receipt_emails where rfq_id = rfq limit 1) = 'Office paper', 'the link opens the request';
  perform pg_temp.act_as(viewer);
  perform pg_temp.refused(format('select accounting.supplier_email_send(%L, ''rfq'', %L, ''[]'')', t, rfq), 'Your role can only view%');
  perform pg_temp.act_as(outsider);
  perform pg_temp.refused(format('select accounting.supplier_email_compose(%L, ''rfq'', %L)', t, rfq), 'Not found');
  -- Nobody reaches the internals or reads signatures directly
  assert not has_function_privilege('authenticated', 'accounting.supplier_email_build(uuid,text,uuid,uuid,text)', 'execute')
    and not has_function_privilege('anon', 'accounting.supplier_email_send(uuid,text,uuid,jsonb,text)', 'execute')
    and not has_function_privilege('anon', 'accounting.decide_purchase_order(uuid,uuid,boolean,text)', 'execute')
    and not has_table_privilege('authenticated', 'accounting.purchase_order_approvals', 'select'), 'grants';
  raise notice 'ALL PASSED';
end $$;
