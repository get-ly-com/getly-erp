select cron.unschedule('churn-radar-daily') where exists (select 1 from cron.job where jobname = 'churn-radar-daily');
drop function if exists analytics.churn_tick();
drop function if exists analytics.churn_task(uuid, uuid);
drop function if exists analytics.churn_mark(uuid, uuid, text, int, text);
drop function if exists analytics.churn_radar(uuid, int);
drop function if exists analytics.churn_scan(uuid);
drop function if exists analytics.churn_rules();
drop table if exists analytics.churn_marks;
