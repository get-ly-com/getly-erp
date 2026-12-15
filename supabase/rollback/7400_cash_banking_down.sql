select cron.unschedule('cash-not-banked-daily') where exists (select 1 from cron.job where jobname = 'cash-not-banked-daily');
drop function if exists commerce.cb7400_notify_all();
drop function if exists commerce.cash_not_banked(uuid, int);
drop function if exists commerce.cb7400_build(uuid, date, int);
drop function if exists commerce.cb7400_deposits(uuid, date, date);
drop function if exists commerce.cb7400_takings(uuid, date, date);
drop function if exists commerce.cb7400_is_cash_deposit(text);
