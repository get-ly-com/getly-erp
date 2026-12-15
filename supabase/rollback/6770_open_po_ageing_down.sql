select cron.unschedule('open-po-ageing-daily') where exists (select 1 from cron.job where jobname = 'open-po-ageing-daily');
drop function if exists analytics.opa_notify_all();
drop function if exists analytics.open_po_ageing(uuid);
drop function if exists analytics.opa_build(uuid, date);
drop function if exists analytics.opa_orders(uuid, date);
