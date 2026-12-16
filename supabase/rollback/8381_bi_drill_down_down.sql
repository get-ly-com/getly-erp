-- Rollback for 8381 BI drill-down. No tables were added.
drop function if exists analytics.bi8381_drill(uuid, text, date, text);
drop function if exists analytics.bi8381_lines(uuid, text, date);
