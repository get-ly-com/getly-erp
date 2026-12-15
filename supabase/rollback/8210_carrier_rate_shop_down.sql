drop function if exists field.lg_delete_rate(uuid, uuid);
drop function if exists field.lg_save_rate(uuid, uuid, jsonb);
drop function if exists field.lg_save_carrier(uuid, uuid, jsonb);
drop function if exists field.lg_carriers_overview(uuid);
drop function if exists field.lg_rate_shop(uuid, text, text, numeric, numeric);
drop function if exists field.lg_quote(uuid, text, text, numeric, numeric, date);
drop table if exists field.lg_carrier_rates;
drop table if exists field.lg_carriers;
