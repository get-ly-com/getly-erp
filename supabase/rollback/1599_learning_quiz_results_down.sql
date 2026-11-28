-- Undo 1599 (quiz results by question). Removes one read-only function; no data is touched.
drop function if exists learning.quiz_results(uuid, uuid);
delete from supabase_migrations.schema_migrations where name = '1599_learning_quiz_results';
notify pgrst, 'reload schema';
