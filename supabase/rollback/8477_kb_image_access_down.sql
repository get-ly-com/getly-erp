-- Undo 8477: pictures go back to "any company member can read" (the 8472 rule).
drop policy if exists kb_images_read on storage.objects;
create policy kb_images_read on storage.objects for select to authenticated
  using (bucket_id = 'kb-images' and docs.kb_image_ok(name, false));
drop function if exists docs.kb_image_can_read(text, uuid);
drop function if exists docs.kb_page_can_read(uuid, uuid);
drop trigger if exists kb_image_pages_sync on docs.kb_pages;
drop function if exists docs.kb_image_pages_sync();
drop table if exists docs.kb_image_pages;
notify pgrst, 'reload schema';
