select cron.unschedule('cert-expiry-daily') where exists (select 1 from cron.job where jobname = 'cert-expiry-daily');
drop function if exists hr.cert_expiry_notify_all();
drop function if exists hr.cert_expiry(uuid);
drop function if exists hr.ce_build(uuid, date);
drop function if exists hr.ce_conflicts(uuid, date, int);
drop function if exists hr.ce_items(uuid);
drop function if exists hr.ce_match(text, text);
