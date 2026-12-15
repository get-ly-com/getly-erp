-- Rollback for 8382 Saved KPIs.
drop function if exists analytics.bi8382_delete(uuid, uuid);
drop function if exists analytics.bi8382_save(uuid, uuid, text, text, numeric, text);
drop function if exists analytics.bi8382_list(uuid);
drop function if exists analytics.bi8382_value(uuid, text, date);
drop table if exists analytics.bi_saved_kpis;
