select cron.unschedule('labour-cost-pct-monthly') where exists (select 1 from cron.job where jobname = 'labour-cost-pct-monthly');
drop function if exists hr.labour_pct_notify_all();
drop function if exists hr.labour_cost_pct(uuid);
drop function if exists hr.lp_calc(uuid, date);
