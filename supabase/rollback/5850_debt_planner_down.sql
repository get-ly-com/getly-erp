select cron.unschedule('debt-plan-daily') where exists (select 1 from cron.job where jobname = 'debt-plan-daily');
drop function if exists analytics.debt_plan_notify_all();
drop function if exists analytics.debt_plan(uuid, numeric, numeric);
drop function if exists analytics.dp_build(uuid, numeric, numeric, date, jsonb);
drop function if exists analytics.dp_debts(uuid, date, numeric);
drop function if exists analytics.dp_sim(jsonb, numeric, boolean, int);
