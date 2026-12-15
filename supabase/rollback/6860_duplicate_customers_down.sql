select cron.unschedule('dup-customers-daily') where exists (select 1 from cron.job where jobname = 'dup-customers-daily');
drop function if exists analytics.dc6860_tick();
drop function if exists analytics.dc6860_not_same_mark(uuid, uuid, uuid);
drop function if exists analytics.dc6860_duplicate_customers(uuid, int);
drop function if exists analytics.dc6860_pairs(uuid);
drop function if exists analytics.dc6860_norm_name(text);
drop table if exists analytics.dc6860_not_same;
