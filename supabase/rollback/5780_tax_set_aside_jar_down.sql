select cron.unschedule('tax-jar-daily') where exists (select 1 from cron.job where jobname = 'tax-jar-daily');
drop function if exists analytics.tax_jar_notify_all();
drop function if exists analytics.tax_jar(uuid);
drop function if exists analytics.tj_build(uuid, date);
drop function if exists analytics.tj_vat(uuid, date, date);
drop function if exists analytics.tj_fiscal_start(uuid, date);
