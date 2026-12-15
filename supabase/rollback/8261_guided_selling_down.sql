-- Undo 8261: removes the selling guide (questions, rules and functions).
DROP FUNCTION IF EXISTS crm.guide_recommend(uuid, jsonb);
DROP FUNCTION IF EXISTS crm.guide_rule_delete(uuid, uuid);
DROP FUNCTION IF EXISTS crm.guide_rule_save(uuid, uuid, text, uuid, int, text);
DROP FUNCTION IF EXISTS crm.guide_question_delete(uuid, uuid);
DROP FUNCTION IF EXISTS crm.guide_question_save(uuid, uuid, text, text[], int);
DROP FUNCTION IF EXISTS crm.guide_get(uuid);
DROP FUNCTION IF EXISTS crm._guide_member(uuid, boolean);
DROP TABLE IF EXISTS crm.guide_rules;
DROP TABLE IF EXISTS crm.guide_questions;
