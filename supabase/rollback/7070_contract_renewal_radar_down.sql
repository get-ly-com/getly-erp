select cron.unschedule('contract-renewal-radar-daily') where exists (select 1 from cron.job where jobname = 'contract-renewal-radar-daily');
drop function if exists analytics.cr7070_tick();
drop function if exists analytics.contract_renewal_decide(uuid, uuid, text, text);
drop function if exists analytics.contract_renewal_radar(uuid);
drop function if exists analytics.cr7070_scan(uuid, date);
-- Decisions already written stay in revenue.contract_events (kind renewal_decided), which planning.contract_renewals also reads.
