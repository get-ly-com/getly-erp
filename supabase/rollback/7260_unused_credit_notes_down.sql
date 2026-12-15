select cron.unschedule('unused-credit-notes-daily') where exists (select 1 from cron.job where jobname = 'unused-credit-notes-daily');
drop function if exists analytics.ucn7260_notify_all();
drop function if exists analytics.unused_credit_notes(uuid);
drop function if exists analytics.ucn7260_build(uuid, date);
drop function if exists analytics.ucn7260_rows(jsonb);
drop function if exists analytics.ucn7260_all(uuid, date);
drop function if exists analytics.ucn7260_bucket(int);
drop function if exists analytics.ucn7260_items(uuid);
