select cron.unschedule('credit-terms-daily') where exists (select 1 from cron.job where jobname = 'credit-terms-daily');
drop function if exists analytics.credit_terms_tick();
drop function if exists analytics.credit_terms_apply(uuid, uuid);
drop function if exists analytics.credit_terms_advisor(uuid, int);
drop function if exists analytics.ct_compute(uuid, date);
drop function if exists analytics.ct_round_up(numeric);
drop function if exists analytics.ct_step_up(numeric);
