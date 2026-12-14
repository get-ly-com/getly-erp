select cron.unschedule('retention-clock-monthly') where exists (select 1 from cron.job where jobname = 'retention-clock-monthly');
drop function if exists analytics.retention_notify_all();
drop function if exists analytics.retention_set(uuid, text, int, text);
drop function if exists analytics.retention_clock(uuid);
drop function if exists analytics.rt_build(uuid, date);
drop function if exists analytics.rt_dates(uuid, text);
drop table if exists core.retention_overrides;
drop table if exists core.retention_rules;
