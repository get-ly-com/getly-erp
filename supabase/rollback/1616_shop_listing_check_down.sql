-- Undo 1616 (shop listing check). Removes the one read-only function; no data was ever stored.
drop function if exists commerce.listing_check(uuid);
delete from supabase_migrations.schema_migrations where name = '1616_shop_listing_check';
notify pgrst, 'reload schema';
