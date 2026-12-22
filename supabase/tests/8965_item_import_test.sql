-- Test for 8965. Everything runs in one transaction and rolls back. Needs 8960 to 8963. Run from the repo root:
--   (echo 'begin;'; cat supabase/migrations/896[45]_*.sql supabase/tests/8965_*.sql; echo 'rollback;') \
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
  t uuid; staff uuid := gen_random_uuid(); boss uuid := gen_random_uuid(); viewer uuid := gen_random_uuid(); outsider uuid := gen_random_uuid();
  main uuid; north uuid; it uuid; r jsonb; before int; i inventory.items;
begin
  select z.id into t from public.tenants z where exists (select 1 from accounting.accounts k where k.tenant_id = z.id and k.code = '1400') order by z.created_at limit 1;
  insert into auth.users (id, email) values (staff, 'staff8965@example.test'), (boss, 'boss8965@example.test'), (viewer, 'viewer8965@example.test'), (outsider, 'outsider8965@example.test');
  insert into public.tenant_members (tenant_id, user_id, role) values (t, boss, 'owner'), (t, staff, 'accountant'), (t, viewer, 'viewer');
  perform pg_temp.act_as(boss);
  main := inventory.main_location(t);
  north := inventory.save_location(t, null, 'North 8965', true, false);
  -- The strictest approval rule: opening stock still goes in, in both warehouses
  perform inventory.save_control_settings(t, '{"adjust_approval":"all","managers_too":true}');

  perform pg_temp.act_as(staff);
  r := jsonb_build_object('sku', ' I8965 ', 'name', 'Lamp', 'price', 12.5, 'barcode', 'B8965', 'unit', 'pcs', 'reorder_level', 3, 'reorder_to', 9,
    'stock', jsonb_build_array(jsonb_build_object('quantity', 30, 'unit_cost', 10, 'location_id', null), jsonb_build_object('quantity', 20, 'unit_cost', 4, 'location_id', north)),
    'tags', jsonb_build_array('red', 'sale'), 'photos', jsonb_build_array('https://example.test/a.jpg'));
  it := inventory.import_item(t, r);
  select * into i from inventory.items where id = it;
  assert i.sku = 'I8965' and i.quantity = 50 and i.stock_value = 380 and i.price = 12.5 and i.reorder_to = 9, format('saved as sent, got %s', to_jsonb(i));
  assert (select quantity from inventory.stock_levels where item_id = it and location_id = main) = 30 and (select quantity from inventory.stock_levels where item_id = it and location_id = north) = 20, 'in the right places';
  assert (select count(*) from inventory.stock_changes where item_id = it and status = 'applied' and reason = 'Opening stock') = 2, 'both written down once';
  assert (select count(*) from accounting.journal_entries where source_type = 'stock_adjustment' and source_id in (select id from inventory.movements where item_id = it) and memo like 'Opening stock%') = 2, 'both booked as opening stock';
  assert (select count(*) from inventory.item_tags where item_id = it) = 2 and (select photo_url from commerce.products where item_id = it) = 'https://example.test/a.jpg', 'tags and photo';
  perform pg_temp.refused(format('select inventory.adjust_stock(%L, %L, 5, ''Opening stock'', 1, true, %L)', t, it, north), 'This stock change needs approval%');

  -- All or nothing
  select count(*) into before from inventory.items where tenant_id = t;
  perform pg_temp.refused(format('select inventory.import_item(%L, %L)', t, r), 'That SKU already exists');
  perform pg_temp.refused(format('select inventory.import_item(%L, %L)', t, r || '{"sku":"i8965","barcode":"x"}'), 'That SKU already exists');
  perform pg_temp.refused(format('select inventory.import_item(%L, %L)', t, r || '{"sku":"I8965b"}'), 'Another item already has that barcode');
  r := r || '{"sku":"I8965c","barcode":"C8965"}';
  perform pg_temp.refused(format('select inventory.import_item(%L, %L)', t, r || '{"photos":["http://example.test/a.jpg"]}'), 'Each photo link%');
  perform pg_temp.refused(format('select inventory.import_item(%L, %L)', t, r || jsonb_build_object('tags', jsonb_build_array(repeat('x', 41)))), 'Keep each tag%');
  perform pg_temp.refused(format('select inventory.import_item(%L, %L)', t, r || jsonb_build_object('stock', jsonb_build_array(jsonb_build_object('quantity', 1, 'location_id', main), jsonb_build_object('quantity', 1, 'location_id', gen_random_uuid())))), '%not found%');
  perform pg_temp.refused(format('select inventory.import_item(%L, %L)', t, r || '{"stock":[{"quantity":-1}]}'), 'Opening stock must%');
  perform pg_temp.refused(format('select inventory.import_item(%L, %L)', t, r || jsonb_build_object('category_id', gen_random_uuid())), 'Category not found');
  perform pg_temp.refused(format('select inventory.import_item(%L, %L)', t, r || '{"price":-1}'), 'Enter a valid price');
  assert (select count(*) from inventory.items where tenant_id = t) = before, 'nothing half saved';

  -- Limited to one warehouse
  perform pg_temp.act_as(boss);
  perform inventory.set_location_staff(t, staff, array[north]);
  perform pg_temp.act_as(staff);
  perform pg_temp.refused(format('select inventory.import_item(%L, %L)', t, r), 'You''re not assigned to%');
  assert inventory.import_item(t, r || jsonb_build_object('stock', jsonb_build_array(jsonb_build_object('quantity', 2, 'location_id', north)))) is not null, 'their own warehouse is fine';

  perform pg_temp.act_as(viewer);
  perform pg_temp.refused(format('select inventory.import_item(%L, ''{"sku":"V","name":"V"}'')', t), '%');
  perform pg_temp.act_as(outsider);
  perform pg_temp.refused(format('select inventory.import_item(%L, ''{"sku":"V","name":"V"}'')', t), 'Not found');
  assert not has_function_privilege('anon', 'inventory.import_item(uuid,jsonb)', 'execute'), 'signed out: refused';
  raise notice 'ALL 8965 CHECKS PASSED';
end $$;
