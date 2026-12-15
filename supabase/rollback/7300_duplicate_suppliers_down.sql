-- Rollback for 7300 Duplicate suppliers. Creates no tables; notifications already sent are left in place.
select cron.unschedule(jobid) from cron.job where jobname = 'dup-suppliers-daily';
drop function if exists analytics.ds7300_notify_all();
drop function if exists analytics.dup_suppliers(uuid, int);
drop function if exists analytics.ds7300_build(uuid, int);
drop function if exists analytics.ds7300_pairs(uuid);
drop function if exists analytics.ds7300_sim(text, text);
drop function if exists analytics.ds7300_name_numbers(text);
drop function if exists analytics.ds7300_bank_key(text, text, text, text, text);
drop function if exists analytics.ds7300_phone_key(text);
drop function if exists analytics.ds7300_email_shared(text);
drop function if exists analytics.ds7300_email_key(text);
drop function if exists analytics.ds7300_tax_key(text);
drop function if exists analytics.ds7300_code(text);
drop function if exists analytics.ds7300_norm_name(text);
