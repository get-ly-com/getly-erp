select cron.unschedule('tips-check-monthly') where exists (select 1 from cron.job where jobname = 'tips-check-monthly');
drop function if exists analytics.tips_check_notify_all();
drop function if exists analytics.tips_check(uuid);
drop function if exists analytics.tc_build(uuid, date);
drop function if exists analytics.tc_month(uuid, date, date);
drop function if exists analytics.tc_paid(uuid, date);
drop function if exists analytics.tc_is_tip(text, text);
