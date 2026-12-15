select cron.unschedule('customer-value-daily') where exists (select 1 from cron.job where jobname = 'customer-value-daily');
drop function if exists analytics.customer_value_tick();
drop function if exists analytics.customer_value_map(uuid, int);
drop function if exists analytics.cv_compute(uuid, date);
drop table if exists analytics.customer_value_snapshots;
