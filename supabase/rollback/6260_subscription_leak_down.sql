select cron.unschedule('subscription-leak-monthly') where exists (select 1 from cron.job where jobname = 'subscription-leak-monthly');
drop function if exists analytics.subscription_leak_notify_all();
drop function if exists analytics.subscription_leak(uuid);
drop function if exists analytics.sl_build(uuid);
drop function if exists analytics.sl_scan(uuid, int);
drop function if exists analytics.sl_brand(text);
drop function if exists analytics.sl_products();
drop function if exists analytics.sl_norm(text);
