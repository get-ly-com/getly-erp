select cron.unschedule('bundle-finder-weekly') where exists (select 1 from cron.job where jobname = 'bundle-finder-weekly');
drop function if exists analytics.bf_notify_all();
drop function if exists analytics.bundle_finder(uuid);
drop function if exists analytics.bf_compute(uuid, date);
drop function if exists analytics.bf_baskets(uuid, date, date);
drop function if exists analytics.bf_num(text);
