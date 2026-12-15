select cron.unschedule('supplier-credit-chaser-daily') where exists (select 1 from cron.job where jobname = 'supplier-credit-chaser-daily');
drop function if exists analytics.scn_notify_all();
drop function if exists analytics.supplier_credit_chaser(uuid);
drop function if exists analytics.scn_build(uuid, date);
