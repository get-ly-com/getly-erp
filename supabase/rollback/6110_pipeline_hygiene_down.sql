select cron.unschedule('pipeline-hygiene-weekly') where exists (select 1 from cron.job where jobname = 'pipeline-hygiene-weekly');
drop function if exists analytics.pipeline_hygiene_notify_all();
drop function if exists analytics.pipeline_hygiene_snooze(uuid, uuid, int);
drop function if exists analytics.pipeline_hygiene(uuid);
drop function if exists analytics.hyg_compute(uuid, date);
drop table if exists analytics.hygiene_snoozes;
