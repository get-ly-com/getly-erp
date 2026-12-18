-- Undo 8474. Restores kb_readable, kb_visible, kb_search and kb_email_line to their pre-8474 bodies.
select cron.unschedule('kb-review-reminders') where exists (select 1 from cron.job where jobname = 'kb-review-reminders');
drop trigger if exists kb_pages_edit_guard on docs.kb_pages;
drop policy if exists kb_pages_space_view on docs.kb_pages;
drop function if exists public.kb_shared(text),
  docs.kb_share_list(uuid, uuid), docs.kb_share_create(uuid, uuid, boolean, date), docs.kb_share_revoke(uuid, uuid),
  docs.kb_restrict_get(uuid, uuid), docs.kb_restrict_set(uuid, uuid, text, text[], uuid[]),
  docs.kb_verify_set(uuid, uuid, text, date, uuid), docs.kb_review_reminders(),
  docs.kb_space_perms_save(uuid, uuid, jsonb), docs.kb_space_overview(uuid, uuid), docs.kb_activity(uuid, uuid, integer),
  docs.kb_copy(uuid, uuid, boolean, uuid), docs.kb_move(uuid, uuid, uuid, uuid),
  docs.kb_archive(uuid, uuid, boolean), docs.kb_archived_list(uuid),
  docs.kb_pages_edit_guard(), docs.kb_require_page_edit(uuid, uuid), docs.kb_user_can_edit(uuid, uuid, uuid),
  docs.kb_edit_source(uuid), docs.kb_public_html(text);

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

create or replace function docs.kb_visible(p_tenant uuid, p_page uuid)
returns docs.kb_pages language plpgsql security definer set search_path to '' as $$
declare v_page docs.kb_pages;
begin
  select * into v_page from docs.kb_pages where id = p_page and tenant_id = p_tenant for update;
  if not found or not docs.roles_allow(p_tenant, v_page.roles) then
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
      and (p.search @@ v_ts or p.title ilike v_like)
    order by rank desc, p.updated_at desc
    limit greatest(1, least(coalesce(p_limit, 10), 25))) x);
end;
$$;

create or replace function docs.kb_email_line(i docs.kb_inbox)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce(docs.sop_person(i.actor_id), 'Someone') || ' '
    || case i.kind when 'edit' then 'changed' when 'comment' then 'commented on' when 'reply' then 'replied on'
         when 'mention' then 'mentioned you on' when 'task' then 'gave you a task on' else 'finished a task on' end
    || ' "' || coalesce((select p.title from docs.kb_pages p where p.id = i.page_id), 'a page') || '"';
$$;
revoke all on function docs.kb_readable(uuid, uuid), docs.kb_visible(uuid, uuid), docs.kb_email_line(docs.kb_inbox) from public, anon, authenticated;

delete from docs.kb_inbox where kind = 'review';
alter table docs.kb_inbox drop constraint if exists kb_inbox_kind_check;
alter table docs.kb_inbox add constraint kb_inbox_kind_check
  check (kind in ('edit', 'comment', 'reply', 'mention', 'task', 'task_done'));

drop function if exists docs.kb_space_viewable(uuid, uuid);
drop table if exists docs.kb_share_links;
alter table docs.kb_spaces drop column if exists home_page_id, drop column if exists edit_roles, drop column if exists view_roles;
alter table docs.kb_pages drop constraint if exists kb_pages_edit_mode_check, drop constraint if exists kb_pages_review_status_check,
  drop column if exists archived_at, drop column if exists archived_by, drop column if exists edit_mode, drop column if exists edit_roles,
  drop column if exists edit_users, drop column if exists owner_id, drop column if exists review_status, drop column if exists review_due,
  drop column if exists verified_by, drop column if exists verified_at, drop column if exists review_reminded_at;
drop index if exists docs.kb_pages_updated_idx;
