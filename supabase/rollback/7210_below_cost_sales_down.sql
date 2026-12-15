select cron.unschedule('bc7210-below-cost-sales-daily') where exists (select 1 from cron.job where jobname = 'bc7210-below-cost-sales-daily');
drop function if exists analytics.bc7210_notify_all();
drop function if exists analytics.below_cost_sales(uuid);
drop function if exists analytics.bc7210_build(uuid, date);
drop function if exists analytics.bc7210_lines(uuid, date, date);
