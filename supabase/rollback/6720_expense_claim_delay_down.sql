select cron.unschedule('expense-claim-delay-daily') where exists (select 1 from cron.job where jobname = 'expense-claim-delay-daily');
drop function if exists analytics.ecd_notify_all();
drop function if exists analytics.expense_claim_delay(uuid);
drop function if exists analytics.ecd_build(uuid, date);
drop function if exists analytics.ecd_waiting(uuid, date);
drop function if exists analytics.ecd_limit_repayment();
drop function if exists analytics.ecd_limit_approval();
