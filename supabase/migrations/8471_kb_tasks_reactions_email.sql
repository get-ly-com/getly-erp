-- 8471: Knowledge base round 2, on top of 8470.
--   * tasks on a page: a short to-do with an owner and a due date; the owner is told, and sees it in "Your tasks"
--   * reactions on comments (a small fixed set)
--   * email alerts: each person picks Off, "Mentions and tasks" (sent at once, the default) or a daily summary
-- Rules only, no AI. Additive: new tables, new functions, one widened check, one trigger, one cron job.
-- Undo: supabase/rollback/8471_kb_tasks_reactions_email_down.sql

-- ---------- tables ----------

create table if not exists docs.kb_tasks (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  title text not null check (length(btrim(title)) between 1 and 300),
  assignee uuid references auth.users(id) on delete set null,
  due_date date,
  done_at timestamptz,
  done_by uuid references auth.users(id) on delete set null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists kb_tasks_page_idx on docs.kb_tasks (page_id);
create index if not exists kb_tasks_tenant_idx on docs.kb_tasks (tenant_id);
create index if not exists kb_tasks_assignee_idx on docs.kb_tasks (tenant_id, assignee) where done_at is null;
create index if not exists kb_tasks_created_by_idx on docs.kb_tasks (created_by);
create index if not exists kb_tasks_done_by_idx on docs.kb_tasks (done_by);

create table if not exists docs.kb_reactions (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  comment_id uuid not null references docs.kb_comments(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  emoji text not null check (emoji in ('👍', '❤️', '🎉', '✅', '👀', '😄')),
  created_at timestamptz not null default now(),
  primary key (comment_id, user_id, emoji)
);
create index if not exists kb_reactions_tenant_idx on docs.kb_reactions (tenant_id);
create index if not exists kb_reactions_user_idx on docs.kb_reactions (user_id);

create table if not exists docs.kb_email_prefs (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  mode text not null default 'mentions' check (mode in ('off', 'mentions', 'daily')),
  last_digest_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, user_id)
);
create index if not exists kb_email_prefs_user_idx on docs.kb_email_prefs (user_id);

-- inbox gets two new kinds, and remembers whether it was emailed
alter table docs.kb_inbox drop constraint if exists kb_inbox_kind_check;
alter table docs.kb_inbox add constraint kb_inbox_kind_check
  check (kind in ('edit', 'comment', 'reply', 'mention', 'task', 'task_done'));
alter table docs.kb_inbox add column if not exists emailed_at timestamptz;
alter table docs.kb_inbox add column if not exists task_id uuid references docs.kb_tasks(id) on delete cascade;
create index if not exists kb_inbox_task_idx on docs.kb_inbox (task_id);

alter table docs.kb_tasks enable row level security;
alter table docs.kb_reactions enable row level security;
alter table docs.kb_email_prefs enable row level security;
revoke all on docs.kb_tasks, docs.kb_reactions, docs.kb_email_prefs from public, anon, authenticated;

-- ---------- email (internal) ----------

create or replace function docs.kb_email_mode(p_tenant uuid, p_user uuid)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce((select mode from docs.kb_email_prefs where tenant_id = p_tenant and user_id = p_user), 'mentions');
$$;

create or replace function docs.kb_email_line(i docs.kb_inbox)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce(docs.sop_person(i.actor_id), 'Someone') || ' '
    || case i.kind when 'edit' then 'changed' when 'comment' then 'commented on' when 'reply' then 'replied on'
         when 'mention' then 'mentioned you on' when 'task' then 'gave you a task on' else 'finished a task on' end
    || ' "' || coalesce((select p.title from docs.kb_pages p where p.id = i.page_id), 'a page') || '"';
$$;

-- Queue one email to a member. Returns false when there is no usable address.
create or replace function docs.kb_email_send(p_tenant uuid, p_user uuid, p_subject text, p_lines text[], p_page uuid)
returns boolean language plpgsql security definer set search_path to '' as $$
declare
  v_to text;
  v_company text;
  v_url text := 'https://app.erpjoy.com/dashboard/docs/knowledge' || coalesce('?page=' || p_page::text, '');
  v_html text;
begin
  select u.email into v_to from auth.users u where u.id = p_user;
  if coalesce(v_to, '') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return false; end if;
  select t.name into v_company from public.tenants t where t.id = p_tenant;
  v_html := '<div style="font-family:Arial,sans-serif;font-size:14px;color:#1f2328;line-height:1.5">'
    || '<p style="color:#59636e;margin:0 0 12px">' || marketing.esc(coalesce(v_company, 'Your company')) || ' · Knowledge base</p>'
    || (select string_agg('<p style="margin:0 0 10px">' || marketing.esc(l) || '</p>', '') from unnest(p_lines) l)
    || '<p style="margin:16px 0"><a href="' || v_url || '" style="background:#1f2328;color:#fff;padding:8px 14px;border-radius:6px;text-decoration:none">Open the knowledge base</a></p>'
    || '<p style="color:#59636e;font-size:12px">Change these emails in the knowledge base: Updates, then Email me.</p></div>';
  insert into marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
  values (p_tenant, 'transactional', 'email', v_to, null, left(p_subject, 200),
    array_to_string(p_lines, E'\n') || E'\n\nOpen: ' || v_url, v_html, null);
  return true;
end;
$$;

-- Mentions and new tasks go out at once to people on the default setting
create or replace function docs.kb_inbox_after_insert()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_snip text;
begin
  if new.kind not in ('mention', 'task') then return null; end if;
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

drop trigger if exists kb_inbox_email on docs.kb_inbox;
create trigger kb_inbox_email after insert on docs.kb_inbox
  for each row execute function docs.kb_inbox_after_insert();

-- Daily summary of unread, not yet emailed updates, for people who chose it. Run by cron each morning.
create or replace function docs.kb_send_digests()
returns integer language plpgsql security definer set search_path to '' as $$
declare r record; v_lines text[]; v_n integer := 0; v_ids uuid[];
begin
  for r in select p.tenant_id, p.user_id from docs.kb_email_prefs p
           where p.mode = 'daily' and (p.last_digest_at is null or p.last_digest_at < now() - interval '20 hours') loop
    select array_agg(i.id), array_agg(docs.kb_email_line(i) || coalesce(': ' || nullif(btrim(i.snippet), ''), '') order by i.created_at desc)
      into v_ids, v_lines
    from (select i.* from docs.kb_inbox i join docs.kb_pages pg on pg.id = i.page_id and pg.deleted_at is null
          where i.tenant_id = r.tenant_id and i.user_id = r.user_id and i.read_at is null and i.emailed_at is null
            and docs.kb_member_can_read(r.tenant_id, r.user_id, pg.roles)
          order by i.created_at desc limit 30) i;
    update docs.kb_email_prefs set last_digest_at = now() where tenant_id = r.tenant_id and user_id = r.user_id;
    if v_ids is null then continue; end if;
    if docs.kb_email_send(r.tenant_id, r.user_id,
         cardinality(v_ids) || case when cardinality(v_ids) = 1 then ' update' else ' updates' end || ' in your knowledge base',
         v_lines, null) then
      update docs.kb_inbox set emailed_at = now() where id = any (v_ids);
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end;
$$;

-- ---------- email setting (users) ----------

create or replace function docs.kb_email_pref_get(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return json_build_object('mode', docs.kb_email_mode(p_tenant, auth.uid()),
    'email', (select u.email from auth.users u where u.id = auth.uid()));
end;
$$;

create or replace function docs.kb_email_pref_set(p_tenant uuid, p_mode text)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  if p_mode not in ('off', 'mentions', 'daily') then raise exception 'Pick Off, Mentions and tasks, or Daily summary'; end if;
  insert into docs.kb_email_prefs (tenant_id, user_id, mode) values (p_tenant, auth.uid(), p_mode)
  on conflict (tenant_id, user_id) do update set mode = excluded.mode, updated_at = now();
  return json_build_object('mode', p_mode);
end;
$$;

-- ---------- tasks ----------

create or replace function docs.kb_task_json(t docs.kb_tasks, p_role text)
returns json language sql stable security definer set search_path to '' as $$
  select json_build_object('id', t.id, 'page_id', t.page_id, 'title', t.title,
    'assignee_id', t.assignee, 'assignee', docs.sop_person(t.assignee), 'due_date', t.due_date,
    'done', t.done_at is not null, 'done_at', t.done_at, 'done_by', docs.sop_person(t.done_by),
    'created_by', docs.sop_person(t.created_by), 'created_at', t.created_at,
    'overdue', t.done_at is null and t.due_date < current_date,
    'can_change', t.created_by = auth.uid() or t.assignee = auth.uid() or p_role in ('owner', 'admin', 'accountant'));
$$;

create or replace function docs.kb_tasks_list(p_tenant uuid, p_page uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  perform docs.kb_readable(p_tenant, p_page);
  v_role := docs.role_in(p_tenant);
  return (select coalesce(json_agg(docs.kb_task_json(t, v_role)
      order by (t.done_at is not null), t.due_date nulls last, t.created_at), '[]'::json)
    from docs.kb_tasks t where t.page_id = p_page and t.tenant_id = p_tenant);
end;
$$;

-- Open tasks given to the caller, on pages they can still read
create or replace function docs.kb_my_tasks(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  perform docs.require_member(p_tenant);
  v_role := docs.role_in(p_tenant);
  return (select coalesce(json_agg(s.j order by s.due_date nulls last, s.created_at), '[]'::json) from (
    select t.due_date, t.created_at, (docs.kb_task_json(t, v_role)::jsonb
        || jsonb_build_object('page_title', p.title, 'page_icon', p.icon)) as j
    from docs.kb_tasks t join docs.kb_pages p on p.id = t.page_id and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
    where t.tenant_id = p_tenant and t.assignee = auth.uid() and t.done_at is null
    order by t.due_date nulls last, t.created_at limit 200) s);
end;
$$;

-- Anyone who can read the page can add a task. p_task null = new.
create or replace function docs.kb_task_save(p_tenant uuid, p_page uuid, p_task uuid, p_title text, p_assignee uuid, p_due date)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_page docs.kb_pages := docs.kb_readable(p_tenant, p_page);
  v_title text := btrim(coalesce(p_title, ''));
  v_old docs.kb_tasks;
  v_id uuid;
begin
  if length(v_title) not between 1 and 300 then raise exception 'Write the task in up to 300 characters'; end if;
  if p_assignee is not null and not docs.kb_member_can_read(p_tenant, p_assignee, v_page.roles) then
    raise exception 'That person cannot read this page, so they cannot take the task';
  end if;
  if p_due is not null and p_due < current_date - 365 then raise exception 'Pick a due date from this year onwards'; end if;
  if p_task is null then
    if (select count(*) from docs.kb_tasks where page_id = p_page) >= 200 then raise exception 'A page can hold up to 200 tasks'; end if;
    insert into docs.kb_tasks (tenant_id, page_id, title, assignee, due_date, created_by)
    values (p_tenant, p_page, v_title, p_assignee, p_due, auth.uid()) returning id into v_id;
  else
    select * into v_old from docs.kb_tasks where id = p_task and page_id = p_page and tenant_id = p_tenant;
    if not found then raise exception 'That task was not found'; end if;
    if not (v_old.created_by = auth.uid() or v_old.assignee = auth.uid() or docs.role_in(p_tenant) in ('owner', 'admin', 'accountant')) then
      raise exception 'Only the person who added the task, its owner or an editor can change it';
    end if;
    update docs.kb_tasks set title = v_title, assignee = p_assignee, due_date = p_due where id = p_task;
    v_id := p_task;
  end if;
  if p_assignee is not null and p_assignee is distinct from v_old.assignee then
    insert into docs.kb_inbox (tenant_id, user_id, page_id, kind, actor_id, snippet, task_id)
    select p_tenant, p_assignee, p_page, 'task', auth.uid(),
      left(v_title || coalesce(' (due ' || to_char(p_due, 'DD Mon YYYY') || ')', ''), 300), v_id
    where p_assignee is distinct from auth.uid();
  end if;
  return json_build_object('id', v_id);
end;
$$;

-- p_action: done, undo, delete
create or replace function docs.kb_task_manage(p_tenant uuid, p_task uuid, p_action text)
returns json language plpgsql security definer set search_path to '' as $$
declare v_t docs.kb_tasks; v_page docs.kb_pages;
begin
  select * into v_t from docs.kb_tasks where id = p_task and tenant_id = p_tenant;
  if not found then raise exception 'That task was not found'; end if;
  v_page := docs.kb_readable(p_tenant, v_t.page_id);
  if p_action = 'delete' then
    if not (v_t.created_by = auth.uid() or docs.role_in(p_tenant) in ('owner', 'admin', 'accountant')) then
      raise exception 'Only the person who added the task or an editor can remove it';
    end if;
    delete from docs.kb_tasks where id = p_task;
  elsif p_action = 'done' then
    if v_t.done_at is null then
      update docs.kb_tasks set done_at = now(), done_by = auth.uid() where id = p_task;
      perform docs.kb_notify(v_page, array[v_t.created_by], 'task_done', null, left(v_t.title, 300));
    end if;
  elsif p_action = 'undo' then
    update docs.kb_tasks set done_at = null, done_by = null where id = p_task;
  else
    raise exception 'Unknown action';
  end if;
  return json_build_object('success', true);
end;
$$;

-- ---------- reactions ----------

create or replace function docs.kb_comment_react(p_tenant uuid, p_comment uuid, p_emoji text)
returns json language plpgsql security definer set search_path to '' as $$
declare v_c docs.kb_comments;
begin
  select * into v_c from docs.kb_comments where id = p_comment and tenant_id = p_tenant and deleted_at is null;
  if not found then raise exception 'That comment was not found'; end if;
  perform docs.kb_readable(p_tenant, v_c.page_id);
  if p_emoji not in ('👍', '❤️', '🎉', '✅', '👀', '😄') then raise exception 'Pick one of the reactions shown'; end if;
  if exists (select 1 from docs.kb_reactions where comment_id = p_comment and user_id = auth.uid() and emoji = p_emoji) then
    delete from docs.kb_reactions where comment_id = p_comment and user_id = auth.uid() and emoji = p_emoji;
    return json_build_object('on', false);
  end if;
  insert into docs.kb_reactions (tenant_id, comment_id, user_id, emoji) values (p_tenant, p_comment, auth.uid(), p_emoji);
  return json_build_object('on', true);
end;
$$;

-- Same as 8470, plus reactions on each comment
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
      'can_manage', c.created_by = auth.uid() or v_role in ('owner', 'admin', 'accountant'),
      'reactions', (select coalesce(json_agg(json_build_object('emoji', r.emoji, 'count', r.n, 'mine', r.mine,
            'people', r.people) order by r.first_at), '[]'::json)
          from (select x.emoji, count(*) as n, bool_or(x.user_id = auth.uid()) as mine, min(x.created_at) as first_at,
                  string_agg(coalesce(docs.sop_person(x.user_id), 'Someone'), ', ' order by x.created_at) as people
                from docs.kb_reactions x where x.comment_id = c.id group by x.emoji) r))
    order by c.created_at), '[]'::json)
    from docs.kb_comments c where c.page_id = p_page and c.tenant_id = p_tenant);
end;
$$;

-- Inbox list: same as 8470, now also says which task an item is about
create or replace function docs.kb_inbox_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return json_build_object(
    'unread', (select count(*) from docs.kb_inbox i join docs.kb_pages p on p.id = i.page_id and p.deleted_at is null
      where i.tenant_id = p_tenant and i.user_id = auth.uid() and i.read_at is null and docs.roles_allow(p_tenant, p.roles)),
    'items', (select coalesce(json_agg(x order by x.created_at desc), '[]'::json) from (
      select i.id, i.kind, i.page_id, p.title as page_title, p.icon as page_icon, i.comment_id, i.task_id, i.snippet,
        docs.sop_person(i.actor_id) as actor, i.created_at, i.read_at is not null as read
      from docs.kb_inbox i join docs.kb_pages p on p.id = i.page_id and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
      where i.tenant_id = p_tenant and i.user_id = auth.uid()
      order by i.created_at desc limit 100) x));
end;
$$;

-- ---------- access ----------

revoke all on function docs.kb_email_mode(uuid, uuid), docs.kb_email_line(docs.kb_inbox),
  docs.kb_email_send(uuid, uuid, text, text[], uuid), docs.kb_inbox_after_insert(), docs.kb_send_digests(),
  docs.kb_task_json(docs.kb_tasks, text)
  from public, anon, authenticated;

revoke all on function docs.kb_email_pref_get(uuid), docs.kb_email_pref_set(uuid, text), docs.kb_tasks_list(uuid, uuid),
  docs.kb_my_tasks(uuid), docs.kb_task_save(uuid, uuid, uuid, text, uuid, date), docs.kb_task_manage(uuid, uuid, text),
  docs.kb_comment_react(uuid, uuid, text)
  from public, anon;
grant execute on function docs.kb_email_pref_get(uuid), docs.kb_email_pref_set(uuid, text), docs.kb_tasks_list(uuid, uuid),
  docs.kb_my_tasks(uuid), docs.kb_task_save(uuid, uuid, uuid, text, uuid, date), docs.kb_task_manage(uuid, uuid, text),
  docs.kb_comment_react(uuid, uuid, text)
  to authenticated;

-- 06:30 UTC every day
select cron.unschedule('kb-daily-digest') where exists (select 1 from cron.job where jobname = 'kb-daily-digest');
select cron.schedule('kb-daily-digest', '30 6 * * *', 'select docs.kb_send_digests()');
