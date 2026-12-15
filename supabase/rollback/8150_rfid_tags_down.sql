drop function if exists inventory.rfid_record_reads(uuid, text, uuid);
drop function if exists inventory.rfid_save_tag(uuid, uuid, text, uuid, uuid, text, text);
drop function if exists inventory.rfid_overview(uuid);
drop function if exists inventory.rf8150_role(uuid, boolean);
drop table if exists inventory.rfid_tags;
