-- Monthly targets the ladder wrote into analytics.goals are kept (they are normal goals now).
select cron.unschedule('goal-ladder-daily') where exists (select 1 from cron.job where jobname = 'goal-ladder-daily');
drop function if exists analytics.ladder_tick();
drop function if exists analytics.ladder_remove(uuid, uuid);
drop function if exists analytics.ladder_set(uuid, text, int, numeric, text);
drop function if exists analytics.ladder_view(uuid);
drop function if exists analytics.ladder_weeks(uuid, text, int, numeric, jsonb);
drop function if exists analytics.ladder_pace(uuid, text, int, numeric, jsonb);
drop function if exists analytics.ladder_targets(numeric, jsonb);
drop function if exists analytics.ladder_shape(uuid, text, int, text);
drop function if exists analytics.ladder_months(uuid, text, int);
drop function if exists analytics.ladder_daily(uuid, text, date, date);
drop function if exists analytics.ladder_metrics();
drop table if exists analytics.goal_ladder;
