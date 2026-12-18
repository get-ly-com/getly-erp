-- 8472: Knowledge base editor (Confluence-style gaps, editor side).
--   * images inside pages: private bucket kb-images, path <tenant>/<uuid>.<png|jpg|jpeg|gif|webp>, 10 MB, images only (no SVG).
--     Editors (owner, admin, accountant) of the company may upload; any member of the company may read.
--     Pages store only the path (data-kb-image); the screen asks for a short-lived signed link each time it shows one.
--     Files are never deleted by the browser, so older page versions keep their pictures.
--   * saved drafts: one draft per person per page (or per "new page"), autosaved while writing.
-- Rules only, no AI. Additive only: one bucket, two storage policies, one table, four functions.
-- Undo: supabase/rollback/8472_kb_editor_down.sql

-- ---------- images ----------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('kb-images', 'kb-images', false, 10485760, array['image/png', 'image/jpeg', 'image/gif', 'image/webp'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- True when the file name is a well-formed kb image path in a company the caller belongs to
-- (and, for uploads, where the caller may edit).
create or replace function docs.kb_image_ok(p_name text, p_write boolean)
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce((
    select exists (
      select 1 from public.tenant_members m
      where m.tenant_id::text = split_part(p_name, '/', 1) and m.user_id = auth.uid()
        and (not p_write or m.role in ('owner', 'admin', 'accountant'))
    )
    where p_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(png|jpe?g|gif|webp)$'
  ), false);
$$;
revoke all on function docs.kb_image_ok(text, boolean) from public, anon;
grant execute on function docs.kb_image_ok(text, boolean) to authenticated;

drop policy if exists kb_images_read on storage.objects;
create policy kb_images_read on storage.objects for select to authenticated
  using (bucket_id = 'kb-images' and docs.kb_image_ok(name, false));
drop policy if exists kb_images_upload on storage.objects;
create policy kb_images_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'kb-images' and docs.kb_image_ok(name, true));

-- ---------- drafts ----------

create table if not exists docs.kb_drafts (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  draft_key text not null check (draft_key ~ '^(new(:[0-9a-f-]{36})?|[0-9a-f-]{36})$'),
  page_id uuid references docs.kb_pages(id) on delete cascade,
  base_version integer,
  title text not null default '' check (length(title) <= 200),
  icon text not null default '' check (length(icon) <= 16),
  body_html text not null default '' check (length(body_html) <= 500000),
  updated_at timestamptz not null default now(),
  primary key (tenant_id, user_id, draft_key)
);
create index if not exists kb_drafts_user_idx on docs.kb_drafts (user_id);
create index if not exists kb_drafts_page_idx on docs.kb_drafts (page_id);

alter table docs.kb_drafts enable row level security;
revoke all on docs.kb_drafts from public, anon, authenticated;

-- Checks the key and, for an existing page, that the caller may read it and edit
create or replace function docs.kb_draft_check(p_tenant uuid, p_key text)
returns uuid language plpgsql stable security definer set search_path to '' as $$
declare v_page docs.kb_pages;
begin
  perform docs.require_editor(p_tenant);
  if p_key is null or p_key !~ '^(new|[0-9a-f-]{36})$' then raise exception 'That draft was not found'; end if;
  if p_key ~ '^new(:[0-9a-f-]{36})?$' then return null; end if;
  v_page := docs.kb_readable(p_tenant, p_key::uuid);
  return v_page.id;
end;
$$;

-- The caller's draft for this page (or for a new page), or null
create or replace function docs.kb_draft_get(p_tenant uuid, p_key text)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.kb_draft_check(p_tenant, p_key);
  return (select json_build_object('title', x.title, 'icon', x.icon, 'body_html', x.body_html,
      'base_version', x.base_version, 'updated_at', x.updated_at)
    from docs.kb_drafts x where x.tenant_id = p_tenant and x.user_id = auth.uid() and x.draft_key = p_key);
end;
$$;

create or replace function docs.kb_draft_save(p_tenant uuid, p_key text, p_title text, p_icon text, p_body text, p_base_version integer)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_page uuid := docs.kb_draft_check(p_tenant, p_key);
  v_at timestamptz := now();
begin
  insert into docs.kb_drafts (tenant_id, user_id, draft_key, page_id, base_version, title, icon, body_html, updated_at)
  values (p_tenant, auth.uid(), p_key, v_page, p_base_version, left(coalesce(p_title, ''), 200), left(coalesce(p_icon, ''), 16),
    coalesce(p_body, ''), v_at)
  on conflict (tenant_id, user_id, draft_key) do update set title = excluded.title, icon = excluded.icon,
    body_html = excluded.body_html, base_version = excluded.base_version, updated_at = v_at;
  return json_build_object('updated_at', v_at);
end;
$$;

create or replace function docs.kb_draft_clear(p_tenant uuid, p_key text)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  delete from docs.kb_drafts where tenant_id = p_tenant and user_id = auth.uid() and draft_key = p_key;
end;
$$;

-- ---------- access ----------

revoke all on function docs.kb_draft_check(uuid, text) from public, anon, authenticated;
revoke all on function docs.kb_draft_get(uuid, text), docs.kb_draft_save(uuid, text, text, text, text, integer),
  docs.kb_draft_clear(uuid, text) from public, anon;
grant execute on function docs.kb_draft_get(uuid, text), docs.kb_draft_save(uuid, text, text, text, text, integer),
  docs.kb_draft_clear(uuid, text) to authenticated;
