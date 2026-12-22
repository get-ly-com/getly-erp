-- Undo 8890. The audit rows stay.
DROP POLICY IF EXISTS platform_file_scan_read ON storage.objects;
DROP FUNCTION IF EXISTS public.platform_file_scan_open();
DROP FUNCTION IF EXISTS public.platform_file_scan_files(bigint, text, text, integer);
DROP FUNCTION IF EXISTS public.platform_file_scan_finish(bigint, integer, integer, integer, boolean);
DROP FUNCTION IF EXISTS public.platform_file_scan_check(bigint);
DROP FUNCTION IF EXISTS public.platform_file_scan_start(text, text);
