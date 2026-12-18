-- Undo 8470. Removes spaces, comments, watches, inbox, templates, labels and views. Pages themselves are untouched.
drop trigger if exists kb_pages_after_save on docs.kb_pages;
drop function if exists docs.kb_pages_after_save();
drop function if exists docs.kb_spaces_list(uuid), docs.kb_space_save(uuid, uuid, jsonb), docs.kb_space_delete(uuid, uuid),
  docs.kb_set_space(uuid, uuid, uuid), docs.kb_open(uuid, uuid), docs.kb_recent(uuid, integer), docs.kb_watch(uuid, uuid, boolean),
  docs.kb_label_set(uuid, uuid, text[]), docs.kb_labels_list(uuid), docs.kb_comments_list(uuid, uuid),
  docs.kb_comment_add(uuid, uuid, text, uuid, text, uuid[]), docs.kb_comment_edit(uuid, uuid, text), docs.kb_comment_manage(uuid, uuid, text),
  docs.kb_inbox_list(uuid), docs.kb_inbox_read(uuid, uuid), docs.kb_templates_list(uuid), docs.kb_template_save(uuid, uuid, jsonb),
  docs.kb_template_delete(uuid, uuid), docs.kb_notify(docs.kb_pages, uuid[], text, uuid, text),
  docs.kb_member_can_read(uuid, uuid, text[]), docs.kb_readable(uuid, uuid), docs.kb_clean_label(text);
drop table if exists docs.kb_inbox, docs.kb_comments, docs.kb_watches, docs.kb_templates, docs.kb_labels, docs.kb_views;
alter table docs.kb_pages drop column if exists space_id;
drop table if exists docs.kb_spaces;
