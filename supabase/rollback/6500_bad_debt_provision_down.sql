select cron.unschedule('bad-debt-provision-daily') where exists (select 1 from cron.job where jobname = 'bad-debt-provision-daily');
drop function if exists analytics.bdp_notify_all();
drop function if exists analytics.bad_debt_provision(uuid);
drop function if exists analytics.bdp_build(uuid, date);
drop function if exists analytics.bdp_history(uuid, date);
drop function if exists analytics.bdp_current_rate(uuid, int);
drop function if exists analytics.bdp_label(int);
drop function if exists analytics.bdp_bucket(int);
