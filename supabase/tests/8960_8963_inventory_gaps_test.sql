-- Test for 8960 to 8963. Everything runs in one transaction and rolls back. Run from the repo root:
--   (echo 'begin;'; cat supabase/migrations/896[0-3]_*.sql supabase/tests/8960_8963_inventory_gaps_test.sql; echo 'rollback;') \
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

do $$
declare
  t uuid; boss uuid; admin2 uuid; staff uuid; viewer uuid; outsider uuid;
  main uuid; second uuid; it uuid; it2 uuid; lotitem uuid; ser uuid; nocost uuid;
  r jsonb; j json; id1 uuid; id2 uuid; tr uuid; po uuid; vend uuid; cust uuid; ord uuid; del uuid; rcpt uuid; cat uuid; sub uuid; n int; x numeric; f uuid;
  sig text := 'data:image/png;base64,iVBORw0KGgo=';
begin
  select z.id into t from public.tenants z
    where exists (select 1 from accounting.accounts k where k.tenant_id = z.id and k.code = '1400') and not coalesce(demo.is_demo_tenant(z.id), false)
      and not exists (select 1 from inventory.items i where i.tenant_id = z.id) order by z.created_at limit 1;
  assert t is not null, 'the test needs a company with accounts and no items';
  delete from public.tenant_members where tenant_id = t;
  select u[1], u[2], u[3], u[4], u[5] into boss, admin2, staff, viewer, outsider from (select array_agg(id) u from (select id from auth.users order by created_at limit 5) z) y;
  insert into public.tenant_members (tenant_id, user_id, role) values (t, boss, 'owner'), (t, admin2, 'admin'), (t, staff, 'accountant'), (t, viewer, 'viewer');
  perform pg_temp.act_as(boss);
  main := inventory.main_location(t);
  second := inventory.save_location(t, null, 'Second place', true, false);
  insert into inventory.items (tenant_id, sku, name, price) values (t, 'T1', 'Widget', 10) returning id into it;
  insert into inventory.items (tenant_id, sku, name, price) values (t, 'T2', 'Gadget', 10) returning id into it2;
  insert into inventory.items (tenant_id, sku, name, price, tracks_lots) values (t, 'T3', 'Milk', 2, true) returning id into lotitem;
  insert into inventory.items (tenant_id, sku, name, price) values (t, 'T4', 'Phone', 300) returning id into ser;
  insert into inventory.items (tenant_id, sku, name, price) values (t, 'T5', 'No cost', 5) returning id into nocost;
  insert into inventory.serial_items (item_id, tenant_id) values (ser, t);

  -- 1 Defaults: as before, and the change is written down
  perform inventory.adjust_stock(t, it, 100, 'Opening', 2, true, main);
  perform inventory.adjust_stock(t, it2, 50, 'Opening', 4, true, main);
  perform pg_temp.act_as(staff);
  perform inventory.adjust_stock(t, it, -1, 'Broken', null, false, main);
  assert (select count(*) from inventory.stock_changes where tenant_id = t and status = 'applied') = 3, 'opening stock and the breakage are both written down';
  r := inventory.request_stock_change(t, it, -1, 'Broken again', null, main);
  assert r->>'status' = 'applied', 'no approval needed by default';
  assert (select quantity from inventory.items where id = it) = 98, 'stock 98';
  assert (select count(*) from inventory.stock_changes where tenant_id = t) = 4, 'request is not written twice';
  perform pg_temp.refused(format('select inventory.save_control_settings(%L, ''{"adjust_approval":"all"}'')', t), '%');

  -- 2 Everything needs approval
  perform pg_temp.act_as(boss);
  perform pg_temp.refused(format('select inventory.save_control_settings(%L, ''{"adjust_approval":"over","adjust_limit":0}'')', t), 'Enter the value%');
  perform pg_temp.refused(format('select inventory.save_control_settings(%L, ''{"prefix_delivery":"GR"}'')', t), 'Each kind%');
  perform pg_temp.refused(format('select inventory.save_control_settings(%L, ''{"prefix_delivery":"a b"}'')', t), 'Use up to 12%');
  perform inventory.save_control_settings(t, jsonb_build_object('adjust_approval', 'all', 'sign_approvals', true, 'approve_counts', true, 'tenant_id', outsider));
  assert (select count(*) from inventory.control_settings where tenant_id = t) = 1, 'saved for the right company';
  perform pg_temp.act_as(staff);
  perform pg_temp.refused(format('select inventory.adjust_stock(%L, %L, -5, ''Direct'', null, false, %L)', t, it, main), 'This stock change needs approval%');
  perform pg_temp.refused(format('select inventory.adjust_stock(%L, %L, 5, ''Direct'', null, true, %L)', t, it, main), 'This stock change needs approval%');
  perform pg_temp.refused(format('select inventory.request_stock_change(%L, %L, -5)', t, it), 'Say why%');
  r := inventory.request_stock_change(t, it, -5, 'Damaged', null, main);
  id1 := (r->>'id')::uuid;
  assert r->>'status' = 'pending' and (select quantity from inventory.items where id = it) = 98, 'nothing moves until approved';
  perform pg_temp.refused(format('select inventory.stock_change_approve(%L, %L)', t, id1), '%');
  perform pg_temp.act_as(viewer);
  perform pg_temp.refused(format('select inventory.request_stock_change(%L, %L, -5, ''x'')', t, it), '%');
  perform pg_temp.act_as(outsider);
  perform pg_temp.refused(format('select inventory.stock_changes_overview(%L)', t), '%');
  perform pg_temp.refused(format('select inventory.stock_document(%L, ''stock_change'', %L)', t, id1), '%');
  perform pg_temp.act_as(boss);
  assert core.approvals_inbox(t)::text like '%stock_change:' || id1 || '%', 'shows in the approvals list';
  perform pg_temp.refused(format('select inventory.stock_change_approve(%L, %L)', t, id1), 'Enter the full name%');
  perform pg_temp.refused(format('select inventory.stock_change_approve(%L, %L, null, ''Pat Lee'', ''data:text/html;base64,AAAA'')', t, id1), 'That signature%');
  perform inventory.stock_change_approve(t, id1, 'OK', 'Pat Lee', sig);
  assert (select quantity from inventory.items where id = it) = 93, 'approved change is applied once';
  assert (select count(*) from inventory.stock_changes where tenant_id = t) = 5, 'approval adds no extra row';
  perform pg_temp.refused(format('select inventory.stock_change_approve(%L, %L, null, ''Pat Lee'', %L)', t, id1, sig), '%already approved');
  assert inventory.stock_document(t, 'stock_change', id1)->'signature'->>'name' = 'Pat Lee', 'signature on the document';
  -- Reject and withdraw
  perform pg_temp.act_as(staff);
  id1 := (inventory.request_stock_change(t, it, -1, 'a')->>'id')::uuid; id2 := (inventory.request_stock_change(t, it, -1, 'b')->>'id')::uuid;
  perform inventory.stock_change_withdraw(t, id2);
  perform pg_temp.act_as(boss);
  perform pg_temp.refused(format('select inventory.stock_change_withdraw(%L, %L)', t, id1), 'You can only%');
  perform inventory.stock_change_reject(t, id1, 'No');
  assert (select quantity from inventory.items where id = it) = 93, 'turned down: no change';
  -- Your own change, when managers need approval too
  perform inventory.save_control_settings(t, '{"managers_too":true,"sign_approvals":false}');
  id1 := (inventory.request_stock_change(t, it, -1, 'mine')->>'id')::uuid;
  perform pg_temp.refused(format('select inventory.stock_change_approve(%L, %L)', t, id1), '%');
  perform pg_temp.act_as(admin2);
  perform inventory.stock_change_approve(t, id1);
  assert (select quantity from inventory.items where id = it) = 92, 'someone else approved it';

  -- 3 Over a value: 10 x 2.00 = 20 is over 15; two of 4 units add up to 16
  perform pg_temp.act_as(boss);
  perform inventory.save_control_settings(t, '{"adjust_approval":"over","adjust_limit":15,"managers_too":false}');
  update inventory.stock_changes set created_at = now() - interval '2 days' where tenant_id = t;
  perform pg_temp.act_as(staff);
  assert inventory.request_stock_change(t, it, -10, 'big', null, main)->>'status' = 'pending', 'over the limit waits';
  assert inventory.request_stock_change(t, it, -4, 'small', null, main)->>'status' = 'applied', 'under the limit goes through';
  assert inventory.request_stock_change(t, it, -4, 'small again', null, main)->>'status' = 'pending', 'splitting adds up';
  assert inventory.request_stock_change(t, nocost, 5, 'found', null, main)->>'status' = 'pending', 'no known value waits';
  -- Counts
  perform pg_temp.act_as(boss);
  perform inventory.start_count(t, main, null, null);
  select id into id2 from inventory.counts where tenant_id = t order by created_at desc limit 1;
  perform pg_temp.act_as(staff);
  perform pg_temp.refused(format('select inventory.apply_count(%L, %L)', t, id2), 'An owner or admin applies%');
  delete from inventory.counts where id = id2;

  -- 4 Transfers: a signature when it is asked for
  perform pg_temp.act_as(boss);
  perform inventory.save_control_settings(t, '{"adjust_approval":"off","sign_approvals":true}');
  insert into inventory.transfers (tenant_id, number, from_location, to_location, created_by, status, requested_by, requested_at) values (t, 900, main, second, staff, 'requested', staff, now()) returning id into tr;
  insert into inventory.transfer_lines (tenant_id, transfer_id, item_id, quantity) values (t, tr, it2, 5);
  perform pg_temp.refused(format('select inventory.transfer_approve(%L, %L, null)', t, tr), 'Sign to approve%');
  perform inventory.transfer_approve_signed(t, tr, null, 'Pat Lee', sig);
  assert (select status from inventory.transfers where id = tr) = 'approved', 'signed and approved';
  assert inventory.stock_document(t, 'transfer', tr)->>'number' = 'TR-0900', 'transfer document';
  perform inventory.transfer_reject(t, tr, null);
  assert not exists (select 1 from inventory.approval_signatures where record_id = tr), 'signature cleared when sent back';
  perform inventory.save_control_settings(t, '{"sign_approvals":false}');

  -- 5 Staff and their places
  perform pg_temp.act_as(staff);
  perform pg_temp.refused(format('select inventory.set_location_staff(%L, %L, %L)', t, staff, array[main]), '%');
  perform pg_temp.act_as(boss);
  perform inventory.set_location_staff(t, staff, array[second]);
  perform inventory.set_location_staff(t, admin2, array[second]);
  perform pg_temp.act_as(staff);
  perform pg_temp.refused(format('select inventory.request_stock_change(%L, %L, -1, ''x'', null, %L)', t, it, main), 'You''re not assigned to %');
  perform pg_temp.refused(format('select inventory.transfer_stock(%L, %L, %L, %L, null)', t, main, second, jsonb_build_array(jsonb_build_object('item_id', it, 'quantity', 1))), 'You''re not assigned to %');
  perform inventory.request_stock_change(t, it, 3, 'found', 2, second);
  assert inventory.my_stock_rules(t)->'places' = jsonb_build_array(second), 'told which places';
  perform pg_temp.act_as(admin2);
  perform inventory.request_stock_change(t, it, -1, 'x', null, main);
  perform pg_temp.act_as(boss);
  perform inventory.set_location_staff(t, staff, '{}');

  -- 6 Movement summary balances, for the company and for one place
  perform inventory.transfer_stock(t, main, second, jsonb_build_array(jsonb_build_object('item_id', it, 'quantity', 7)), null);
  r := inventory.movement_summary(t, current_date, current_date);
  assert (select bool_and((v->>'opening')::numeric + (v->>'came')::numeric - (v->>'went')::numeric = (v->>'closing')::numeric
      and abs((v->>'opening_value')::numeric + (v->>'in_value')::numeric - (v->>'out_value')::numeric + (v->>'value_change')::numeric - (v->>'closing_value')::numeric) < 0.01
      and (v->>'closing')::int = (select quantity from inventory.items where id = (v->>'item_id')::uuid)) from jsonb_array_elements(r->'items') v), 'the company balances';
  select (v->>'came')::int into n from jsonb_array_elements(r->'items') v where v->>'item_id' = it::text;
  assert n = 103, format('a move between places is not stock in: %s', n);
  r := inventory.movement_summary(t, current_date, current_date, second);
  assert (select (v->>'came')::int = 10 and (v->>'closing')::int = 10 and v->>'closing_value' is null from jsonb_array_elements(r->'items') v where v->>'item_id' = it::text), 'one place shows the move in';
  r := inventory.movement_summary(t, current_date + 1, current_date + 2);
  assert (select (v->>'opening')::int = (v->>'closing')::int from jsonb_array_elements(r->'items') v where v->>'item_id' = it::text), 'opening carries forward';

  -- 7 Goods in: automatic lots and serials, own prefix
  perform inventory.save_control_settings(t, '{"auto_lots":true,"auto_serials":true,"prefix_receipt":"rcv","prefix_delivery":"DEL"}');
  insert into accounting.vendors (tenant_id, name) values (t, 'Supplier Co') returning id into vend;
  insert into accounting.purchase_orders (tenant_id, po_number, vendor_id, order_date, status, currency, line_items, amount)
    values (t, 'PO-T1', vend, current_date, 'approved', 'USD', jsonb_build_array(
      jsonb_build_object('item_id', lotitem, 'description', 'Milk', 'quantity', 6, 'unit_price', 1),
      jsonb_build_object('item_id', ser, 'description', 'Phone', 'quantity', 3, 'unit_price', 100)), 306) returning id into po;
  j := inventory.receive_with_lots(t, po, jsonb_build_object('received_on', current_date, 'location_id', main, 'lines', jsonb_build_array(
    jsonb_build_object('po_line', 1, 'quantity', 6, 'rejected', 1, 'reject_reason', 'Leaking'), jsonb_build_object('po_line', 2, 'quantity', 3))));
  assert j->>'number' like 'RCV-%', format('own prefix, got %s', j->>'number');
  rcpt := (j->>'id')::uuid;
  assert (select lot_number like 'LOT-%-0001' and quantity = 5 from inventory.lots where tenant_id = t and item_id = lotitem), 'automatic lot for the good units';
  assert (select count(*) from inventory.serials where tenant_id = t and item_id = ser and status = 'in_stock' and receipt_id = rcpt) = 3, 'three automatic serials';
  r := inventory.stock_document(t, 'receipt', rcpt);
  assert r->>'number' = j->>'number' and jsonb_array_length(r->'lines') = 2 and r->'party'->>'name' = 'Supplier Co', 'goods-in document';
  perform pg_temp.refused(format('select inventory.generate_serials(%L, %L, %L, 1)', t, ser, main), '%');
  perform inventory.adjust_stock(t, ser, 2, 'found', 100, false, main);
  assert (inventory.generate_serials(t, ser, main, 2)->>'last') like 'SN-%-0005', 'numbers carry on';
  -- A typed number is kept, and one already used by hand is skipped
  assert inventory.fill_auto_lots(t, (select p from accounting.purchase_orders p where p.id = po), '{"lines":[{"po_line":1,"quantity":1,"lot_number":"MINE"}]}')->'lines'->0->>'lot_number' = 'MINE', 'typed lot kept';
  insert into inventory.lots (tenant_id, item_id, lot_number, quantity, location_id) values (t, lotitem, 'LOT-' || to_char(current_date, 'YYMMDD') || '-0002', 0, main);
  assert (inventory.next_auto_numbers(t, 'lot', 1))[1] like '%-0003', 'used number skipped';

  -- 8 Delivery: own prefix, email once, signature
  insert into accounting.customers (tenant_id, name, email) values (t, 'Buyer Ltd', 'buyer@example.com') returning id into cust;
  insert into revenue.orders (tenant_id, number, customer_id, currency, line_items, subtotal, tax_amount, total) values (t, 1, cust, 'USD', '[]', 0, 0, 0) returning id into ord;
  perform inventory.save_control_settings(t, '{"delivery_email":true,"delivery_note":"Please check the <goods>"}');
  insert into revenue.deliveries (tenant_id, number, order_id, status, location_id, created_by) values (t, 12345, ord, 'picking', main, boss) returning id into del;
  insert into revenue.delivery_lines (tenant_id, delivery_id, line_no, item_id, description, quantity) values (t, del, 1, it, 'Widget', 2);
  perform pg_temp.refused(format('select inventory.delivery_sign(%L, %L, ''Sam Roe'', %L)', t, del, sig), 'Mark it delivered first');
  perform revenue.confirm_delivery(t, del, jsonb_build_object('delivered_on', current_date, 'carrier', 'DHL', 'tracking_number', 'ABC1'));
  assert (select count(*) from marketing.sends where tenant_id = t and address = 'buyer@example.com' and text_body like '%DEL-12345%ABC1%' and html like '%&lt;goods&gt;%') = 1, 'one email, escaped, full number';
  perform inventory.delivery_email_queue(del);
  assert (select count(*) from marketing.sends where tenant_id = t) = 1, 'never twice';
  perform inventory.delivery_sign(t, del, 'Sam Roe', sig);
  perform pg_temp.refused(format('select inventory.delivery_sign(%L, %L, ''Sam Roe'', %L)', t, del, sig), '%already signed');
  assert inventory.stock_document(t, 'delivery', del)->'signature'->>'name' = 'Sam Roe', 'signed note';
  assert revenue.fulfilment_list(t)::text like '%DEL-12345%', 'list uses the prefix';
  insert into revenue.deliveries (tenant_id, number, order_id, status, location_id, created_by) values (t, 2, ord, 'picking', main, boss) returning id into del;
  insert into revenue.delivery_lines (tenant_id, delivery_id, line_no, item_id, description, quantity) values (t, del, 1, it, 'Widget', 1);
  update accounting.customers set email = null where id = cust;
  perform revenue.confirm_delivery(t, del, '{}');
  assert (select status from inventory.delivery_emails where delivery_id = del) = 'skipped', 'no address: delivered, email skipped';

  -- 9 Warehouse details and custom fields
  perform inventory.save_location_details(t, main, '{"address":"1 Dock Road","city":"Leeds","country":"United Kingdom"}');
  assert inventory.stock_document(t, 'receipt', rcpt)->'from'->>'address' = E'1 Dock Road\nLeeds\nUnited Kingdom', 'address on documents';
  perform core.record_field_save(t, '{"entity":"receipt","label":"Seal number","kind":"text"}');
  select id into f from core.record_fields where tenant_id = t and entity = 'receipt';
  perform core.record_field_values_save(t, 'receipt', rcpt::text, jsonb_build_object(f, 'S-77'));
  assert inventory.stock_document(t, 'receipt', rcpt)->'custom'->0->>'value' = 'S-77', 'custom field on the document';
  perform core.record_field_save(t, '{"entity":"location","label":"Dock doors","kind":"number"}');

  -- 10 Sub-categories and tags
  cat := inventory.save_category(t, null, 'Food', null);
  sub := inventory.save_category(t, null, 'Dairy', cat);
  perform pg_temp.refused(format('select inventory.save_category(%L, null, ''Deep'', %L)', t, sub), 'Choose a main%');
  perform pg_temp.refused(format('select inventory.save_category(%L, %L, ''Food'', %L)', t, cat, cat), 'A category can%');
  update inventory.items set category_id = sub where id = lotitem;
  assert jsonb_array_length(inventory.movement_summary(t, current_date, current_date, null, cat)->'items') = 1, 'main category includes its sub-categories';
  perform inventory.set_item_tags(t, it, array['Fragile', ' fragile ', 'New']);
  assert jsonb_array_length(inventory.tags_overview(t)->'items'->(it::text)) = 2, 'tags are not doubled';
  perform pg_temp.act_as(viewer);
  perform pg_temp.refused(format('select inventory.set_item_tags(%L, %L, array[''x''])', t, it), '%');

  -- 11 Prices from cost
  assert inventory.price_from_cost(2, 'markup', 50, 'none') = 3 and inventory.price_from_cost(2, 'margin', 50, 'none') = 4
    and inventory.price_from_cost(2.01, 'markup', 0, '1') = 3 and inventory.price_from_cost(2, 'markup', 50, '0.99') = 3.99
    and inventory.price_from_cost(2.99, 'markup', 0, '0.99') = 2.99 and inventory.price_from_cost(2.01, 'markup', 0, '0.05') = 2.05, 'price sums';
  perform pg_temp.act_as(boss);
  r := inventory.set_prices_from_cost(t, array[it, nocost], 'markup', 50, 'none');
  assert (r->>'changed')::int = 1 and (r->>'no_cost')::int = 1, 'no cost is skipped';
  assert (select price from inventory.items where id = it) = 3 and (select price from inventory.items where id = nocost) = 5, 'prices set';
  perform pg_temp.refused(format('select inventory.set_prices_from_cost(%L, array[%L]::uuid[], ''margin'', 100, ''none'')', t, it), 'A margin%');
  perform pg_temp.refused(format('select inventory.set_prices_from_cost(%L, array[%L]::uuid[], null, 10, ''none'')', t, it), 'Choose from%');

  -- 11b From the review. A tiny typed cost can't slip under the limit
  perform inventory.save_control_settings(t, '{"adjust_approval":"over","adjust_limit":100,"approve_counts":false,"managers_too":false,"sign_approvals":false}');
  insert into inventory.items (tenant_id, sku, name, price) values (t, 'T6', 'Pump', 90) returning id into it2;
  perform inventory.adjust_stock(t, it2, 100, 'Opening', 50, true, main);
  perform pg_temp.act_as(staff);
  assert inventory.request_stock_change(t, it2, 5000, 'x', 0.001, main)->>'status' = 'pending', 'valued at no less than the real cost';
  assert inventory.request_stock_change(t, nocost, 5, 'x', 0.00001, main)->>'status' = 'pending', 'no known cost waits, whatever is typed';
  -- Counts follow the approval rule even with their own switch off
  perform inventory.start_count(t, main, null, null);
  select id into id2 from inventory.counts where tenant_id = t and status = 'open' limit 1;
  perform pg_temp.refused(format('select inventory.apply_count(%L, %L)', t, id2), 'An owner or admin applies%');
  -- Someone limited to Second: system-made movements at Main still work, a lot at Main is off limits, a blank place means Main
  perform pg_temp.act_as(boss);
  perform inventory.save_control_settings(t, '{"adjust_approval":"off"}');
  perform inventory.set_location_staff(t, staff, array[second]);
  select id into f from inventory.lots where tenant_id = t and item_id = lotitem and quantity > 0 limit 1;
  perform pg_temp.act_as(staff);
  perform inventory.move_stock_at(t, it2, null, 1, 50, 'Order refunded', null, null, null);
  perform inventory.move_stock_at(t, it2, main, -1, -50, 'Billed on B-1', null, null, null);
  perform pg_temp.refused(format('select inventory.request_stock_change(%L, %L, -1, ''x'', null, %L, %L)', t, lotitem, second, f), 'You''re not assigned to %');
  perform pg_temp.refused(format('select inventory.request_stock_change(%L, %L, -1, ''x'')', t, it2), 'You''re not assigned to %');
  perform pg_temp.refused(format('select inventory.start_count(%L, %L, null, null)', t, main), 'You''re not assigned to %');
  update inventory.count_lines set counted = expected where count_id = id2;
  perform pg_temp.refused(format('select inventory.apply_count(%L, %L)', t, id2), 'You''re not assigned to %');
  perform pg_temp.act_as(boss);
  perform inventory.set_location_staff(t, staff, '{}');
  -- A typed reason that looks like a transfer still counts as stock in
  select (v->>'came')::int into n from jsonb_array_elements(inventory.movement_summary(t, current_date, current_date)->'items') v where v->>'item_id' = it2::text;
  perform inventory.request_stock_change(t, it2, 1, 'Transfer back', 50, main);
  assert (select (v->>'came')::int from jsonb_array_elements(inventory.movement_summary(t, current_date, current_date)->'items') v where v->>'item_id' = it2::text) = n + 1, 'not hidden by its reason';
  -- A drop shipment emails the customer too
  update accounting.customers set email = 'drop@example.com' where id = cust;
  update revenue.orders set line_items = jsonb_build_array(jsonb_build_object('description', 'Pump', 'quantity', 2, 'unit_price', 90)) where id = ord;
  insert into inventory.drop_ships (tenant_id, number, source, revenue_order_id, vendor_id, status, currency, ship_to_name, ship_to_address)
    values (t, 1, 'revenue', ord, vend, 'sent', 'USD', 'Buyer Ltd', '1 Road') returning id into f;
  insert into inventory.drop_ship_lines (tenant_id, drop_ship_id, order_line, po_line, description, po_description, quantity, unit_cost) values (t, f, 1, 1, 'Pump', 'Pump', 2, 50);
  perform inventory.drop_ship_ship(t, f, '{"carrier":"DHL","tracking_number":"DS1"}');
  assert (select count(*) from marketing.sends where tenant_id = t and address = 'drop@example.com' and text_body like '%2 x Pump%DS1%') = 1, 'drop shipment emailed with its lines';

  -- 12 Signed-in people can't reach the tables or the inner functions, only the screens' functions
  set local role authenticated;
  perform pg_temp.refused('select * from inventory.stock_changes', 'permission denied%');
  perform pg_temp.refused('select * from inventory.approval_signatures', 'permission denied%');
  perform pg_temp.refused(format('select inventory.delivery_email_queue(%L)', del), 'permission denied%');
  perform pg_temp.refused(format('select inventory.save_signature(%L, ''transfer'', %L, ''Pat Lee'', %L)', t, tr, sig), 'permission denied%');
  perform pg_temp.refused(format('select inventory.doc_ref(%L, ''GR'', 1)', t), 'permission denied%');
  perform inventory.stock_changes_overview(t);
  perform inventory.movement_summary(t, current_date, current_date);
  set local role anon;
  perform pg_temp.refused(format('select inventory.control_settings_get(%L)', t), 'permission denied%');
  reset role;
  raise notice 'ALL 8960-8963 CHECKS PASSED';
end $$;
