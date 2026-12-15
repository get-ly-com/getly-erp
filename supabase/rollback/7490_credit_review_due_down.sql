select cron.unschedule('credit-review-daily') where exists (select 1 from cron.job where jobname = 'credit-review-daily');
drop function if exists analytics.cr7490_tick();
drop function if exists analytics.cr7490_mark_reviewed(uuid, uuid, text);
drop function if exists analytics.cr7490_credit_review(uuid, int);
drop function if exists analytics.cr7490_compute(uuid, date);
drop function if exists analytics.cr7490_extras(uuid, date);
