-- Undo 5830. Budgets already saved by accepting a draft are normal budgets and stay (delete them on the Budgets page if wanted).
select cron.unschedule('budget-autopilot-daily') where exists (select 1 from cron.job where jobname = 'budget-autopilot-daily');
drop function if exists analytics.budget_autopilot_notify_all();
drop function if exists analytics.budget_autopilot(uuid);
drop function if exists analytics.budget_autopilot_accept(uuid, int, uuid[]);
drop function if exists analytics.budget_autopilot_plan(uuid, int);
drop function if exists analytics.ba_variance(uuid, date);
drop function if exists analytics.ba_plan(uuid, int, date);
