select cron.unschedule('credit-note-ratio-daily') where exists (select 1 from cron.job where jobname = 'credit-note-ratio-daily');
drop function if exists analytics.cnr_notify_all();
drop function if exists analytics.credit_note_ratio(uuid);
drop function if exists analytics.cnr_build(uuid, date);
