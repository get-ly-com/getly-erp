select cron.unschedule('split-purchase-watch-daily') where exists (select 1 from cron.job where jobname = 'split-purchase-watch-daily');
drop function if exists analytics.sp7370_notify_all();
drop function if exists analytics.split_purchase_watch(uuid, int, int);
drop function if exists analytics.sp7370_build(uuid, int, int);
drop function if exists analytics.sp7370_chains(uuid, int, int);
drop function if exists analytics.sp7370_docs(uuid, date);
drop function if exists analytics.sp7370_limits(uuid);
drop function if exists analytics.sp7370_party(text, text);
