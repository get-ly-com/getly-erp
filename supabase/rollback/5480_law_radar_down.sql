select cron.unschedule('law-radar-daily') where exists (select 1 from cron.job where jobname = 'law-radar-daily');
drop function if exists core.radar_warn_all();
drop function if exists core.radar_ack(uuid, text, boolean);
drop function if exists core.radar_view(uuid);
drop function if exists core.radar_items(uuid);
drop function if exists core.radar_band(text);
drop function if exists core.radar_revenue(uuid, date, date);
drop table if exists core.radar_acks;
