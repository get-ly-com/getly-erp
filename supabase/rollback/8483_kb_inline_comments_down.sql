-- Undo 8483_kb_inline_comments.sql
drop function if exists docs.kb_comment_anchors(uuid, uuid);
drop function if exists docs.kb_comment_anchor(uuid, uuid, jsonb);
alter table docs.kb_comments
  drop column if exists anchor_block, drop column if exists anchor_quote, drop column if exists anchor_prefix,
  drop column if exists anchor_suffix, drop column if exists anchor_start, drop column if exists anchor_end;
notify pgrst, 'reload schema';
