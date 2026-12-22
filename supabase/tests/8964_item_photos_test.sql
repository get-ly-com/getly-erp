-- Test for 8964. Everything runs in one transaction and rolls back. Run from the repo root:
--   (echo 'begin;'; cat supabase/migrations/8964_*.sql supabase/tests/8964_*.sql; echo 'rollback;') \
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
  t uuid; staff uuid := gen_random_uuid(); viewer uuid := gen_random_uuid(); outsider uuid := gen_random_uuid(); it uuid; other uuid;
  a text := 'https://example.test/a.jpg'; b text := 'https://example.test/b.jpg'; p commerce.products;
begin
  select id into t from public.tenants order by created_at limit 1;
  insert into auth.users (id, email) values (staff, 'staff8964@example.test'), (viewer, 'viewer8964@example.test'), (outsider, 'outsider8964@example.test');
  insert into public.tenant_members (tenant_id, user_id, role) values (t, staff, 'accountant'), (t, viewer, 'viewer');
  insert into inventory.items (tenant_id, sku, name, price) values (t, 'P8964-1', 'Lamp', 10) returning id into it;
  insert into inventory.items (tenant_id, sku, name, price) values (t, 'P8964-2', 'Chair', 20) returning id into other;

  perform pg_temp.act_as(staff);
  assert inventory.item_photo_list(t, it) = '[]'::jsonb, 'no photos yet';
  assert inventory.set_item_photos(t, it, array[a, ' ' || b || ' ', '', a]) = jsonb_build_array(a, b), 'trimmed, blanks and repeats dropped, order kept';
  select * into p from commerce.products where tenant_id = t and item_id = it;
  assert p.photo_url = a and p.images = array[b] and not p.online, 'the shop has the same photos and the item is not online';
  assert inventory.item_photos(t)->>(it::text) = a and not inventory.item_photos(t) ? other::text, 'main photo in the list, items without one left out';

  -- Shop details are left alone
  update commerce.products set online = true, description = 'Bright', slug = 'lamp-8964' where tenant_id = t and item_id = it;
  assert inventory.set_item_photos(t, it, array[b]) = jsonb_build_array(b), 'replaced';
  select * into p from commerce.products where tenant_id = t and item_id = it;
  assert p.online and p.description = 'Bright' and p.slug = 'lamp-8964' and p.photo_url = b and p.images = '{}', 'only the photos changed';
  assert inventory.set_item_photos(t, it, '{}') = '[]'::jsonb, 'all removed';
  assert inventory.item_photo_list(t, it) = '[]'::jsonb and not inventory.item_photos(t) ? it::text, 'and gone from the list';
  assert inventory.set_item_photos(t, it, null) = '[]'::jsonb, 'nothing sent is the same as none';

  -- Refused
  perform pg_temp.refused(format('select inventory.set_item_photos(%L, %L, array[''http://example.test/a.jpg''])', t, it), 'Each photo link%');
  perform pg_temp.refused(format('select inventory.set_item_photos(%L, %L, array[''javascript:alert(1)''])', t, it), 'Each photo link%');
  perform pg_temp.refused(format('select inventory.set_item_photos(%L, %L, (select array_agg(''https://example.test/'' || n) from generate_series(1, 10) n))', t, it), 'Add up to 9%');
  perform pg_temp.refused(format('select inventory.set_item_photos(%L, %L, array[%L])', t, gen_random_uuid(), a), 'Item not found');
  perform inventory.set_item_photos(t, it, (select array_agg('https://example.test/' || n) from generate_series(1, 9) n));
  assert jsonb_array_length(inventory.item_photo_list(t, it)) = 9, 'nine fit';
  perform pg_temp.act_as(viewer);
  assert jsonb_array_length(inventory.item_photo_list(t, it)) = 9, 'viewers can look';
  perform pg_temp.refused(format('select inventory.set_item_photos(%L, %L, array[%L])', t, it, a), '%');
  perform pg_temp.act_as(outsider);
  perform pg_temp.refused(format('select inventory.item_photos(%L)', t), '%');
  perform pg_temp.refused(format('select inventory.item_photo_list(%L, %L)', t, it), '%');
  perform pg_temp.refused(format('select inventory.set_item_photos(%L, %L, array[%L])', t, it, a), '%');
  assert not has_function_privilege('anon', 'inventory.item_photos(uuid)', 'execute') and not has_function_privilege('anon', 'inventory.set_item_photos(uuid,uuid,text[])', 'execute'), 'signed out: refused';
  raise notice 'ALL 8964 CHECKS PASSED';
end $$;
