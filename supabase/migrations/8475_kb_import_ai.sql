-- 8475: Knowledge base analytics and search filters (Confluence-style gaps), built on 8470.
--   * docs.kb_view_days: views per page, per person, per day (8470's docs.kb_views only keeps totals)
--   * docs.kb_open: same as 8470, plus one insert into kb_view_days
--   * docs.kb_page_analytics: last 30 days of views, unique viewers, and (editors only) who viewed
--   * docs.kb_insights: popular pages and pages nobody has read in 90 days
--   * docs.kb_search_filtered: kb_search plus filters for space, label, author and last updated
-- Import uses the existing docs.kb_save and docs.kb_set_space, so it needs nothing new here.
-- Opt-in AI goes through the app's aiFor gate (Settings -> AI); nothing in this file calls a model.
-- Additive only: one new table, new functions, kb_open re-created. Undo: supabase/rollback/8475_kb_import_ai_down.sql

create table if not exists docs.kb_view_days (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  day date not null default current_date,
  views integer not null default 1,
  primary key (page_id, day, user_id)
);
create index if not exists kb_view_days_tenant_idx on docs.kb_view_days (tenant_id, day desc);
create index if not exists kb_view_days_user_idx on docs.kb_view_days (user_id);

alter table docs.kb_view_days enable row level security;
revoke all on docs.kb_view_days from public, anon, authenticated;

-- Keep the history so far: one row per person on the day they last opened each page
insert into docs.kb_view_days (tenant_id, page_id, user_id, day, views)
select v.tenant_id, v.page_id, v.user_id, v.last_viewed_at::date, 1 from docs.kb_views v
on conflict do nothing;

-- ---------- opening a page (identical to 8470 plus the daily count) ----------

create or replace function docs.kb_open(p_tenant uuid, p_page uuid)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_page docs.kb_pages := docs.kb_readable(p_tenant, p_page);
  v_role text := docs.role_in(p_tenant);
begin
  insert into docs.kb_views (tenant_id, page_id, user_id) values (p_tenant, p_page, auth.uid())
  on conflict (page_id, user_id) do update set view_count = docs.kb_views.view_count + 1, last_viewed_at = now();
  insert into docs.kb_view_days (tenant_id, page_id, user_id, day) values (p_tenant, p_page, auth.uid(), current_date)
  on conflict (page_id, day, user_id) do update set views = docs.kb_view_days.views + 1;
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

-- ---------- one page: views over 30 days, viewers, who viewed (editors only) ----------

create or replace function docs.kb_page_analytics(p_tenant uuid, p_page uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  v_page docs.kb_pages := docs.kb_readable(p_tenant, p_page);
  v_editor boolean := docs.role_in(p_tenant) in ('owner', 'admin', 'accountant');
begin
  return json_build_object(
    'days', (select coalesce(json_agg(json_build_object('day', g.day, 'views', coalesce(x.views, 0), 'viewers', coalesce(x.viewers, 0)) order by g.day), '[]'::json)
      from (select generate_series(current_date - 29, current_date, interval '1 day')::date as day) g
      left join (select d.day, sum(d.views)::int as views, count(*)::int as viewers from docs.kb_view_days d
        where d.page_id = v_page.id and d.day >= current_date - 29 group by d.day) x on x.day = g.day),
    'views_30', (select coalesce(sum(d.views), 0) from docs.kb_view_days d where d.page_id = v_page.id and d.day >= current_date - 29),
    'viewers_30', (select count(distinct d.user_id) from docs.kb_view_days d where d.page_id = v_page.id and d.day >= current_date - 29),
    'views_all', (select coalesce(sum(v.view_count), 0) from docs.kb_views v where v.page_id = v_page.id),
    'viewers_all', (select count(*) from docs.kb_views v where v.page_id = v_page.id),
    'can_see_people', v_editor,
    'people', case when v_editor then (select coalesce(json_agg(json_build_object('user_id', v.user_id, 'views', v.view_count,
        'first_viewed_at', v.first_viewed_at, 'last_viewed_at', v.last_viewed_at) order by v.last_viewed_at desc), '[]'::json)
      from (select * from docs.kb_views v where v.page_id = v_page.id order by v.last_viewed_at desc limit 200) v) else '[]'::json end
  );
end;
$$;

-- ---------- whole knowledge base: popular pages and pages nobody has read in 90 days ----------

create or replace function docs.kb_insights(p_tenant uuid, p_limit integer default 10)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_limit integer := least(greatest(coalesce(p_limit, 10), 1), 50);
begin
  perform docs.require_member(p_tenant);
  return json_build_object(
    'popular', (select coalesce(json_agg(row_to_json(x)), '[]'::json) from (
      select p.id, p.title, p.icon, sum(d.views)::int as views, count(distinct d.user_id)::int as viewers
      from docs.kb_view_days d join docs.kb_pages p on p.id = d.page_id
      where d.tenant_id = p_tenant and d.day >= current_date - 29 and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
      group by p.id, p.title, p.icon order by views desc, viewers desc limit v_limit) x),
    'unread_count', (select count(*) from docs.kb_pages p where p.tenant_id = p_tenant and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
      and not exists (select 1 from docs.kb_views v where v.page_id = p.id and v.last_viewed_at >= now() - interval '90 days')),
    'unread', (select coalesce(json_agg(row_to_json(x)), '[]'::json) from (
      select p.id, p.title, p.icon, p.updated_at, (select max(v.last_viewed_at) from docs.kb_views v where v.page_id = p.id) as last_viewed_at
      from docs.kb_pages p where p.tenant_id = p_tenant and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
        and not exists (select 1 from docs.kb_views v where v.page_id = p.id and v.last_viewed_at >= now() - interval '90 days')
      order by last_viewed_at asc nulls first, p.updated_at asc limit 50) x)
  );
end;
$$;

-- ---------- search with filters ----------
-- Same matching as docs.kb_search. With no words, lists the pages that match the filters, newest first.

create or replace function docs.kb_search_filtered(p_tenant uuid, p_query text, p_space uuid default null, p_label text default null,
  p_author uuid default null, p_updated_after date default null, p_limit integer default 20)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  v_q text := left(btrim(coalesce(p_query, '')), 200);
  v_ts tsquery;
  v_like text;
  v_label text := nullif(lower(btrim(coalesce(p_label, ''))), '');
begin
  perform docs.require_member(p_tenant);
  if v_q = '' and p_space is null and v_label is null and p_author is null and p_updated_after is null then
    return '[]'::json;
  end if;
  if v_q <> '' then
    v_ts := websearch_to_tsquery('simple', v_q);
    v_like := '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  end if;
  return (select coalesce(json_agg(row_to_json(x)), '[]'::json) from (
    select p.id, p.title, p.icon, p.updated_at, p.space_id,
      case when v_q = '' then left(p.body_text, 160)
        else ts_headline('simple', left(p.body_text, 20000), v_ts, 'MaxWords=30, MinWords=12, MaxFragments=1, StartSel=<<, StopSel=>>') end as snippet,
      case when v_q = '' then 0 else ts_rank(p.search, v_ts) + case when p.title ilike v_like then 1 else 0 end end as rank
    from docs.kb_pages p
    where p.tenant_id = p_tenant and p.deleted_at is null and docs.roles_allow(p.tenant_id, p.roles)
      and (v_q = '' or p.search @@ v_ts or p.title ilike v_like)
      and (p_space is null or p.space_id = p_space)
      and (v_label is null or exists (select 1 from docs.kb_labels l where l.page_id = p.id and l.label = v_label))
      and (p_author is null or p.created_by = p_author or p.updated_by = p_author)
      and (p_updated_after is null or p.updated_at >= p_updated_after)
    order by rank desc, p.updated_at desc
    limit greatest(1, least(coalesce(p_limit, 20), 50))) x);
end;
$$;

-- ---------- access ----------

revoke all on function docs.kb_page_analytics(uuid, uuid), docs.kb_insights(uuid, integer),
  docs.kb_search_filtered(uuid, text, uuid, text, uuid, date, integer) from public, anon;
grant execute on function docs.kb_page_analytics(uuid, uuid), docs.kb_insights(uuid, integer),
  docs.kb_search_filtered(uuid, text, uuid, text, uuid, date, integer) to authenticated;
