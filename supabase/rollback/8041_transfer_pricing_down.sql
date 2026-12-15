drop function if exists accounting.transfer_pricing_delete_deal(uuid, uuid);
drop function if exists accounting.transfer_pricing_add_deal(uuid, uuid, date, text, numeric, numeric, numeric);
drop function if exists accounting.transfer_pricing_save_policy(uuid, jsonb);
drop function if exists accounting.transfer_pricing_overview(uuid);
drop function if exists accounting.tp8041_rows(uuid);
drop table if exists accounting.tp_deals;
drop table if exists accounting.tp_policies;
