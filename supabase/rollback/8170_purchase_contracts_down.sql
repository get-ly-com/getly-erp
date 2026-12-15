drop function if exists procure.purchase_contract_end(uuid, uuid);
drop function if exists procure.purchase_contract_save(uuid, uuid, jsonb);
drop function if exists procure.purchase_contracts_list(uuid);
drop function if exists procure.pc8170_spent(uuid);
drop function if exists procure.pc8170_require_write(uuid);
drop table if exists procure.purchase_contracts;
