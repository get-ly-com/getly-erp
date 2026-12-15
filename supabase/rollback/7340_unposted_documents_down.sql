select cron.unschedule('unposted-documents-daily') where exists (select 1 from cron.job where jobname = 'unposted-documents-daily');
drop function if exists accounting.up7340_notify_all();
drop function if exists accounting.up7340_unposted(uuid);
drop function if exists accounting.up7340_build(uuid, date);
drop function if exists accounting.up7340_items(uuid, date, int);
