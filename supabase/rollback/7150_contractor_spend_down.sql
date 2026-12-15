select cron.unschedule('contractor-spend-daily') where exists (select 1 from cron.job where jobname = 'contractor-spend-daily');
drop function if exists analytics.cs7150_notify_all();
drop function if exists analytics.contractor_spend(uuid);
drop function if exists analytics.cs7150_build(uuid, date);
drop function if exists analytics.cs7150_payroll(uuid, date, date);
drop function if exists analytics.cs7150_lines(uuid, date, date);
drop function if exists analytics.cs7150_words(text);
