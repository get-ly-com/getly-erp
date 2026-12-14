select cron.unschedule('supplier-dependency-monthly') where exists (select 1 from cron.job where jobname = 'supplier-dependency-monthly');
drop function if exists analytics.supplier_dependency_notify_all();
drop function if exists analytics.supplier_dependency(uuid);
drop table if exists analytics.supplier_dependency_snapshots;
drop function if exists analytics.sd_build(uuid, date);
drop function if exists analytics.sd_item_sources(uuid, date);
drop function if exists analytics.sd_item_sales(uuid, date);
drop function if exists analytics.sd_vendor_place(uuid);
drop function if exists analytics.sd_limits();
