drop function if exists projects.levelling_apply(uuid, uuid, int);
drop function if exists projects.levelling(uuid, uuid);
drop function if exists projects.health_board(uuid);
drop function if exists projects.health_one(uuid, uuid);
notify pgrst, 'reload schema';
