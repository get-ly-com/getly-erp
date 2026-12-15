select cron.unschedule('stored-value-monthly') where exists (select 1 from cron.job where jobname = 'stored-value-monthly');
drop function if exists analytics.stored_value_notify_all();
drop function if exists analytics.stored_value_liability(uuid);
drop function if exists analytics.sv_build(uuid, int, int, int);
drop function if exists analytics.sv_breakage(uuid, int, int, numeric, numeric);
drop function if exists analytics.sv_unpack(jsonb);
drop function if exists analytics.sv_accounts(uuid);
drop function if exists analytics.sv_items(uuid);
