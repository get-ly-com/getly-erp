-- Undo for 6140_usage_tiers_proration.sql. Drops the usage charge and proration audit tables.
-- Only run after the app has stopped calling the /billing-usage routes, since the rows are lost.
drop table if exists billing.plan_change_prorations;
drop table if exists billing.usage_period_charges;

notify pgrst, 'reload schema';
