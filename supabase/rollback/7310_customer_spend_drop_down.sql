select cron.unschedule('spend-drop-daily') where exists (select 1 from cron.job where jobname = 'spend-drop-daily');
drop function if exists analytics.sd7310_tick();
drop function if exists analytics.sd7310_task(uuid, uuid);
drop function if exists analytics.sd7310_mark(uuid, uuid, text, int);
drop function if exists analytics.sd7310_view(uuid, int);
drop function if exists analytics.sd7310_scan(uuid);
drop function if exists analytics.sd7310_rules();
drop table if exists analytics.sd7310_marks;
