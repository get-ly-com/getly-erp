-- Undo 8190 demand planning.
drop function if exists procure.df_save_sop(uuid, date, text, text, text, text, boolean);
drop function if exists procure.df_sop(uuid, date);
drop function if exists procure.df_delete_scenario(uuid, uuid);
drop function if exists procure.df_save_scenario(uuid, text, uuid, numeric, int, text);
drop function if exists procure.df_save_snapshot(uuid);
drop function if exists procure.df_save_settings(uuid, int, int);
drop function if exists procure.df_overview(uuid);
drop function if exists procure.df_units(uuid, uuid, date, date);
drop function if exists procure.df_item(uuid, uuid, int);
drop function if exists procure.df_run(numeric[], text, int);
drop function if exists procure.df_demand(uuid, uuid, date, date);
drop function if exists procure.df_require_member(uuid);
drop table if exists procure.df_sop_reviews;
drop table if exists procure.df_scenarios;
drop table if exists procure.df_snapshots;
drop table if exists procure.df_settings;
notify pgrst, 'reload schema';
