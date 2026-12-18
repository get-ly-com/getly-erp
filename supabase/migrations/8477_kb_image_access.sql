-- 8477: knowledge base pictures follow the read rules of the pages that use them.
-- Before this, any company member could open any kb-images picture by its path,
-- even when the page it sits on is limited to certain roles or a space they cannot view.
-- Now a picture can be read by the person who uploaded it, or by anyone who can read
-- at least one page (not in Trash) whose text uses it. Runs after 8472 and 8474.

create table if not exists docs.kb_image_pages (
  path text not null,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  primary key (path, page_id)
);
create index if not exists kb_image_pages_page_idx on docs.kb_image_pages (page_id);
alter table docs.kb_image_pages enable row level security;
revoke all on docs.kb_image_pages from public, anon, authenticated;

-- Keeps the picture list of a page in step with its text
create or replace function docs.kb_image_pages_sync()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  delete from docs.kb_image_pages where page_id = new.id;
  insert into docs.kb_image_pages (path, page_id, tenant_id)
  select distinct m[1], new.id, new.tenant_id
  from regexp_matches(coalesce(new.body_html, ''), 'data-kb-image="([0-9a-f-]{36}/[0-9a-f-]{36}\.(?:png|jpe?g|gif|webp))"', 'g') as m
  where split_part(m[1], '/', 1) = new.tenant_id::text
  on conflict do nothing;
  return new;
end;
$$;
revoke all on function docs.kb_image_pages_sync() from public, anon, authenticated;

drop trigger if exists kb_image_pages_sync on docs.kb_pages;
create trigger kb_image_pages_sync after insert or update of body_html on docs.kb_pages
  for each row execute function docs.kb_image_pages_sync();

-- Pages saved before this migration
insert into docs.kb_image_pages (path, page_id, tenant_id)
select distinct m[1], p.id, p.tenant_id
from docs.kb_pages p,
     regexp_matches(coalesce(p.body_html, ''), 'data-kb-image="([0-9a-f-]{36}/[0-9a-f-]{36}\.(?:png|jpe?g|gif|webp))"', 'g') as m
where split_part(m[1], '/', 1) = p.tenant_id::text
on conflict do nothing;

-- True when the caller can read the page (same rule as docs.kb_readable, without raising)
create or replace function docs.kb_page_can_read(p_tenant uuid, p_page uuid)
returns boolean language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.kb_readable(p_tenant, p_page);
  return true;
exception when others then
  return false;
end;
$$;
revoke all on function docs.kb_page_can_read(uuid, uuid) from public, anon;
grant execute on function docs.kb_page_can_read(uuid, uuid) to authenticated;

-- Reading: member of the company, and either the uploader or a reader of a page that uses it
create or replace function docs.kb_image_can_read(p_name text, p_owner uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select docs.kb_image_ok(p_name, false)
     and (p_owner = auth.uid()
          or exists (select 1 from docs.kb_image_pages ip
                     join docs.kb_pages p on p.id = ip.page_id and p.deleted_at is null
                     where ip.path = p_name
                       and docs.kb_page_can_read(ip.tenant_id, ip.page_id)));
$$;
revoke all on function docs.kb_image_can_read(text, uuid) from public, anon;
grant execute on function docs.kb_image_can_read(text, uuid) to authenticated;

drop policy if exists kb_images_read on storage.objects;
create policy kb_images_read on storage.objects for select to authenticated
  using (bucket_id = 'kb-images' and docs.kb_image_can_read(name, owner));

notify pgrst, 'reload schema';
