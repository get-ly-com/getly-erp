-- Undo 1617 (social posting schedule). Removes the weekly times; posts and their dates are not touched.
drop function if exists social.queue_next_slot(uuid, uuid);
drop function if exists social.queue_slots_save(uuid, jsonb);
drop function if exists social.queue_slots_list(uuid);
drop table if exists social.queue_slots;
delete from supabase_migrations.schema_migrations where name = '1617_social_posting_schedule';
notify pgrst, 'reload schema';
