-- Undo 8484_kb_translations.sql. Drops the translations table (all page translations are lost) and its functions.
drop function if exists docs.kb_search_translations(uuid, text, integer);
drop function if exists docs.kb_translation_delete(uuid, uuid, text);
drop function if exists docs.kb_translation_save(uuid, uuid, text, text, text, boolean);
drop function if exists docs.kb_translation_get(uuid, uuid, text);
drop function if exists docs.kb_translations_list(uuid, uuid);
drop table if exists docs.kb_page_translations;
drop function if exists docs.kb_translation_text();
notify pgrst, 'reload schema';
