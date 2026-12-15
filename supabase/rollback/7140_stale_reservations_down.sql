select cron.unschedule('stale-reservations-daily') where exists (select 1 from cron.job where jobname = 'stale-reservations-daily');
drop function if exists analytics.ssr7140_notify_all();
drop function if exists analytics.stale_reservations(uuid);
drop function if exists analytics.ssr7140_build(uuid, date);
drop function if exists analytics.ssr7140_bucket(int);
drop function if exists analytics.ssr7140_items(uuid, date);
drop function if exists analytics.ssr7140_lines(uuid, date);
drop function if exists analytics.ssr7140_open_lines(uuid, date);
