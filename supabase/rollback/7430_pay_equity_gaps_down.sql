-- Undo 7430 Pay Equity Gaps. Read-only feature: no tables or data to restore.
select cron.unschedule(jobid) from cron.job where jobname = 'pay-equity-gaps-daily';
drop function if exists comp.pe7430_notify_all();
drop function if exists comp.pe7430_pay_equity(uuid);
drop function if exists comp.pe7430_build(uuid, numeric);
drop function if exists comp.pe7430_rows(uuid);
