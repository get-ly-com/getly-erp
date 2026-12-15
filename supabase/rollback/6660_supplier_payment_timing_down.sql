select cron.unschedule('supplier-payment-timing-daily') where exists (select 1 from cron.job where jobname = 'supplier-payment-timing-daily');
drop function if exists analytics.spt_notify_all();
drop function if exists analytics.supplier_payment_timing(uuid, int);
drop function if exists analytics.spt_by_supplier(uuid, date);
drop function if exists analytics.spt_events(uuid, date);
drop function if exists analytics.spt_rules();
