-- Undo 1615 (saved messages in Team chat). Removes everyone's saved list; messages themselves are untouched.
drop function if exists discuss.saved_in(uuid, uuid);
drop function if exists discuss.my_saved(uuid, boolean);
drop function if exists discuss.set_saved_done(uuid, bigint, boolean);
drop function if exists discuss.unsave_message(uuid, bigint);
drop function if exists discuss.save_message(uuid, bigint, timestamptz);
drop table if exists discuss.saved;
delete from supabase_migrations.schema_migrations where name = '1615_discuss_saved_messages';
notify pgrst, 'reload schema';
