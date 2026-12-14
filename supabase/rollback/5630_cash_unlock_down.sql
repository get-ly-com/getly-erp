select cron.unschedule('cash-unlock-weekly') where exists (select 1 from cron.job where jobname = 'cash-unlock-weekly');
drop function if exists analytics.cash_unlock_warn_all(uuid);
drop function if exists analytics.cash_unlock(uuid);
drop function if exists analytics.cash_unlock_calc(uuid);
