-- Undo 8071 Budget requests. Money already added to budgets by approved requests stays in the budget lines.
drop function if exists accounting.budget_request_decide(uuid, uuid, boolean, text);
drop function if exists accounting.budget_request_withdraw(uuid, uuid);
drop function if exists accounting.budget_request_save(uuid, jsonb, boolean);
drop function if exists accounting.budget_requests_list(uuid);
drop function if exists accounting.br8071_member(uuid);
drop table if exists accounting.budget_requests;
