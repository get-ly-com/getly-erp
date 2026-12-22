-- 8890: access and audit trail for the platform file scanner (/dashboard/platform/file-scanner). Adds no tables.
-- The app server holds no master storage key, so customers' uploads are read with the platform admin's own sign-in.
-- One new read rule on storage.objects lets that work, only for a platform admin signed in with two steps, and only
-- between "file_scan_started" (uploads) and "file_scan_finished" in sysadmin.audit, 4 hours at most.
--   platform_file_scan_start   writes "file_scan_started" and returns its audit id
--   platform_file_scan_check   the route calls this before every batch: same admin, scan still running
--   platform_file_scan_files   the stored files, a page at a time
--   platform_file_scan_open    the test in the storage rule; false for everyone else, never an error
--   platform_file_scan_finish  writes "file_scan_finished" with the totals, which closes the access
-- Undo: supabase/rollback/8890_platform_file_scanner_down.sql

CREATE OR REPLACE FUNCTION public.platform_file_scan_start(p_source text, p_mode text)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_admin uuid := sysadmin.require_admin(); v_id bigint;
BEGIN
  IF p_source IS NULL OR p_source NOT IN ('storage', 'server') THEN RAISE EXCEPTION 'Choose what to scan'; END IF;
  IF p_mode IS NULL OR p_mode NOT IN ('normal', 'deep') THEN RAISE EXCEPTION 'Choose a normal or deep scan'; END IF;
  INSERT INTO sysadmin.audit (admin_id, action, detail)
  VALUES (v_admin, 'file_scan_started', jsonb_build_object('source', p_source, 'mode', p_mode))
  RETURNING id INTO v_id;
  RETURN v_id;
END $function$;

CREATE OR REPLACE FUNCTION public.platform_file_scan_check(p_scan bigint)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_admin uuid := sysadmin.require_admin(); v_source text;
BEGIN
  SELECT a.detail ->> 'source' INTO v_source FROM sysadmin.audit a
   WHERE a.id = p_scan AND a.admin_id = v_admin AND a.action = 'file_scan_started' AND a.at > now() - interval '4 hours'
     AND NOT EXISTS (SELECT 1 FROM sysadmin.audit f WHERE f.at >= a.at AND f.admin_id = v_admin AND f.action = 'file_scan_finished' AND f.detail ->> 'scan' = a.id::text);
  IF v_source IS NULL THEN RAISE EXCEPTION 'This scan has ended. Start a new one.'; END IF;
  RETURN v_source;
END $function$;

CREATE OR REPLACE FUNCTION public.platform_file_scan_files(p_scan bigint, p_after_bucket text DEFAULT '', p_after_name text DEFAULT '', p_limit integer DEFAULT 1000)
RETURNS TABLE (bucket text, name text, size bigint)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF public.platform_file_scan_check(p_scan) <> 'storage' THEN RAISE EXCEPTION 'This scan is not for uploads'; END IF;
  RETURN QUERY
    SELECT o.bucket_id, o.name, coalesce((o.metadata ->> 'size')::bigint, 0) FROM storage.objects o
     WHERE (o.bucket_id, o.name COLLATE "C") > (coalesce(p_after_bucket, ''), coalesce(p_after_name, '') COLLATE "C")
       AND o.archived_at IS NULL AND NOT o.is_delete_marker
     ORDER BY o.bucket_id, o.name COLLATE "C"
     LIMIT least(greatest(coalesce(p_limit, 1000), 1), 1000);
END $function$;

CREATE OR REPLACE FUNCTION public.platform_file_scan_open()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = (SELECT auth.uid()))
     AND coalesce((SELECT auth.jwt()) ->> 'aal', 'aal1') = 'aal2'
     AND EXISTS (SELECT 1 FROM sysadmin.audit a
                  WHERE a.at > now() - interval '4 hours' AND a.admin_id = (SELECT auth.uid())
                    AND a.action = 'file_scan_started' AND a.detail ->> 'source' = 'storage'
                    AND NOT EXISTS (SELECT 1 FROM sysadmin.audit f WHERE f.at >= a.at AND f.admin_id = a.admin_id
                                       AND f.action = 'file_scan_finished' AND f.detail ->> 'scan' = a.id::text));
$function$;

CREATE OR REPLACE FUNCTION public.platform_file_scan_finish(p_scan bigint, p_files integer, p_malicious integer, p_suspicious integer, p_stopped boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_source text := public.platform_file_scan_check(p_scan);
BEGIN
  INSERT INTO sysadmin.audit (admin_id, action, detail)
  VALUES (auth.uid(), 'file_scan_finished', jsonb_build_object('scan', p_scan, 'source', v_source,
    'files', greatest(p_files, 0), 'malicious', greatest(p_malicious, 0), 'suspicious', greatest(p_suspicious, 0), 'stopped', coalesce(p_stopped, false)));
END $function$;

REVOKE ALL ON FUNCTION public.platform_file_scan_start(text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.platform_file_scan_check(bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.platform_file_scan_finish(bigint, integer, integer, integer, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.platform_file_scan_start(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.platform_file_scan_check(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.platform_file_scan_finish(bigint, integer, integer, integer, boolean) TO authenticated;
REVOKE ALL ON FUNCTION public.platform_file_scan_files(bigint, text, text, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.platform_file_scan_open() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.platform_file_scan_files(bigint, text, text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.platform_file_scan_open() TO authenticated;

-- Read only. In a sub-select so it runs once per query, not once per file.
DROP POLICY IF EXISTS platform_file_scan_read ON storage.objects;
CREATE POLICY platform_file_scan_read ON storage.objects FOR SELECT TO authenticated
  USING ((SELECT public.platform_file_scan_open()));
