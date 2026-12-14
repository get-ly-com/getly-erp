select cron.unschedule('concentration-alarm-daily') where exists (select 1 from cron.job where jobname = 'concentration-alarm-daily');
drop function if exists analytics.concentration_notify_all();
drop function if exists analytics.concentration_alarm(uuid);
drop function if exists analytics.cc_build(uuid, date);
drop function if exists analytics.cc_single_source(uuid, date);
drop function if exists analytics.cc_side(uuid, text, date);
drop function if exists analytics.cc_party(uuid, text, date, date);
drop function if exists analytics.cc_limits();
