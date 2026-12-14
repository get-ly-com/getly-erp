select cron.unschedule('pay-habit-weekly') where exists (select 1 from cron.job where jobname = 'pay-habit-weekly');
drop function if exists analytics.pay_habit_tick();
drop function if exists analytics.customer_payment_habit(uuid, int);
drop function if exists analytics.ph_expected(uuid, date);
drop function if exists analytics.ph_compute(uuid, date);
drop function if exists analytics.ph_events(uuid, date);
drop function if exists analytics.ph_rules();
