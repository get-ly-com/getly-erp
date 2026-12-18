-- Undo 8475. Puts docs.kb_open back exactly as 8470 made it and removes the daily views table and new functions.
drop function if exists docs.kb_page_analytics(uuid, uuid), docs.kb_insights(uuid, integer),
  docs.kb_search_filtered(uuid, text, uuid, text, uuid, date, integer);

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

drop table if exists docs.kb_view_days;
