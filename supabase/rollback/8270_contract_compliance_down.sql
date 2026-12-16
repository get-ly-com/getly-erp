drop function if exists revenue.cc8270_delete(uuid, uuid);
drop function if exists revenue.cc8270_set_status(uuid, uuid, text, text);
drop function if exists revenue.cc8270_save(uuid, uuid, jsonb);
drop function if exists revenue.cc8270_list(uuid);
drop table if exists revenue.contract_requirements;
