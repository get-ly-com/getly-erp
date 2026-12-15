-- Rollback for 7030 Customer overpayments
select cron.unschedule(jobid) from cron.job where jobname = 'customer-overpayments-daily';
drop function if exists analytics.customer_overpayments(uuid);
drop function if exists analytics.op7030_notify_all();
drop function if exists analytics.op7030_build(uuid, date);
drop function if exists analytics.op7030_bucket(int);
drop function if exists analytics.op7030_customers(uuid, date);
