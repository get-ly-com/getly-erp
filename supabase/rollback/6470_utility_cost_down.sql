select cron.unschedule('utility-cost-monthly') where exists (select 1 from cron.job where jobname = 'utility-cost-monthly');
drop function if exists analytics.utility_cost_notify_all();
drop function if exists analytics.utility_cost(uuid);
drop function if exists analytics.uc_build(uuid, date);
drop function if exists analytics.uc_kinds(uuid, date);
drop function if exists analytics.uc_sales(uuid, date);
drop function if exists analytics.uc_costs(uuid, date);
drop function if exists analytics.uc_kind(text, text, text);
drop function if exists analytics.uc_kind_of(text);
