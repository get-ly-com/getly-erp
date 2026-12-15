select cron.unschedule('petty-cash-control-daily') where exists (select 1 from cron.job where jobname = 'petty-cash-control-daily');
drop function if exists analytics.pcc_notify_all();
drop function if exists analytics.petty_cash_control(uuid, int);
drop function if exists analytics.pcc_build(uuid, date, int);
drop function if exists analytics.pcc_boxes(uuid, date, int);
drop function if exists analytics.pcc_tills(uuid, date, int);
