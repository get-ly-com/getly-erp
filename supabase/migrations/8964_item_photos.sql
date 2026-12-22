-- 8964 Item photos in Inventory.
--
-- An item has one set of photos, the ones the shop already uses (commerce.products.photo_url for the main photo, images for
-- the rest). Saving them here never puts an item online and leaves its price, description and web address alone.
-- Rollback: supabase/rollback/8964_item_photos_down.sql

set local lock_timeout = '5s';

-- The main photo of every item that has one, for the item list
create or replace function inventory.item_photos(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return coalesce((select jsonb_object_agg(p.item_id, p.photo_url) from commerce.products p
    where p.tenant_id = p_tenant and p.photo_url is not null), '{}'::jsonb);
end $$;

-- All photos of one item, main photo first
create or replace function inventory.item_photo_list(p_tenant uuid, p_item uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  if not exists (select 1 from inventory.items where id = p_item and tenant_id = p_tenant) then raise exception 'Item not found'; end if;
  return coalesce((select to_jsonb(array_remove(array_prepend(p.photo_url, p.images), null)) from commerce.products p
    where p.tenant_id = p_tenant and p.item_id = p_item), '[]'::jsonb);
end $$;

-- Replaces an item's photos. The first link becomes the main photo; an empty list removes them all.
create or replace function inventory.set_item_photos(p_tenant uuid, p_item uuid, p_photos text[]) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_photos text[];
begin
  perform accounting.require_member(p_tenant);
  if not exists (select 1 from inventory.items where id = p_item and tenant_id = p_tenant) then raise exception 'Item not found'; end if;
  select coalesce(array_agg(x.link order by x.n), '{}') into v_photos
    from (select btrim(u) link, min(n) n from unnest(p_photos) with ordinality t(u, n) where btrim(u) <> '' group by btrim(u)) x;
  if cardinality(v_photos) > 9 then raise exception 'Add up to 9 photos'; end if;
  if exists (select 1 from unnest(v_photos) u where u !~ '^https://[^\s<>"'']+$' or char_length(u) > 500) then
    raise exception 'Each photo link must start with https:// and be under 500 characters';
  end if;
  insert into commerce.products (tenant_id, item_id, photo_url, images, updated_at) values (p_tenant, p_item, v_photos[1], v_photos[2:], now())
    on conflict (tenant_id, item_id) do update set photo_url = excluded.photo_url, images = excluded.images, updated_at = now();
  return to_jsonb(v_photos);
end $$;

revoke all on function inventory.item_photos(uuid), inventory.item_photo_list(uuid, uuid), inventory.set_item_photos(uuid, uuid, text[]) from public, anon;
grant execute on function inventory.item_photos(uuid), inventory.item_photo_list(uuid, uuid), inventory.set_item_photos(uuid, uuid, text[]) to authenticated;
notify pgrst, 'reload schema';
