select cron.unschedule('order-combiner-daily') where exists (select 1 from cron.job where jobname = 'order-combiner-daily');
drop function if exists procure.order_combiner_notify_all();
drop function if exists procure.save_order_rules(uuid, uuid, numeric, numeric, numeric);
drop function if exists procure.order_combiner(uuid);
drop function if exists procure.oc_build(uuid);
drop function if exists procure.oc_items(uuid);
drop function if exists procure.oc_role(uuid);
alter table procure.vendor_terms drop column if exists min_order_value, drop column if exists free_delivery_over, drop column if exists delivery_fee;
