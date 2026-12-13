-- Undo 5200: drop the ripple functions. planning.sim_* from 1631 are untouched.
drop function if exists planning.sim_ripple(uuid, jsonb, integer, integer);
drop function if exists planning.sim_employer_share(uuid);
drop function if exists planning.sim_eos_share(text);
drop function if exists planning.sim_threshold(jsonb);
notify pgrst, 'reload schema';
