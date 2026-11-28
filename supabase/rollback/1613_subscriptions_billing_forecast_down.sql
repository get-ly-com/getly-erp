-- Undo 1613 (subscriptions billing forecast). Removes the one read-only function; no data is touched.
drop function if exists billing.billing_forecast(uuid, integer);
delete from supabase_migrations.schema_migrations where name = '1613_subscriptions_billing_forecast';
notify pgrst, 'reload schema';
