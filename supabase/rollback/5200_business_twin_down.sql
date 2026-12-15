-- Rollback for 5200_business_twin.sql
DROP FUNCTION IF EXISTS analytics.twin_scenario_delete(uuid, uuid);
DROP FUNCTION IF EXISTS analytics.twin_scenario_save(uuid, uuid, text, jsonb);
DROP FUNCTION IF EXISTS analytics.twin_scenarios_list(uuid);
DROP FUNCTION IF EXISTS analytics.twin_project(uuid, jsonb);
DROP FUNCTION IF EXISTS analytics.twin_baseline(uuid);
DROP FUNCTION IF EXISTS analytics.twin_lever(jsonb, text, numeric, numeric, numeric);
DROP TABLE IF EXISTS analytics.twin_scenarios;
