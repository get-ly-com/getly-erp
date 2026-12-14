select cron.unschedule('contract-radar-daily') where exists (select 1 from cron.job where jobname = 'contract-radar-daily');
drop function if exists analytics.contract_radar_tick();
drop function if exists analytics.contract_price_save(uuid, uuid, numeric, date);
drop function if exists analytics.contract_radar(uuid, int);
drop function if exists analytics.contract_scan(uuid);
drop function if exists analytics.cr_next_anniversary(date, date);
drop function if exists analytics.cr_annual(numeric, date, date);
drop table if exists analytics.contract_price_terms;
