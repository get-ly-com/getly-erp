-- Undo 8479. Removes database fields, rows, views and their functions. Database pages stay as empty pages.
-- docs.kb_pages.kind and kb_pages_kind_check are shared with whiteboards (8478): they are only removed when no
-- whiteboard pages exist and 8478 is not in use.
drop function if exists docs.kb_db_list(uuid, text), docs.kb_db_view_delete(uuid, uuid, uuid),
  docs.kb_db_view_save(uuid, uuid, uuid, text, text, jsonb), docs.kb_db_row_page(uuid, uuid, uuid, text),
  docs.kb_db_rows_delete(uuid, uuid, uuid[]), docs.kb_db_rows_import(uuid, uuid, jsonb),
  docs.kb_db_row_save(uuid, uuid, uuid, jsonb, timestamptz, double precision), docs.kb_db_fields_order(uuid, uuid, uuid[]),
  docs.kb_db_field_delete(uuid, uuid, uuid), docs.kb_db_field_save(uuid, uuid, uuid, text, text, jsonb),
  docs.kb_db_get(uuid, uuid), docs.kb_db_create(uuid, text, text, uuid, uuid, text), docs.kb_db_seed(uuid, uuid, text),
  docs.kb_db_clean_values(uuid, jsonb), docs.kb_db_edit(uuid, uuid), docs.kb_db_page(uuid, uuid),
  docs.kb_db_max_views(), docs.kb_db_max_rows(), docs.kb_db_max_fields();
drop function if exists docs.kb_db_row_json(docs.kb_db_rows);
drop table if exists docs.kb_db_views, docs.kb_db_rows, docs.kb_db_fields;

update docs.kb_pages set kind = 'page' where kind = 'database';
do $$
begin
  if not exists (select 1 from docs.kb_pages where kind <> 'page')
     and not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'docs' and c.relname like 'kb_whiteboard%') then
    alter table docs.kb_pages drop constraint if exists kb_pages_kind_check;
    alter table docs.kb_pages drop column if exists kind;
  end if;
end $$;

notify pgrst, 'reload schema';
