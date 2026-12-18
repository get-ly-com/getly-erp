-- 8484: knowledge base page translations (page content only; the app interface stays English).
-- A page can have one version per language. Each translation remembers the page version it was written from
-- (source_version), so the screen can say "out of date" when the page has moved on.
-- Reading follows the page's own read rules (docs.kb_readable: member, page roles, space view roles).
-- Writing follows the page's edit rules (docs.kb_require_page_edit). AI drafts are made by /api/docs/kb-translate
-- through aiFor (opt-in) and are only saved here when a person presses Save; ai_drafted records that.
-- Rules only, no AI in the database. Additive: one table, one trigger, five functions. Runs after 8474 and 8477.

create table if not exists docs.kb_page_translations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  lang text not null check (lang in ('ar', 'ur', 'fr', 'es', 'de', 'hi', 'zh', 'pt', 'tr', 'ru')),
  title text not null check (char_length(title) between 1 and 200),
  body_html text not null default '' check (char_length(body_html) <= 1000000),
  body_text text not null default '',
  source_version integer not null,
  translated_by uuid,
  ai_drafted boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  search tsvector generated always as (to_tsvector('simple', coalesce(title, '') || ' ' || left(coalesce(body_text, ''), 200000))) stored,
  unique (page_id, lang)
);
create index if not exists kb_page_translations_tenant_idx on docs.kb_page_translations (tenant_id);
create index if not exists kb_page_translations_search_idx on docs.kb_page_translations using gin (search);
alter table docs.kb_page_translations enable row level security;
revoke all on docs.kb_page_translations from public, anon, authenticated;

-- Plain text for search, kept in step with the HTML
create or replace function docs.kb_translation_text()
returns trigger language plpgsql set search_path to '' as $$
begin
  new.body_text := left(btrim(regexp_replace(regexp_replace(coalesce(new.body_html, ''), '<[^>]*>', ' ', 'g'), '\s+', ' ', 'g')), 200000);
  new.updated_at := now();
  return new;
end;
$$;
revoke all on function docs.kb_translation_text() from public, anon, authenticated;
drop trigger if exists kb_translation_text on docs.kb_page_translations;
create trigger kb_translation_text before insert or update of body_html, title on docs.kb_page_translations
  for each row execute function docs.kb_translation_text();

-- Languages a page has, with an out-of-date flag
create or replace function docs.kb_translations_list(p_tenant uuid, p_page uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_page docs.kb_pages;
begin
  v_page := docs.kb_readable(p_tenant, p_page);
  return (select coalesce(json_agg(json_build_object(
      'lang', t.lang, 'title', t.title, 'source_version', t.source_version, 'page_version', v_page.version,
      'out_of_date', t.source_version < v_page.version, 'ai_drafted', t.ai_drafted,
      'translated_by', t.translated_by, 'updated_at', t.updated_at) order by t.lang), '[]'::json)
    from docs.kb_page_translations t where t.page_id = p_page and t.tenant_id = p_tenant);
end;
$$;

create or replace function docs.kb_translation_get(p_tenant uuid, p_page uuid, p_lang text)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_page docs.kb_pages;
begin
  v_page := docs.kb_readable(p_tenant, p_page);
  return (select json_build_object('lang', t.lang, 'title', t.title, 'body_html', t.body_html,
      'source_version', t.source_version, 'page_version', v_page.version, 'out_of_date', t.source_version < v_page.version,
      'ai_drafted', t.ai_drafted, 'translated_by', t.translated_by, 'updated_at', t.updated_at)
    from docs.kb_page_translations t where t.page_id = p_page and t.tenant_id = p_tenant and t.lang = p_lang);
end;
$$;

-- Save by hand (or a reviewed AI draft). Marks the translation as written from the page's current version.
create or replace function docs.kb_translation_save(p_tenant uuid, p_page uuid, p_lang text, p_title text, p_body_html text,
  p_ai_drafted boolean default false)
returns json language plpgsql security definer set search_path to '' as $$
declare v_page docs.kb_pages;
begin
  v_page := docs.kb_readable(p_tenant, p_page);
  perform docs.kb_require_page_edit(p_tenant, p_page);
  if p_lang not in ('ar', 'ur', 'fr', 'es', 'de', 'hi', 'zh', 'pt', 'tr', 'ru') then raise exception 'That language is not supported'; end if;
  if char_length(btrim(coalesce(p_title, ''))) = 0 then raise exception 'Give the translation a title'; end if;
  insert into docs.kb_page_translations (tenant_id, page_id, lang, title, body_html, source_version, translated_by, ai_drafted)
  values (p_tenant, p_page, p_lang, left(btrim(p_title), 200), coalesce(p_body_html, ''), v_page.version, auth.uid(), coalesce(p_ai_drafted, false))
  on conflict (page_id, lang) do update set title = excluded.title, body_html = excluded.body_html,
    source_version = excluded.source_version, translated_by = excluded.translated_by, ai_drafted = excluded.ai_drafted;
  return json_build_object('lang', p_lang, 'source_version', v_page.version);
end;
$$;

create or replace function docs.kb_translation_delete(p_tenant uuid, p_page uuid, p_lang text)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform docs.kb_readable(p_tenant, p_page);
  perform docs.kb_require_page_edit(p_tenant, p_page);
  delete from docs.kb_page_translations where tenant_id = p_tenant and page_id = p_page and lang = p_lang;
  return json_build_object('deleted', found);
end;
$$;

-- Search inside translations, with the same read rules as docs.kb_search
create or replace function docs.kb_search_translations(p_tenant uuid, p_query text, p_limit integer default 10)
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
    select p.id, t.lang, t.title, p.icon, t.updated_at,
      ts_headline('simple', left(t.body_text, 20000), v_ts, 'MaxWords=30, MinWords=12, MaxFragments=1, StartSel=<<, StopSel=>>') as snippet,
      ts_rank(t.search, v_ts) + case when t.title ilike v_like then 1 else 0 end as rank
    from docs.kb_page_translations t
    join docs.kb_pages p on p.id = t.page_id and p.tenant_id = t.tenant_id
    where t.tenant_id = p_tenant and p.deleted_at is null and docs.roles_allow(p.tenant_id, p.roles)
      and docs.kb_space_viewable(p.tenant_id, p.space_id)
      and (t.search @@ v_ts or t.title ilike v_like)
    order by rank desc, t.updated_at desc
    limit greatest(1, least(coalesce(p_limit, 10), 25))) x);
end;
$$;

revoke all on function docs.kb_translations_list(uuid, uuid), docs.kb_translation_get(uuid, uuid, text),
  docs.kb_translation_save(uuid, uuid, text, text, text, boolean), docs.kb_translation_delete(uuid, uuid, text),
  docs.kb_search_translations(uuid, text, integer) from public, anon;
grant execute on function docs.kb_translations_list(uuid, uuid), docs.kb_translation_get(uuid, uuid, text),
  docs.kb_translation_save(uuid, uuid, text, text, text, boolean), docs.kb_translation_delete(uuid, uuid, text),
  docs.kb_search_translations(uuid, text, integer) to authenticated;

notify pgrst, 'reload schema';
