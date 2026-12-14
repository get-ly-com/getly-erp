select cron.unschedule('leave-liability-monthly') where exists (select 1 from cron.job where jobname = 'leave-liability-monthly');
drop function if exists hr.leave_liability_notify_all();
drop function if exists hr.leave_liability_notify(uuid);
drop function if exists hr.leave_liability(uuid);
drop function if exists hr.ll_build(uuid, date, numeric);
drop function if exists hr.ll_people(uuid, date, boolean);
drop function if exists hr.ll_oncost_pct(uuid, uuid, date);
drop function if exists hr.ll_yearly_pay(uuid, uuid);
drop table if exists hr.leave_liability_snapshots;
