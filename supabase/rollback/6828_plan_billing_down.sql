-- Rollback for 6828_plan_billing. Companies already switched to 'paid' by a card charge keep that
-- plan (sysadmin.tenant_plans rows with reason 'card subscription'); move them by hand if needed.
drop function if exists integrations.plan_billing_record(uuid, text, text, text, text);
drop function if exists integrations.plan_billing_due();
drop function if exists integrations.plan_billing_set_card(uuid, text, text);
drop function if exists integrations.plan_billing_set_customer(uuid, text);
drop function if exists integrations.plan_billing_info(uuid);
drop function if exists public.platform_set_quote(uuid, integer, text, text);
drop function if exists public.platform_upgrade_requests();
drop function if exists public.request_upgrade(uuid, text);
drop function if exists public.my_upgrade(uuid);
drop table if exists sysadmin.plan_subscriptions;
