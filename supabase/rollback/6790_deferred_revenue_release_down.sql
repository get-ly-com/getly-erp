select cron.unschedule('drr-6790-deferred-revenue-release') where exists (select 1 from cron.job where jobname = 'drr-6790-deferred-revenue-release');
drop function if exists analytics.drr_notify_all();
drop function if exists analytics.deferred_revenue_release(uuid);
drop function if exists analytics.drr_build(uuid, date);
drop function if exists analytics.drr_rows(uuid, date);
drop function if exists analytics.drr_candidates(uuid, date);
drop function if exists analytics.drr_term_months(text);
