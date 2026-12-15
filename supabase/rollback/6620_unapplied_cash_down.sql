select cron.unschedule('unapplied-cash-daily') where exists (select 1 from cron.job where jobname = 'unapplied-cash-daily');
drop function if exists analytics.uac_notify_all();
drop function if exists analytics.unapplied_cash(uuid);
drop function if exists analytics.uac_build(uuid, date);
drop function if exists analytics.uac_aged(uuid, date);
drop function if exists analytics.uac_bucket(int);
drop function if exists analytics.uac_items(uuid);
