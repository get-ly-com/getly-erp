select cron.unschedule('pay-method-cost-daily') where exists (select 1 from cron.job where jobname = 'pay-method-cost-daily');
drop function if exists analytics.pmc7060_notify_all();
drop function if exists analytics.pay_method_cost(uuid);
drop function if exists analytics.pmc7060_build(uuid, date);
drop function if exists analytics.pmc7060_rows(uuid, date, date);
drop function if exists analytics.pmc7060_is_card(text);
drop function if exists analytics.pmc7060_method(text);
