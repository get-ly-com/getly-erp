select cron.unschedule('po-bill-match-daily') where exists (select 1 from cron.job where jobname = 'po-bill-match-daily');
drop function if exists analytics.pom_warn_all();
drop function if exists analytics.pom_unagree(uuid, uuid);
drop function if exists analytics.pom_agree(uuid, uuid, text);
drop function if exists analytics.pom_report(uuid, int);
drop function if exists analytics.pom_pos(uuid, int, uuid);
drop function if exists analytics.pom_lines(uuid, int, uuid);
drop function if exists analytics.pom_role(uuid);
drop table if exists analytics.pom_agreed;
