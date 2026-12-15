drop function if exists grc.df8352_delete(uuid, uuid);
drop function if exists grc.df8352_close(uuid, uuid, date, text);
drop function if exists grc.df8352_step(uuid, uuid, text, uuid, text, date);
drop function if exists grc.df8352_save(uuid, uuid, jsonb);
drop function if exists grc.df8352_list(uuid);
drop function if exists grc.df8352_severity(text, text, boolean);
drop table if exists grc.remediation_steps;
drop table if exists grc.deficiencies;
