-- Undo 1610 (help article feedback and searches with no results). Removes the two tables and their functions;
-- the help articles themselves are not touched.
drop function if exists public.platform_help_miss_clear(text);
drop function if exists public.platform_help_feedback();
drop function if exists public.help_search_miss(text);
drop function if exists public.help_feedback_mine(text);
drop function if exists public.help_feedback_save(text, boolean, text);
drop table if exists platform.help_search_misses;
drop table if exists platform.help_feedback;
delete from supabase_migrations.schema_migrations where name = '1610_help_feedback';
notify pgrst, 'reload schema';
