-- 8470: Knowledge base collaboration (Confluence-style gaps), built on docs.kb_pages.
-- docs.kb_pages already has a page tree, versions (kb_revisions), revert, search, favourites, trash and role limits.
-- This adds what a team wiki needs on top:
--   * spaces: group top-level pages by team or project (sub-pages follow their top page)
--   * comments on a page, replies, an optional quoted passage, @mentions, resolve / reopen
--   * watching a page, and an "updates for you" inbox (edits, comments, replies, mentions)
--   * templates: built-in starters plus the company's own
--   * labels, recently viewed pages and view counts
-- Anyone who can read a page can comment and watch it. Spaces, labels and templates need an editor
-- (owner, admin, accountant: docs.require_editor). Rules only, no AI.
-- Additive only: one nullable column on docs.kb_pages, new tables, new functions, one trigger.
-- Undo: supabase/rollback/8470_kb_collaboration_down.sql

-- ---------- tables ----------

create table if not exists docs.kb_spaces (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  icon text not null default '' check (length(icon) <= 16),
  description text not null default '' check (length(description) <= 500),
  position integer not null default 0,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists kb_spaces_tenant_idx on docs.kb_spaces (tenant_id);
create index if not exists kb_spaces_created_by_idx on docs.kb_spaces (created_by);

alter table docs.kb_pages add column if not exists space_id uuid references docs.kb_spaces(id) on delete set null;
create index if not exists kb_pages_space_idx on docs.kb_pages (space_id);

create table if not exists docs.kb_comments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  parent_id uuid references docs.kb_comments(id) on delete cascade,
  quote text check (quote is null or length(quote) <= 500),
  body text not null check (length(btrim(body)) between 1 and 4000),
  mentions uuid[] not null default '{}',
  resolved_at timestamptz,
  resolved_by uuid references auth.users(id) on delete set null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  edited_at timestamptz,
  deleted_at timestamptz
);
create index if not exists kb_comments_page_idx on docs.kb_comments (page_id, created_at);
create index if not exists kb_comments_tenant_idx on docs.kb_comments (tenant_id);
create index if not exists kb_comments_parent_idx on docs.kb_comments (parent_id);
create index if not exists kb_comments_created_by_idx on docs.kb_comments (created_by);
create index if not exists kb_comments_resolved_by_idx on docs.kb_comments (resolved_by);

create table if not exists docs.kb_watches (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (page_id, user_id)
);
create index if not exists kb_watches_tenant_idx on docs.kb_watches (tenant_id);
create index if not exists kb_watches_user_idx on docs.kb_watches (user_id);

create table if not exists docs.kb_inbox (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  comment_id uuid references docs.kb_comments(id) on delete cascade,
  kind text not null check (kind in ('edit', 'comment', 'reply', 'mention')),
  actor_id uuid references auth.users(id) on delete set null,
  snippet text not null default '' check (length(snippet) <= 300),
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index if not exists kb_inbox_user_idx on docs.kb_inbox (tenant_id, user_id, created_at desc);
create index if not exists kb_inbox_page_idx on docs.kb_inbox (page_id);
create index if not exists kb_inbox_comment_idx on docs.kb_inbox (comment_id);
create index if not exists kb_inbox_actor_idx on docs.kb_inbox (actor_id);
create index if not exists kb_inbox_owner_idx on docs.kb_inbox (user_id);

create table if not exists docs.kb_templates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid references public.tenants(id) on delete cascade, -- null = built-in, everyone sees it
  name text not null check (length(btrim(name)) between 1 and 80),
  icon text not null default '' check (length(icon) <= 16),
  description text not null default '' check (length(description) <= 300),
  body_html text not null default '' check (length(body_html) <= 100000),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists kb_templates_tenant_idx on docs.kb_templates (tenant_id);
create index if not exists kb_templates_created_by_idx on docs.kb_templates (created_by);
create unique index if not exists kb_templates_builtin_name on docs.kb_templates (name) where tenant_id is null;

create table if not exists docs.kb_labels (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  label text not null check (label ~ '^[a-z0-9][a-z0-9-]{0,39}$'),
  primary key (page_id, label)
);
create index if not exists kb_labels_tenant_idx on docs.kb_labels (tenant_id, label);

create table if not exists docs.kb_views (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  view_count integer not null default 1,
  first_viewed_at timestamptz not null default now(),
  last_viewed_at timestamptz not null default now(),
  primary key (page_id, user_id)
);
create index if not exists kb_views_user_idx on docs.kb_views (tenant_id, user_id, last_viewed_at desc);
create index if not exists kb_views_owner_idx on docs.kb_views (user_id);

-- Read and written only through the functions below.
alter table docs.kb_spaces enable row level security;
alter table docs.kb_comments enable row level security;
alter table docs.kb_watches enable row level security;
alter table docs.kb_inbox enable row level security;
alter table docs.kb_templates enable row level security;
alter table docs.kb_labels enable row level security;
alter table docs.kb_views enable row level security;
revoke all on docs.kb_spaces, docs.kb_comments, docs.kb_watches, docs.kb_inbox, docs.kb_templates, docs.kb_labels, docs.kb_views
  from public, anon, authenticated;

-- ---------- internal helpers (not callable by users) ----------

-- The page, if the caller is a member who may read it; raises otherwise
create or replace function docs.kb_readable(p_tenant uuid, p_page uuid)
returns docs.kb_pages language plpgsql stable security definer set search_path to '' as $$
declare v_page docs.kb_pages;
begin
  perform docs.require_member(p_tenant);
  select * into v_page from docs.kb_pages where id = p_page and tenant_id = p_tenant and deleted_at is null;
  if not found or not docs.roles_allow(p_tenant, v_page.roles) then
    raise exception 'That page was not found';
  end if;
  return v_page;
end;
$$;

-- Can this member (not the caller) read a page with these roles?
create or replace function docs.kb_member_can_read(p_tenant uuid, p_user uuid, p_roles text[])
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce((select m.role in ('owner', 'admin') or cardinality(coalesce(p_roles, '{}')) = 0 or m.role = any (p_roles)
    from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = p_user), false);
$$;

-- Notify a set of people about a page, skipping the actor and anyone who can no longer read it
create or replace function docs.kb_notify(p_page docs.kb_pages, p_users uuid[], p_kind text, p_comment uuid, p_snippet text)
returns void language sql security definer set search_path to '' as $$
  insert into docs.kb_inbox (tenant_id, user_id, page_id, comment_id, kind, actor_id, snippet)
  select p_page.tenant_id, u, p_page.id, p_comment, p_kind, auth.uid(), left(coalesce(p_snippet, ''), 300)
  from (select distinct unnest(p_users) as u) x
  where u is not null and u is distinct from auth.uid()
    and docs.kb_member_can_read(p_page.tenant_id, u, p_page.roles);
$$;

create or replace function docs.kb_clean_label(p text)
returns text language sql immutable set search_path to '' as $$
  select left(trim(both '-' from regexp_replace(lower(btrim(coalesce(p, ''))), '[^a-z0-9]+', '-', 'g')), 40);
$$;

-- ---------- page saved: creator watches it; watchers hear about edits ----------

create or replace function docs.kb_pages_after_save()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if tg_op = 'INSERT' then
    if new.created_by is not null then
      insert into docs.kb_watches (tenant_id, page_id, user_id) values (new.tenant_id, new.id, new.created_by) on conflict do nothing;
    end if;
    return new;
  end if;
  if new.version is distinct from old.version and new.deleted_at is null then
    perform docs.kb_notify(new, array(select w.user_id from docs.kb_watches w where w.page_id = new.id),
      'edit', null, 'Updated to version ' || new.version);
    if auth.uid() is not null then
      insert into docs.kb_watches (tenant_id, page_id, user_id) values (new.tenant_id, new.id, auth.uid()) on conflict do nothing;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists kb_pages_after_save on docs.kb_pages;
create trigger kb_pages_after_save after insert or update of version on docs.kb_pages
  for each row execute function docs.kb_pages_after_save();

-- ---------- spaces ----------

create or replace function docs.kb_spaces_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return (select coalesce(json_agg(json_build_object('id', s.id, 'name', s.name, 'icon', s.icon, 'description', s.description,
      'pages', (select count(*) from docs.kb_pages p where p.space_id = s.id and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)))
    order by s.position, lower(s.name)), '[]'::json)
    from docs.kb_spaces s where s.tenant_id = p_tenant);
end;
$$;

create or replace function docs.kb_space_save(p_tenant uuid, p_space uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_name text := btrim(coalesce(p_data->>'name', ''));
  v_id uuid;
begin
  perform docs.require_editor(p_tenant);
  if length(v_name) not between 1 and 80 then raise exception 'Give the space a name of up to 80 characters'; end if;
  if p_space is null then
    if (select count(*) from docs.kb_spaces where tenant_id = p_tenant) >= 200 then raise exception 'You can have up to 200 spaces'; end if;
    insert into docs.kb_spaces (tenant_id, name, icon, description, position, created_by)
    values (p_tenant, v_name, left(coalesce(p_data->>'icon', ''), 16), left(coalesce(p_data->>'description', ''), 500),
      (select coalesce(max(position), 0) + 1 from docs.kb_spaces where tenant_id = p_tenant), auth.uid())
    returning id into v_id;
  else
    update docs.kb_spaces set name = v_name, icon = left(coalesce(p_data->>'icon', icon), 16),
      description = left(coalesce(p_data->>'description', description), 500)
    where id = p_space and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'That space was not found'; end if;
  end if;
  return json_build_object('id', v_id);
end;
$$;

-- Pages in a removed space go back to "All pages"; nothing is deleted
create or replace function docs.kb_space_delete(p_tenant uuid, p_space uuid)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform docs.require_editor(p_tenant);
  delete from docs.kb_spaces where id = p_space and tenant_id = p_tenant;
  if not found then raise exception 'That space was not found'; end if;
  return json_build_object('success', true);
end;
$$;

-- Moves a page and every page inside it into a space (null = no space)
create or replace function docs.kb_set_space(p_tenant uuid, p_page uuid, p_space uuid)
returns json language plpgsql security definer set search_path to '' as $$
declare v_count integer;
begin
  perform docs.require_editor(p_tenant);
  perform docs.kb_readable(p_tenant, p_page);
  if p_space is not null and not exists (select 1 from docs.kb_spaces where id = p_space and tenant_id = p_tenant) then
    raise exception 'That space was not found';
  end if;
  with recursive tree as (
    select id, 0 as depth from docs.kb_pages where id = p_page and tenant_id = p_tenant
    union all
    select p.id, t.depth + 1 from docs.kb_pages p join tree t on p.parent_id = t.id where p.tenant_id = p_tenant and t.depth < 10
  )
  update docs.kb_pages set space_id = p_space where id in (select id from tree);
  get diagnostics v_count = row_count;
  return json_build_object('moved', v_count);
end;
$$;

-- ---------- opening a page: count the view, return what the side panel needs ----------

create or replace function docs.kb_open(p_tenant uuid, p_page uuid)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_page docs.kb_pages := docs.kb_readable(p_tenant, p_page);
  v_role text := docs.role_in(p_tenant);
begin
  insert into docs.kb_views (tenant_id, page_id, user_id) values (p_tenant, p_page, auth.uid())
  on conflict (page_id, user_id) do update set view_count = docs.kb_views.view_count + 1, last_viewed_at = now();
  update docs.kb_inbox set read_at = now() where user_id = auth.uid() and page_id = p_page and read_at is null and kind = 'edit';
  return json_build_object(
    'space_id', v_page.space_id,
    'labels', (select coalesce(json_agg(l.label order by l.label), '[]'::json) from docs.kb_labels l where l.page_id = p_page),
    'watching', exists (select 1 from docs.kb_watches w where w.page_id = p_page and w.user_id = auth.uid()),
    'watchers', (select count(*) from docs.kb_watches w where w.page_id = p_page),
    'views', (select coalesce(sum(view_count), 0) from docs.kb_views v where v.page_id = p_page),
    'viewers', (select count(*) from docs.kb_views v where v.page_id = p_page),
    'open_comments', (select count(*) from docs.kb_comments c where c.page_id = p_page and c.parent_id is null and c.deleted_at is null and c.resolved_at is null),
    'can_edit', v_role in ('owner', 'admin', 'accountant')
  );
end;
$$;

create or replace function docs.kb_recent(p_tenant uuid, p_limit integer default 12)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return (select coalesce(json_agg(json_build_object('id', p.id, 'title', p.title, 'icon', p.icon, 'viewed_at', v.last_viewed_at)
    order by v.last_viewed_at desc), '[]'::json)
    from (select v.page_id, v.last_viewed_at from docs.kb_views v
      join docs.kb_pages p on p.id = v.page_id and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
      where v.tenant_id = p_tenant and v.user_id = auth.uid()
      order by v.last_viewed_at desc limit least(greatest(coalesce(p_limit, 12), 1), 50)) v
    join docs.kb_pages p on p.id = v.page_id);
end;
$$;

-- ---------- watching ----------

create or replace function docs.kb_watch(p_tenant uuid, p_page uuid, p_on boolean)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform docs.kb_readable(p_tenant, p_page);
  if p_on then
    insert into docs.kb_watches (tenant_id, page_id, user_id) values (p_tenant, p_page, auth.uid()) on conflict do nothing;
  else
    delete from docs.kb_watches where page_id = p_page and user_id = auth.uid();
  end if;
  return json_build_object('watching', p_on);
end;
$$;

-- ---------- labels ----------

create or replace function docs.kb_label_set(p_tenant uuid, p_page uuid, p_labels text[])
returns json language plpgsql security definer set search_path to '' as $$
declare v_labels text[];
begin
  perform docs.require_editor(p_tenant);
  perform docs.kb_readable(p_tenant, p_page);
  select coalesce(array_agg(distinct l), '{}') into v_labels
  from (select docs.kb_clean_label(x) l from unnest(coalesce(p_labels, '{}')) x) y where l <> '';
  if cardinality(v_labels) > 20 then raise exception 'A page can have up to 20 labels'; end if;
  delete from docs.kb_labels where page_id = p_page and not (label = any (v_labels));
  insert into docs.kb_labels (tenant_id, page_id, label) select p_tenant, p_page, l from unnest(v_labels) l on conflict do nothing;
  return json_build_object('labels', to_json(v_labels));
end;
$$;

-- Every label in use (on pages the caller can read), with the pages that carry it
create or replace function docs.kb_labels_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return (select coalesce(json_agg(json_build_object('label', label, 'pages', pages) order by label), '[]'::json) from (
    select l.label, json_agg(l.page_id) as pages
    from docs.kb_labels l join docs.kb_pages p on p.id = l.page_id and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
    where l.tenant_id = p_tenant group by l.label) x);
end;
$$;

-- ---------- comments ----------

create or replace function docs.kb_comments_list(p_tenant uuid, p_page uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  perform docs.kb_readable(p_tenant, p_page);
  v_role := docs.role_in(p_tenant);
  return (select coalesce(json_agg(json_build_object(
      'id', c.id, 'parent_id', c.parent_id, 'quote', c.quote,
      'body', case when c.deleted_at is null then c.body else '' end,
      'deleted', c.deleted_at is not null,
      'resolved', c.resolved_at is not null, 'resolved_at', c.resolved_at, 'resolved_by', docs.sop_person(c.resolved_by),
      'author_id', c.created_by, 'author', docs.sop_person(c.created_by),
      'created_at', c.created_at, 'edited_at', c.edited_at,
      'mine', c.created_by = auth.uid(),
      'can_manage', c.created_by = auth.uid() or v_role in ('owner', 'admin', 'accountant'))
    order by c.created_at), '[]'::json)
    from docs.kb_comments c where c.page_id = p_page and c.tenant_id = p_tenant);
end;
$$;

create or replace function docs.kb_comment_add(p_tenant uuid, p_page uuid, p_body text, p_parent uuid default null,
  p_quote text default null, p_mentions uuid[] default '{}')
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_page docs.kb_pages := docs.kb_readable(p_tenant, p_page);
  v_body text := btrim(coalesce(p_body, ''));
  v_parent docs.kb_comments;
  v_mentions uuid[];
  v_id uuid;
  v_snip text;
begin
  if length(v_body) not between 1 and 4000 then raise exception 'Write a comment of up to 4,000 characters'; end if;
  if p_parent is not null then
    select * into v_parent from docs.kb_comments where id = p_parent and page_id = p_page and deleted_at is null;
    if not found then raise exception 'That comment was not found'; end if;
    if v_parent.parent_id is not null then p_parent := v_parent.parent_id; end if; -- replies stay one level deep
  end if;
  -- Only mention people in this company who can read the page
  select coalesce(array_agg(distinct m), '{}') into v_mentions
  from unnest(coalesce(p_mentions, '{}')) m where docs.kb_member_can_read(p_tenant, m, v_page.roles);
  if cardinality(v_mentions) > 20 then raise exception 'Mention up to 20 people in one comment'; end if;

  insert into docs.kb_comments (tenant_id, page_id, parent_id, quote, body, mentions, created_by)
  values (p_tenant, p_page, p_parent, nullif(left(btrim(coalesce(p_quote, '')), 500), ''), v_body, v_mentions, auth.uid())
  returning id into v_id;
  insert into docs.kb_watches (tenant_id, page_id, user_id) values (p_tenant, p_page, auth.uid()) on conflict do nothing;

  v_snip := left(v_body, 200);
  perform docs.kb_notify(v_page, v_mentions, 'mention', v_id, v_snip);
  if p_parent is not null then
    perform docs.kb_notify(v_page,
      array(select created_by from docs.kb_comments where (id = p_parent or parent_id = p_parent) and created_by <> all (v_mentions)),
      'reply', v_id, v_snip);
  end if;
  perform docs.kb_notify(v_page,
    array(select w.user_id from docs.kb_watches w where w.page_id = p_page and w.user_id <> all (v_mentions)
      and (p_parent is null or not exists (select 1 from docs.kb_comments c where (c.id = p_parent or c.parent_id = p_parent) and c.created_by = w.user_id))),
    'comment', v_id, v_snip);
  return json_build_object('id', v_id);
end;
$$;

create or replace function docs.kb_comment_edit(p_tenant uuid, p_comment uuid, p_body text)
returns json language plpgsql security definer set search_path to '' as $$
declare v_c docs.kb_comments; v_body text := btrim(coalesce(p_body, ''));
begin
  select * into v_c from docs.kb_comments where id = p_comment and tenant_id = p_tenant and deleted_at is null;
  if not found then raise exception 'That comment was not found'; end if;
  perform docs.kb_readable(p_tenant, v_c.page_id);
  if v_c.created_by is distinct from auth.uid() then raise exception 'Only the person who wrote a comment can change it'; end if;
  if length(v_body) not between 1 and 4000 then raise exception 'Write a comment of up to 4,000 characters'; end if;
  update docs.kb_comments set body = v_body, edited_at = now() where id = p_comment;
  return json_build_object('success', true);
end;
$$;

-- The writer or an editor can resolve, reopen or remove a comment
create or replace function docs.kb_comment_manage(p_tenant uuid, p_comment uuid, p_action text)
returns json language plpgsql security definer set search_path to '' as $$
declare v_c docs.kb_comments; v_role text;
begin
  select * into v_c from docs.kb_comments where id = p_comment and tenant_id = p_tenant and deleted_at is null;
  if not found then raise exception 'That comment was not found'; end if;
  perform docs.kb_readable(p_tenant, v_c.page_id);
  v_role := docs.role_in(p_tenant);
  if p_action in ('resolve', 'reopen') then
    -- anyone who can read the page may resolve a thread, as in most wikis
    if v_c.parent_id is not null then raise exception 'Resolve the first comment in the thread'; end if;
    update docs.kb_comments set resolved_at = case when p_action = 'resolve' then now() end,
      resolved_by = case when p_action = 'resolve' then auth.uid() end where id = p_comment;
  elsif p_action = 'delete' then
    if v_c.created_by is distinct from auth.uid() and v_role not in ('owner', 'admin', 'accountant') then
      raise exception 'Only the writer or an editor can remove a comment';
    end if;
    update docs.kb_comments set deleted_at = now() where id = p_comment;
  else
    raise exception 'Unknown action';
  end if;
  return json_build_object('success', true);
end;
$$;

-- ---------- updates for you ----------

create or replace function docs.kb_inbox_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return json_build_object(
    'unread', (select count(*) from docs.kb_inbox i join docs.kb_pages p on p.id = i.page_id and p.deleted_at is null
      where i.tenant_id = p_tenant and i.user_id = auth.uid() and i.read_at is null and docs.roles_allow(p_tenant, p.roles)),
    'items', (select coalesce(json_agg(x order by x.created_at desc), '[]'::json) from (
      select i.id, i.kind, i.page_id, p.title as page_title, p.icon as page_icon, i.comment_id, i.snippet,
        docs.sop_person(i.actor_id) as actor, i.created_at, i.read_at is not null as read
      from docs.kb_inbox i join docs.kb_pages p on p.id = i.page_id and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
      where i.tenant_id = p_tenant and i.user_id = auth.uid()
      order by i.created_at desc limit 100) x));
end;
$$;

-- p_item null = mark everything read
create or replace function docs.kb_inbox_read(p_tenant uuid, p_item uuid default null)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  update docs.kb_inbox set read_at = now()
  where tenant_id = p_tenant and user_id = auth.uid() and read_at is null and (p_item is null or id = p_item);
  return json_build_object('success', true);
end;
$$;

-- ---------- templates ----------

create or replace function docs.kb_templates_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return (select coalesce(json_agg(json_build_object('id', t.id, 'name', t.name, 'icon', t.icon, 'description', t.description,
      'body_html', t.body_html, 'built_in', t.tenant_id is null) order by t.tenant_id is null, lower(t.name)), '[]'::json)
    from docs.kb_templates t where t.tenant_id = p_tenant or t.tenant_id is null);
end;
$$;

create or replace function docs.kb_template_save(p_tenant uuid, p_template uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare v_name text := btrim(coalesce(p_data->>'name', '')); v_id uuid;
begin
  perform docs.require_editor(p_tenant);
  if length(v_name) not between 1 and 80 then raise exception 'Give the template a name of up to 80 characters'; end if;
  if length(coalesce(p_data->>'body_html', '')) > 100000 then raise exception 'This template is too long'; end if;
  if p_template is null then
    if (select count(*) from docs.kb_templates where tenant_id = p_tenant) >= 200 then raise exception 'You can have up to 200 templates'; end if;
    insert into docs.kb_templates (tenant_id, name, icon, description, body_html, created_by)
    values (p_tenant, v_name, left(coalesce(p_data->>'icon', ''), 16), left(coalesce(p_data->>'description', ''), 300),
      coalesce(p_data->>'body_html', ''), auth.uid()) returning id into v_id;
  else
    update docs.kb_templates set name = v_name, icon = left(coalesce(p_data->>'icon', icon), 16),
      description = left(coalesce(p_data->>'description', description), 300), body_html = coalesce(p_data->>'body_html', body_html)
    where id = p_template and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Built-in templates can''t be changed. Save a copy instead.'; end if;
  end if;
  return json_build_object('id', v_id);
end;
$$;

create or replace function docs.kb_template_delete(p_tenant uuid, p_template uuid)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform docs.require_editor(p_tenant);
  delete from docs.kb_templates where id = p_template and tenant_id = p_tenant;
  if not found then raise exception 'That template was not found, or it is built in'; end if;
  return json_build_object('success', true);
end;
$$;

-- ---------- built-in templates ----------

insert into docs.kb_templates (tenant_id, name, icon, description, body_html) values
(null, 'Meeting notes', '📝', 'Who came, what was decided, who does what next.',
 '<h2>Meeting details</h2><p><b>Date:</b> </p><p><b>Attendees:</b> </p><h2>Agenda</h2><ol><li></li></ol><h2>Notes</h2><p></p><h2>Decisions</h2><ul><li></li></ul><h2>Action items</h2><table><thead><tr><th>What</th><th>Who</th><th>By when</th></tr></thead><tbody><tr><td></td><td></td><td></td></tr></tbody></table>'),
(null, 'How-to guide', '🧭', 'Step-by-step instructions for one task.',
 '<p>Use this guide when you need to …</p><h2>Before you start</h2><ul><li></li></ul><h2>Steps</h2><ol><li></li><li></li><li></li></ol><h2>If something goes wrong</h2><p></p><h2>Related pages</h2><ul><li></li></ul>'),
(null, 'Decision log', '⚖️', 'Record a decision, the options and why.',
 '<table><tbody><tr><th>Status</th><td>Proposed / Decided / Reversed</td></tr><tr><th>Owner</th><td></td></tr><tr><th>Decided on</th><td></td></tr></tbody></table><h2>Background</h2><p></p><h2>Options considered</h2><table><thead><tr><th>Option</th><th>Pros</th><th>Cons</th></tr></thead><tbody><tr><td></td><td></td><td></td></tr></tbody></table><h2>Decision</h2><p></p><h2>Why</h2><p></p>'),
(null, 'Project plan', '🗺️', 'Goal, scope, milestones and risks.',
 '<h2>Goal</h2><p></p><h2>In scope</h2><ul><li></li></ul><h2>Out of scope</h2><ul><li></li></ul><h2>Milestones</h2><table><thead><tr><th>Milestone</th><th>Owner</th><th>Date</th><th>Status</th></tr></thead><tbody><tr><td></td><td></td><td></td><td></td></tr></tbody></table><h2>Risks</h2><ul><li></li></ul>'),
(null, 'Retrospective', '🔁', 'What went well, what didn''t, what we will change.',
 '<p><b>Period:</b> </p><h2>What went well</h2><ul><li></li></ul><h2>What didn''t go well</h2><ul><li></li></ul><h2>What we will change</h2><table><thead><tr><th>Change</th><th>Owner</th></tr></thead><tbody><tr><td></td><td></td></tr></tbody></table>'),
(null, 'Incident report', '🚨', 'What happened, the impact and how to stop it again.',
 '<table><tbody><tr><th>When</th><td></td></tr><tr><th>Severity</th><td></td></tr><tr><th>Reported by</th><td></td></tr></tbody></table><h2>What happened</h2><p></p><h2>Impact</h2><p></p><h2>Timeline</h2><ul><li></li></ul><h2>Root cause</h2><p></p><h2>Follow-up actions</h2><ul><li>☐ </li></ul>'),
(null, 'Onboarding checklist', '👋', 'Everything a new starter needs in week one.',
 '<p><b>New starter:</b> </p><p><b>Start date:</b> </p><h2>Before day one</h2><ul><li>☐ Laptop and logins ready</li><li>☐ Welcome email sent</li></ul><h2>Day one</h2><ul><li>☐ Meet the team</li><li>☐ Read the company handbook</li></ul><h2>First week</h2><ul><li>☐ </li></ul>')
on conflict (name) where tenant_id is null do nothing;

-- ---------- access ----------

revoke all on function docs.kb_readable(uuid, uuid), docs.kb_member_can_read(uuid, uuid, text[]),
  docs.kb_notify(docs.kb_pages, uuid[], text, uuid, text), docs.kb_clean_label(text), docs.kb_pages_after_save()
  from public, anon, authenticated;

revoke all on function docs.kb_spaces_list(uuid), docs.kb_space_save(uuid, uuid, jsonb), docs.kb_space_delete(uuid, uuid),
  docs.kb_set_space(uuid, uuid, uuid), docs.kb_open(uuid, uuid), docs.kb_recent(uuid, integer), docs.kb_watch(uuid, uuid, boolean),
  docs.kb_label_set(uuid, uuid, text[]), docs.kb_labels_list(uuid), docs.kb_comments_list(uuid, uuid),
  docs.kb_comment_add(uuid, uuid, text, uuid, text, uuid[]), docs.kb_comment_edit(uuid, uuid, text), docs.kb_comment_manage(uuid, uuid, text),
  docs.kb_inbox_list(uuid), docs.kb_inbox_read(uuid, uuid), docs.kb_templates_list(uuid), docs.kb_template_save(uuid, uuid, jsonb),
  docs.kb_template_delete(uuid, uuid)
  from public, anon;

grant execute on function docs.kb_spaces_list(uuid), docs.kb_space_save(uuid, uuid, jsonb), docs.kb_space_delete(uuid, uuid),
  docs.kb_set_space(uuid, uuid, uuid), docs.kb_open(uuid, uuid), docs.kb_recent(uuid, integer), docs.kb_watch(uuid, uuid, boolean),
  docs.kb_label_set(uuid, uuid, text[]), docs.kb_labels_list(uuid), docs.kb_comments_list(uuid, uuid),
  docs.kb_comment_add(uuid, uuid, text, uuid, text, uuid[]), docs.kb_comment_edit(uuid, uuid, text), docs.kb_comment_manage(uuid, uuid, text),
  docs.kb_inbox_list(uuid), docs.kb_inbox_read(uuid, uuid), docs.kb_templates_list(uuid), docs.kb_template_save(uuid, uuid, jsonb),
  docs.kb_template_delete(uuid, uuid)
  to authenticated;
