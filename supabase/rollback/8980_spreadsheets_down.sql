-- Undo 8980. This deletes every spreadsheet: export them first.
drop function if exists marketing.portal_sheets(text), marketing.portal_sheet(text, uuid), marketing.sheet_embed_open(text, integer);
do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'docs' and p.proname like 'sheet\_%' loop
    execute format('drop function if exists %s cascade', f.sig);
  end loop;
end $$;
drop table if exists docs.sheet_settings, docs.sheet_versions, docs.sheet_embeds, docs.sheet_clients, docs.sheet_shares, docs.sheet_links, docs.sheets, docs.sheet_folders;
notify pgrst, 'reload schema';
