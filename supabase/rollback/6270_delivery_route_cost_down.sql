select cron.unschedule('delivery-cost-monthly') where exists (select 1 from cron.job where jobname = 'delivery-cost-monthly');
drop function if exists analytics.delivery_cost_notify_all();
drop function if exists analytics.delivery_cost_default_save(uuid, text, numeric);
drop function if exists analytics.delivery_cost(uuid, int);
drop function if exists analytics.drc_build(uuid, int, date);
drop table if exists commerce.delivery_cost_defaults;
