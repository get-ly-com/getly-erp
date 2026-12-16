drop function if exists learning.spend_delete(uuid, uuid);
drop function if exists learning.spend_add(uuid, date, text, numeric, uuid, uuid, uuid);
drop function if exists learning.budget_set(uuid, int, uuid, numeric);
drop function if exists learning.budget_overview(uuid, int);
drop table if exists learning.training_spend;
drop table if exists learning.budgets;
