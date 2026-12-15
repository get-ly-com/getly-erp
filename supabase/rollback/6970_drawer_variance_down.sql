select cron.unschedule('drawer-variance-daily') where exists (select 1 from cron.job where jobname = 'drawer-variance-daily');
drop function if exists commerce.dv6970_notify_all();
drop function if exists commerce.drawer_variance(uuid, int);
drop function if exists commerce.dv6970_build(uuid, date, int);
drop function if exists commerce.dv6970_shifts(uuid, timestamptz, timestamptz);
drop function if exists commerce.dv6970_tolerance(numeric);
