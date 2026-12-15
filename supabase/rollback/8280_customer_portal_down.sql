-- Rollback 8280 Customer portal
drop function if exists crm.cp_report(uuid, int), crm.cp_welcome_preview(uuid, text, int, boolean), crm.cp_rule_delete(uuid, uuid),
  crm.cp_rule_save(uuid, uuid, text, text, text, text, uuid, int, boolean), crm.cp_rules_list(uuid), crm.cp_phone_checks(uuid),
  crm.cp_settings_save(uuid, jsonb), crm.cp_settings_get(uuid), crm.cp_feedback_update(uuid, uuid, text, text),
  crm.cp_feedback_add(uuid, text, int, text, text), crm.cp_feedback_list(uuid), crm.cp_question_status(uuid, uuid, text),
  crm.cp_answer(uuid, uuid, text, boolean), crm.cp_question_add(uuid, text, text), crm.cp_questions_list(uuid, text),
  crm.cp_article_delete(uuid, uuid), crm.cp_article_save(uuid, uuid, text, text, text, boolean), crm.cp_articles_list(uuid, text),
  crm.cp_member(uuid, boolean);
drop table if exists crm.cp_events, crm.cp_feedback, crm.cp_welcome_rules, crm.cp_settings, crm.cp_answers, crm.cp_questions, crm.cp_articles;
