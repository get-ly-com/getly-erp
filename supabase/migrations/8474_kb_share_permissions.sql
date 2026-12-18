-- 8474: Knowledge base sharing, permissions and page structure (Confluence parity), built on docs.kb_pages (8470, 8471).
--   * public read-only share links per page (random 64-character token, optional expiry, optional pages inside)
--   * "who can edit" restriction per page (people and/or roles), inherited by pages inside unless a page sets its own;
--     enforced by a trigger on docs.kb_pages, so every save path (kb_save, kb_revert, kb_trash, ...) is covered
--   * space permissions (who can view / edit by role), a space home page and a space overview
--   * copy a page (with or without pages inside), move by drag and drop, reorder, archive (separate from Trash)
--   * a "recently updated" feed for the whole knowledge base or one space
--   * page owner + Verified / Needs review status with a review date; the owner gets a 'review' inbox item when it is due
-- Rules only, no AI. Additive: new columns, one new table, new functions, two triggers, one restrictive read policy,
-- one widened check, one cron job. Three existing functions (kb_readable, kb_visible, kb_search) gain a space check;
-- kb_email_line gains the 'review' wording. Undo: supabase/rollback/8474_kb_share_permissions_down.sql

-- ---------- columns ----------

alter table docs.kb_pages
  add column if not exists archived_at timestamptz,
  add column if not exists archived_by uuid references auth.users(id) on delete set null,
  add column if not exists edit_mode text not null default 'inherit',
  add column if not exists edit_roles text[] not null default '{}',
  add column if not exists edit_users uuid[] not null default '{}',
  add column if not exists owner_id uuid references auth.users(id) on delete set null,
  add column if not exists review_status text not null default 'none',
  add column if not exists review_due date,
  add column if not exists verified_by uuid references auth.users(id) on delete set null,
  add column if not exists verified_at timestamptz,
  add column if not exists review_reminded_at timestamptz;

alter table docs.kb_pages drop constraint if exists kb_pages_edit_mode_check;
alter table docs.kb_pages add constraint kb_pages_edit_mode_check check (edit_mode in ('inherit', 'own'));
alter table docs.kb_pages drop constraint if exists kb_pages_review_status_check;
alter table docs.kb_pages add constraint kb_pages_review_status_check check (review_status in ('none', 'verified', 'needs_review'));
create index if not exists kb_pages_archived_idx on docs.kb_pages (tenant_id, archived_at) where archived_at is not null;
create index if not exists kb_pages_review_due_idx on docs.kb_pages (review_due) where review_status = 'verified';
create index if not exists kb_pages_owner_idx on docs.kb_pages (owner_id);
create index if not exists kb_pages_archived_by_idx on docs.kb_pages (archived_by);
create index if not exists kb_pages_verified_by_idx on docs.kb_pages (verified_by);
create index if not exists kb_pages_updated_idx on docs.kb_pages (tenant_id, updated_at desc);

alter table docs.kb_spaces
  add column if not exists view_roles text[] not null default '{}',
  add column if not exists edit_roles text[] not null default '{}',
  add column if not exists home_page_id uuid references docs.kb_pages(id) on delete set null;
create index if not exists kb_spaces_home_idx on docs.kb_spaces (home_page_id);

-- inbox: owners hear when a verified page is due for review
alter table docs.kb_inbox drop constraint if exists kb_inbox_kind_check;
alter table docs.kb_inbox add constraint kb_inbox_kind_check
  check (kind in ('edit', 'comment', 'reply', 'mention', 'task', 'task_done', 'review'));

-- ---------- share links ----------

create table if not exists docs.kb_share_links (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  token text not null unique check (token ~ '^[0-9a-f]{64}$'),
  include_children boolean not null default false,
  expires_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  opens integer not null default 0,
  last_opened_at timestamptz,
  window_start timestamptz not null default now(),
  window_opens integer not null default 0
);
create index if not exists kb_share_links_page_idx on docs.kb_share_links (page_id);
create index if not exists kb_share_links_tenant_idx on docs.kb_share_links (tenant_id);
create index if not exists kb_share_links_created_by_idx on docs.kb_share_links (created_by);
create index if not exists kb_share_links_revoked_by_idx on docs.kb_share_links (revoked_by);
alter table docs.kb_share_links enable row level security;
revoke all on docs.kb_share_links from public, anon, authenticated;

-- ---------- internal helpers ----------

-- Can the caller see pages in this space? (no space, or no view roles set, or owner/admin, or role listed)
create or replace function docs.kb_space_viewable(p_tenant uuid, p_space uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select p_space is null or coalesce((select docs.roles_allow(p_tenant, s.view_roles) from docs.kb_spaces s
    where s.id = p_space and s.tenant_id = p_tenant), true);
$$;

-- The page whose restriction applies (itself or the nearest page above with edit_mode 'own'), or null
create or replace function docs.kb_edit_source(p_page uuid)
returns docs.kb_pages language plpgsql stable security definer set search_path to '' as $$
declare v_page docs.kb_pages; v_cursor uuid := p_page; v_guard integer := 0;
begin
  while v_cursor is not null and v_guard < 12 loop
    select * into v_page from docs.kb_pages where id = v_cursor;
    if not found then return null; end if;
    if v_page.edit_mode = 'own' then return v_page; end if;
    v_cursor := v_page.parent_id;
    v_guard := v_guard + 1;
  end loop;
  return null;
end;
$$;

-- Can this user edit this page? Editor role, space edit roles, then the page's own or inherited restriction.
create or replace function docs.kb_user_can_edit(p_tenant uuid, p_page uuid, p_user uuid)
returns boolean language plpgsql stable security definer set search_path to '' as $$
declare
  v_role text;
  v_page docs.kb_pages;
  v_space docs.kb_spaces;
  v_src docs.kb_pages;
begin
  select role into v_role from public.tenant_members where tenant_id = p_tenant and user_id = p_user;
  if v_role is null then return false; end if;
  if v_role in ('owner', 'admin') then return true; end if;
  if v_role <> 'accountant' then return false; end if;
  select * into v_page from docs.kb_pages where id = p_page and tenant_id = p_tenant;
  if not found then return false; end if;
  if v_page.space_id is not null then
    select * into v_space from docs.kb_spaces where id = v_page.space_id;
    if found and cardinality(v_space.edit_roles) > 0 and not v_role = any (v_space.edit_roles) then return false; end if;
  end if;
  v_src := docs.kb_edit_source(p_page);
  if v_src.id is null then return true; end if;
  return (cardinality(v_src.edit_roles) = 0 and cardinality(v_src.edit_users) = 0)
    or v_role = any (v_src.edit_roles) or p_user = any (v_src.edit_users);
end;
$$;

create or replace function docs.kb_require_page_edit(p_tenant uuid, p_page uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_editor(p_tenant);
  if not docs.kb_user_can_edit(p_tenant, p_page, auth.uid()) then
    raise exception 'This page has edit restrictions. Ask the page owner or an admin for edit access.';
  end if;
end;
$$;

-- Guard every change to a page made by a signed-in person. Service jobs (auth.uid() null) are not checked.
-- Moves made as a side effect of a parent change (Trash lifts pages up a level, a space change cascades) only need
-- edit rights on the old parent page.
create or replace function docs.kb_pages_edit_guard()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then return coalesce(new, old); end if;
  if tg_op = 'INSERT' then
    if new.parent_id is not null and not docs.kb_user_can_edit(new.tenant_id, new.parent_id, v_uid) then
      raise exception 'The parent page has edit restrictions, so you can''t add a page inside it.';
    end if;
    return new;
  end if;
  if tg_op = 'DELETE' then
    if not docs.kb_user_can_edit(old.tenant_id, old.id, v_uid) then
      raise exception 'This page has edit restrictions. Ask the page owner or an admin for edit access.';
    end if;
    return old;
  end if;
  if (new.title, new.body_html, new.icon, new.roles, new.deleted_at, new.archived_at, new.edit_mode, new.edit_roles,
      new.edit_users, new.owner_id, new.review_status, new.review_due)
     is not distinct from
     (old.title, old.body_html, old.icon, old.roles, old.deleted_at, old.archived_at, old.edit_mode, old.edit_roles,
      old.edit_users, old.owner_id, old.review_status, old.review_due) then
    -- only position, parent or space changed
    if (new.parent_id, new.space_id) is not distinct from (old.parent_id, old.space_id) then return new; end if;
    if old.parent_id is not null and docs.kb_user_can_edit(old.tenant_id, old.parent_id, v_uid) then return new; end if;
  end if;
  if not docs.kb_user_can_edit(old.tenant_id, old.id, v_uid) then
    raise exception 'This page has edit restrictions. Ask the page owner or an admin for edit access.';
  end if;
  return new;
end;
$$;

drop trigger if exists kb_pages_edit_guard on docs.kb_pages;
create trigger kb_pages_edit_guard before insert or update or delete on docs.kb_pages
  for each row execute function docs.kb_pages_edit_guard();

-- Pages in a space with view roles are hidden from people outside those roles (on top of the page's own roles)
drop policy if exists kb_pages_space_view on docs.kb_pages;
create policy kb_pages_space_view on docs.kb_pages as restrictive for select to authenticated
  using (space_id is null or docs.kb_space_viewable(tenant_id, space_id));

-- Strip active content before a page leaves the company (the public page also cleans it in the browser)
create or replace function docs.kb_public_html(p_html text)
returns text language sql immutable set search_path to '' as $$
  -- active tags become hidden spans, so any code inside them is shown as nothing but inert text
  select regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(coalesce(p_html, ''),
    '<(script|style|iframe|object|embed|form|template|noscript|svg|math)\M[^>]*>', '<span hidden>', 'gi'),
    '</(script|style|iframe|object|embed|form|template|noscript|svg|math)\s*>', '</span>', 'gi'),
    '<(input|button|link|meta|base|frame|frameset)\M[^>]*>', '', 'gi'),
    '\son[a-z]+\s*=\s*("[^"]*"|''[^'']*''|[^\s>]+)', '', 'gi'),
    '(href|src)\s*=\s*(["'']?)\s*(javascript:|vbscript:|data:(?!image/(png|jpe?g|gif|webp)))[^"''\s>]*\2', '\1="#"', 'gi');
$$;

-- ---------- existing readers gain the space check (bodies otherwise unchanged) ----------

create or replace function docs.kb_readable(p_tenant uuid, p_page uuid)
returns docs.kb_pages language plpgsql stable security definer set search_path to '' as $$
declare v_page docs.kb_pages;
begin
  perform docs.require_member(p_tenant);
  select * into v_page from docs.kb_pages where id = p_page and tenant_id = p_tenant and deleted_at is null;
  if not found or not docs.roles_allow(p_tenant, v_page.roles) or not docs.kb_space_viewable(p_tenant, v_page.space_id) then
    raise exception 'That page was not found';
  end if;
  return v_page;
end;
$$;

create or replace function docs.kb_visible(p_tenant uuid, p_page uuid)
returns docs.kb_pages language plpgsql security definer set search_path to '' as $$
declare v_page docs.kb_pages;
begin
  select * into v_page from docs.kb_pages where id = p_page and tenant_id = p_tenant for update;
  if not found or not docs.roles_allow(p_tenant, v_page.roles) or not docs.kb_space_viewable(p_tenant, v_page.space_id) then
    raise exception 'That page was not found';
  end if;
  return v_page;
end;
$$;

create or replace function docs.kb_search(p_tenant uuid, p_query text, p_limit integer default 10)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  v_q text := left(btrim(coalesce(p_query, '')), 200);
  v_ts tsquery;
  v_like text;
begin
  perform docs.require_member(p_tenant);
  if v_q = '' then return '[]'::json; end if;
  v_ts := websearch_to_tsquery('simple', v_q);
  v_like := '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  return (select coalesce(json_agg(row_to_json(x)), '[]'::json) from (
    select p.id, p.title, p.icon, p.updated_at,
      ts_headline('simple', left(p.body_text, 20000), v_ts, 'MaxWords=30, MinWords=12, MaxFragments=1, StartSel=<<, StopSel=>>') as snippet,
      left(p.body_text, 4000) as text,
      ts_rank(p.search, v_ts) + case when p.title ilike v_like then 1 else 0 end as rank
    from docs.kb_pages p
    where p.tenant_id = p_tenant and p.deleted_at is null and docs.roles_allow(p.tenant_id, p.roles)
      and docs.kb_space_viewable(p.tenant_id, p.space_id)
      and (p.search @@ v_ts or p.title ilike v_like)
    order by (p.archived_at is not null), rank desc, p.updated_at desc
    limit greatest(1, least(coalesce(p_limit, 10), 25))) x);
end;
$$;

create or replace function docs.kb_email_line(i docs.kb_inbox)
returns text language sql stable security definer set search_path to '' as $$
  select case when i.kind = 'review' then 'A page you own is due for a review: "'
      || coalesce((select p.title from docs.kb_pages p where p.id = i.page_id), 'a page') || '"'
    else coalesce(docs.sop_person(i.actor_id), 'Someone') || ' '
    || case i.kind when 'edit' then 'changed' when 'comment' then 'commented on' when 'reply' then 'replied on'
         when 'mention' then 'mentioned you on' when 'task' then 'gave you a task on' else 'finished a task on' end
    || ' "' || coalesce((select p.title from docs.kb_pages p where p.id = i.page_id), 'a page') || '"' end;
$$;

-- ---------- share links (signed-in editors) ----------

create or replace function docs.kb_share_list(p_tenant uuid, p_page uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_editor(p_tenant);
  perform docs.kb_readable(p_tenant, p_page);
  return (select coalesce(json_agg(json_build_object('id', l.id, 'token', l.token, 'include_children', l.include_children,
      'expires_at', l.expires_at, 'created_at', l.created_at, 'created_by', docs.sop_person(l.created_by),
      'opens', l.opens, 'last_opened_at', l.last_opened_at,
      'active', l.revoked_at is null and (l.expires_at is null or l.expires_at > now()))
    order by l.created_at desc), '[]'::json)
    from docs.kb_share_links l where l.page_id = p_page and l.tenant_id = p_tenant and l.revoked_at is null);
end;
$$;

create or replace function docs.kb_share_create(p_tenant uuid, p_page uuid, p_children boolean default false, p_expires date default null)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_token text := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
  v_id uuid;
begin
  perform docs.kb_require_page_edit(p_tenant, p_page);
  perform docs.kb_readable(p_tenant, p_page);
  if p_expires is not null and (p_expires < current_date or p_expires > current_date + 366) then
    raise exception 'Pick an end date between today and one year from now';
  end if;
  if (select count(*) from docs.kb_share_links where page_id = p_page and revoked_at is null) >= 10 then
    raise exception 'A page can have up to 10 open links. Turn one off first.';
  end if;
  if (select count(*) from docs.kb_share_links where tenant_id = p_tenant and created_at > now() - interval '1 hour') >= 60 then
    raise exception 'Too many links made in the last hour. Try again later.';
  end if;
  insert into docs.kb_share_links (tenant_id, page_id, token, include_children, expires_at, created_by)
  values (p_tenant, p_page, v_token, coalesce(p_children, false),
    case when p_expires is null then null else (p_expires + 1)::timestamptz end, auth.uid())
  returning id into v_id;
  return json_build_object('id', v_id, 'token', v_token);
end;
$$;

create or replace function docs.kb_share_revoke(p_tenant uuid, p_link uuid)
returns json language plpgsql security definer set search_path to '' as $$
declare v_page uuid;
begin
  perform docs.require_editor(p_tenant);
  select page_id into v_page from docs.kb_share_links where id = p_link and tenant_id = p_tenant and revoked_at is null;
  if v_page is null then raise exception 'That link was not found'; end if;
  perform docs.kb_readable(p_tenant, v_page);
  update docs.kb_share_links set revoked_at = now(), revoked_by = auth.uid() where id = p_link;
  return json_build_object('success', true);
end;
$$;

-- ---------- share links (public, no login) ----------
-- Returns {status: ok|missing|busy}. Only the shared page and, if allowed, live pages inside it that have no
-- "who can read" roles. Each link allows 300 opens per 10 minutes.
-- Images stored in the private docs bucket will not load for outside readers; a later build can swap their src for
-- short signed URLs here (look for 'img' in body_html) once that bucket has a public-safe path.
create or replace function public.kb_shared(p_token text)
returns json language plpgsql volatile security definer set search_path to '' as $$
declare
  v_link docs.kb_share_links;
  v_page docs.kb_pages;
  v_company text;
begin
  if p_token is null or p_token !~ '^[0-9a-f]{64}$' then return json_build_object('status', 'missing'); end if;
  select * into v_link from docs.kb_share_links where token = p_token for update;
  if not found or v_link.revoked_at is not null or (v_link.expires_at is not null and v_link.expires_at <= now()) then
    return json_build_object('status', 'missing');
  end if;
  if v_link.window_start < now() - interval '10 minutes' then
    update docs.kb_share_links set window_start = now(), window_opens = 1, opens = opens + 1, last_opened_at = now() where id = v_link.id;
  elsif v_link.window_opens >= 300 then
    return json_build_object('status', 'busy');
  else
    update docs.kb_share_links set window_opens = window_opens + 1, opens = opens + 1, last_opened_at = now() where id = v_link.id;
  end if;
  select * into v_page from docs.kb_pages where id = v_link.page_id and deleted_at is null and archived_at is null;
  if not found then return json_build_object('status', 'missing'); end if;
  select name into v_company from public.tenants where id = v_link.tenant_id;
  return json_build_object(
    'status', 'ok',
    'company', coalesce(v_company, ''),
    'page', json_build_object('id', v_page.id, 'title', v_page.title, 'icon', v_page.icon,
      'html', docs.kb_public_html(v_page.body_html), 'updated_at', v_page.updated_at),
    'children', case when not v_link.include_children then '[]'::json else (
      with recursive tree as (
        select p.id, p.parent_id, p.title, p.icon, p.body_html, p.updated_at, p.position, 1 as depth
        from docs.kb_pages p where p.parent_id = v_page.id and p.deleted_at is null and p.archived_at is null
          and cardinality(p.roles) = 0
        union all
        select p.id, p.parent_id, p.title, p.icon, p.body_html, p.updated_at, p.position, t.depth + 1
        from docs.kb_pages p join tree t on p.parent_id = t.id
        where p.deleted_at is null and p.archived_at is null and cardinality(p.roles) = 0 and t.depth < 8
      )
      select coalesce(json_agg(json_build_object('id', id, 'parent_id', parent_id, 'title', title, 'icon', icon,
        'html', docs.kb_public_html(body_html), 'updated_at', updated_at, 'depth', depth) order by depth, position, title), '[]'::json)
      from (select * from tree order by depth, position, title limit 100) x) end
  );
end;
$$;

-- ---------- page restrictions ----------

create or replace function docs.kb_restrict_get(p_tenant uuid, p_page uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_page docs.kb_pages := docs.kb_readable(p_tenant, p_page); v_src docs.kb_pages;
begin
  v_src := docs.kb_edit_source(p_page);
  return json_build_object(
    'mode', v_page.edit_mode, 'roles', v_page.edit_roles, 'users', v_page.edit_users,
    'source', case when v_src.id is null then null else json_build_object('id', v_src.id, 'title', v_src.title,
      'roles', v_src.edit_roles, 'users', v_src.edit_users) end,
    'can_edit', docs.role_in(p_tenant) in ('owner', 'admin', 'accountant') and docs.kb_user_can_edit(p_tenant, p_page, auth.uid()),
    'owner_id', v_page.owner_id, 'owner', docs.sop_person(v_page.owner_id),
    'review_status', v_page.review_status, 'review_due', v_page.review_due,
    'verified_by', docs.sop_person(v_page.verified_by), 'verified_at', v_page.verified_at,
    'archived_at', v_page.archived_at);
end;
$$;

-- p_mode 'inherit' clears the page's own rule; 'own' sets it (empty lists = any editor may edit, which stops inheritance)
create or replace function docs.kb_restrict_set(p_tenant uuid, p_page uuid, p_mode text, p_roles text[], p_users uuid[])
returns json language plpgsql security definer set search_path to '' as $$
declare v_roles text[]; v_users uuid[];
begin
  perform docs.kb_require_page_edit(p_tenant, p_page);
  perform docs.kb_readable(p_tenant, p_page);
  if p_mode not in ('inherit', 'own') then raise exception 'Unknown setting'; end if;
  v_roles := array(select distinct r from unnest(coalesce(p_roles, '{}')) r where r in ('admin', 'accountant'));
  v_users := array(select distinct u from unnest(coalesce(p_users, '{}')) u
    where exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = u));
  if p_mode = 'own' and (cardinality(v_roles) > 0 or cardinality(v_users) > 0) and not auth.uid() = any (v_users)
     and docs.role_in(p_tenant) not in ('owner', 'admin') then
    v_users := v_users || auth.uid(); -- never lock yourself out
  end if;
  if cardinality(v_users) > 100 then raise exception 'Up to 100 people per page'; end if;
  update docs.kb_pages set edit_mode = p_mode,
    edit_roles = case when p_mode = 'own' then v_roles else '{}' end,
    edit_users = case when p_mode = 'own' then v_users else '{}' end
  where id = p_page and tenant_id = p_tenant;
  return docs.kb_restrict_get(p_tenant, p_page);
end;
$$;

-- ---------- owner + verification ----------

-- p_action: verify (needs p_due, a date within 2 years), needs_review, clear, owner (sets p_owner)
create or replace function docs.kb_verify_set(p_tenant uuid, p_page uuid, p_action text, p_due date default null, p_owner uuid default null)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform docs.kb_require_page_edit(p_tenant, p_page);
  perform docs.kb_readable(p_tenant, p_page);
  if p_action = 'verify' then
    if p_due is null or p_due <= current_date or p_due > current_date + 730 then
      raise exception 'Pick a review date between tomorrow and two years from now';
    end if;
    update docs.kb_pages set review_status = 'verified', review_due = p_due, verified_by = auth.uid(), verified_at = now(),
      review_reminded_at = null, owner_id = coalesce(owner_id, auth.uid()) where id = p_page;
  elsif p_action = 'needs_review' then
    update docs.kb_pages set review_status = 'needs_review' where id = p_page;
  elsif p_action = 'clear' then
    update docs.kb_pages set review_status = 'none', review_due = null, verified_by = null, verified_at = null, review_reminded_at = null
    where id = p_page;
  elsif p_action = 'owner' then
    if p_owner is not null and not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = p_owner) then
      raise exception 'That person is not in this company';
    end if;
    update docs.kb_pages set owner_id = p_owner where id = p_page;
  else
    raise exception 'Unknown action';
  end if;
  return docs.kb_restrict_get(p_tenant, p_page);
end;
$$;

-- Daily: verified pages past their review date become "needs review" and the owner (or last editor) gets an inbox item
create or replace function docs.kb_review_reminders()
returns integer language plpgsql security definer set search_path to '' as $$
declare v_count integer;
begin
  with due as (
    update docs.kb_pages set review_status = 'needs_review', review_reminded_at = now()
    where review_status = 'verified' and review_due <= current_date and deleted_at is null and archived_at is null
    returning id, tenant_id, coalesce(owner_id, verified_by, updated_by, created_by) as who, roles
  ), ins as (
    insert into docs.kb_inbox (tenant_id, user_id, page_id, kind, snippet)
    select d.tenant_id, d.who, d.id, 'review', 'The review date for this page has passed. Check it and verify it again.'
    from due d where d.who is not null and docs.kb_member_can_read(d.tenant_id, d.who, d.roles)
    returning 1
  )
  select count(*) into v_count from ins;
  return v_count;
end;
$$;

-- ---------- spaces ----------

-- Owners and admins set who can view and edit a space, its description and home page
create or replace function docs.kb_space_perms_save(p_tenant uuid, p_space uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare v_home uuid := nullif(p_data->>'home_page_id', '')::uuid;
begin
  perform docs.require_editor(p_tenant);
  if docs.role_in(p_tenant) not in ('owner', 'admin') then raise exception 'Only owners and admins can change space permissions'; end if;
  if not exists (select 1 from docs.kb_spaces where id = p_space and tenant_id = p_tenant) then raise exception 'That space was not found'; end if;
  if v_home is not null and not exists (select 1 from docs.kb_pages where id = v_home and tenant_id = p_tenant and space_id = p_space and deleted_at is null) then
    raise exception 'Pick a home page from this space';
  end if;
  update docs.kb_spaces set
    view_roles = case when p_data ? 'view_roles' then array(select distinct r from jsonb_array_elements_text(p_data->'view_roles') r
      where r in ('admin', 'accountant', 'viewer')) else view_roles end,
    edit_roles = case when p_data ? 'edit_roles' then array(select distinct r from jsonb_array_elements_text(p_data->'edit_roles') r
      where r in ('admin', 'accountant')) else edit_roles end,
    description = case when p_data ? 'description' then left(coalesce(p_data->>'description', ''), 500) else description end,
    home_page_id = case when p_data ? 'home_page_id' then v_home else home_page_id end
  where id = p_space;
  return docs.kb_space_overview(p_tenant, p_space);
end;
$$;

create or replace function docs.kb_space_overview(p_tenant uuid, p_space uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_space docs.kb_spaces;
begin
  perform docs.require_member(p_tenant);
  select * into v_space from docs.kb_spaces where id = p_space and tenant_id = p_tenant;
  if not found or not docs.kb_space_viewable(p_tenant, p_space) then raise exception 'That space was not found'; end if;
  return json_build_object(
    'id', v_space.id, 'name', v_space.name, 'icon', v_space.icon, 'description', v_space.description,
    'view_roles', v_space.view_roles, 'edit_roles', v_space.edit_roles, 'home_page_id', v_space.home_page_id,
    'home', (select json_build_object('id', p.id, 'title', p.title, 'icon', p.icon) from docs.kb_pages p
      where p.id = v_space.home_page_id and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)),
    'pages', (select count(*) from docs.kb_pages p where p.space_id = p_space and p.deleted_at is null and p.archived_at is null
      and docs.roles_allow(p_tenant, p.roles)),
    'archived', (select count(*) from docs.kb_pages p where p.space_id = p_space and p.deleted_at is null and p.archived_at is not null
      and docs.roles_allow(p_tenant, p.roles)),
    'contributors', (select coalesce(json_agg(json_build_object('name', docs.sop_person(x.who), 'pages', x.n) order by x.n desc), '[]'::json)
      from (select coalesce(p.updated_by, p.created_by) as who, count(*) as n from docs.kb_pages p
        where p.space_id = p_space and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
          and coalesce(p.updated_by, p.created_by) is not null
        group by 1 order by 2 desc limit 8) x),
    'can_manage', docs.role_in(p_tenant) in ('owner', 'admin'),
    'recent', docs.kb_activity(p_tenant, p_space, 10));
end;
$$;

-- ---------- recently updated feed ----------

-- Latest page changes the caller can read, newest first. p_space null = the whole knowledge base.
create or replace function docs.kb_activity(p_tenant uuid, p_space uuid default null, p_limit integer default 30)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return (select coalesce(json_agg(row_to_json(x)), '[]'::json) from (
    select p.id, p.title, p.icon, p.space_id, p.version, p.updated_at,
      case when p.archived_at is not null then 'archived' when p.version <= 1 and p.updated_at - p.created_at < interval '1 minute' then 'created' else 'updated' end as action,
      docs.sop_person(coalesce(p.updated_by, p.created_by)) as who
    from docs.kb_pages p
    where p.tenant_id = p_tenant and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
      and docs.kb_space_viewable(p_tenant, p.space_id) and (p_space is null or p.space_id = p_space)
    order by p.updated_at desc
    limit greatest(1, least(coalesce(p_limit, 30), 100))) x);
end;
$$;

-- ---------- page operations ----------

-- Copies a page (and, if asked, the pages inside it, up to 200) next to the original or under p_parent
create or replace function docs.kb_copy(p_tenant uuid, p_page uuid, p_children boolean default false, p_parent uuid default null)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_src docs.kb_pages := docs.kb_readable(p_tenant, p_page);
  v_parent uuid := coalesce(p_parent, v_src.parent_id);
  v_new uuid;
  v_map jsonb;
  r record;
  v_count integer := 1;
begin
  perform docs.require_editor(p_tenant);
  if p_parent is not null then perform docs.kb_readable(p_tenant, p_parent); end if;
  insert into docs.kb_pages (tenant_id, parent_id, space_id, title, icon, body_html, body_text, roles, position, created_by, updated_by)
  values (p_tenant, v_parent, coalesce((select space_id from docs.kb_pages where id = v_parent), v_src.space_id),
    left('Copy of ' || v_src.title, 200), v_src.icon, v_src.body_html, v_src.body_text, v_src.roles,
    (select coalesce(max(position), 0) + 1 from docs.kb_pages where tenant_id = p_tenant and parent_id is not distinct from v_parent),
    auth.uid(), auth.uid())
  returning id into v_new;
  v_map := jsonb_build_object(p_page::text, v_new);
  if coalesce(p_children, false) then
    for r in
      with recursive tree as (
        select p.*, 1 as depth from docs.kb_pages p where p.parent_id = p_page and p.deleted_at is null and p.archived_at is null
        union all
        select p.*, t.depth + 1 from docs.kb_pages p join tree t on p.parent_id = t.id
        where p.deleted_at is null and p.archived_at is null and t.depth < 8
      )
      select * from tree where docs.roles_allow(p_tenant, roles) order by depth, position limit 199
    loop
      if v_map ? r.parent_id::text then
        insert into docs.kb_pages (tenant_id, parent_id, space_id, title, icon, body_html, body_text, roles, position, created_by, updated_by)
        values (p_tenant, (v_map->>r.parent_id::text)::uuid, coalesce((select space_id from docs.kb_pages where id = v_parent), v_src.space_id),
          r.title, r.icon, r.body_html, r.body_text, r.roles, r.position, auth.uid(), auth.uid())
        returning id into v_new;
        v_map := v_map || jsonb_build_object(r.id::text, v_new);
        v_count := v_count + 1;
      end if;
    end loop;
  end if;
  return json_build_object('id', (v_map->>p_page::text)::uuid, 'pages', v_count);
end;
$$;

-- Drag and drop: put a page under p_parent (null = top level), just before sibling p_before (null = at the end)
create or replace function docs.kb_move(p_tenant uuid, p_page uuid, p_parent uuid, p_before uuid default null)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_page docs.kb_pages := docs.kb_readable(p_tenant, p_page);
  v_cursor uuid := p_parent;
  v_depth integer := 0;
  v_ids uuid[];
  v_at integer;
begin
  perform docs.kb_require_page_edit(p_tenant, p_page);
  if p_parent is not null then
    perform docs.kb_readable(p_tenant, p_parent);
    if not docs.kb_user_can_edit(p_tenant, p_parent, auth.uid()) then
      raise exception 'The page you dropped it on has edit restrictions';
    end if;
    while v_cursor is not null loop
      if v_cursor = p_page then raise exception 'A page can''t go inside itself or one of its own sub-pages'; end if;
      v_depth := v_depth + 1;
      if v_depth >= 8 then raise exception 'Pages can go up to 8 levels deep'; end if;
      select parent_id into v_cursor from docs.kb_pages where id = v_cursor;
    end loop;
  end if;
  update docs.kb_pages set parent_id = p_parent where id = p_page;
  -- new parent's space follows to the moved branch
  if p_parent is not null then
    with recursive tree as (
      select id, 0 as depth from docs.kb_pages where id = p_page
      union all select p.id, t.depth + 1 from docs.kb_pages p join tree t on p.parent_id = t.id where t.depth < 10
    )
    update docs.kb_pages set space_id = (select space_id from docs.kb_pages where id = p_parent)
    where id in (select id from tree) and space_id is distinct from (select space_id from docs.kb_pages where id = p_parent);
  end if;
  v_ids := array(select id from docs.kb_pages where tenant_id = p_tenant and parent_id is not distinct from p_parent
    and deleted_at is null and id <> p_page order by position, title);
  v_at := coalesce(array_position(v_ids, p_before), cardinality(v_ids) + 1) - 1;
  v_ids := v_ids[1:v_at] || p_page || v_ids[v_at + 1:];
  update docs.kb_pages p set position = x.n from unnest(v_ids) with ordinality as x(id, n)
  where p.id = x.id and p.position is distinct from x.n::integer;
  return json_build_object('success', true);
end;
$$;

-- Archive hides a page and the pages inside it from the tree; they stay readable under "Archived" and can come back
create or replace function docs.kb_archive(p_tenant uuid, p_page uuid, p_on boolean)
returns json language plpgsql security definer set search_path to '' as $$
declare v_count integer;
begin
  perform docs.kb_require_page_edit(p_tenant, p_page);
  perform docs.kb_readable(p_tenant, p_page);
  with recursive tree as (
    select id, 0 as depth from docs.kb_pages where id = p_page and tenant_id = p_tenant
    union all select p.id, t.depth + 1 from docs.kb_pages p join tree t on p.parent_id = t.id where t.depth < 10 and p.deleted_at is null
  )
  update docs.kb_pages set archived_at = case when p_on then coalesce(archived_at, now()) end,
    archived_by = case when p_on then coalesce(archived_by, auth.uid()) end
  where id in (select id from tree) and (archived_at is null) = coalesce(p_on, false);
  get diagnostics v_count = row_count;
  return json_build_object('pages', v_count);
end;
$$;

create or replace function docs.kb_archived_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return (select coalesce(json_agg(json_build_object('id', p.id, 'title', p.title, 'icon', p.icon, 'parent_id', p.parent_id,
      'archived_at', p.archived_at, 'archived_by', docs.sop_person(p.archived_by)) order by p.archived_at desc), '[]'::json)
    from docs.kb_pages p where p.tenant_id = p_tenant and p.deleted_at is null and p.archived_at is not null
      and docs.roles_allow(p_tenant, p.roles) and docs.kb_space_viewable(p_tenant, p.space_id)
      and not exists (select 1 from docs.kb_pages q where q.id = p.parent_id and q.archived_at is not null and q.deleted_at is null));
end;
$$;

-- ---------- access ----------

revoke all on function docs.kb_space_viewable(uuid, uuid), docs.kb_edit_source(uuid), docs.kb_user_can_edit(uuid, uuid, uuid),
  docs.kb_require_page_edit(uuid, uuid), docs.kb_pages_edit_guard(), docs.kb_public_html(text), docs.kb_review_reminders(),
  docs.kb_email_line(docs.kb_inbox), docs.kb_readable(uuid, uuid), docs.kb_visible(uuid, uuid)
  from public, anon, authenticated;
-- the restrictive read policy calls this as the signed-in reader
grant execute on function docs.kb_space_viewable(uuid, uuid) to authenticated;

revoke all on function docs.kb_search(uuid, text, integer), docs.kb_share_list(uuid, uuid), docs.kb_share_create(uuid, uuid, boolean, date),
  docs.kb_share_revoke(uuid, uuid), docs.kb_restrict_get(uuid, uuid), docs.kb_restrict_set(uuid, uuid, text, text[], uuid[]),
  docs.kb_verify_set(uuid, uuid, text, date, uuid), docs.kb_space_perms_save(uuid, uuid, jsonb), docs.kb_space_overview(uuid, uuid),
  docs.kb_activity(uuid, uuid, integer), docs.kb_copy(uuid, uuid, boolean, uuid), docs.kb_move(uuid, uuid, uuid, uuid),
  docs.kb_archive(uuid, uuid, boolean), docs.kb_archived_list(uuid)
  from public, anon;
grant execute on function docs.kb_search(uuid, text, integer), docs.kb_share_list(uuid, uuid), docs.kb_share_create(uuid, uuid, boolean, date),
  docs.kb_share_revoke(uuid, uuid), docs.kb_restrict_get(uuid, uuid), docs.kb_restrict_set(uuid, uuid, text, text[], uuid[]),
  docs.kb_verify_set(uuid, uuid, text, date, uuid), docs.kb_space_perms_save(uuid, uuid, jsonb), docs.kb_space_overview(uuid, uuid),
  docs.kb_activity(uuid, uuid, integer), docs.kb_copy(uuid, uuid, boolean, uuid), docs.kb_move(uuid, uuid, uuid, uuid),
  docs.kb_archive(uuid, uuid, boolean), docs.kb_archived_list(uuid)
  to authenticated;

revoke all on function public.kb_shared(text) from public;
grant execute on function public.kb_shared(text) to anon, authenticated;

-- 05:45 UTC every day, before the 06:30 digest
select cron.unschedule('kb-review-reminders') where exists (select 1 from cron.job where jobname = 'kb-review-reminders');
select cron.schedule('kb-review-reminders', '45 5 * * *', 'select docs.kb_review_reminders()');
