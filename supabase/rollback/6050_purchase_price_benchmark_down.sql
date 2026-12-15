select cron.unschedule('buy-price-weekly') where exists (select 1 from cron.job where jobname = 'buy-price-weekly');
drop function if exists analytics.buy_price_notify_all();
drop function if exists analytics.buy_price_benchmark(uuid, numeric);
drop function if exists analytics.bp_build(uuid, jsonb, numeric);
