-- Undo 8070 Budget forecasts.
drop function if exists analytics.budget_drill(uuid, uuid, int, int);
drop function if exists analytics.budget_suggestion_apply(uuid, uuid, numeric);
drop function if exists analytics.budget_suggestions(uuid);
drop function if exists analytics.bm8070_suggest(uuid, date);
drop function if exists analytics.budget_forecast_accuracy(uuid);
drop function if exists analytics.budget_forecast_snapshot(uuid);
drop function if exists analytics.budget_rolling_forecast(uuid, int);
drop function if exists analytics.bm8070_forecast(uuid, int, date);
drop function if exists analytics.bm8070_actuals(uuid, date, date);
drop table if exists accounting.forecast_snapshots;
