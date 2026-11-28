-- Undo 1614 (register sales report). Read-only report, so nothing else needs undoing.
drop function if exists commerce.pos_sales_report(uuid, integer, text);
delete from supabase_migrations.schema_migrations where name = '1614_pos_sales_report';
notify pgrst, 'reload schema';
