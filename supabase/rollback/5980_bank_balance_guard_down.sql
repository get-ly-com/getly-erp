select cron.unschedule('bank-guard-daily') where exists (select 1 from cron.job where jobname = 'bank-guard-daily');
drop function if exists analytics.bank_guard_notify_all();
drop function if exists analytics.bank_guard_set_limit(uuid, uuid, numeric);
drop function if exists analytics.bank_guard(uuid);
drop function if exists analytics.bg_build(uuid, date);
drop function if exists analytics.bg_assign(uuid, jsonb, uuid);
drop table if exists accounting.bank_overdraft_limits;
