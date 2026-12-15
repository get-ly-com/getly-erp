select cron.unschedule('supplier-score-daily') where exists (select 1 from cron.job where jobname = 'supplier-score-daily');
drop function if exists analytics.supplier_score_watch_all();
drop function if exists analytics.supplier_score_board(uuid);
drop table if exists analytics.supplier_score_snapshots;
