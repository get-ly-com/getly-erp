-- Undo 9140. Roll the app back first. This deletes every company's changed wording.
drop function if exists core.words_settings_save(uuid, text[], text[]), core.words_restore(uuid, int), core.words_publish(uuid, text, text),
  core.words_draft_discard(uuid, jsonb), core.words_draft_save(uuid, jsonb), core.words_editor(uuid), core.words_live(uuid),
  core.words_add_version(uuid, jsonb, int, text), core.words_lock(uuid), core.words_draft_mark(uuid), core.words_current(uuid),
  core.words_require(uuid, text), core.words_may(uuid, text);
drop table if exists core.word_versions, core.word_drafts, core.word_settings;
notify pgrst, 'reload schema';
