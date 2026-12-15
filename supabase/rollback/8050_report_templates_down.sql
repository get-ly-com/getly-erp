drop function if exists accounting.fr_run_template(uuid, text, date, date);
drop function if exists accounting.fr_list_templates(uuid);
drop function if exists accounting.fr_rule_text(jsonb);
drop function if exists accounting.fr_values(uuid, jsonb, date, date);
drop function if exists accounting.fr_amount(uuid, jsonb, date, date);
drop table if exists accounting.fr_templates;
