-- Undo 7460 Month-End Cut-off. No tables were added.
select cron.unschedule('month-end-cutoff-daily') where exists (select 1 from cron.job where jobname = 'month-end-cutoff-daily');
drop function if exists analytics.month_end_cutoff(uuid, date);
drop function if exists analytics.co7460_notify_all();
drop function if exists analytics.co7460_build(uuid, date);
drop function if exists analytics.co7460_lines(uuid, date, date);
drop function if exists analytics.co7460_role(uuid);
