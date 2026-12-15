select cron.unschedule('bank-fee-watch-daily') where exists (select 1 from cron.job where jobname = 'bank-fee-watch-daily');
drop function if exists accounting.bf7080_notify_all();
drop function if exists accounting.bf7080_bank_fees(uuid);
drop function if exists accounting.bf7080_build(uuid, date);
drop function if exists accounting.bf7080_months(uuid, date);
drop function if exists accounting.bf7080_lines(uuid, date);
drop function if exists accounting.bf7080_is_fee_text(text);
drop function if exists accounting.bf7080_is_fee_account(text);
