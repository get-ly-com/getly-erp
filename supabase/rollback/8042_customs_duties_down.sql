drop function if exists accounting.customs_overview(uuid);
drop function if exists accounting.customs_delete_tariff(uuid, uuid);
drop function if exists accounting.customs_save_tariff(uuid, jsonb);
drop function if exists accounting.customs_save_entry(uuid, text, date, text, text, text, numeric, numeric, numeric);
drop function if exists accounting.customs_estimate(uuid, text, text, text, numeric, numeric, numeric);
drop table if exists accounting.customs_entries;
drop table if exists accounting.customs_tariffs;
