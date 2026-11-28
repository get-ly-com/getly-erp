-- 1632: SOPs and how-tos, built on the existing company knowledge base (docs.kb_pages).
-- The knowledge base already keeps every saved version (docs.kb_revisions), can restore one (docs.kb_revert),
-- searches title and text (docs.kb_search) and limits pages by role. This adds what an SOP library needs on top:
--   * an owner, a category and an optional linked module
--   * a draft that only editors see; members only ever see the published page
--   * a "review by" date, so overdue SOPs can be listed and marked reviewed
--   * acknowledgements: staff tick that they read the current version; editors see who has not
-- Drafts live here (not in docs.kb_pages), so the existing knowledge base screens and search never show them.
-- Publishing goes through docs.kb_save, so each publish keeps the previous version in docs.kb_revisions.
-- Editors = owner, admin, accountant (the knowledge base's own docs.require_editor). Rules only, no AI.
-- Additive only: two new tables and new functions. Undo: supabase/rollback/1632_knowledge_library_down.sql

create table if not exists docs.kb_sops (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  page_id uuid unique references docs.kb_pages(id) on delete cascade,
  category text not null default 'General' check (length(btrim(category)) between 1 and 60),
  owner_id uuid references auth.users(id) on delete set null,
  module text check (module ~ '^[a-z0-9_-]{1,40}$'),
  requires_ack boolean not null default true,
  review_by date,
  last_reviewed_at timestamptz,
  last_reviewed_by uuid references auth.users(id) on delete set null,
  draft_title text check (draft_title is null or length(btrim(draft_title)) between 1 and 200),
  draft_body_html text check (draft_body_html is null or length(draft_body_html) <= 400000),
  draft_by uuid references auth.users(id) on delete set null,
  draft_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (page_id is not null or draft_title is not null)
);
create index if not exists kb_sops_tenant_idx on docs.kb_sops (tenant_id);
create index if not exists kb_sops_owner_idx on docs.kb_sops (owner_id);
create index if not exists kb_sops_reviewer_idx on docs.kb_sops (last_reviewed_by);
create index if not exists kb_sops_draft_by_idx on docs.kb_sops (draft_by);
create index if not exists kb_sops_created_by_idx on docs.kb_sops (created_by);

create table if not exists docs.kb_sop_acks (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  sop_id uuid not null references docs.kb_sops(id) on delete cascade,
  version integer not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  acknowledged_at timestamptz not null default now(),
  primary key (sop_id, version, user_id)
);
create index if not exists kb_sop_acks_tenant_idx on docs.kb_sop_acks (tenant_id);
create index if not exists kb_sop_acks_user_idx on docs.kb_sop_acks (user_id);

-- Read and written only through the functions below.
alter table docs.kb_sops enable row level security;
alter table docs.kb_sop_acks enable row level security;
revoke all on docs.kb_sops, docs.kb_sop_acks from public, anon, authenticated;

-- ---------- internal helpers (not callable by users) ----------

create or replace function docs.sop_person(p_user uuid)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), nullif(btrim(u.raw_user_meta_data->>'name'), ''), u.email)
  from auth.users u where u.id = p_user;
$$;

-- Can a member with this role read a page limited to these roles? Same rule as docs.roles_allow, for any member.
create or replace function docs.sop_reader_ok(p_role text, p_roles text[])
returns boolean language sql immutable set search_path to '' as $$
  select p_role in ('owner', 'admin') or cardinality(coalesce(p_roles, '{}'::text[])) = 0 or p_role = any (p_roles);
$$;

-- Loads one SOP the caller may see. Members only see published pages they are allowed to read.
create or replace function docs.sop_load(p_tenant uuid, p_sop uuid, p_editor boolean)
returns docs.kb_sops language plpgsql stable security definer set search_path to '' as $$
declare
  v docs.kb_sops;
  v_page docs.kb_pages;
begin
  select * into v from docs.kb_sops where id = p_sop and tenant_id = p_tenant;
  if not found then raise exception 'That SOP was not found'; end if;
  if v.page_id is null then
    if not p_editor then raise exception 'That SOP was not found'; end if;
  else
    select * into v_page from docs.kb_pages where id = v.page_id and tenant_id = p_tenant;
    if not found or not docs.roles_allow(p_tenant, v_page.roles) or (not p_editor and v_page.deleted_at is not null) then
      raise exception 'That SOP was not found';
    end if;
  end if;
  return v;
end;
$$;

create or replace function docs.sop_date(p text)
returns date language plpgsql immutable set search_path to '' as $$
begin
  return nullif(btrim(p), '')::date;
exception when others then
  raise exception 'Enter dates as YYYY-MM-DD';
end;
$$;

-- ---------- functions the app calls ----------

-- Lets the app show the SOP screen only once this migration is in.
create or replace function docs.sop_enabled(p_tenant uuid)
returns boolean language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return true;
end;
$$;

-- The list, with optional search over title and text. Editors also see drafts, ack counts and pages they can turn into SOPs.
create or replace function docs.sop_list(p_tenant uuid, p_query text default null)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  v_role text := docs.require_member(p_tenant);
  v_edit boolean := v_role in ('owner', 'admin', 'accountant');
  v_q text := left(btrim(coalesce(p_query, '')), 200);
  v_like text;
begin
  if v_q <> '' then
    v_like := '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  end if;
  return json_build_object(
    'can_edit', v_edit,
    'today', current_date,
    'sops', (select coalesce(json_agg(json_build_object(
        'id', x.id, 'page_id', x.page_id,
        'title', coalesce(x.p_title, x.draft_title),
        'status', case when x.page_id is null then 'draft' when x.deleted_at is not null then 'trash' else 'published' end,
        'has_changes', v_edit and x.page_id is not null and x.draft_title is not null,
        'category', x.category, 'owner_id', x.owner_id, 'owner', docs.sop_person(x.owner_id), 'module', x.module,
        'requires_ack', x.requires_ack, 'review_by', x.review_by,
        'overdue', x.page_id is not null and x.deleted_at is null and x.review_by < current_date,
        'version', x.p_version,
        'updated_at', greatest(x.updated_at, x.p_updated),
        'mine', case when x.page_id is not null and x.deleted_at is null and x.requires_ack then
          exists (select 1 from docs.kb_sop_acks k where k.sop_id = x.id and k.version = x.p_version and k.user_id = auth.uid()) end,
        'needed', case when v_edit and x.page_id is not null and x.requires_ack then
          (select count(*) from public.tenant_members m where m.tenant_id = p_tenant and docs.sop_reader_ok(m.role, x.roles)) end,
        'acked', case when v_edit and x.page_id is not null and x.requires_ack then
          (select count(*) from public.tenant_members m join docs.kb_sop_acks k on k.user_id = m.user_id and k.sop_id = x.id and k.version = x.p_version
           where m.tenant_id = p_tenant and docs.sop_reader_ok(m.role, x.roles)) end
      ) order by x.deleted_at is not null, lower(coalesce(x.p_title, x.draft_title))), '[]'::json)
      from (
        select s.*, p.title as p_title, p.body_text, p.version as p_version, p.updated_at as p_updated, p.deleted_at, p.roles
        from docs.kb_sops s left join docs.kb_pages p on p.id = s.page_id
        where s.tenant_id = p_tenant
          and (s.page_id is null or docs.roles_allow(p_tenant, p.roles))
          and (v_edit or (s.page_id is not null and p.deleted_at is null))
          and (v_like is null or p.title ilike v_like or p.body_text ilike v_like
            or (v_edit and (s.draft_title ilike v_like or docs.kb_plain(s.draft_body_html) ilike v_like)))
      ) x),
    'people', case when v_edit then (select coalesce(json_agg(json_build_object('id', m.user_id, 'name', docs.sop_person(m.user_id), 'email', u.email,
        'role', m.role, 'is_me', m.user_id = auth.uid()) order by docs.sop_person(m.user_id)), '[]'::json)
      from public.tenant_members m join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant) else '[]'::json end,
    'pages', case when v_edit then (select coalesce(json_agg(json_build_object('id', p.id, 'title', p.title) order by lower(p.title)), '[]'::json)
      from (select p.id, p.title from docs.kb_pages p
            where p.tenant_id = p_tenant and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
              and not exists (select 1 from docs.kb_sops s where s.page_id = p.id)
            order by p.updated_at desc limit 500) p) else '[]'::json end
  );
end;
$$;

-- One SOP: published text, versions, the editor's draft and, for editors, who has and has not acknowledged.
create or replace function docs.sop_get(p_tenant uuid, p_sop uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  v_role text := docs.require_member(p_tenant);
  v_edit boolean := v_role in ('owner', 'admin', 'accountant');
  v docs.kb_sops := docs.sop_load(p_tenant, p_sop, v_edit);
  v_page docs.kb_pages;
begin
  if v.page_id is not null then
    select * into v_page from docs.kb_pages where id = v.page_id;
  end if;
  return json_build_object(
    'id', v.id, 'page_id', v.page_id,
    'status', case when v.page_id is null then 'draft' when v_page.deleted_at is not null then 'trash' else 'published' end,
    'can_edit', v_edit,
    'category', v.category, 'owner_id', v.owner_id, 'owner', docs.sop_person(v.owner_id), 'module', v.module,
    'requires_ack', v.requires_ack, 'review_by', v.review_by,
    'last_reviewed_at', v.last_reviewed_at, 'last_reviewed_by', docs.sop_person(v.last_reviewed_by),
    'title', coalesce(v_page.title, v.draft_title),
    'body_html', v_page.body_html,
    'version', v_page.version,
    'published_at', v_page.updated_at,
    'published_by', docs.sop_person(coalesce(v_page.updated_by, v_page.created_by)),
    'draft', case when v_edit and v.draft_title is not null then json_build_object('title', v.draft_title, 'body_html', coalesce(v.draft_body_html, ''),
      'by', docs.sop_person(v.draft_by), 'at', v.draft_at) end,
    'versions', case when v.page_id is not null then (select coalesce(json_agg(json_build_object('id', r.id, 'version', r.version, 'title', r.title,
        'body_html', r.body_html, 'by', docs.sop_person(r.edited_by), 'at', r.created_at) order by r.version desc), '[]'::json)
      from (select * from docs.kb_revisions where page_id = v.page_id order by version desc limit 50) r) else '[]'::json end,
    'mine', case when v.page_id is not null and v.requires_ack then
      exists (select 1 from docs.kb_sop_acks k where k.sop_id = v.id and k.version = v_page.version and k.user_id = auth.uid()) end,
    'acks', case when v_edit and v.page_id is not null and v.requires_ack then (select coalesce(json_agg(json_build_object(
        'user_id', m.user_id, 'name', docs.sop_person(m.user_id), 'role', m.role,
        'acked_at', (select k.acknowledged_at from docs.kb_sop_acks k where k.sop_id = v.id and k.version = v_page.version and k.user_id = m.user_id),
        'older_version', (select max(k.version) from docs.kb_sop_acks k where k.sop_id = v.id and k.version < v_page.version and k.user_id = m.user_id)
      ) order by docs.sop_person(m.user_id)), '[]'::json)
      from public.tenant_members m where m.tenant_id = p_tenant and docs.sop_reader_ok(m.role, v_page.roles)) end
  );
end;
$$;

-- Create or edit. Text changes go into the draft; owner, category, module, review date and sign-off apply at once.
-- A new SOP can also be made from an existing knowledge base page (p_data.page_id).
create or replace function docs.sop_save(p_tenant uuid, p_sop uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
declare
  v docs.kb_sops;
  v_page docs.kb_pages;
  v_title text := btrim(coalesce(p_data->>'title', ''));
  v_body text := coalesce(p_data->>'body_html', '');
  v_cat text := coalesce(nullif(btrim(p_data->>'category'), ''), 'General');
  v_owner uuid := docs.uuid_or_null(p_data->>'owner_id');
  v_module text := nullif(lower(btrim(coalesce(p_data->>'module', ''))), '');
  v_review date := docs.sop_date(p_data->>'review_by');
  v_ack boolean := coalesce((p_data->>'requires_ack')::boolean, true);
  v_from uuid := docs.uuid_or_null(p_data->>'page_id');
  v_id uuid;
begin
  perform docs.require_editor(p_tenant);
  if length(v_cat) > 60 then raise exception 'Keep the category to 60 characters'; end if;
  if v_module is not null and v_module !~ '^[a-z0-9_-]{1,40}$' then raise exception 'Choose a module from the list'; end if;
  if v_owner is not null and not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = v_owner) then
    raise exception 'Choose someone on your team';
  end if;
  if p_data ? 'title' and length(v_title) not between 1 and 200 then raise exception 'Give the SOP a title of up to 200 characters'; end if;
  if length(v_body) > 400000 then raise exception 'This SOP is too long. Split it into a few.'; end if;

  if p_sop is null then
    if v_from is not null then
      v_page := docs.kb_visible(p_tenant, v_from);
      if v_page.deleted_at is not null then raise exception 'Restore this page from Trash first'; end if;
      if exists (select 1 from docs.kb_sops where page_id = v_from) then raise exception 'That page is already an SOP'; end if;
      insert into docs.kb_sops (tenant_id, page_id, category, owner_id, module, requires_ack, review_by, created_by)
      values (p_tenant, v_from, v_cat, v_owner, v_module, v_ack, coalesce(v_review, current_date + 365), auth.uid())
      returning id into v_id;
    else
      if length(v_title) not between 1 and 200 then raise exception 'Give the SOP a title of up to 200 characters'; end if;
      insert into docs.kb_sops (tenant_id, category, owner_id, module, requires_ack, review_by, draft_title, draft_body_html, draft_by, draft_at, created_by)
      values (p_tenant, v_cat, v_owner, v_module, v_ack, v_review, v_title, v_body, auth.uid(), now(), auth.uid())
      returning id into v_id;
    end if;
    return v_id;
  end if;

  v := docs.sop_load(p_tenant, p_sop, true);
  perform 1 from docs.kb_sops where id = v.id for update;
  update docs.kb_sops set category = v_cat, owner_id = v_owner, module = v_module, requires_ack = v_ack, review_by = v_review, updated_at = now()
  where id = v.id;
  if p_data ? 'title' then
    if v.page_id is not null then
      select * into v_page from docs.kb_pages where id = v.page_id;
      if v_page.title = v_title and v_page.body_html = v_body then
        -- Same as what is published: nothing left to publish
        update docs.kb_sops set draft_title = null, draft_body_html = null, draft_by = null, draft_at = null where id = v.id;
        return v.id;
      end if;
    end if;
    update docs.kb_sops set draft_title = v_title, draft_body_html = v_body, draft_by = auth.uid(), draft_at = now() where id = v.id;
  end if;
  return v.id;
end;
$$;

-- Publishes the draft through the knowledge base, which keeps the previous version. Returns the new version.
create or replace function docs.sop_publish(p_tenant uuid, p_sop uuid)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v docs.kb_sops;
  v_res json;
begin
  perform docs.require_editor(p_tenant);
  v := docs.sop_load(p_tenant, p_sop, true);
  select * into v from docs.kb_sops where id = v.id for update;
  if v.draft_title is null then raise exception 'There are no changes to publish'; end if;
  v_res := docs.kb_save(p_tenant, v.page_id, jsonb_build_object('title', v.draft_title, 'body_html', coalesce(v.draft_body_html, '')));
  update docs.kb_sops set page_id = (v_res->>'id')::uuid, draft_title = null, draft_body_html = null, draft_by = null, draft_at = null,
    review_by = coalesce(case when review_by > current_date then review_by end, current_date + 365), updated_at = now()
  where id = v.id;
  return json_build_object('page_id', v_res->>'id', 'version', (v_res->>'version')::int);
end;
$$;

-- Throws away the draft. An SOP that was never published is removed.
create or replace function docs.sop_discard(p_tenant uuid, p_sop uuid)
returns text language plpgsql security definer set search_path to '' as $$
declare
  v docs.kb_sops;
begin
  perform docs.require_editor(p_tenant);
  v := docs.sop_load(p_tenant, p_sop, true);
  if v.page_id is null then
    delete from docs.kb_sops where id = v.id;
    return 'deleted';
  end if;
  update docs.kb_sops set draft_title = null, draft_body_html = null, draft_by = null, draft_at = null, updated_at = now() where id = v.id;
  return 'discarded';
end;
$$;

-- Brings back an old version as the newest one (the current text is kept as a version too).
create or replace function docs.sop_restore(p_tenant uuid, p_sop uuid, p_revision uuid)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v docs.kb_sops;
begin
  perform docs.require_editor(p_tenant);
  v := docs.sop_load(p_tenant, p_sop, true);
  if v.page_id is null then raise exception 'This SOP has not been published yet'; end if;
  if not exists (select 1 from docs.kb_revisions where id = p_revision and page_id = v.page_id) then
    raise exception 'That version was not found';
  end if;
  return docs.kb_revert(p_tenant, v.page_id, p_revision);
end;
$$;

-- Marks the SOP as reviewed and sets the next review date (a year from today unless given).
create or replace function docs.sop_reviewed(p_tenant uuid, p_sop uuid, p_next date default null)
returns date language plpgsql security definer set search_path to '' as $$
declare
  v docs.kb_sops;
  v_next date := coalesce(p_next, current_date + 365);
begin
  perform docs.require_editor(p_tenant);
  v := docs.sop_load(p_tenant, p_sop, true);
  if v.page_id is null then raise exception 'Publish the SOP before marking it reviewed'; end if;
  if v_next <= current_date then raise exception 'Pick a next review date after today'; end if;
  update docs.kb_sops set last_reviewed_at = now(), last_reviewed_by = auth.uid(), review_by = v_next, updated_at = now() where id = v.id;
  return v_next;
end;
$$;

-- The caller ticks that they read the current published version. Returns that version.
create or replace function docs.sop_acknowledge(p_tenant uuid, p_sop uuid)
returns integer language plpgsql security definer set search_path to '' as $$
declare
  v docs.kb_sops;
  v_page docs.kb_pages;
begin
  perform docs.require_member(p_tenant);
  v := docs.sop_load(p_tenant, p_sop, false);
  if not v.requires_ack then raise exception 'This SOP does not need a sign-off'; end if;
  select * into v_page from docs.kb_pages where id = v.page_id;
  insert into docs.kb_sop_acks (tenant_id, sop_id, version, user_id)
  values (p_tenant, v.id, v_page.version, auth.uid())
  on conflict do nothing;
  return v_page.version;
end;
$$;

revoke all on function docs.sop_person(uuid), docs.sop_reader_ok(text, text[]), docs.sop_load(uuid, uuid, boolean), docs.sop_date(text)
  from public, anon, authenticated;
revoke all on function docs.sop_enabled(uuid), docs.sop_list(uuid, text), docs.sop_get(uuid, uuid), docs.sop_save(uuid, uuid, jsonb),
  docs.sop_publish(uuid, uuid), docs.sop_discard(uuid, uuid), docs.sop_restore(uuid, uuid, uuid), docs.sop_reviewed(uuid, uuid, date),
  docs.sop_acknowledge(uuid, uuid) from public, anon;
grant execute on function docs.sop_enabled(uuid), docs.sop_list(uuid, text), docs.sop_get(uuid, uuid), docs.sop_save(uuid, uuid, jsonb),
  docs.sop_publish(uuid, uuid), docs.sop_discard(uuid, uuid), docs.sop_restore(uuid, uuid, uuid), docs.sop_reviewed(uuid, uuid, date),
  docs.sop_acknowledge(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
