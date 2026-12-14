select cron.unschedule('self-close-daily') where exists (select 1 from cron.job where jobname = 'self-close-daily');
drop function if exists accounting.self_close_cron();
drop function if exists accounting.self_close_view(uuid);
drop function if exists accounting.self_close_undo_lock(uuid, uuid);
drop function if exists accounting.self_close_set(uuid, boolean, int, boolean, boolean);
drop function if exists accounting.self_close_now(uuid);
drop function if exists accounting.self_close_do(uuid, date, text, boolean, boolean);
drop table if exists accounting.self_close_runs;
drop table if exists accounting.self_close_settings;
