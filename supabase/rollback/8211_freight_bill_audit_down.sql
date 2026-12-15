drop function if exists field.lg_bills_overview(uuid);
drop function if exists field.lg_set_bill_status(uuid, uuid, text, text);
drop function if exists field.lg_save_bill(uuid, jsonb);
drop table if exists field.lg_freight_bills;
