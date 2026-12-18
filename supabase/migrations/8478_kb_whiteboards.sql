-- 8478: Knowledge base whiteboards (Confluence parity). A whiteboard is a kind of knowledge base page.
--   * docs.kb_pages.kind: 'page' (default), 'whiteboard' or 'database'. The database pages build (8479) adds the same
--     column and the same check, both written so either migration can run first.
--   * docs.kb_whiteboards: one row per whiteboard page, the board as JSON (shapes, connectors), with a version number.
--   * kb_whiteboard_get / kb_whiteboard_save (optimistic version, page edit rights as for page saves),
--     kb_whiteboard_create (new whiteboard page through docs.kb_save, so it gets history, restrictions and spaces).
-- Live drawing uses the same private realtime channel as page co-editing (kb:<tenant>:<page>, migration 8473), so no
-- new realtime policy. Rules only, no AI. Additive. Undo: supabase/rollback/8478_kb_whiteboards_down.sql

-- ---------- page kind (shared with 8479) ----------

alter table docs.kb_pages add column if not exists kind text not null default 'page';
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'kb_pages_kind_check' and conrelid = 'docs.kb_pages'::regclass) then
    alter table docs.kb_pages add constraint kb_pages_kind_check check (kind in ('page', 'whiteboard', 'database'));
  end if;
end;
$$;

-- ---------- whiteboard content ----------

create table if not exists docs.kb_whiteboards (
  page_id uuid primary key references docs.kb_pages(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  doc jsonb not null default '{"shapes": []}'::jsonb,
  version integer not null default 1,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  constraint kb_whiteboards_doc_size check (pg_column_size(doc) <= 2097152)
);
create index if not exists kb_whiteboards_tenant_idx on docs.kb_whiteboards (tenant_id);
create index if not exists kb_whiteboards_updated_by_idx on docs.kb_whiteboards (updated_by);
-- read and written only through the functions below
alter table docs.kb_whiteboards enable row level security;
revoke all on docs.kb_whiteboards from public, anon, authenticated;

-- Board must be {"shapes": [...]} with at most 2,000 shapes and at most 2 MB of text
create or replace function docs.kb_whiteboard_check(p_doc jsonb)
returns jsonb language plpgsql immutable set search_path to '' as $$
begin
  if p_doc is null or jsonb_typeof(p_doc) <> 'object' or jsonb_typeof(p_doc->'shapes') <> 'array' then
    raise exception 'The whiteboard could not be read';
  end if;
  if jsonb_array_length(p_doc->'shapes') > 2000 then
    raise exception 'A whiteboard can hold up to 2,000 shapes';
  end if;
  if length(p_doc::text) > 2097152 then
    raise exception 'This whiteboard is too big to save (over 2 MB). Remove some pictures or drawings.';
  end if;
  return p_doc;
end;
$$;

-- Anyone who can read the page can open the board
create or replace function docs.kb_whiteboard_get(p_tenant uuid, p_page uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  v_page docs.kb_pages := docs.kb_readable(p_tenant, p_page);
  v_wb docs.kb_whiteboards;
begin
  if v_page.kind <> 'whiteboard' then raise exception 'That page is not a whiteboard'; end if;
  select * into v_wb from docs.kb_whiteboards where page_id = p_page;
  return json_build_object(
    'doc', coalesce(v_wb.doc, '{"shapes": []}'::jsonb),
    'version', coalesce(v_wb.version, 0),
    'updated_at', v_wb.updated_at,
    'updated_by', docs.sop_person(v_wb.updated_by),
    'can_edit', docs.kb_user_can_edit(p_tenant, p_page, auth.uid()) and v_page.archived_at is null);
end;
$$;

-- Saves only if nobody saved since p_version (returns status 'conflict' with the newer board otherwise)
create or replace function docs.kb_whiteboard_save(p_tenant uuid, p_page uuid, p_doc jsonb, p_version integer)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_page docs.kb_pages := docs.kb_readable(p_tenant, p_page);
  v_wb docs.kb_whiteboards;
  v_doc jsonb := docs.kb_whiteboard_check(p_doc);
begin
  perform docs.kb_require_page_edit(p_tenant, p_page);
  if v_page.kind <> 'whiteboard' then raise exception 'That page is not a whiteboard'; end if;
  if v_page.archived_at is not null then raise exception 'This whiteboard is archived. Bring it back before changing it.'; end if;
  select * into v_wb from docs.kb_whiteboards where page_id = p_page for update;
  if found and v_wb.version <> coalesce(p_version, -1) then
    return json_build_object('status', 'conflict', 'version', v_wb.version, 'doc', v_wb.doc,
      'changed_by', coalesce(docs.sop_person(v_wb.updated_by), 'Someone'));
  end if;
  if not found then
    insert into docs.kb_whiteboards (page_id, tenant_id, doc, version, updated_by)
    values (p_page, p_tenant, v_doc, 1, auth.uid()) returning * into v_wb;
  else
    update docs.kb_whiteboards set doc = v_doc, version = version + 1, updated_by = auth.uid(), updated_at = now()
    where page_id = p_page returning * into v_wb;
  end if;
  -- the page shows as recently updated; the trigger lets this through (only updated_at/updated_by change)
  update docs.kb_pages set updated_at = now(), updated_by = auth.uid() where id = p_page;
  return json_build_object('status', 'saved', 'version', v_wb.version);
end;
$$;

-- New whiteboard page. p_data is what docs.kb_save takes (title, icon, parent_id, roles); the body stays empty.
create or replace function docs.kb_whiteboard_create(p_tenant uuid, p_data jsonb, p_doc jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_doc jsonb := docs.kb_whiteboard_check(coalesce(p_doc, '{"shapes": []}'::jsonb));
  v_res json;
  v_id uuid;
begin
  perform docs.require_editor(p_tenant);
  v_res := docs.kb_save(p_tenant, null, (coalesce(p_data, '{}'::jsonb) - 'body_html') || jsonb_build_object('body_html', ''));
  v_id := (v_res->>'id')::uuid;
  update docs.kb_pages set kind = 'whiteboard' where id = v_id;
  insert into docs.kb_whiteboards (page_id, tenant_id, doc, version, updated_by) values (v_id, p_tenant, v_doc, 1, auth.uid());
  return json_build_object('id', v_id);
end;
$$;

revoke all on function docs.kb_whiteboard_check(jsonb) from public, anon, authenticated;
revoke all on function docs.kb_whiteboard_get(uuid, uuid), docs.kb_whiteboard_save(uuid, uuid, jsonb, integer),
  docs.kb_whiteboard_create(uuid, jsonb, jsonb) from public, anon;
grant execute on function docs.kb_whiteboard_get(uuid, uuid), docs.kb_whiteboard_save(uuid, uuid, jsonb, integer),
  docs.kb_whiteboard_create(uuid, jsonb, jsonb) to authenticated;

notify pgrst, 'reload schema';
