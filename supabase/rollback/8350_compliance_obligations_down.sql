drop function if exists grc.ob8350_delete(uuid, uuid);
drop function if exists grc.ob8350_done(uuid, uuid, date, text);
drop function if exists grc.ob8350_save(uuid, uuid, jsonb);
drop function if exists grc.ob8350_list(uuid);
drop function if exists grc.ob8350_next(date, text);
drop table if exists grc.obligation_log;
drop table if exists grc.obligations;
-- cg8350_role / cg8350_people are used by 8351 and 8352: roll those back first
drop function if exists grc.cg8350_people(uuid);
drop function if exists grc.cg8350_role(uuid, boolean);
