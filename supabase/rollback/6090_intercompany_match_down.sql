select cron.unschedule('intercompany-match-weekly') where exists (select 1 from cron.job where jobname = 'intercompany-match-weekly');
drop function if exists analytics.intercompany_match_notify_all();
drop function if exists analytics.intercompany_match(uuid);
drop function if exists analytics.im_build(uuid, uuid, boolean, date);
drop function if exists analytics.im_others(uuid, uuid, boolean);
drop function if exists analytics.im_direction(uuid, uuid, date);
drop function if exists analytics.im_link(uuid, uuid);
drop function if exists analytics.im_party(uuid, uuid, text);
drop function if exists analytics.im_norm_tax(text);
