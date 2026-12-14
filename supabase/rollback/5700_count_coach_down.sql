select cron.unschedule('count-coach-weekly') where exists (select 1 from cron.job where jobname = 'count-coach-weekly');
drop function if exists inventory.cc_notify_all();
drop function if exists inventory.count_coach(uuid);
drop function if exists inventory.cc_build(uuid, date, boolean);
drop function if exists inventory.cc_accuracy(uuid, date, date);
drop function if exists inventory.cc_counters(uuid, date);
drop function if exists inventory.cc_items(uuid, date);
drop function if exists inventory.cc_today(uuid, date);
drop function if exists inventory.cc_plan(uuid, date);
