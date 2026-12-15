-- Rollback for 8380 BI data mart.
select cron.unschedule(jobid) from cron.job where jobname = 'bi-month-mart-nightly';
drop function if exists analytics.bi8380_refresh_all();
drop function if exists analytics.bi8380_overview(uuid, int);
drop function if exists analytics.bi8380_refresh(uuid);
drop function if exists analytics.bi8380_build(uuid);
drop table if exists analytics.bi_month_mart;
