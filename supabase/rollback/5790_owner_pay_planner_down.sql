select cron.unschedule('owner-pay-daily') where exists (select 1 from cron.job where jobname = 'owner-pay-daily');
drop function if exists analytics.owner_pay_notify_all();
drop function if exists analytics.owner_pay_plan(uuid);
drop function if exists analytics.op_build(uuid, date);
drop function if exists analytics.op_liability(uuid, date, text, text);
drop function if exists analytics.op_history(uuid, date);
drop function if exists analytics.op_fixed_monthly(uuid, date);
drop function if exists analytics.op_is_draw(text, text);
