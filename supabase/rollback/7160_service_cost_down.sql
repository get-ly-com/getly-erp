select cron.unschedule('service-cost-daily') where exists (select 1 from cron.job where jobname = 'service-cost-daily');
drop function if exists analytics.cs7160_tick();
drop function if exists analytics.service_cost_map(uuid, numeric, numeric, numeric);
drop function if exists analytics.cs7160_compute(uuid, numeric, numeric, numeric, date);
