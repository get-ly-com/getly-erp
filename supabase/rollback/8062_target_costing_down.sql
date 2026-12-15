drop function if exists accounting.target_cost_delete(uuid, uuid);
drop function if exists accounting.target_cost_save(uuid, uuid, text, uuid, numeric, numeric, jsonb, text);
drop function if exists accounting.target_costing(uuid);
drop table if exists accounting.target_costs;
