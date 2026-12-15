select cron.unschedule('manual-journal-watch-daily') where exists (select 1 from cron.job where jobname = 'manual-journal-watch-daily');
drop function if exists analytics.mjw_notify_all();
drop function if exists analytics.manual_journal_watch(uuid);
drop function if exists analytics.mjw_scan(uuid, date, int);
