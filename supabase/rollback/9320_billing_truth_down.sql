-- Undo 9320
select cron.unschedule('platform-billing-truth');
drop function public.platform_billing_agree(uuid, text, date), public.platform_billing_truth(text);
drop function platform.billing_truth_daily(), platform.billing_truth();
drop table platform.billing_told, platform.billing_agreements;
