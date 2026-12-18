-- Undo 8478_kb_whiteboards.sql
-- Whiteboard pages stay as (empty) pages. The kind column is shared with 8479 (database pages): it is only dropped
-- when no page uses a kind other than 'page' and 'whiteboard'.
drop function if exists docs.kb_whiteboard_create(uuid, jsonb, jsonb);
drop function if exists docs.kb_whiteboard_save(uuid, uuid, jsonb, integer);
drop function if exists docs.kb_whiteboard_get(uuid, uuid);
drop function if exists docs.kb_whiteboard_check(jsonb);
drop table if exists docs.kb_whiteboards;
update docs.kb_pages set kind = 'page' where kind = 'whiteboard';
do $$
begin
  if not exists (select 1 from docs.kb_pages where kind = 'database')
     and to_regclass('docs.kb_databases') is null then
    alter table docs.kb_pages drop constraint if exists kb_pages_kind_check;
    alter table docs.kb_pages drop column if exists kind;
  end if;
end;
$$;
notify pgrst, 'reload schema';
