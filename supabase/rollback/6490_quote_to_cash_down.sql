select cron.unschedule('quote-to-cash-monthly') where exists (select 1 from cron.job where jobname = 'quote-to-cash-monthly');
drop function if exists analytics.quote_to_cash_tick();
drop function if exists analytics.quote_to_cash(uuid);
drop function if exists analytics.q2c_build(uuid, date);
drop function if exists analytics.q2c_quotes(uuid, date);
drop function if exists analytics.q2c_rules();
