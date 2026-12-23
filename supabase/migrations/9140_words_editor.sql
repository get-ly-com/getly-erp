-- 9140 Words and language: each company can change the wording of the app's own labels, buttons and headings.
--
--   * A change is a draft until somebody publishes it. Publishing saves the whole list as a new numbered version,
--     so any earlier version can be brought back.
--   * Only display text: nothing here touches a company's records. The app decides what is its own text when it is
--     built (frontend/scripts/words), so names, notes and amounts are never candidates.
--   * area '' means everywhere; otherwise the first part of the address after /dashboard/ ('crm', 'hr').
--   * The owner can always edit and publish, and picks which other roles can.
--
-- Additive only; no AI. Undo: supabase/rollback/9140_words_editor_down.sql

create table if not exists core.word_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  edit_roles text[] not null default '{admin}' check (edit_roles <@ '{admin,accountant}'::text[]),
  publish_roles text[] not null default '{admin}' check (publish_roles <@ '{admin,accountant}'::text[]),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists core.word_drafts (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  area text not null default '' check (area ~ '^[a-z0-9-]{0,40}$'),
  source text not null check (length(source) between 1 and 300),
  words text check (length(words) between 1 and 500),               -- null: go back to ErpJoy's own wording
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, area, source)
);

create table if not exists core.word_versions (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  number int not null,
  words jsonb not null check (jsonb_typeof(words) = 'array'),        -- [[area, source, words], ...], the whole list
  changes int not null default 0,
  note text check (length(note) <= 200),
  published_by uuid references auth.users(id) on delete set null,
  published_at timestamptz not null default now(),
  primary key (tenant_id, number)
);

-- Everything goes through the functions below
alter table core.word_settings enable row level security;
alter table core.word_drafts enable row level security;
alter table core.word_versions enable row level security;
revoke all on core.word_settings, core.word_drafts, core.word_versions from public, anon, authenticated;

-- ---------- helpers (not callable from outside) ----------

create or replace function core.words_may(p_tenant uuid, p_what text)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((
    select m.role = 'owner' or m.role = any (case p_what when 'edit' then coalesce(s.edit_roles, '{admin}') else coalesce(s.publish_roles, '{admin}') end)
    from public.tenant_members m left join core.word_settings s on s.tenant_id = m.tenant_id
    where m.tenant_id = p_tenant and m.user_id = (select auth.uid())), false);
$$;

create or replace function core.words_require(p_tenant uuid, p_what text)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  perform accounting.require_member(p_tenant);
  if not core.words_may(p_tenant, p_what) then
    raise exception 'Your role can''t % wording. The company owner chooses who can.', p_what;
  end if;
end;
$$;

create or replace function core.words_current(p_tenant uuid)
returns table (area text, source text, words text) language sql stable security definer set search_path = '' as $$
  select x ->> 0, x ->> 1, x ->> 2
  from (select v.words from core.word_versions v where v.tenant_id = p_tenant order by v.number desc limit 1) v,
    jsonb_array_elements(v.words) x;
$$;

-- Changes whenever a draft is added, edited or removed, so nobody publishes a draft they have not seen
create or replace function core.words_draft_mark(p_tenant uuid)
returns text language sql stable security definer set search_path = '' as $$
  select md5(coalesce(string_agg(jsonb_build_array(d.area, d.source, d.words)::text, ',' order by d.area, d.source), ''))
  from core.word_drafts d where d.tenant_id = p_tenant;
$$;

-- One writer at a time for each company
create or replace function core.words_lock(p_tenant uuid)
returns void language sql security definer set search_path = '' as $$
  select pg_advisory_xact_lock(hashtextextended('core.words:' || p_tenant::text, 0));
$$;

-- ---------- for the app ----------

-- What everybody in the company sees. Any role, view-only included.
create or replace function core.words_live(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid())) then
    raise exception 'Not found';
  end if;
  return coalesce((select jsonb_build_object('version', v.number, 'words', v.words)
    from core.word_versions v where v.tenant_id = p_tenant order by v.number desc limit 1), '{"version": 0, "words": []}');
end;
$$;

create or replace function core.words_editor(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_edit boolean; v_publish boolean;
begin
  perform accounting.require_member(p_tenant);
  v_edit := core.words_may(p_tenant, 'edit');
  v_publish := core.words_may(p_tenant, 'publish');
  if not v_edit and not v_publish then
    raise exception 'Your role can''t change wording. The company owner chooses who can.';
  end if;
  return jsonb_build_object(
    'can_edit', v_edit, 'can_publish', v_publish,
    'owner', exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid()) and m.role = 'owner'),
    'edit_roles', coalesce((select to_jsonb(s.edit_roles) from core.word_settings s where s.tenant_id = p_tenant), '["admin"]'),
    'publish_roles', coalesce((select to_jsonb(s.publish_roles) from core.word_settings s where s.tenant_id = p_tenant), '["admin"]'),
    'live', core.words_live(p_tenant),
    'mark', core.words_draft_mark(p_tenant),
    'drafts', coalesce((select jsonb_agg(jsonb_build_object('area', d.area, 'source', d.source, 'words', d.words, 'at', d.updated_at,
        'by', (select u.email from auth.users u where u.id = d.updated_by)) order by d.updated_at desc, d.source)
      from core.word_drafts d where d.tenant_id = p_tenant), '[]'),
    'versions', coalesce((select jsonb_agg(jsonb_build_object('number', v.number, 'changes', v.changes, 'total', jsonb_array_length(v.words), 'note', v.note,
        'at', v.published_at, 'by', (select u.email from auth.users u where u.id = v.published_by)) order by v.number desc)
      from core.word_versions v where v.tenant_id = p_tenant), '[]'));
end;
$$;

-- p_items: [{area, source, words}]. words null or the same as source: go back to ErpJoy's own wording.
create or replace function core.words_draft_save(p_tenant uuid, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_saved int; v_bad text;
begin
  perform core.words_require(p_tenant, 'edit');
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Nothing to save'; end if;
  if jsonb_array_length(p_items) > 3000 then raise exception 'Change up to 3,000 phrases at a time'; end if;
  select min(case
      when coalesce(length(btrim(x ->> 'source')), 0) not between 1 and 300 then 'The original text must be 1 to 300 characters'
      when coalesce(x ->> 'area', '') !~ '^[a-z0-9-]{0,40}$' then 'Choose a module from the list'
      when length(btrim(x ->> 'words')) > 500 then 'New wording can be up to 500 characters'
      when (x ->> 'words') ~ '[[:cntrl:]]' or (x ->> 'source') ~ '[[:cntrl:]]' then 'Keep the wording on one line' end)
    into v_bad from jsonb_array_elements(p_items) x;
  if v_bad is not null then raise exception '%', v_bad; end if;
  perform core.words_lock(p_tenant);

  with live as materialized (select c.area, c.source, c.words from core.words_current(p_tenant) c),
  given as materialized (
    select distinct on (coalesce(x ->> 'area', ''), btrim(x ->> 'source')) coalesce(x ->> 'area', '') as area, btrim(x ->> 'source') as source, nullif(btrim(x ->> 'words'), '') as words
    from jsonb_array_elements(p_items) with ordinality e(x, n) order by coalesce(x ->> 'area', ''), btrim(x ->> 'source'), n desc),
  wanted as materialized (
    -- The original wording means "no change", except in one module when the app-wide wording is different: there it's a real choice
    select g.area, g.source, l.words as live, case when g.words is distinct from g.source then g.words
        when g.area <> '' and (exists (select 1 from live a where a.area = '' and a.source = g.source)
          or exists (select 1 from given a where a.area = '' and a.source = g.source and a.words is distinct from a.source)
          or exists (select 1 from core.word_drafts d where d.tenant_id = p_tenant and d.area = '' and d.source = g.source and d.words is not null)) then g.source end as words
    from given g left join live l on l.area = g.area and l.source = g.source),
  gone as (delete from core.word_drafts d using wanted w where d.tenant_id = p_tenant and d.area = w.area and d.source = w.source and w.words is not distinct from w.live)
  insert into core.word_drafts (tenant_id, area, source, words, updated_by)
    select p_tenant, w.area, w.source, w.words, (select auth.uid()) from wanted w where w.words is distinct from w.live
  on conflict (tenant_id, area, source) do update set words = excluded.words, updated_by = excluded.updated_by, updated_at = now();
  get diagnostics v_saved = row_count;
  if (select count(*) from core.word_drafts d where d.tenant_id = p_tenant) > 5000 then raise exception 'A company can have up to 5,000 changed phrases'; end if;
  return jsonb_build_object('saved', v_saved);
end;
$$;

-- p_items: [{area, source}], or null for every draft
create or replace function core.words_draft_discard(p_tenant uuid, p_items jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  perform core.words_require(p_tenant, 'edit');
  if p_items is not null and jsonb_typeof(p_items) <> 'array' then raise exception 'Nothing to remove'; end if;
  perform core.words_lock(p_tenant);
  delete from core.word_drafts d where d.tenant_id = p_tenant and (p_items is null or exists (
    select 1 from jsonb_array_elements(p_items) x where coalesce(x ->> 'area', '') = d.area and x ->> 'source' = d.source));
  get diagnostics v_n = row_count;
  return jsonb_build_object('removed', v_n);
end;
$$;

create or replace function core.words_add_version(p_tenant uuid, p_words jsonb, p_changes int, p_note text)
returns int language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  select coalesce(max(v.number), 0) + 1 into v_n from core.word_versions v where v.tenant_id = p_tenant;
  insert into core.word_versions (tenant_id, number, words, changes, note, published_by)
    values (p_tenant, v_n, p_words, p_changes, nullif(btrim(left(p_note, 200)), ''), (select auth.uid()));
  delete from core.word_versions v where v.tenant_id = p_tenant and v.number <= v_n - 50;
  return v_n;
end;
$$;

create or replace function core.words_publish(p_tenant uuid, p_mark text, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_changes int; v_words jsonb;
begin
  perform core.words_require(p_tenant, 'publish');
  perform core.words_lock(p_tenant);
  select count(*) into v_changes from core.word_drafts d where d.tenant_id = p_tenant;
  if v_changes = 0 then raise exception 'There are no drafts to publish'; end if;
  if p_mark is distinct from core.words_draft_mark(p_tenant) then
    raise exception 'The drafts changed since you opened this page. Look at them again, then publish.';
  end if;
  select coalesce(jsonb_agg(jsonb_build_array(w.area, w.source, w.words) order by w.source, w.area), '[]') into v_words from (
    select c.area, c.source, c.words from core.words_current(p_tenant) c
      where not exists (select 1 from core.word_drafts d where d.tenant_id = p_tenant and d.area = c.area and d.source = c.source)
    union all
    select d.area, d.source, d.words from core.word_drafts d where d.tenant_id = p_tenant and d.words is not null) w;
  if jsonb_array_length(v_words) > 5000 then raise exception 'A company can have up to 5,000 changed phrases'; end if;
  delete from core.word_drafts d where d.tenant_id = p_tenant;
  return jsonb_build_object('version', core.words_add_version(p_tenant, v_words, v_changes, p_note), 'words', v_words);
end;
$$;

-- Brings an earlier version back as a new one. 0 is ErpJoy's own wording. Drafts are kept.
create or replace function core.words_restore(p_tenant uuid, p_number int)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_words jsonb; v_now int; v_changes int;
begin
  perform core.words_require(p_tenant, 'publish');
  perform core.words_lock(p_tenant);
  select coalesce(max(v.number), 0) into v_now from core.word_versions v where v.tenant_id = p_tenant;
  if p_number is null or p_number = v_now then raise exception 'That is the wording in use now'; end if;
  if p_number = 0 then v_words := '[]';
  else select v.words into v_words from core.word_versions v where v.tenant_id = p_tenant and v.number = p_number; end if;
  if v_words is null then raise exception 'That version is no longer kept'; end if;
  select count(*) into v_changes from (select c.area, c.source, c.words from core.words_current(p_tenant) c) a
    full join (select x ->> 0 as area, x ->> 1 as source, x ->> 2 as words from jsonb_array_elements(v_words) x) b using (area, source)
    where a.words is distinct from b.words;
  return jsonb_build_object('version', core.words_add_version(p_tenant, v_words, v_changes,
    case when p_number = 0 then 'Back to ErpJoy''s own wording' else 'Back to version ' || p_number end), 'words', v_words);
end;
$$;

create or replace function core.words_settings_save(p_tenant uuid, p_edit_roles text[], p_publish_roles text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform accounting.require_member(p_tenant);
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid()) and m.role = 'owner') then
    raise exception 'Only the company owner can choose who changes wording';
  end if;
  if p_edit_roles is null or p_publish_roles is null or not (p_edit_roles <@ '{admin,accountant}'::text[] and p_publish_roles <@ '{admin,accountant}'::text[]) then
    raise exception 'Choose from Admin and Accountant';
  end if;
  insert into core.word_settings (tenant_id, edit_roles, publish_roles, updated_by) values (p_tenant, p_edit_roles, p_publish_roles, (select auth.uid()))
  on conflict (tenant_id) do update set edit_roles = excluded.edit_roles, publish_roles = excluded.publish_roles, updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('saved', true);
end;
$$;

revoke all on function core.words_may(uuid, text), core.words_require(uuid, text), core.words_current(uuid), core.words_draft_mark(uuid), core.words_lock(uuid),
  core.words_add_version(uuid, jsonb, int, text), core.words_live(uuid), core.words_editor(uuid), core.words_draft_save(uuid, jsonb), core.words_draft_discard(uuid, jsonb),
  core.words_publish(uuid, text, text), core.words_restore(uuid, int), core.words_settings_save(uuid, text[], text[]) from public, anon, authenticated;
grant execute on function core.words_live(uuid), core.words_editor(uuid), core.words_draft_save(uuid, jsonb), core.words_draft_discard(uuid, jsonb),
  core.words_publish(uuid, text, text), core.words_restore(uuid, int), core.words_settings_save(uuid, text[], text[]) to authenticated;

notify pgrst, 'reload schema';
