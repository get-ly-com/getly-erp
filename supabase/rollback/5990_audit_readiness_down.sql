select cron.unschedule('audit-readiness-weekly') where exists (select 1 from cron.job where jobname = 'audit-readiness-weekly');
drop function if exists analytics.audit_ready_notify_all();
drop function if exists analytics.audit_readiness(uuid);
drop function if exists analytics.ar_build(uuid, date);
drop function if exists analytics.ar_check(text, text, int, boolean, numeric, numeric, numeric, numeric, text, text, text, text);
drop function if exists analytics.ar_loss(numeric, numeric, numeric);
drop table if exists accounting.audit_ready_snapshots;
