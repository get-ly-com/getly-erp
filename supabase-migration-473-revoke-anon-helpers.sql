-- 473: internal permission helpers that signed-out callers (anon) could run.
-- None is used by a signed-out page; signed-in users keep access.
-- access.group_allows(uuid,text,uuid) let anyone test another user's permissions.
DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure AS fn
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname, p.proname) IN (
      ('access','group_allows'), ('access','require_group_permission'),
      ('platform','is_member'), ('platform','is_manager'), ('platform','role_of'),
      ('grc','role_in'), ('grc','need'),
      ('marketing','role_in'), ('marketing','require_admin'), ('marketing','require_editor'),
      ('spend','sees'), ('spend','sees_trip'), ('spend','sees_card'), ('spend','sees_advance'),
      ('planning','agent_learning'), ('planning','link_disconnect'),
      ('accounting','consolidated_cash'), ('accounting','intercompany_invoice_list'),
      ('public','getly_waitlist_count'))
  LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM anon, public', r.fn);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated, service_role', r.fn);
  END LOOP;
END $$;
