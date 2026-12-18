-- 8481: Knowledge base blog posts per space, page + space templates, and automation rules.
--   * Blog posts: dated announcements in a space. Stored as docs.kb_pages rows with kind 'blog', so comments,
--     watching and the inbox work as they do for pages. Publish now or at a set time (cron every 10 minutes).
--     People who watch the space get an inbox item (and an email, following their 8471 email setting).
--     Likes are a small table. Blog posts are hidden from the page tree by a restrictive read policy;
--     the blog screens read them through the functions below.
--   * Templates: page templates get a category and fill {{date}}, {{space}} and {{author}} when used.
--     Space templates create a new space with a starter page tree (five built in; companies can save their own
--     from an existing space).
--   * Automation rules: "When <trigger> [if <condition>] then <action>", per space or for the whole knowledge base.
--     Rules only, no AI. Run from database triggers and a daily cron job, with a run log.
--     Loop guard: a rule never runs again inside its own chain, and chains stop at depth 3.
-- Additive: new columns (kind, blog fields, template category, task overdue flag), new tables, new functions,
-- triggers and two cron jobs. kb_templates_list, kb_template_save and kb_email_line are replaced with supersets.
-- The inbox kind check is widened with 'blog' and 'rule'. kb_pages gets a kind check (page, whiteboard, database, blog).
-- Undo: supabase/rollback/8481_kb_blog_templates_automation_down.sql

-- ---------- columns ----------

alter table docs.kb_pages
  add column if not exists kind text not null default 'page',
  add column if not exists blog_publish_at timestamptz,
  add column if not exists blog_published_at timestamptz,
  add column if not exists blog_cover text;
-- Widened safely: other knowledge base builds add 'whiteboard' and 'database'; keep all four
alter table docs.kb_pages drop constraint if exists kb_pages_kind_check;
alter table docs.kb_pages add constraint kb_pages_kind_check check (kind in ('page', 'whiteboard', 'database', 'blog'));
alter table docs.kb_pages drop constraint if exists kb_pages_blog_cover_check;
alter table docs.kb_pages add constraint kb_pages_blog_cover_check
  check (blog_cover is null or (length(blog_cover) <= 1000 and blog_cover ~* '^(https://|/)'));
create index if not exists kb_pages_blog_idx on docs.kb_pages (tenant_id, space_id, blog_publish_at desc) where kind = 'blog';
create index if not exists kb_pages_blog_due_idx on docs.kb_pages (blog_publish_at) where kind = 'blog' and blog_published_at is null;

alter table docs.kb_templates add column if not exists category text not null default 'General';
alter table docs.kb_templates drop constraint if exists kb_templates_category_check;
alter table docs.kb_templates add constraint kb_templates_category_check check (length(btrim(category)) between 1 and 40);

alter table docs.kb_tasks add column if not exists overdue_fired_at timestamptz;

alter table docs.kb_inbox drop constraint if exists kb_inbox_kind_check;
alter table docs.kb_inbox add constraint kb_inbox_kind_check
  check (kind in ('edit', 'comment', 'reply', 'mention', 'task', 'task_done', 'review', 'blog', 'rule'));

-- ---------- tables ----------

create table if not exists docs.kb_space_watches (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  space_id uuid not null references docs.kb_spaces(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (space_id, user_id)
);
create index if not exists kb_space_watches_tenant_idx on docs.kb_space_watches (tenant_id);
create index if not exists kb_space_watches_user_idx on docs.kb_space_watches (user_id);

create table if not exists docs.kb_post_likes (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (page_id, user_id)
);
create index if not exists kb_post_likes_tenant_idx on docs.kb_post_likes (tenant_id);
create index if not exists kb_post_likes_user_idx on docs.kb_post_likes (user_id);

-- pages: [{ "title", "icon", "body_html", "children": [...] }], up to 4 levels and 60 pages
create table if not exists docs.kb_space_templates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid references public.tenants(id) on delete cascade, -- null = built in
  name text not null check (length(btrim(name)) between 1 and 80),
  icon text not null default '' check (length(icon) <= 16),
  description text not null default '' check (length(description) <= 300),
  category text not null default 'General' check (length(btrim(category)) between 1 and 40),
  pages jsonb not null default '[]'::jsonb check (jsonb_typeof(pages) = 'array' and length(pages::text) <= 400000),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists kb_space_templates_tenant_idx on docs.kb_space_templates (tenant_id);
create index if not exists kb_space_templates_created_by_idx on docs.kb_space_templates (created_by);
create unique index if not exists kb_space_templates_builtin_name on docs.kb_space_templates (name) where tenant_id is null;

create table if not exists docs.kb_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  space_id uuid references docs.kb_spaces(id) on delete cascade, -- null = whole knowledge base
  name text not null check (length(btrim(name)) between 1 and 120),
  trigger_kind text not null check (trigger_kind in ('page_created', 'page_updated', 'page_verified', 'review_overdue',
    'comment_added', 'label_added', 'blog_published', 'task_overdue')),
  conditions jsonb not null default '{}'::jsonb check (jsonb_typeof(conditions) = 'object'),
  action text not null check (action in ('notify', 'add_label', 'set_review', 'assign_task', 'move', 'archive', 'post_chat')),
  args jsonb not null default '{}'::jsonb check (jsonb_typeof(args) = 'object' and length(args::text) <= 4000),
  enabled boolean not null default true,
  run_count integer not null default 0,
  last_run_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists kb_rules_tenant_idx on docs.kb_rules (tenant_id, trigger_kind) where enabled;
create index if not exists kb_rules_space_idx on docs.kb_rules (space_id);
create index if not exists kb_rules_created_by_idx on docs.kb_rules (created_by);

create table if not exists docs.kb_rule_runs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  rule_id uuid not null references docs.kb_rules(id) on delete cascade,
  page_id uuid references docs.kb_pages(id) on delete set null,
  trigger_kind text not null,
  status text not null check (status in ('done', 'skipped', 'failed')),
  detail text not null default '' check (length(detail) <= 500),
  created_at timestamptz not null default now()
);
create index if not exists kb_rule_runs_tenant_idx on docs.kb_rule_runs (tenant_id, created_at desc);
create index if not exists kb_rule_runs_rule_idx on docs.kb_rule_runs (rule_id, created_at desc);
create index if not exists kb_rule_runs_page_idx on docs.kb_rule_runs (page_id);

alter table docs.kb_space_watches enable row level security;
alter table docs.kb_post_likes enable row level security;
alter table docs.kb_space_templates enable row level security;
alter table docs.kb_rules enable row level security;
alter table docs.kb_rule_runs enable row level security;
revoke all on docs.kb_space_watches, docs.kb_post_likes, docs.kb_space_templates, docs.kb_rules, docs.kb_rule_runs
  from public, anon, authenticated;

-- Blog posts stay out of the page tree and direct reads; the blog functions below serve them
drop policy if exists kb_pages_hide_blog on docs.kb_pages;
create policy kb_pages_hide_blog on docs.kb_pages as restrictive for select to authenticated using (kind <> 'blog');

-- ---------- helpers (internal) ----------

create or replace function docs.kb_html_esc(p text)
returns text language sql immutable set search_path to '' as $$
  select replace(replace(replace(replace(coalesce(p, ''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;');
$$;

create or replace function docs.kb_plain(p_html text)
returns text language sql immutable set search_path to '' as $$
  select btrim(regexp_replace(regexp_replace(coalesce(p_html, ''), '<[^>]*>', ' ', 'g'), '\s+', ' ', 'g'));
$$;

-- Fill {{date}}, {{space}} and {{author}} in template text
create or replace function docs.kb_fill_vars(p_html text, p_space uuid, p_user uuid)
returns text language sql stable security definer set search_path to '' as $$
  select replace(replace(replace(coalesce(p_html, ''),
    '{{date}}', to_char(current_date, 'FMDD Mon YYYY')),
    '{{space}}', docs.kb_html_esc(coalesce((select s.name from docs.kb_spaces s where s.id = p_space), 'this space'))),
    '{{author}}', docs.kb_html_esc(coalesce(docs.sop_person(p_user), 'the author')));
$$;

-- Can this member edit in this space (space edit roles; nothing set = every editor)
create or replace function docs.kb_space_editable(p_tenant uuid, p_space uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select p_space is null or coalesce((select cardinality(s.edit_roles) = 0 or docs.role_in(p_tenant) in ('owner', 'admin')
      or docs.role_in(p_tenant) = any (s.edit_roles)
    from docs.kb_spaces s where s.id = p_space and s.tenant_id = p_tenant), false);
$$;

-- ---------- email: blog and rule items ----------

create or replace function docs.kb_email_line(i docs.kb_inbox)
returns text language sql stable security definer set search_path to '' as $$
  select case
    when i.kind = 'review' then 'A page you own is due for a review: "'
      || coalesce((select p.title from docs.kb_pages p where p.id = i.page_id), 'a page') || '"'
    when i.kind = 'blog' then coalesce(docs.sop_person(i.actor_id), 'Someone') || ' posted "'
      || coalesce((select p.title from docs.kb_pages p where p.id = i.page_id), 'a post') || '"'
    when i.kind = 'rule' then 'Automation rule on "'
      || coalesce((select p.title from docs.kb_pages p where p.id = i.page_id), 'a page') || '"'
    else coalesce(docs.sop_person(i.actor_id), 'Someone') || ' '
    || case i.kind when 'edit' then 'changed' when 'comment' then 'commented on' when 'reply' then 'replied on'
         when 'mention' then 'mentioned you on' when 'task' then 'gave you a task on' else 'finished a task on' end
    || ' "' || coalesce((select p.title from docs.kb_pages p where p.id = i.page_id), 'a page') || '"' end;
$$;

-- New blog posts and rule notices go out at once to people on the default email setting (daily people get the digest)
create or replace function docs.kb_inbox_email_more()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_snip text;
begin
  if new.kind not in ('blog', 'rule') then return null; end if;
  if docs.kb_email_mode(new.tenant_id, new.user_id) <> 'mentions' then return null; end if;
  v_snip := nullif(btrim(new.snippet), '');
  if docs.kb_email_send(new.tenant_id, new.user_id, docs.kb_email_line(new),
       array_remove(array[docs.kb_email_line(new) || '.', case when v_snip is null then null else '"' || v_snip || '"' end], null),
       new.page_id) then
    update docs.kb_inbox set emailed_at = now() where id = new.id;
  end if;
  return null;
end;
$$;

drop trigger if exists kb_inbox_email_more on docs.kb_inbox;
create trigger kb_inbox_email_more after insert on docs.kb_inbox
  for each row execute function docs.kb_inbox_email_more();

-- ======================================================================
-- Automation rules engine
-- ======================================================================

create or replace function docs.kb_rule_matches(r docs.kb_rules, p docs.kb_pages, p_extra jsonb)
returns boolean language plpgsql stable security definer set search_path to '' as $$
declare c jsonb := coalesce(r.conditions, '{}'::jsonb);
begin
  if r.space_id is not null and p.space_id is distinct from r.space_id then return false; end if;
  if nullif(c->>'space_id', '') is not null and p.space_id is distinct from (c->>'space_id')::uuid then return false; end if;
  if nullif(c->>'label', '') is not null then
    if r.trigger_kind = 'label_added' then
      if coalesce(p_extra->>'label', '') <> c->>'label' then return false; end if;
    elsif not exists (select 1 from docs.kb_labels l where l.page_id = p.id and l.label = c->>'label') then
      return false;
    end if;
  end if;
  if nullif(c->>'owner_id', '') is not null and p.owner_id is distinct from (c->>'owner_id')::uuid then return false; end if;
  if nullif(c->>'author_id', '') is not null and p.created_by is distinct from (c->>'author_id')::uuid then return false; end if;
  if nullif(c->>'under_page', '') is not null then
    if not exists (
      with recursive up as (
        select p.parent_id as id, 1 as depth
        union all
        select x.parent_id, up.depth + 1 from docs.kb_pages x join up on x.id = up.id where up.depth < 20 and x.parent_id is not null
      ) select 1 from up where up.id = (c->>'under_page')::uuid) then
      return false;
    end if;
  end if;
  return true;
end;
$$;

-- People a rule should tell: owner / author / watchers keywords, named people and roles. Only those who can read the page.
create or replace function docs.kb_rule_people(r docs.kb_rules, p docs.kb_pages, p_who jsonb, p_users jsonb, p_roles jsonb)
returns uuid[] language sql stable security definer set search_path to '' as $$
  select coalesce(array_agg(distinct u), '{}') from (
    select p.owner_id as u where coalesce(p_who, '[]'::jsonb) ? 'owner'
    union all select coalesce(p.owner_id, p.created_by) where coalesce(p_who, '[]'::jsonb) ? 'owner' and p.owner_id is null
    union all select p.created_by where coalesce(p_who, '[]'::jsonb) ? 'author'
    union all select w.user_id from docs.kb_watches w where w.page_id = p.id and coalesce(p_who, '[]'::jsonb) ? 'watchers'
    union all select (x)::uuid from jsonb_array_elements_text(coalesce(p_users, '[]'::jsonb)) x
    union all select m.user_id from public.tenant_members m
      where m.tenant_id = p.tenant_id and m.role in (select jsonb_array_elements_text(coalesce(p_roles, '[]'::jsonb)))
  ) y
  where u is not null and exists (select 1 from public.tenant_members m where m.tenant_id = p.tenant_id and m.user_id = u)
    and docs.kb_member_can_read(p.tenant_id, u, p.roles);
$$;

-- Do the rule's action. Returns a short note for the run log. Raises on failure (the caller logs it).
create or replace function docs.kb_rule_act(r docs.kb_rules, p docs.kb_pages, p_extra jsonb)
returns text language plpgsql security definer set search_path to '' as $$
declare
  a jsonb := coalesce(r.args, '{}'::jsonb);
  v_users uuid[];
  v_msg text := left(coalesce(nullif(btrim(a->>'message'), ''), r.name), 300);
  v_label text;
  v_who uuid;
  v_task uuid;
  v_parent uuid;
  v_space uuid;
  v_n integer;
begin
  if r.action = 'notify' then
    v_users := docs.kb_rule_people(r, p, a->'who', a->'users', a->'roles');
    insert into docs.kb_inbox (tenant_id, user_id, page_id, kind, actor_id, snippet)
    select p.tenant_id, u, p.id, 'rule', auth.uid(), v_msg from unnest(v_users) u;
    get diagnostics v_n = row_count;
    return 'Told ' || v_n || case when v_n = 1 then ' person' else ' people' end;

  elsif r.action = 'add_label' then
    v_label := docs.kb_clean_label(a->>'label');
    if coalesce(v_label, '') = '' then raise exception 'The rule has no label'; end if;
    insert into docs.kb_labels (tenant_id, page_id, label) values (p.tenant_id, p.id, v_label) on conflict do nothing;
    return 'Added label ' || v_label;

  elsif r.action = 'set_review' then
    if coalesce(a->>'status', '') not in ('needs_review', 'none') then raise exception 'Unknown review status'; end if;
    update docs.kb_pages set review_status = a->>'status',
      review_due = case when a->>'status' = 'none' then null else review_due end
    where id = p.id;
    return case when a->>'status' = 'none' then 'Cleared the review status' else 'Marked as needs review' end;

  elsif r.action = 'assign_task' then
    v_who := case a->>'assignee' when 'owner' then coalesce(p.owner_id, p.created_by) when 'author' then p.created_by
      else nullif(a->>'assignee', '')::uuid end;
    if v_who is null or not exists (select 1 from public.tenant_members m where m.tenant_id = p.tenant_id and m.user_id = v_who) then
      raise exception 'Nobody to give the task to';
    end if;
    insert into docs.kb_tasks (tenant_id, page_id, title, assignee, due_date, created_by)
    values (p.tenant_id, p.id, left(coalesce(nullif(btrim(a->>'title'), ''), r.name), 300), v_who,
      case when coalesce(a->>'due_days', '') ~ '^[0-9]{1,3}$' then current_date + (a->>'due_days')::integer end,
      coalesce(auth.uid(), r.created_by))
    returning id into v_task;
    if docs.kb_member_can_read(p.tenant_id, v_who, p.roles) then
      insert into docs.kb_inbox (tenant_id, user_id, page_id, kind, actor_id, snippet, task_id)
      values (p.tenant_id, v_who, p.id, 'task', auth.uid(), left(coalesce(nullif(btrim(a->>'title'), ''), r.name), 300), v_task);
    end if;
    return 'Gave a task to ' || coalesce(docs.sop_person(v_who), 'someone');

  elsif r.action = 'move' then
    v_parent := nullif(a->>'parent_id', '')::uuid;
    v_space := nullif(a->>'space_id', '')::uuid;
    if v_parent is null and v_space is null then raise exception 'The rule has no place to move to'; end if;
    if v_parent is not null then
      if v_parent = p.id or exists (
        with recursive up as (
          select x.id, x.parent_id, 1 as depth from docs.kb_pages x where x.id = v_parent
          union all
          select x.id, x.parent_id, up.depth + 1 from docs.kb_pages x join up on x.id = up.parent_id where up.depth < 20
        ) select 1 from up where up.id = p.id) then
        raise exception 'A page can''t be moved inside itself';
      end if;
      select space_id into v_space from docs.kb_pages
        where id = v_parent and tenant_id = p.tenant_id and deleted_at is null and kind <> 'blog';
      if not found then raise exception 'The target page was not found'; end if;
    elsif not exists (select 1 from docs.kb_spaces where id = v_space and tenant_id = p.tenant_id) then
      raise exception 'The target space was not found';
    end if;
    update docs.kb_pages set parent_id = v_parent, space_id = v_space where id = p.id;
    return 'Moved the page';

  elsif r.action = 'archive' then
    if p.archived_at is not null then return 'Already archived'; end if;
    update docs.kb_pages set archived_at = now(), archived_by = coalesce(auth.uid(), r.created_by) where id = p.id;
    return 'Archived the page';

  elsif r.action = 'post_chat' then
    if to_regclass('discuss.messages') is null then raise exception 'Team chat is not set up'; end if;
    v_who := coalesce(auth.uid(), r.created_by);
    execute 'select count(*) from discuss.channels where id = $1 and tenant_id = $2'
      into v_n using nullif(a->>'channel_id', '')::uuid, p.tenant_id;
    if v_n = 0 then raise exception 'The chat channel was not found'; end if;
    execute 'insert into discuss.messages (tenant_id, channel_id, user_id, body) values ($1, $2, $3, $4)'
      using p.tenant_id, (a->>'channel_id')::uuid, v_who,
        left(v_msg || ': ' || p.title || ' https://app.erpjoy.com/dashboard/docs/knowledge?page=' || p.id, 2000);
    return 'Posted in team chat';
  end if;
  raise exception 'Unknown action';
end;
$$;

-- Run every matching rule for one event. Never raises: a failing rule is logged and the user's change still saves.
create or replace function docs.kb_rules_fire(p_tenant uuid, p_trigger text, p_page uuid, p_extra jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path to '' as $$
declare
  v_depth integer := coalesce(nullif(current_setting('kb.rule_depth', true), '')::integer, 0);
  v_chain text := coalesce(current_setting('kb.rule_chain', true), '');
  v_page docs.kb_pages;
  r docs.kb_rules;
  v_status text;
  v_detail text;
begin
  if not exists (select 1 from docs.kb_rules where tenant_id = p_tenant and enabled and trigger_kind = p_trigger) then return; end if;
  select * into v_page from docs.kb_pages where id = p_page and tenant_id = p_tenant and deleted_at is null;
  if not found then return; end if;
  for r in select * from docs.kb_rules
    where tenant_id = p_tenant and enabled and trigger_kind = p_trigger and (space_id is null or space_id = v_page.space_id)
    order by created_at limit 50
  loop
    if position(r.id::text in v_chain) > 0 then
      insert into docs.kb_rule_runs (tenant_id, rule_id, page_id, trigger_kind, status, detail)
      values (p_tenant, r.id, p_page, p_trigger, 'skipped', 'Skipped: this rule started the change, so it does not run again');
      continue;
    end if;
    if v_depth >= 3 then
      insert into docs.kb_rule_runs (tenant_id, rule_id, page_id, trigger_kind, status, detail)
      values (p_tenant, r.id, p_page, p_trigger, 'skipped', 'Skipped: too many rules set each other off');
      continue;
    end if;
    begin
      if not docs.kb_rule_matches(r, v_page, coalesce(p_extra, '{}'::jsonb)) then continue; end if;
      perform set_config('kb.rule_depth', (v_depth + 1)::text, true);
      perform set_config('kb.rule_chain', v_chain || ',' || r.id::text, true);
      v_detail := docs.kb_rule_act(r, v_page, coalesce(p_extra, '{}'::jsonb));
      v_status := 'done';
    exception when others then
      v_status := 'failed';
      v_detail := 'Failed: ' || sqlerrm;
    end;
    perform set_config('kb.rule_depth', v_depth::text, true);
    perform set_config('kb.rule_chain', v_chain, true);
    insert into docs.kb_rule_runs (tenant_id, rule_id, page_id, trigger_kind, status, detail)
    values (p_tenant, r.id, p_page, p_trigger, v_status, left(coalesce(v_detail, ''), 500));
    update docs.kb_rules set run_count = run_count + 1, last_run_at = now() where id = r.id;
  end loop;
exception when others then
  -- never block the change that set the rules off
  raise warning 'kb rules: %', sqlerrm;
end;
$$;

-- ---------- event triggers ----------

create or replace function docs.kb_pages_rules()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.deleted_at is not null then return null; end if;
  if tg_op = 'INSERT' then
    if new.kind <> 'blog' then perform docs.kb_rules_fire(new.tenant_id, 'page_created', new.id); end if;
    return null;
  end if;
  if new.version is distinct from old.version and new.kind <> 'blog' then
    perform docs.kb_rules_fire(new.tenant_id, 'page_updated', new.id);
  end if;
  if new.review_status = 'verified' and new.verified_at is distinct from old.verified_at then
    perform docs.kb_rules_fire(new.tenant_id, 'page_verified', new.id);
  end if;
  if new.review_status = 'needs_review' and new.review_reminded_at is not null
     and new.review_reminded_at is distinct from old.review_reminded_at then
    perform docs.kb_rules_fire(new.tenant_id, 'review_overdue', new.id);
  end if;
  return null;
end;
$$;

drop trigger if exists kb_pages_rules on docs.kb_pages;
create trigger kb_pages_rules after insert or update on docs.kb_pages
  for each row execute function docs.kb_pages_rules();

create or replace function docs.kb_comments_rules()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.deleted_at is null then
    perform docs.kb_rules_fire(new.tenant_id, 'comment_added', new.page_id, jsonb_build_object('comment_id', new.id));
  end if;
  return null;
end;
$$;

drop trigger if exists kb_comments_rules on docs.kb_comments;
create trigger kb_comments_rules after insert on docs.kb_comments
  for each row execute function docs.kb_comments_rules();

create or replace function docs.kb_labels_rules()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  perform docs.kb_rules_fire(new.tenant_id, 'label_added', new.page_id, jsonb_build_object('label', new.label));
  return null;
end;
$$;

drop trigger if exists kb_labels_rules on docs.kb_labels;
create trigger kb_labels_rules after insert on docs.kb_labels
  for each row execute function docs.kb_labels_rules();

-- Daily: overdue tasks set off "task overdue" rules once per task; old run log rows are pruned
create or replace function docs.kb_rules_daily()
returns integer language plpgsql security definer set search_path to '' as $$
declare t record; v_count integer := 0;
begin
  for t in
    update docs.kb_tasks k set overdue_fired_at = now()
    where k.done_at is null and k.due_date < current_date and k.overdue_fired_at is null
      and exists (select 1 from docs.kb_rules r where r.tenant_id = k.tenant_id and r.enabled and r.trigger_kind = 'task_overdue')
    returning k.tenant_id, k.page_id, k.id, k.title
  loop
    perform docs.kb_rules_fire(t.tenant_id, 'task_overdue', t.page_id, jsonb_build_object('task_id', t.id, 'title', t.title));
    v_count := v_count + 1;
  end loop;
  delete from docs.kb_rule_runs where created_at < now() - interval '90 days';
  return v_count;
end;
$$;

-- ======================================================================
-- Blog posts
-- ======================================================================

-- Mark a post published, tell the space's watchers and run "blog published" rules
create or replace function docs.kb_blog_publish(p_page uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare v_page docs.kb_pages; v_space docs.kb_spaces;
begin
  update docs.kb_pages set blog_published_at = now()
  where id = p_page and kind = 'blog' and blog_published_at is null and deleted_at is null
  returning * into v_page;
  if not found then return; end if;
  select * into v_space from docs.kb_spaces where id = v_page.space_id;
  insert into docs.kb_inbox (tenant_id, user_id, page_id, kind, actor_id, snippet)
  select v_page.tenant_id, w.user_id, v_page.id, 'blog', v_page.created_by, left(docs.kb_plain(v_page.body_html), 300)
  from docs.kb_space_watches w
  where w.space_id = v_page.space_id and w.user_id is distinct from v_page.created_by
    and docs.kb_member_can_read(v_page.tenant_id, w.user_id, v_page.roles)
    and docs.kb_member_can_read(v_page.tenant_id, w.user_id, coalesce(v_space.view_roles, '{}'));
  perform docs.kb_rules_fire(v_page.tenant_id, 'blog_published', v_page.id);
end;
$$;

-- Cron, every 10 minutes: publish scheduled posts whose time has come
create or replace function docs.kb_blog_publish_due()
returns integer language plpgsql security definer set search_path to '' as $$
declare r record; v_count integer := 0;
begin
  for r in select id from docs.kb_pages
    where kind = 'blog' and blog_published_at is null and deleted_at is null and blog_publish_at <= now()
    order by blog_publish_at limit 200
  loop
    perform docs.kb_blog_publish(r.id);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

create or replace function docs.kb_blog_json(p docs.kb_pages, p_body boolean)
returns json language sql stable security definer set search_path to '' as $$
  select json_build_object('id', p.id, 'space_id', p.space_id, 'title', p.title, 'icon', p.icon, 'cover', p.blog_cover,
    'publish_at', p.blog_publish_at, 'published_at', p.blog_published_at,
    'status', case when p.blog_published_at is null then 'scheduled' else 'published' end,
    'author_id', p.created_by, 'author', docs.sop_person(p.created_by),
    'mine', p.created_by = auth.uid(),
    'likes', (select count(*) from docs.kb_post_likes l where l.page_id = p.id),
    'liked', exists (select 1 from docs.kb_post_likes l where l.page_id = p.id and l.user_id = auth.uid()),
    'comments', (select count(*) from docs.kb_comments c where c.page_id = p.id and c.deleted_at is null),
    'excerpt', left(docs.kb_plain(p.body_html), 240),
    'body_html', case when p_body then p.body_html end);
$$;

-- Posts in a space (or every space when p_space is null). Scheduled posts show only to their author, owners and admins.
create or replace function docs.kb_blog_list(p_tenant uuid, p_space uuid default null, p_limit integer default 100)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_admin boolean;
begin
  perform docs.require_member(p_tenant);
  if p_space is not null and not docs.kb_space_viewable(p_tenant, p_space) then raise exception 'That space was not found'; end if;
  v_admin := docs.role_in(p_tenant) in ('owner', 'admin');
  return json_build_object(
    'posts', (select coalesce(json_agg(docs.kb_blog_json(x, false) order by coalesce(x.blog_published_at, x.blog_publish_at) desc), '[]'::json)
      from (select p.* from docs.kb_pages p
        where p.tenant_id = p_tenant and p.kind = 'blog' and p.deleted_at is null
          and (p_space is null or p.space_id = p_space) and docs.kb_space_viewable(p_tenant, p.space_id)
          and docs.roles_allow(p_tenant, p.roles)
          and (p.blog_published_at is not null or p.created_by = auth.uid() or v_admin)
        order by coalesce(p.blog_published_at, p.blog_publish_at) desc
        limit greatest(1, least(coalesce(p_limit, 100), 300))) x),
    'watching', p_space is not null and exists (select 1 from docs.kb_space_watches w where w.space_id = p_space and w.user_id = auth.uid()),
    'can_post', p_space is not null and docs.role_in(p_tenant) in ('owner', 'admin', 'accountant') and docs.kb_space_editable(p_tenant, p_space));
end;
$$;

create or replace function docs.kb_blog_get(p_tenant uuid, p_post uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_page docs.kb_pages := docs.kb_readable(p_tenant, p_post);
begin
  if v_page.kind <> 'blog' or not docs.kb_space_viewable(p_tenant, v_page.space_id)
     or (v_page.blog_published_at is null and v_page.created_by is distinct from auth.uid() and docs.role_in(p_tenant) not in ('owner', 'admin')) then
    raise exception 'That post was not found';
  end if;
  return docs.kb_blog_json(v_page, true);
end;
$$;

-- p_data: space_id, title, body_html, icon, cover, publish_at (null or past = now)
create or replace function docs.kb_blog_save(p_tenant uuid, p_post uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_title text := btrim(coalesce(p_data->>'title', ''));
  v_body text := coalesce(p_data->>'body_html', '');
  v_cover text := nullif(btrim(coalesce(p_data->>'cover', '')), '');
  v_at timestamptz := coalesce(nullif(p_data->>'publish_at', '')::timestamptz, now());
  v_space uuid := nullif(p_data->>'space_id', '')::uuid;
  v_page docs.kb_pages;
  v_id uuid;
begin
  perform docs.require_editor(p_tenant);
  if length(v_title) not between 1 and 200 then raise exception 'Give the post a title of up to 200 characters'; end if;
  if length(v_body) > 500000 then raise exception 'This post is too long'; end if;
  if v_cover is not null and (length(v_cover) > 1000 or v_cover !~* '^(https://|/)') then
    raise exception 'The cover picture must be a link starting with https://';
  end if;
  if v_at > now() + interval '1 year' then raise exception 'Pick a publish time within the next year'; end if;
  if p_post is null then
    if v_space is null or not exists (select 1 from docs.kb_spaces where id = v_space and tenant_id = p_tenant)
       or not docs.kb_space_viewable(p_tenant, v_space) then
      raise exception 'Pick a space for the post';
    end if;
    if not docs.kb_space_editable(p_tenant, v_space) then raise exception 'You can''t post in this space'; end if;
    insert into docs.kb_pages (tenant_id, parent_id, space_id, kind, title, icon, body_html, body_text, roles, position,
      created_by, updated_by, blog_publish_at, blog_cover)
    values (p_tenant, null, v_space, 'blog', v_title, left(coalesce(p_data->>'icon', ''), 16), v_body, docs.kb_plain(v_body), '{}', 0,
      auth.uid(), auth.uid(), greatest(v_at, now()), v_cover)
    returning id into v_id;
  else
    v_page := docs.kb_readable(p_tenant, p_post);
    if v_page.kind <> 'blog' then raise exception 'That post was not found'; end if;
    if v_page.created_by is distinct from auth.uid() and docs.role_in(p_tenant) not in ('owner', 'admin') then
      raise exception 'Only the author, owners and admins can change this post';
    end if;
    update docs.kb_pages set title = v_title, body_html = v_body, body_text = docs.kb_plain(v_body),
      icon = left(coalesce(p_data->>'icon', icon), 16), blog_cover = v_cover, updated_by = auth.uid(), updated_at = now(),
      blog_publish_at = case when blog_published_at is null then greatest(v_at, now()) else blog_publish_at end
    where id = p_post returning id into v_id;
  end if;
  select * into v_page from docs.kb_pages where id = v_id;
  if v_page.blog_published_at is null and v_page.blog_publish_at <= now() then
    perform docs.kb_blog_publish(v_id);
    select * into v_page from docs.kb_pages where id = v_id;
  end if;
  return docs.kb_blog_json(v_page, true);
end;
$$;

create or replace function docs.kb_blog_delete(p_tenant uuid, p_post uuid)
returns json language plpgsql security definer set search_path to '' as $$
declare v_page docs.kb_pages := docs.kb_readable(p_tenant, p_post);
begin
  perform docs.require_editor(p_tenant);
  if v_page.kind <> 'blog' then raise exception 'That post was not found'; end if;
  if v_page.created_by is distinct from auth.uid() and docs.role_in(p_tenant) not in ('owner', 'admin') then
    raise exception 'Only the author, owners and admins can remove this post';
  end if;
  update docs.kb_pages set deleted_at = now() where id = p_post;
  return json_build_object('success', true);
end;
$$;

create or replace function docs.kb_blog_like(p_tenant uuid, p_post uuid, p_on boolean)
returns json language plpgsql security definer set search_path to '' as $$
declare v_page docs.kb_pages;
begin
  v_page := docs.kb_readable(p_tenant, p_post);
  if v_page.kind <> 'blog' or v_page.blog_published_at is null then raise exception 'That post was not found'; end if;
  if p_on then
    insert into docs.kb_post_likes (tenant_id, page_id, user_id) values (p_tenant, p_post, auth.uid()) on conflict do nothing;
  else
    delete from docs.kb_post_likes where page_id = p_post and user_id = auth.uid();
  end if;
  return json_build_object('likes', (select count(*) from docs.kb_post_likes where page_id = p_post), 'liked', p_on);
end;
$$;

create or replace function docs.kb_space_watch(p_tenant uuid, p_space uuid, p_on boolean)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  if not exists (select 1 from docs.kb_spaces where id = p_space and tenant_id = p_tenant) or not docs.kb_space_viewable(p_tenant, p_space) then
    raise exception 'That space was not found';
  end if;
  if p_on then
    insert into docs.kb_space_watches (tenant_id, space_id, user_id) values (p_tenant, p_space, auth.uid()) on conflict do nothing;
  else
    delete from docs.kb_space_watches where space_id = p_space and user_id = auth.uid();
  end if;
  return json_build_object('watching', p_on);
end;
$$;

-- ======================================================================
-- Templates
-- ======================================================================

create or replace function docs.kb_templates_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return (select coalesce(json_agg(json_build_object('id', t.id, 'name', t.name, 'icon', t.icon, 'description', t.description,
      'body_html', t.body_html, 'built_in', t.tenant_id is null, 'category', t.category)
      order by t.tenant_id is null, lower(t.category), lower(t.name)), '[]'::json)
    from docs.kb_templates t where t.tenant_id = p_tenant or t.tenant_id is null);
end;
$$;

create or replace function docs.kb_template_save(p_tenant uuid, p_template uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_name text := btrim(coalesce(p_data->>'name', ''));
  v_cat text := left(coalesce(nullif(btrim(p_data->>'category'), ''), 'General'), 40);
  v_id uuid;
begin
  perform docs.require_editor(p_tenant);
  if length(v_name) not between 1 and 80 then raise exception 'Give the template a name of up to 80 characters'; end if;
  if length(coalesce(p_data->>'body_html', '')) > 100000 then raise exception 'This template is too long'; end if;
  if p_template is null then
    if (select count(*) from docs.kb_templates where tenant_id = p_tenant) >= 200 then raise exception 'You can have up to 200 templates'; end if;
    insert into docs.kb_templates (tenant_id, name, icon, description, body_html, category, created_by)
    values (p_tenant, v_name, left(coalesce(p_data->>'icon', ''), 16), left(coalesce(p_data->>'description', ''), 300),
      coalesce(p_data->>'body_html', ''), v_cat, auth.uid()) returning id into v_id;
  else
    update docs.kb_templates set name = v_name, icon = left(coalesce(p_data->>'icon', icon), 16),
      description = left(coalesce(p_data->>'description', description), 300), body_html = coalesce(p_data->>'body_html', body_html),
      category = case when p_data ? 'category' then v_cat else category end
    where id = p_template and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Built-in templates can''t be changed. Save a copy instead.'; end if;
  end if;
  return json_build_object('id', v_id);
end;
$$;

-- A page template with {{date}}, {{space}} and {{author}} filled in
create or replace function docs.kb_template_fill(p_tenant uuid, p_template uuid, p_space uuid default null)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_body text;
begin
  perform docs.require_member(p_tenant);
  select body_html into v_body from docs.kb_templates where id = p_template and (tenant_id = p_tenant or tenant_id is null);
  if not found then raise exception 'That template was not found'; end if;
  if p_space is not null and not exists (select 1 from docs.kb_spaces where id = p_space and tenant_id = p_tenant) then
    p_space := null;
  end if;
  return json_build_object('body_html', docs.kb_fill_vars(v_body, p_space, auth.uid()));
end;
$$;

create or replace function docs.kb_space_templates_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return (select coalesce(json_agg(json_build_object('id', t.id, 'name', t.name, 'icon', t.icon, 'description', t.description,
      'category', t.category, 'built_in', t.tenant_id is null,
      'outline', (select coalesce(json_agg(e->>'title'), '[]'::json) from jsonb_array_elements(t.pages) e))
      order by t.tenant_id is null, lower(t.name)), '[]'::json)
    from docs.kb_space_templates t where t.tenant_id = p_tenant or t.tenant_id is null);
end;
$$;

-- Insert a template page list under p_parent; returns the first page made at this level
create or replace function docs.kb_tpl_insert(p_tenant uuid, p_space uuid, p_parent uuid, p_pages jsonb, p_depth integer, inout p_budget integer, out first_id uuid)
language plpgsql security definer set search_path to '' as $$
declare e jsonb; v_id uuid; v_pos integer := 0; v_body text; v_child uuid;
begin
  if p_depth > 4 or jsonb_typeof(p_pages) is distinct from 'array' then return; end if;
  for e in select * from jsonb_array_elements(p_pages) loop
    exit when p_budget <= 0;
    v_pos := v_pos + 1;
    p_budget := p_budget - 1;
    v_body := docs.kb_fill_vars(coalesce(e->>'body_html', ''), p_space, auth.uid());
    insert into docs.kb_pages (tenant_id, parent_id, space_id, title, icon, body_html, body_text, roles, position, created_by, updated_by)
    values (p_tenant, p_parent, p_space, left(coalesce(nullif(btrim(docs.kb_fill_vars(e->>'title', p_space, auth.uid())), ''), 'Untitled'), 200),
      left(coalesce(e->>'icon', ''), 16), v_body, docs.kb_plain(v_body), '{}', v_pos, auth.uid(), auth.uid())
    returning id into v_id;
    if first_id is null then first_id := v_id; end if;
    if e ? 'children' then
      select t.p_budget into p_budget from docs.kb_tpl_insert(p_tenant, p_space, v_id, e->'children', p_depth + 1, p_budget) t;
    end if;
  end loop;
end;
$$;

-- Create a new space from a space template: the space plus its starter pages. The first top page becomes the home page.
create or replace function docs.kb_space_from_template(p_tenant uuid, p_template uuid, p_name text, p_icon text default null)
returns json language plpgsql security definer set search_path to '' as $$
declare v_t docs.kb_space_templates; v_space uuid; v_home uuid; v_left integer;
begin
  perform docs.require_editor(p_tenant);
  select * into v_t from docs.kb_space_templates where id = p_template and (tenant_id = p_tenant or tenant_id is null);
  if not found then raise exception 'That space template was not found'; end if;
  if length(btrim(coalesce(p_name, ''))) not between 1 and 80 then raise exception 'Give the space a name of up to 80 characters'; end if;
  insert into docs.kb_spaces (tenant_id, name, icon, description, position, created_by)
  values (p_tenant, btrim(p_name), left(coalesce(nullif(p_icon, ''), v_t.icon), 16), left(v_t.description, 500),
    (select coalesce(max(position), 0) + 1 from docs.kb_spaces where tenant_id = p_tenant), auth.uid())
  returning id into v_space;
  select t.first_id, t.p_budget into v_home, v_left from docs.kb_tpl_insert(p_tenant, v_space, null, v_t.pages, 1, 60) t;
  update docs.kb_spaces set home_page_id = v_home where id = v_space;
  return json_build_object('id', v_space, 'home_page_id', v_home, 'pages', 60 - coalesce(v_left, 60));
end;
$$;

-- Save an existing space's page tree (up to 60 pages, 4 levels) as a company space template
create or replace function docs.kb_space_template_from_space(p_tenant uuid, p_space uuid, p_name text, p_description text default '')
returns json language plpgsql security definer set search_path to '' as $$
declare v_s docs.kb_spaces; v_pages jsonb; v_id uuid;
begin
  perform docs.require_editor(p_tenant);
  select * into v_s from docs.kb_spaces where id = p_space and tenant_id = p_tenant;
  if not found or not docs.kb_space_viewable(p_tenant, p_space) then raise exception 'That space was not found'; end if;
  if length(btrim(coalesce(p_name, ''))) not between 1 and 80 then raise exception 'Give the template a name of up to 80 characters'; end if;
  if (select count(*) from docs.kb_space_templates where tenant_id = p_tenant) >= 50 then raise exception 'You can have up to 50 space templates'; end if;
  with recursive tree as (
    select p.id, p.parent_id, p.title, p.icon, p.body_html, p.position, 1 as depth from docs.kb_pages p
    where p.space_id = p_space and p.parent_id is null and p.kind = 'page' and p.deleted_at is null and p.archived_at is null
      and docs.roles_allow(p_tenant, p.roles)
    union all
    select p.id, p.parent_id, p.title, p.icon, p.body_html, p.position, t.depth + 1 from docs.kb_pages p join tree t on p.parent_id = t.id
    where p.kind = 'page' and p.deleted_at is null and p.archived_at is null and t.depth < 4 and docs.roles_allow(p_tenant, p.roles)
  ), limited as (select * from tree order by depth, position limit 60)
  select docs.kb_tpl_tree(coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb), null) into v_pages from limited l;
  insert into docs.kb_space_templates (tenant_id, name, icon, description, category, pages, created_by)
  values (p_tenant, btrim(p_name), v_s.icon, left(coalesce(p_description, ''), 300), 'Company', v_pages, auth.uid())
  returning id into v_id;
  return json_build_object('id', v_id);
end;
$$;

-- Turn flat rows (id, parent_id, title, icon, body_html, position) into the nested template shape
create or replace function docs.kb_tpl_tree(p_rows jsonb, p_parent uuid)
returns jsonb language plpgsql immutable set search_path to '' as $$
begin
  return (select coalesce(jsonb_agg(jsonb_build_object('title', r->>'title', 'icon', r->>'icon', 'body_html', r->>'body_html',
      'children', docs.kb_tpl_tree(p_rows, (r->>'id')::uuid)) order by (r->>'position')::integer), '[]'::jsonb)
    from jsonb_array_elements(p_rows) r
    where (r->>'parent_id')::uuid is not distinct from p_parent);
end;
$$;

create or replace function docs.kb_space_template_delete(p_tenant uuid, p_template uuid)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform docs.require_editor(p_tenant);
  delete from docs.kb_space_templates where id = p_template and tenant_id = p_tenant;
  if not found then raise exception 'That template was not found, or it is built in'; end if;
  return json_build_object('success', true);
end;
$$;

-- ======================================================================
-- Rule screens
-- ======================================================================

create or replace function docs.kb_rules_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_editor(p_tenant);
  return json_build_object(
    'can_manage', docs.role_in(p_tenant) in ('owner', 'admin'),
    'rules', (select coalesce(json_agg(json_build_object('id', r.id, 'name', r.name, 'space_id', r.space_id,
        'space', (select s.name from docs.kb_spaces s where s.id = r.space_id), 'trigger_kind', r.trigger_kind,
        'conditions', r.conditions, 'action', r.action, 'args', r.args, 'enabled', r.enabled, 'run_count', r.run_count,
        'last_run_at', r.last_run_at, 'created_by', docs.sop_person(r.created_by)) order by r.created_at), '[]'::json)
      from docs.kb_rules r where r.tenant_id = p_tenant),
    'channels', case when to_regclass('discuss.channels') is null then '[]'::json else
      (select coalesce(json_agg(c), '[]'::json) from docs.kb_chat_channels(p_tenant) c) end);
end;
$$;

-- Team chat channels for the "post to team chat" action (empty when chat is not set up)
create or replace function docs.kb_chat_channels(p_tenant uuid)
returns table (id uuid, name text) language plpgsql stable security definer set search_path to '' as $$
begin
  if to_regclass('discuss.channels') is null then return; end if;
  return query execute 'select c.id, c.name::text from discuss.channels c where c.tenant_id = $1 and c.archived_at is null and c.dm_key is null order by c.name limit 200' using p_tenant;
exception when others then
  return;
end;
$$;

create or replace function docs.kb_rule_save(p_tenant uuid, p_rule uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_name text := btrim(coalesce(p_data->>'name', ''));
  v_space uuid := nullif(p_data->>'space_id', '')::uuid;
  v_cond jsonb := coalesce(p_data->'conditions', '{}'::jsonb);
  v_args jsonb := coalesce(p_data->'args', '{}'::jsonb);
  v_action text := p_data->>'action';
  v_id uuid;
  k text;
begin
  perform docs.require_editor(p_tenant);
  if docs.role_in(p_tenant) not in ('owner', 'admin') then raise exception 'Only owners and admins can change automation rules'; end if;
  if length(v_name) not between 1 and 120 then raise exception 'Give the rule a name of up to 120 characters'; end if;
  if coalesce(p_data->>'trigger_kind', '') not in ('page_created', 'page_updated', 'page_verified', 'review_overdue',
     'comment_added', 'label_added', 'blog_published', 'task_overdue') then raise exception 'Pick what starts the rule'; end if;
  if coalesce(v_action, '') not in ('notify', 'add_label', 'set_review', 'assign_task', 'move', 'archive', 'post_chat') then
    raise exception 'Pick what the rule does';
  end if;
  if jsonb_typeof(v_cond) <> 'object' or jsonb_typeof(v_args) <> 'object' then raise exception 'The rule is not set up right'; end if;
  if v_space is not null and not exists (select 1 from docs.kb_spaces where id = v_space and tenant_id = p_tenant) then
    raise exception 'That space was not found';
  end if;
  -- conditions: only known keys, ids from this company
  for k in select jsonb_object_keys(v_cond) loop
    if k not in ('space_id', 'label', 'owner_id', 'author_id', 'under_page') then raise exception 'Unknown condition %', k; end if;
  end loop;
  if nullif(v_cond->>'label', '') is not null then v_cond := jsonb_set(v_cond, '{label}', to_jsonb(docs.kb_clean_label(v_cond->>'label'))); end if;
  if nullif(v_cond->>'space_id', '') is not null and not exists (select 1 from docs.kb_spaces where id = (v_cond->>'space_id')::uuid and tenant_id = p_tenant) then
    raise exception 'The space in the condition was not found';
  end if;
  if nullif(v_cond->>'under_page', '') is not null and not exists (select 1 from docs.kb_pages where id = (v_cond->>'under_page')::uuid and tenant_id = p_tenant) then
    raise exception 'The page in the condition was not found';
  end if;
  if exists (select 1 from (values (v_cond->>'owner_id'), (v_cond->>'author_id')) x(u)
      where nullif(u, '') is not null and not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = u::uuid)) then
    raise exception 'A person in the condition is not in this company';
  end if;
  -- action settings
  if v_action = 'notify' then
    if jsonb_array_length(coalesce(v_args->'who', '[]')) + jsonb_array_length(coalesce(v_args->'users', '[]')) + jsonb_array_length(coalesce(v_args->'roles', '[]')) = 0 then
      raise exception 'Pick who to tell';
    end if;
    if exists (select 1 from jsonb_array_elements_text(coalesce(v_args->'users', '[]')) u
        where not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = u::uuid)) then
      raise exception 'Someone in the list is not in this company';
    end if;
  elsif v_action = 'add_label' then
    if coalesce(docs.kb_clean_label(v_args->>'label'), '') = '' then raise exception 'Type a label to add'; end if;
    v_args := jsonb_set(v_args, '{label}', to_jsonb(docs.kb_clean_label(v_args->>'label')));
    if v_args->>'label' = v_cond->>'label' and p_data->>'trigger_kind' = 'label_added' then
      raise exception 'A rule can''t add the same label that starts it';
    end if;
  elsif v_action = 'set_review' then
    if coalesce(v_args->>'status', '') not in ('needs_review', 'none') then raise exception 'Pick a review status'; end if;
  elsif v_action = 'assign_task' then
    if coalesce(v_args->>'assignee', '') not in ('owner', 'author') and not exists (select 1 from public.tenant_members m
        where m.tenant_id = p_tenant and m.user_id::text = coalesce(v_args->>'assignee', '')) then
      raise exception 'Pick who gets the task';
    end if;
  elsif v_action = 'move' then
    if nullif(v_args->>'parent_id', '') is null and nullif(v_args->>'space_id', '') is null then raise exception 'Pick where to move pages'; end if;
    if nullif(v_args->>'parent_id', '') is not null and not exists (select 1 from docs.kb_pages where id = (v_args->>'parent_id')::uuid and tenant_id = p_tenant) then
      raise exception 'The target page was not found';
    end if;
    if nullif(v_args->>'space_id', '') is not null and not exists (select 1 from docs.kb_spaces where id = (v_args->>'space_id')::uuid and tenant_id = p_tenant) then
      raise exception 'The target space was not found';
    end if;
  elsif v_action = 'post_chat' then
    if not exists (select 1 from docs.kb_chat_channels(p_tenant) c where c.id::text = coalesce(v_args->>'channel_id', '')) then
      raise exception 'Pick a team chat channel';
    end if;
  end if;
  if p_rule is null then
    if (select count(*) from docs.kb_rules where tenant_id = p_tenant) >= 100 then raise exception 'You can have up to 100 rules'; end if;
    insert into docs.kb_rules (tenant_id, space_id, name, trigger_kind, conditions, action, args, enabled, created_by)
    values (p_tenant, v_space, v_name, p_data->>'trigger_kind', v_cond, v_action, v_args, coalesce((p_data->>'enabled')::boolean, true), auth.uid())
    returning id into v_id;
  else
    update docs.kb_rules set space_id = v_space, name = v_name, trigger_kind = p_data->>'trigger_kind', conditions = v_cond,
      action = v_action, args = v_args, enabled = coalesce((p_data->>'enabled')::boolean, enabled), updated_at = now()
    where id = p_rule and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'That rule was not found'; end if;
  end if;
  return json_build_object('id', v_id);
end;
$$;

create or replace function docs.kb_rule_manage(p_tenant uuid, p_rule uuid, p_action text)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform docs.require_editor(p_tenant);
  if docs.role_in(p_tenant) not in ('owner', 'admin') then raise exception 'Only owners and admins can change automation rules'; end if;
  if p_action = 'on' then update docs.kb_rules set enabled = true, updated_at = now() where id = p_rule and tenant_id = p_tenant;
  elsif p_action = 'off' then update docs.kb_rules set enabled = false, updated_at = now() where id = p_rule and tenant_id = p_tenant;
  elsif p_action = 'delete' then delete from docs.kb_rules where id = p_rule and tenant_id = p_tenant;
  else raise exception 'Unknown action'; end if;
  if not found then raise exception 'That rule was not found'; end if;
  return json_build_object('success', true);
end;
$$;

create or replace function docs.kb_rule_runs_list(p_tenant uuid, p_rule uuid default null, p_limit integer default 100)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_editor(p_tenant);
  return (select coalesce(json_agg(row_to_json(x)), '[]'::json) from (
    select u.id, u.rule_id, r.name as rule, u.page_id, p.title as page_title, u.trigger_kind, u.status, u.detail, u.created_at
    from docs.kb_rule_runs u join docs.kb_rules r on r.id = u.rule_id
    left join docs.kb_pages p on p.id = u.page_id
    where u.tenant_id = p_tenant and (p_rule is null or u.rule_id = p_rule)
      and (p.id is null or docs.roles_allow(p_tenant, p.roles))
    order by u.created_at desc
    limit greatest(1, least(coalesce(p_limit, 100), 300))) x);
end;
$$;

-- ======================================================================
-- Built-in templates
-- ======================================================================

update docs.kb_templates set category = case name
    when 'Meeting notes' then 'Meetings' when 'Retrospective' then 'Meetings'
    when 'How-to guide' then 'Guides' when 'Decision log' then 'Decisions' when 'Project plan' then 'Projects'
    else category end
  where tenant_id is null and category = 'General';

insert into docs.kb_templates (tenant_id, name, icon, description, category, body_html) values
(null, 'Weekly update', '🗓️', 'What the team did this week and what comes next.', 'Updates',
 '<p><b>Week of:</b> {{date}} · <b>Space:</b> {{space}} · <b>Written by:</b> {{author}}</p><h2>Done this week</h2><ul><li></li></ul><h2>Next week</h2><ul><li></li></ul><h2>Blocked or need help</h2><ul><li></li></ul>'),
(null, 'Policy page', '📜', 'A company policy with owner, scope and review date.', 'Policies',
 '<table><tbody><tr><th>Owner</th><td>{{author}}</td></tr><tr><th>Applies to</th><td></td></tr><tr><th>Last reviewed</th><td>{{date}}</td></tr></tbody></table><h2>Purpose</h2><p></p><h2>Policy</h2><ol><li></li></ol><h2>Exceptions</h2><p></p><h2>Questions</h2><p>Ask in {{space}}.</p>')
on conflict (name) where tenant_id is null do nothing;

insert into docs.kb_space_templates (tenant_id, name, icon, description, category, pages) values
(null, 'Team space', '👥', 'A home for one team: who we are, how we work, meeting notes.', 'Teams', $j$[
  {"title": "{{space}} home", "icon": "🏠", "body_html": "<h2>Who we are</h2><p></p><h2>What we look after</h2><ul><li></li></ul><h2>How to reach us</h2><p></p>"},
  {"title": "How we work", "icon": "🧭", "body_html": "<h2>Our week</h2><ul><li></li></ul><h2>Tools we use</h2><ul><li></li></ul><h2>Ground rules</h2><ol><li></li></ol>"},
  {"title": "Meeting notes", "icon": "📝", "body_html": "<p>Add one page per meeting inside this page.</p>",
   "children": [{"title": "First meeting", "icon": "📝", "body_html": "<p><b>Date:</b> {{date}}</p><h2>Notes</h2><p></p><h2>Actions</h2><ul><li></li></ul>"}]},
  {"title": "Team members", "icon": "🙋", "body_html": "<table><thead><tr><th>Name</th><th>Role</th><th>Ask me about</th></tr></thead><tbody><tr><td></td><td></td><td></td></tr></tbody></table>"}
]$j$::jsonb),
(null, 'Project space', '🗺️', 'Plan, decisions, status and notes for one project.', 'Projects', $j$[
  {"title": "Project overview", "icon": "🏠", "body_html": "<table><tbody><tr><th>Owner</th><td>{{author}}</td></tr><tr><th>Started</th><td>{{date}}</td></tr><tr><th>Status</th><td>On track</td></tr></tbody></table><h2>Goal</h2><p></p>"},
  {"title": "Plan and milestones", "icon": "📅", "body_html": "<table><thead><tr><th>Milestone</th><th>Owner</th><th>Date</th><th>Status</th></tr></thead><tbody><tr><td></td><td></td><td></td><td></td></tr></tbody></table>"},
  {"title": "Decisions", "icon": "⚖️", "body_html": "<p>One line per decision: what, who, when, why.</p><ul><li></li></ul>"},
  {"title": "Risks and issues", "icon": "⚠️", "body_html": "<table><thead><tr><th>Risk</th><th>Impact</th><th>What we do</th></tr></thead><tbody><tr><td></td><td></td><td></td></tr></tbody></table>"},
  {"title": "Status updates", "icon": "📣", "body_html": "<p>Add a page per update, or post on the space blog.</p>"}
]$j$::jsonb),
(null, 'Knowledge base', '📚', 'Answers people need: getting started, how-tos and FAQs.', 'Knowledge', $j$[
  {"title": "Start here", "icon": "🏠", "body_html": "<p>Welcome to {{space}}. Find answers below, or search.</p><h2>Most asked</h2><ul><li></li></ul>"},
  {"title": "How-to guides", "icon": "🧭", "body_html": "<p>One page per task.</p>",
   "children": [{"title": "How to ...", "icon": "🧭", "body_html": "<h2>Steps</h2><ol><li></li></ol>"}]},
  {"title": "FAQs", "icon": "❓", "body_html": "<h3>Question</h3><p>Answer</p>"},
  {"title": "Glossary", "icon": "🔤", "body_html": "<table><thead><tr><th>Word</th><th>Meaning</th></tr></thead><tbody><tr><td></td><td></td></tr></tbody></table>"}
]$j$::jsonb),
(null, 'HR policies', '📜', 'The company handbook: leave, conduct, pay and benefits.', 'HR', $j$[
  {"title": "Employee handbook", "icon": "🏠", "body_html": "<p>Last reviewed {{date}}. Owner: {{author}}.</p><h2>What is in this space</h2><ul><li>Leave</li><li>Code of conduct</li><li>Pay and benefits</li><li>Starting and leaving</li></ul>"},
  {"title": "Leave and time off", "icon": "🌴", "body_html": "<h2>Annual leave</h2><p></p><h2>Sick leave</h2><p></p><h2>How to ask for leave</h2><ol><li></li></ol>"},
  {"title": "Code of conduct", "icon": "🤝", "body_html": "<h2>What we expect</h2><ul><li></li></ul><h2>How to raise a concern</h2><p></p>"},
  {"title": "Pay and benefits", "icon": "💷", "body_html": "<h2>Pay days</h2><p></p><h2>Benefits</h2><ul><li></li></ul>"},
  {"title": "Starting and leaving", "icon": "🚪", "body_html": "<h2>First week</h2><ul><li></li></ul><h2>Leaving</h2><ul><li></li></ul>"}
]$j$::jsonb),
(null, 'IT help desk', '🖥️', 'Fixes for common problems and how to ask IT for help.', 'IT', $j$[
  {"title": "IT help desk", "icon": "🏠", "body_html": "<h2>How to get help</h2><p>Ask in team chat, or raise a request.</p><h2>Quick fixes</h2><ul><li></li></ul>"},
  {"title": "Common fixes", "icon": "🔧", "body_html": "<p>One page per problem.</p>",
   "children": [{"title": "Reset your password", "icon": "🔑", "body_html": "<h2>Steps</h2><ol><li></li></ol>"},
                {"title": "Printer not working", "icon": "🖨️", "body_html": "<h2>Try this first</h2><ol><li></li></ol>"}]},
  {"title": "New starter set-up", "icon": "🧑‍💻", "body_html": "<h2>Accounts to create</h2><ul><li></li></ul><h2>Equipment</h2><ul><li></li></ul>"},
  {"title": "Equipment list", "icon": "📦", "body_html": "<table><thead><tr><th>Item</th><th>Who has it</th><th>Since</th></tr></thead><tbody><tr><td></td><td></td><td></td></tr></tbody></table>"}
]$j$::jsonb)
on conflict (name) where tenant_id is null do nothing;

-- ======================================================================
-- Access
-- ======================================================================

revoke all on function docs.kb_html_esc(text), docs.kb_plain(text), docs.kb_fill_vars(text, uuid, uuid), docs.kb_space_editable(uuid, uuid),
  docs.kb_inbox_email_more(), docs.kb_rule_matches(docs.kb_rules, docs.kb_pages, jsonb),
  docs.kb_rule_people(docs.kb_rules, docs.kb_pages, jsonb, jsonb, jsonb), docs.kb_rule_act(docs.kb_rules, docs.kb_pages, jsonb),
  docs.kb_rules_fire(uuid, text, uuid, jsonb), docs.kb_pages_rules(), docs.kb_comments_rules(), docs.kb_labels_rules(),
  docs.kb_rules_daily(), docs.kb_blog_publish(uuid), docs.kb_blog_publish_due(), docs.kb_blog_json(docs.kb_pages, boolean),
  docs.kb_tpl_insert(uuid, uuid, uuid, jsonb, integer, integer), docs.kb_tpl_tree(jsonb, uuid), docs.kb_chat_channels(uuid),
  docs.kb_email_line(docs.kb_inbox)
  from public, anon, authenticated;

revoke all on function docs.kb_blog_list(uuid, uuid, integer), docs.kb_blog_get(uuid, uuid), docs.kb_blog_save(uuid, uuid, jsonb),
  docs.kb_blog_delete(uuid, uuid), docs.kb_blog_like(uuid, uuid, boolean), docs.kb_space_watch(uuid, uuid, boolean),
  docs.kb_templates_list(uuid), docs.kb_template_save(uuid, uuid, jsonb), docs.kb_template_fill(uuid, uuid, uuid),
  docs.kb_space_templates_list(uuid), docs.kb_space_from_template(uuid, uuid, text, text),
  docs.kb_space_template_from_space(uuid, uuid, text, text), docs.kb_space_template_delete(uuid, uuid),
  docs.kb_rules_list(uuid), docs.kb_rule_save(uuid, uuid, jsonb), docs.kb_rule_manage(uuid, uuid, text),
  docs.kb_rule_runs_list(uuid, uuid, integer)
  from public, anon;
grant execute on function docs.kb_blog_list(uuid, uuid, integer), docs.kb_blog_get(uuid, uuid), docs.kb_blog_save(uuid, uuid, jsonb),
  docs.kb_blog_delete(uuid, uuid), docs.kb_blog_like(uuid, uuid, boolean), docs.kb_space_watch(uuid, uuid, boolean),
  docs.kb_templates_list(uuid), docs.kb_template_save(uuid, uuid, jsonb), docs.kb_template_fill(uuid, uuid, uuid),
  docs.kb_space_templates_list(uuid), docs.kb_space_from_template(uuid, uuid, text, text),
  docs.kb_space_template_from_space(uuid, uuid, text, text), docs.kb_space_template_delete(uuid, uuid),
  docs.kb_rules_list(uuid), docs.kb_rule_save(uuid, uuid, jsonb), docs.kb_rule_manage(uuid, uuid, text),
  docs.kb_rule_runs_list(uuid, uuid, integer)
  to authenticated;

-- Scheduled posts every 10 minutes; overdue-task rules daily at 05:50 UTC (before the 06:30 digest)
select cron.unschedule('kb-blog-publish') where exists (select 1 from cron.job where jobname = 'kb-blog-publish');
select cron.schedule('kb-blog-publish', '*/10 * * * *', 'select docs.kb_blog_publish_due()');
select cron.unschedule('kb-rules-daily') where exists (select 1 from cron.job where jobname = 'kb-rules-daily');
select cron.schedule('kb-rules-daily', '50 5 * * *', 'select docs.kb_rules_daily()');
