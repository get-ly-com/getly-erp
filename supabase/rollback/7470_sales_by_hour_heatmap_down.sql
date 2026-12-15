-- Rollback for 7470 Sales by Hour Heatmap. No tables were added; drops the job and the functions only.
select cron.unschedule(jobid) from cron.job where jobname = 'hour-heatmap-daily';
drop function if exists analytics.hh7470_notify_all();
drop function if exists analytics.hh7470_heatmap(uuid);
drop function if exists analytics.hh7470_calc(uuid, date);
drop function if exists analytics.hh7470_grid(uuid, date, date, text, int);
