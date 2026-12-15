select cron.unschedule('asset-ledger-daily') where exists (select 1 from cron.job where jobname = 'asset-ledger-daily');
drop function if exists analytics.arl_notify_all();
drop function if exists analytics.asset_register_ledger(uuid);
drop function if exists analytics.arl_build(uuid, date);
drop function if exists analytics.arl_balance(uuid, uuid[], date);
drop function if exists analytics.arl_assets(uuid, date);
