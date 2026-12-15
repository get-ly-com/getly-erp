select cron.unschedule('weekly-letter-monday') where exists (select 1 from cron.job where jobname = 'weekly-letter-monday');
drop function if exists analytics.letter_write_all();
drop function if exists analytics.letter_generate(uuid);
drop function if exists analytics.letter_view(uuid);
drop function if exists analytics.letter_write(uuid, boolean);
drop function if exists analytics.letter_build(uuid);
drop function if exists analytics.letter_money(numeric, text);
drop table if exists analytics.weekly_letters;
