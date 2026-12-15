select cron.unschedule('bounced-contacts-daily') where exists (select 1 from cron.job where jobname = 'bounced-contacts-daily');
drop function if exists analytics.bc7360_notify_all();
drop function if exists analytics.bounced_contacts(uuid);
drop function if exists analytics.bc7360_build(uuid);
drop function if exists analytics.bc7360_scan(uuid);
drop function if exists analytics.bc7360_rules();
