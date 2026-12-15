select cron.unschedule('lease-clock-daily') where exists (select 1 from cron.job where jobname = 'lease-clock-daily');
drop function if exists analytics.lease_clock_tick();
drop function if exists analytics.lease_terms_save(uuid, uuid, int, boolean, int);
drop function if exists analytics.lease_clock(uuid, int);
drop function if exists analytics.lease_scan(uuid);
drop function if exists analytics.lc_kind(text, text);
drop table if exists analytics.lease_terms;
