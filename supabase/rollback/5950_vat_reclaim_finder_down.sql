select cron.unschedule('vat-reclaim-daily') where exists (select 1 from cron.job where jobname = 'vat-reclaim-daily');
drop function if exists analytics.vat_reclaim_notify_all();
drop function if exists analytics.vat_reclaim(uuid, int);
drop function if exists analytics.vr_build(uuid, int, date);
drop function if exists analytics.vr_scan(uuid, date, date, numeric);
drop function if exists analytics.vr_registered(uuid, date);
drop function if exists analytics.vr_rate(uuid, date);
drop function if exists analytics.vr_taxable_asset(text);
drop function if exists analytics.vr_not_taxable(text);
