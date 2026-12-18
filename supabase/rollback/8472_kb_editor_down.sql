-- Undo 8472. Uploaded pictures stay in storage; empty the kb-images bucket by hand before removing it if wanted.
drop function if exists docs.kb_draft_get(uuid, text), docs.kb_draft_save(uuid, text, text, text, text, integer),
  docs.kb_draft_clear(uuid, text), docs.kb_draft_check(uuid, text);
drop table if exists docs.kb_drafts;
drop policy if exists kb_images_read on storage.objects;
drop policy if exists kb_images_upload on storage.objects;
drop function if exists docs.kb_image_ok(text, boolean);
-- delete from storage.buckets where id = 'kb-images';  -- only once the bucket is empty
