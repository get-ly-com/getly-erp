-- Migration 162a: switch on row level security for grc tables that had it off.
-- Safe: none of these tables are granted to anon/authenticated; the grc functions
-- are SECURITY DEFINER owned by postgres (table owner), so they keep working.
DO $$ DECLARE r record; BEGIN
  FOR r IN SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
           WHERE n.nspname='grc' AND c.relkind='r' AND NOT c.relrowsecurity
             AND NOT has_table_privilege('anon', c.oid, 'select,insert,update,delete')
             AND NOT has_table_privilege('authenticated', c.oid, 'select,insert,update,delete')
  LOOP EXECUTE format('ALTER TABLE grc.%I ENABLE ROW LEVEL SECURITY', r.relname); END LOOP;
END $$;
NOTIFY pgrst, 'reload schema';
