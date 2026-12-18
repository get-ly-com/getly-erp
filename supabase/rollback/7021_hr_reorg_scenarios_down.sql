-- Down for 7021 Org planning / reorgs
DROP FUNCTION IF EXISTS hr.reorg_apply(uuid, uuid);
DROP FUNCTION IF EXISTS hr.reorg_preview(uuid, uuid);
DROP FUNCTION IF EXISTS hr.reorg_move_delete(uuid, uuid);
DROP FUNCTION IF EXISTS hr.reorg_move_save(uuid, uuid, jsonb);
DROP FUNCTION IF EXISTS hr.reorg_delete(uuid, uuid);
DROP FUNCTION IF EXISTS hr.reorg_save(uuid, uuid, jsonb);
DROP FUNCTION IF EXISTS hr.reorg_list(uuid);
DROP FUNCTION IF EXISTS hr.reorg_draft(uuid, uuid);
DROP FUNCTION IF EXISTS hr.reorg_annual(text, numeric, numeric);
DROP TABLE IF EXISTS hr.reorg_moves;
DROP TABLE IF EXISTS hr.reorg_scenarios;
