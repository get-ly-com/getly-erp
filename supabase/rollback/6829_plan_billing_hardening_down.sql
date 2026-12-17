-- Rollback for 6829: re-apply the 6828 bodies of plan_billing_info (6828b), plan_billing_record and
-- platform_set_quote from supabase/migrations/6828_plan_billing.sql, then:
drop function if exists integrations.plan_billing_lapse();
drop table if exists sysadmin.plan_charges;
