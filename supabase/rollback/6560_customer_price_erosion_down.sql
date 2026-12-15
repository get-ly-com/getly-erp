select cron.unschedule('price-erosion-daily') where exists (select 1 from cron.job where jobname = 'price-erosion-daily');
drop function if exists analytics.cpe_notify_all();
drop function if exists analytics.customer_price_erosion(uuid, int, int);
drop function if exists analytics.cpe_build(uuid, date, int, int);
drop function if exists analytics.cpe_lines(uuid, date, date);
drop function if exists analytics.cpe_num(text);
