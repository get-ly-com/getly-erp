-- Rollback for 7120 Supplier reject rate. Read only build: no tables to drop.
select cron.unschedule('supplier-reject-rate-daily') where exists (select 1 from cron.job where jobname = 'supplier-reject-rate-daily');
drop function if exists analytics.supplier_reject_rate(uuid);
drop function if exists analytics.sr7120_notify_all();
drop function if exists analytics.sr7120_build(uuid, date);
drop function if exists analytics.sr7120_lines(uuid, date, date);
drop function if exists analytics.sr7120_reason(text);
