-- 8482: knowledge base media (kb-media) — file attachments, uploaded videos and pictures/files on public share pages.
--   * private bucket kb-files, path <tenant>/<uuid>.<ext>; only common document, sheet, slide, text, archive, picture
--     and video types (no executables, no HTML or SVG). 100 MB bucket cap; 25 MB for anything but video is checked
--     when the file is registered (an unregistered file is readable by its uploader only).
--   * docs.kb_files: one row per uploaded version. Uploading a file with the same name over an existing card adds a
--     version to the same series; older versions are kept.
--   * a file is readable by its uploader, or by anyone who can read a live page whose text has a card for it
--     (or for another version of the same file). Same model as 8477 pictures: docs.kb_file_pages, kept by a trigger
--     that reads data-kb-file="..." from body_html.
--   * public.kb_shared_media(token, page): for a live share link, the pictures and files of one page inside that
--     share. The server route /api/kb/share-media signs short links for exactly those paths.
-- Rules only, no AI. Additive. Runs after 8472, 8474 and 8477.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('kb-files', 'kb-files', false, 104857600, array[
  'application/pdf', 'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.ms-excel', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'application/vnd.ms-powerpoint', 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'application/vnd.oasis.opendocument.text', 'application/vnd.oasis.opendocument.spreadsheet',
  'application/vnd.oasis.opendocument.presentation', 'application/rtf', 'text/csv', 'text/plain', 'text/markdown',
  'application/json', 'application/zip', 'image/png', 'image/jpeg', 'image/gif', 'image/webp', 'video/mp4', 'video/webm'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- Well-formed kb file path in a company the caller belongs to (and, for uploads, where the caller may edit)
create or replace function docs.kb_file_ok(p_name text, p_write boolean)
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce((
    select exists (
      select 1 from public.tenant_members m
      where m.tenant_id::text = split_part(p_name, '/', 1) and m.user_id = auth.uid()
        and (not p_write or m.role in ('owner', 'admin', 'accountant'))
    )
    where p_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(pdf|docx?|xlsx?|pptx?|od[tsp]|rtf|csv|txt|md|json|zip|png|jpe?g|gif|webp|mp4|webm)$'
  ), false);
$$;
revoke all on function docs.kb_file_ok(text, boolean) from public, anon;
grant execute on function docs.kb_file_ok(text, boolean) to authenticated;

create table if not exists docs.kb_files (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  series_id uuid not null,
  version integer not null default 1,
  path text not null unique,
  name text not null check (length(name) between 1 and 200),
  size_bytes bigint not null default 0,
  mime text not null default '',
  uploaded_by uuid,
  created_at timestamptz not null default now(),
  unique (series_id, version)
);
create index if not exists kb_files_series_idx on docs.kb_files (series_id);
alter table docs.kb_files enable row level security;
revoke all on docs.kb_files from public, anon, authenticated;

create table if not exists docs.kb_file_pages (
  path text not null,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  primary key (path, page_id)
);
create index if not exists kb_file_pages_page_idx on docs.kb_file_pages (page_id);
alter table docs.kb_file_pages enable row level security;
revoke all on docs.kb_file_pages from public, anon, authenticated;

create or replace function docs.kb_file_pages_sync()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  delete from docs.kb_file_pages where page_id = new.id;
  insert into docs.kb_file_pages (path, page_id, tenant_id)
  select distinct m[1], new.id, new.tenant_id
  from regexp_matches(coalesce(new.body_html, ''),
    'data-kb-file="([0-9a-f-]{36}/[0-9a-f-]{36}\.(?:pdf|docx?|xlsx?|pptx?|od[tsp]|rtf|csv|txt|md|json|zip|png|jpe?g|gif|webp|mp4|webm))"', 'g') as m
  where split_part(m[1], '/', 1) = new.tenant_id::text
  on conflict do nothing;
  return new;
end;
$$;
revoke all on function docs.kb_file_pages_sync() from public, anon, authenticated;

drop trigger if exists kb_file_pages_sync on docs.kb_pages;
create trigger kb_file_pages_sync after insert or update of body_html on docs.kb_pages
  for each row execute function docs.kb_file_pages_sync();

-- Reading: member of the company, and either the uploader or a reader of a live page that has a card for this
-- file or for another version of it
create or replace function docs.kb_file_can_read(p_name text, p_owner uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select docs.kb_file_ok(p_name, false)
     and (p_owner = auth.uid()
          or exists (select 1 from docs.kb_file_pages fp
                     join docs.kb_pages p on p.id = fp.page_id and p.deleted_at is null
                     where (fp.path = p_name
                            or fp.path in (select g.path from docs.kb_files f join docs.kb_files g on g.series_id = f.series_id
                                           where f.path = p_name))
                       and docs.kb_page_can_read(fp.tenant_id, fp.page_id)));
$$;
revoke all on function docs.kb_file_can_read(text, uuid) from public, anon;
grant execute on function docs.kb_file_can_read(text, uuid) to authenticated;

drop policy if exists kb_files_read on storage.objects;
create policy kb_files_read on storage.objects for select to authenticated
  using (bucket_id = 'kb-files' and docs.kb_file_can_read(name, owner));
drop policy if exists kb_files_upload on storage.objects;
create policy kb_files_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'kb-files' and docs.kb_file_ok(name, true));

-- Records an uploaded file. p_prev: the path of the card being replaced (same name) to add a version to its series.
create or replace function docs.kb_file_register(p_path text, p_name text, p_prev text default null)
returns json language plpgsql volatile security definer set search_path to '' as $$
declare
  v_size bigint;
  v_mime text;
  v_series uuid;
  v_version integer := 1;
  v_prev docs.kb_files;
  v_name text := left(btrim(regexp_replace(coalesce(p_name, ''), '[\x00-\x1f<>"]', '', 'g')), 200);
begin
  if not docs.kb_file_ok(p_path, true) then raise exception 'You can’t add files here.'; end if;
  if v_name = '' then raise exception 'The file needs a name.'; end if;
  select (o.metadata->>'size')::bigint, coalesce(o.metadata->>'mimetype', '') into v_size, v_mime
  from storage.objects o where o.bucket_id = 'kb-files' and o.name = p_path and o.owner = auth.uid();
  if not found then raise exception 'That upload was not found. Please try again.'; end if;
  if v_mime not like 'video/%' and coalesce(v_size, 0) > 26214400 then raise exception 'Files can be up to 25 MB (videos up to 100 MB).'; end if;
  if p_prev is not null then
    select * into v_prev from docs.kb_files where path = p_prev;
    if found and v_prev.tenant_id::text = split_part(p_path, '/', 1)
       and docs.kb_file_can_read(p_prev, v_prev.uploaded_by) then
      v_series := v_prev.series_id;
      select coalesce(max(version), 0) + 1 into v_version from docs.kb_files where series_id = v_series;
    end if;
  end if;
  insert into docs.kb_files (tenant_id, series_id, version, path, name, size_bytes, mime, uploaded_by)
  values (split_part(p_path, '/', 1)::uuid, coalesce(v_series, gen_random_uuid()), v_version, p_path, v_name, coalesce(v_size, 0), v_mime, auth.uid())
  on conflict (path) do nothing;
  return (select json_build_object('path', path, 'name', name, 'version', version, 'size', size_bytes, 'mime', mime)
          from docs.kb_files where path = p_path);
end;
$$;
revoke all on function docs.kb_file_register(text, text, text) from public, anon;
grant execute on function docs.kb_file_register(text, text, text) to authenticated;

-- Every version of the files behind these card paths, for files the caller may read (the Attachments list)
create or replace function docs.kb_file_versions(p_paths text[])
returns json language sql stable security definer set search_path to '' as $$
  select coalesce(json_agg(s order by s->>'name'), '[]'::json) from (
    select json_build_object('series_id', r.series_id,
      'name', (select g.name from docs.kb_files g where g.series_id = r.series_id order by g.version desc limit 1),
      'versions', (select json_agg(json_build_object('path', g.path, 'version', g.version, 'name', g.name, 'size', g.size_bytes,
        'mime', g.mime, 'created_at', g.created_at) order by g.version desc) from docs.kb_files g where g.series_id = r.series_id)) as s
    from (select distinct f.series_id from docs.kb_files f
          where f.path = any(p_paths[1:100]) and docs.kb_file_can_read(f.path, f.uploaded_by)) r
  ) x;
$$;
revoke all on function docs.kb_file_versions(text[]) from public, anon;
grant execute on function docs.kb_file_versions(text[]) to authenticated;

-- Public share pages: the pictures and files of one page inside a live share link. No login; the 64-hex token is
-- the key. Pages outside the share (or with read roles, trashed, archived) give nothing. Does not count as an open,
-- but stops while the link is over its open limit.
create or replace function public.kb_shared_media(p_token text, p_page uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  v_link docs.kb_share_links;
  v_ok boolean;
begin
  if p_token is null or p_token !~ '^[0-9a-f]{64}$' or p_page is null then return json_build_object('status', 'missing'); end if;
  select * into v_link from docs.kb_share_links where token = p_token;
  if not found or v_link.revoked_at is not null or (v_link.expires_at is not null and v_link.expires_at <= now()) then
    return json_build_object('status', 'missing');
  end if;
  if v_link.window_start >= now() - interval '10 minutes' and v_link.window_opens >= 300 then
    return json_build_object('status', 'busy');
  end if;
  if p_page = v_link.page_id then
    v_ok := exists (select 1 from docs.kb_pages where id = p_page and deleted_at is null and archived_at is null);
  elsif v_link.include_children then
    with recursive tree as (
      select p.id, 1 as depth from docs.kb_pages p
      where p.parent_id = v_link.page_id and p.deleted_at is null and p.archived_at is null and cardinality(p.roles) = 0
      union all
      select p.id, t.depth + 1 from docs.kb_pages p join tree t on p.parent_id = t.id
      where p.deleted_at is null and p.archived_at is null and cardinality(p.roles) = 0 and t.depth < 8
    )
    select exists (select 1 from tree where id = p_page) into v_ok;
  else
    v_ok := false;
  end if;
  if not v_ok then return json_build_object('status', 'missing'); end if;
  return json_build_object('status', 'ok',
    'images', coalesce((select json_agg(ip.path) from docs.kb_image_pages ip where ip.page_id = p_page and ip.tenant_id = v_link.tenant_id), '[]'::json),
    'files', coalesce((select json_agg(fp.path) from docs.kb_file_pages fp where fp.page_id = p_page and fp.tenant_id = v_link.tenant_id), '[]'::json));
end;
$$;
revoke all on function public.kb_shared_media(text, uuid) from public;
grant execute on function public.kb_shared_media(text, uuid) to anon, authenticated;

notify pgrst, 'reload schema';
