drop function if exists accounting.fr_delete_question(uuid, uuid);
drop function if exists accounting.fr_save_question(uuid, text, text);
drop function if exists accounting.fr_list_questions(uuid);
drop function if exists accounting.fr_ask(uuid, text);
drop function if exists accounting.fr_parse_question(text, date);
drop table if exists accounting.fr_saved_questions;
