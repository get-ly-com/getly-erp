drop function if exists billing.w8030_delete(uuid, uuid);
drop function if exists billing.w8030_save(uuid, text, numeric, numeric, numeric, numeric, int);
drop function if exists billing.w8030_list(uuid);
drop function if exists billing.w8030_project(uuid, numeric, numeric, numeric, numeric, int);
drop table if exists billing.whatif_scenarios;
-- billing.g8030_require_manager is also used by 8031: drop it after 8031 is rolled back.
drop function if exists billing.g8030_require_manager(uuid);
