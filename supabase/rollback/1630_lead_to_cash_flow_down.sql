-- Undo 1630 (lead to cash flow). Removes the two read-only functions; no data was stored, nothing else is touched.
drop function if exists analytics.lead_to_cash(uuid, int);
drop function if exists analytics.lead_to_cash_items(uuid);
delete from supabase_migrations.schema_migrations where name = '1630_lead_to_cash_flow';
notify pgrst, 'reload schema';
