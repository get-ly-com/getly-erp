select cron.unschedule('payroll-change-bridge-daily') where exists (select 1 from cron.job where jobname = 'payroll-change-bridge-daily');
drop function if exists hr.pcb_notify_all();
drop function if exists hr.payroll_change_bridge(uuid, uuid);
drop function if exists hr.pcb_build(uuid, uuid);
drop function if exists hr.pcb_people(uuid, uuid, uuid);
drop function if exists hr.pcb_pair(uuid, uuid);
