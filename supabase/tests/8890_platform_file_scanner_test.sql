-- Run on a throwaway database that has 8890 and sysadmin. Everything is rolled back.
-- Needs storage.objects with row security on and 3 current files in it, none readable by these users.
-- Needs two rows in sysadmin.admins: ...0001 and ...0002; auth.uid() and the "aal" claim come from t.uid / t.aal.
BEGIN;
CREATE FUNCTION pg_temp.refuses(p_sql text, p_like text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN EXECUTE p_sql; EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE p_like THEN RETURN; END IF;
    RAISE EXCEPTION 'wrong refusal for %: %', p_sql, SQLERRM;
  END;
  RAISE EXCEPTION 'not refused: %', p_sql;
END $$;
SET LOCAL ROLE anon;
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_start('storage','normal')$q$, 'permission denied%');
RESET ROLE; SET LOCAL ROLE authenticated;
SET LOCAL t.aal = 'aal2'; SET LOCAL t.uid = '00000000-0000-0000-0000-000000000009';
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_start('storage','normal')$q$, 'Not found');
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_check(1)$q$, 'Not found');
SET LOCAL t.uid = '00000000-0000-0000-0000-000000000001'; SET LOCAL t.aal = 'aal1';
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_start('storage','normal')$q$, 'Two-factor%');
SET LOCAL t.aal = 'aal2';
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_start('other','normal')$q$, 'Choose what%');
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_start('storage',NULL)$q$, 'Choose a normal%');
DO $$ BEGIN ASSERT (SELECT count(*) FROM storage.objects) = 0, 'closed before a scan'; END $$;
SELECT public.platform_file_scan_start('server','normal');
DO $$ BEGIN ASSERT (SELECT count(*) FROM storage.objects) = 0, 'a server scan opens no uploads'; END $$;
SELECT set_config('t.scan', public.platform_file_scan_start('storage','deep')::text, true);
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_check(NULL)$q$, 'This scan has ended%');
DO $$ BEGIN ASSERT public.platform_file_scan_check(current_setting('t.scan')::bigint) = 'storage'; END $$;
DO $$ DECLARE s bigint := current_setting('t.scan')::bigint; n int; BEGIN
  ASSERT (SELECT count(*) FROM storage.objects) = 3, 'open during a scan';
  ASSERT (SELECT count(*) FROM public.platform_file_scan_files(s)) = 3;
  ASSERT (SELECT string_agg(f.name, ',') FROM public.platform_file_scan_files(s, 'a', 'x', 1) f) = 'y';
  UPDATE storage.objects SET name = 'changed'; GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 0, 'read only';
  DELETE FROM storage.objects; GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 0, 'read only';
END $$;
SET LOCAL t.aal = 'aal1';
DO $$ BEGIN ASSERT (SELECT count(*) FROM storage.objects) = 0, 'needs two steps'; END $$;
SET LOCAL t.aal = 'aal2'; SET LOCAL t.uid = '00000000-0000-0000-0000-000000000002';
DO $$ BEGIN ASSERT (SELECT count(*) FROM storage.objects) = 0, 'only the admin who started it'; END $$;
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_files(current_setting('t.scan')::bigint)$q$, 'This scan has ended%');
SET LOCAL t.uid = '00000000-0000-0000-0000-000000000001';
SELECT public.platform_file_scan_finish(current_setting('t.scan')::bigint, 11, 1, 2, false);
DO $$ BEGIN ASSERT (SELECT count(*) FROM storage.objects) = 0, 'closed after the scan'; END $$;
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_check(current_setting('t.scan')::bigint)$q$, 'This scan has ended%');
SET LOCAL t.uid = '00000000-0000-0000-0000-000000000002';
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_check(current_setting('t.scan')::bigint)$q$, 'This scan has ended%');
RESET ROLE;
DO $$ BEGIN ASSERT (SELECT count(*) FROM sysadmin.audit WHERE action = 'file_scan_finished' AND detail @> '{"files":11,"malicious":1,"source":"storage"}') = 1; END $$;
UPDATE sysadmin.audit SET at = now() - interval '5 hours';
SET LOCAL t.uid = '00000000-0000-0000-0000-000000000001';
SELECT pg_temp.refuses($q$SELECT public.platform_file_scan_check(current_setting('t.scan')::bigint)$q$, 'This scan has ended%');
ROLLBACK;
SELECT '8890 tests passed' AS result;
