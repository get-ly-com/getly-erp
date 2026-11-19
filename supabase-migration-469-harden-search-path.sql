-- 469: pin search_path on functions flagged by the Supabase security advisor; close an unused anon-callable function.
ALTER FUNCTION demo_seed.clear(uuid) SET search_path = pg_catalog, demo_seed, public;
ALTER FUNCTION demo_seed.guess(text, text, integer) SET search_path = pg_catalog, demo_seed, public;
ALTER FUNCTION demo_seed.allowed(regclass, text) SET search_path = pg_catalog, demo_seed, public;
ALTER FUNCTION demo_seed.fill(uuid, regclass, integer) SET search_path = pg_catalog, demo_seed, public;
ALTER FUNCTION demo_seed.name_for(text, text, integer) SET search_path = pg_catalog, demo_seed, public;
ALTER FUNCTION marketing.register_push_device(uuid, text, text, text) SET search_path = pg_catalog, marketing;
-- not called by the app; anyone could have registered a device against any company once grants existed
REVOKE EXECUTE ON FUNCTION marketing.register_push_device(uuid, text, text, text) FROM PUBLIC, anon, authenticated;
