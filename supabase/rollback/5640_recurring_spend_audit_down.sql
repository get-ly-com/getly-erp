select cron.unschedule('spend-audit-daily') where exists (select 1 from cron.job where jobname = 'spend-audit-daily');
drop function if exists analytics.spend_audit_warn_all();
drop function if exists analytics.spend_flag(uuid, text, text, text);
drop function if exists analytics.spend_audit(uuid, int);
drop function if exists analytics.spend_scan(uuid, int);
drop table if exists analytics.spend_flags;
