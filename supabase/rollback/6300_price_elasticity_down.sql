select cron.unschedule('price-elasticity-monthly') where exists (select 1 from cron.job where jobname = 'price-elasticity-monthly');
drop function if exists analytics.el_notify_all();
drop function if exists analytics.price_elasticity(uuid);
drop function if exists analytics.el_build(uuid, date);
drop function if exists analytics.el_events(uuid, date);
drop function if exists analytics.el_logged(uuid, date);
drop function if exists analytics.el_lines(uuid, date, date);
drop function if exists analytics.el_pct(numeric);
