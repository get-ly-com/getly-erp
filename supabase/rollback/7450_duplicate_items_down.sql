-- Rollback for 7450 Duplicate items. Report only, so there is no data to restore.
select cron.unschedule(jobid) from cron.job where jobname = 'dup-items-daily';
drop function if exists analytics.di7450_notify_all();
drop function if exists analytics.di7450_dup_items(uuid, int);
drop function if exists analytics.di7450_build(uuid, int);
drop function if exists analytics.di7450_pairs(uuid);
drop function if exists analytics.di7450_sim(text, text);
drop function if exists analytics.di7450_variants(text);
drop function if exists analytics.di7450_numbers(text);
drop function if exists analytics.di7450_code_key(text, int);
drop function if exists analytics.di7450_norm_name(text);
