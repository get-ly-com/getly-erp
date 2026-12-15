-- Rollback for 8200 Order desk.
drop function if exists revenue.od8200_priorities(uuid);
drop function if exists revenue.od8200_delete_rule(uuid, uuid);
drop function if exists revenue.od8200_save_rule(uuid, uuid, jsonb);
drop function if exists revenue.od8200_rules(uuid);
drop function if exists revenue.od8200_all_orders(uuid);
drop function if exists revenue.od8200_open_orders(uuid);
drop function if exists revenue.od8200_require_manager(uuid);
drop table if exists revenue.order_rules;
