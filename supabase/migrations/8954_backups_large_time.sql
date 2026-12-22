-- 8954 Backups for very large companies, part 2: time.
-- A call from the app gets 3 seconds unless its function says otherwise. Opening a backup of 1,100 lists takes about that long
-- (each list's restore rule is looked up), and the other three may clear away a big unfinished job first.
-- They check the server key before anything else, so this gives a stranger no extra time.
-- Undo: alter function ... reset statement_timeout, for the same four.
alter function planning.backup_srv_restore_tables(text, uuid, jsonb, jsonb, boolean, timestamptz) set statement_timeout to '60s';
alter function planning.backup_srv_claim(text) set statement_timeout to '60s';
alter function planning.backup_srv_made(text, uuid, bigint, text, integer, integer, text[]) set statement_timeout to '60s';
alter function planning.backup_srv_finish(text, uuid, text) set statement_timeout to '60s';
notify pgrst, 'reload schema';
