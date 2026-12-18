-- Undo 8482 (kb-media). Stored files in the kb-files bucket are left in place; remove them from Storage by hand if wanted.
drop function if exists public.kb_shared_media(text, uuid);
drop function if exists docs.kb_file_versions(text[]);
drop function if exists docs.kb_file_register(text, text, text);
drop policy if exists kb_files_read on storage.objects;
drop policy if exists kb_files_upload on storage.objects;
drop function if exists docs.kb_file_can_read(text, uuid);
drop trigger if exists kb_file_pages_sync on docs.kb_pages;
drop function if exists docs.kb_file_pages_sync();
drop table if exists docs.kb_file_pages;
drop table if exists docs.kb_files;
drop function if exists docs.kb_file_ok(text, boolean);
notify pgrst, 'reload schema';
