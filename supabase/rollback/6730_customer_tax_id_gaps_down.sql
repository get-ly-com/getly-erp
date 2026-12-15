select cron.unschedule('tax-id-gaps-daily') where exists (select 1 from cron.job where jobname = 'tax-id-gaps-daily');
drop function if exists analytics.tig_notify_all();
drop function if exists analytics.customer_tax_id_gaps(uuid, int);
drop function if exists analytics.tig_compute(uuid, date);
drop function if exists analytics.tig_business_name(text);
drop function if exists analytics.tig_is_placeholder(text);
drop function if exists analytics.tig_prefix_country(text);
drop function if exists analytics.tig_rules();
drop function if exists analytics.tig_norm(text);
