-- Undo 5204: drop check back functions and the commitments table.
drop function if exists planning.check_back(uuid);
drop function if exists planning.cb_prices(uuid, text);
drop function if exists planning.cb_one(uuid, planning.commitments, text);
drop function if exists planning.cb_pace(numeric, numeric, numeric);
drop function if exists planning.sim_uncommit(uuid, uuid);
drop function if exists planning.sim_commit(uuid, uuid, text);
drop table if exists planning.commitments;
notify pgrst, 'reload schema';
