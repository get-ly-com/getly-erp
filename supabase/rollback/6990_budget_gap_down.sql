select cron.unschedule('budget-gap-daily') where exists (select 1 from cron.job where jobname = 'budget-gap-daily');
drop function if exists analytics.bg6990_notify_all();
drop function if exists analytics.budget_gap(uuid);
drop function if exists analytics.bg6990_build(uuid, date);
drop function if exists analytics.bg6990_lines(uuid, date);
