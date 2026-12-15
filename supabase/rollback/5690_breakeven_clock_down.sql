select cron.unschedule('breakeven-clock-daily') where exists (select 1 from cron.job where jobname = 'breakeven-clock-daily');
drop function if exists analytics.breakeven_notify_all();
drop function if exists analytics.breakeven_clock(uuid);
drop function if exists analytics.be_build(uuid, date);
drop function if exists analytics.be_month(uuid, date, date, numeric);
drop function if exists analytics.be_fixed_lines(uuid, date, date);
drop function if exists analytics.be_daily(uuid, date, date);
drop function if exists analytics.be_fixed_group(text);
drop function if exists analytics.be_class(text, text, text);
