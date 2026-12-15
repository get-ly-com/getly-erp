select cron.unschedule('returns-not-sent-back-daily') where exists (select 1 from cron.job where jobname = 'returns-not-sent-back-daily');
drop function if exists inventory.rtv7410_notify_all();
drop function if exists inventory.returns_not_sent_back(uuid);
drop function if exists inventory.rtv7410_build(uuid, date);
