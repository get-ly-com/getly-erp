select cron.unschedule('rep-scoreboard-weekly') where exists (select 1 from cron.job where jobname = 'rep-scoreboard-weekly');
drop function if exists analytics.rep_score_notify_all();
drop function if exists analytics.rep_scoreboard(uuid);
drop function if exists analytics.rs_compute(uuid, date, boolean);
