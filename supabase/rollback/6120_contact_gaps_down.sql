select cron.unschedule('contact-gaps-daily') where exists (select 1 from cron.job where jobname = 'contact-gaps-daily');
drop function if exists analytics.contact_gap_tick();
drop function if exists analytics.contact_gap_task(uuid, uuid, int);
drop function if exists analytics.contact_gap_snooze(uuid, uuid, int, int);
drop function if exists analytics.contact_gaps(uuid, int, int);
drop function if exists analytics.contact_gap_scan(uuid, numeric, int, int);
drop function if exists analytics.contact_gap_rules();
drop table if exists analytics.contact_gap_marks;
