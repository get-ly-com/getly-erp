select cron.unschedule('promise-graph-daily') where exists (select 1 from cron.job where jobname = 'promise-graph-daily');
drop function if exists analytics.promise_graph_warn_all();
drop function if exists analytics.promise_graph(uuid, int);
drop function if exists analytics.pgraph_out(uuid, int);
drop function if exists analytics.pgraph_cash_on(numeric, jsonb, date);
