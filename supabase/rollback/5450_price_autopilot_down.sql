select cron.unschedule('price-autopilot-daily') where exists (select 1 from cron.job where jobname = 'price-autopilot-daily');
drop function if exists analytics.price_autopilot_cron();
drop function if exists analytics.price_autopilot_view(uuid);
drop function if exists analytics.price_autopilot_undo(uuid, uuid);
drop function if exists analytics.price_leash_set(uuid, text, numeric, int, int);
drop function if exists analytics.price_autopilot_run(uuid);
drop function if exists analytics.price_autopilot_plan(uuid);
drop table if exists analytics.price_autopilot_log;
drop table if exists analytics.price_leash;
