select cron.unschedule('credit-limit-weekly') where exists (select 1 from cron.job where jobname = 'credit-limit-weekly');
drop function if exists analytics.credit_limit_tick();
drop function if exists analytics.credit_limit_apply(uuid, uuid);
drop function if exists analytics.credit_limit_advisor(uuid, int);
drop function if exists analytics.cl_compute(uuid, date);
drop function if exists analytics.cl_habit(uuid, date);
drop function if exists analytics.cl_round_up(numeric);
