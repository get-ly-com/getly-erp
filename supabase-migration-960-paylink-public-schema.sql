-- 960: The public pay page has no signed-in user, and anon has no USAGE on the accounting schema.
-- Move only the five server-key-protected pay link functions to public instead of opening the schema.
-- They are SECURITY DEFINER with search_path '' and fully qualified names, so moving them changes nothing else.
ALTER FUNCTION accounting.paylink_info(TEXT, TEXT) SET SCHEMA public;
ALTER FUNCTION accounting.paylink_context(TEXT, TEXT) SET SCHEMA public;
ALTER FUNCTION accounting.paylink_started(TEXT, TEXT, TEXT, TEXT, TEXT, NUMERIC, TEXT, TEXT) SET SCHEMA public;
ALTER FUNCTION accounting.paylink_pending(TEXT, TEXT) SET SCHEMA public;
ALTER FUNCTION accounting.paylink_paid(TEXT, TEXT, TEXT, TEXT) SET SCHEMA public;
NOTIFY pgrst, 'reload schema';
