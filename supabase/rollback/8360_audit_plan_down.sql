drop function if exists grc.am_plan_delete(uuid, uuid);
drop function if exists grc.am_plan_save(uuid, uuid, int, text, text, int, int, date, boolean, int, int, text, uuid, text);
drop function if exists grc.am_plan(uuid, int);
drop function if exists grc.am8360_score(int, int, date, boolean, int, int);
drop table if exists grc.am8360_plan_items;
drop function if exists grc.am8360_access(uuid, boolean);
