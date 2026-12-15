select cron.unschedule('reorder-due-daily') where exists (select 1 from cron.job where jobname = 'reorder-due-daily');
drop function if exists analytics.rod_tick();
drop function if exists analytics.rod_task(uuid, uuid);
drop function if exists analytics.rod_mark(uuid, uuid, text, int, text);
drop function if exists analytics.customer_reorder_due(uuid, int);
drop function if exists analytics.rod_scan(uuid);
drop function if exists analytics.rod_rules();
drop table if exists analytics.rod_marks;
