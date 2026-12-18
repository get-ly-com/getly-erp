-- Undo 8660 export guard. Drops the rules, log and requests (the log is lost).
-- accounting.data_exports keeps its widened format check: rows written with xlsx/pdf/other would fail the
-- old json/csv check, so it is put back only as NOT VALID (new rows checked, old rows kept).
drop function if exists public.export_guard_check(uuid, text, text, int, text[], jsonb);
drop function if exists public.export_guard_record(uuid, text, text, int, text[], text[], uuid);
drop function if exists public.export_guard_request(uuid, text, text, int, text[], text);
drop function if exists public.export_guard_decide(uuid, uuid, boolean, text);
drop function if exists public.export_guard_settings_get(uuid);
drop function if exists public.export_guard_settings_save(uuid, text[], int, int, text, text[], text[], boolean);
drop function if exists public.export_guard_overview(uuid, int);
drop function if exists public.export_guard_my_requests(uuid);
drop function if exists security.export_alert(uuid, uuid, text, text, text, text, text, jsonb, text);
drop function if exists security.export_rules_of(uuid);
drop function if exists security.export_clean_format(text);
drop function if exists security.export_clean_columns(text[]);
drop table if exists security.export_log;
drop function if exists security.export_log_append_only();
drop table if exists security.export_requests;
drop table if exists security.export_rules;
alter table accounting.data_exports drop constraint if exists data_exports_format_check;
alter table accounting.data_exports add constraint data_exports_format_check check (format in ('json', 'csv', 'zip')) not valid;
