select cron.unschedule('source-roi-monthly') where exists (select 1 from cron.job where jobname = 'source-roi-monthly');
drop function if exists analytics.source_roi_notify_all();
drop function if exists analytics.source_roi(uuid);
drop function if exists analytics.sr_build(uuid, date);
drop function if exists analytics.sr_row(text, text, int, int, int, numeric, numeric, numeric, numeric, numeric);
drop function if exists analytics.sr_customers(uuid, date, date);
drop function if exists analytics.sr_links(uuid);
drop function if exists analytics.sr_entries(uuid);
drop function if exists analytics.sr_norm(text);
