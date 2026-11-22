-- 977d (applied 2026-11-22): boards saved before 977b keep the old auto values. Items the rules added are recognised by
-- extra.auto (set by the page from now on) or, for older ones, by the exact note text the rules write. "Stale" = auto item
-- with no current suggestion of the same title and scores. analytics.framework returns 'stale'; framework_refresh_auto
-- replaces only those auto items with today's suggestions, on the owner's click. Items people typed are never touched.
create or replace function intelligence.fw_is_auto(p_key text, p_note text, p_extra jsonb)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce((p_extra->>'auto')::boolean, false)
      or (p_key = 'bcg' and coalesce(p_note, '') ~ ' in 12 months, [0-9]+ customer\(s\)\. ')
      or (p_key = 'ge_nine_box' and coalesce(p_note, '') like 'Strength from your share of sales and number of customers; attractiveness from sales growth%') $$;

create or replace function intelligence.fw_stale(p_tenant uuid, p_key text, p_sugg jsonb)
returns setof uuid language sql stable security definer set search_path = '' as $$
  select i.id from intelligence.framework_items i
  where i.tenant_id = p_tenant and i.framework = p_key and p_key in ('bcg','ge_nine_box')
    and intelligence.fw_is_auto(p_key, i.note, i.extra)
    and not exists (select 1 from jsonb_array_elements(p_sugg) s
                    where s->>'title' = i.title and (s->>'score')::numeric is not distinct from i.score
                      and (s->>'score2')::numeric is not distinct from i.score2) $$;

create or replace function analytics.framework(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); c intelligence.framework_catalog; sugg jsonb;
begin
  select * into c from intelligence.framework_catalog where key = p_key;
  if c.key is null then raise exception 'No such framework' using errcode = 'P0002'; end if;
  sugg := case when p_key in ('bcg','ge_nine_box') then intelligence.framework_suggest_lines(p_tenant, p_key)
               else intelligence.framework_suggest(p_tenant, p_key) end;
  return jsonb_build_object('key', c.key, 'family', c.family, 'name', c.name, 'purpose', c.purpose, 'how', c.how, 'layout', c.layout,
    'sections', c.sections, 'x_label', c.x_label, 'y_label', c.y_label, 'x_mid', c.x_mid, 'y_mid', c.y_mid,
    'base', coalesce(accounting.base_currency(p_tenant), 'USD'), 'can_edit', v_role in ('owner','admin','accountant'),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'section', i.section, 'parent_id', i.parent_id, 'title', i.title,
        'note', i.note, 'score', i.score, 'score2', i.score2, 'extra', i.extra, 'updated_at', i.updated_at) order by i.sort, i.created_at)
      from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = p_key), '[]'::jsonb),
    'suggestions', sugg,
    'stale', (select count(*) from intelligence.fw_stale(p_tenant, p_key, sugg)));
end $$;

create or replace function analytics.framework_refresh_auto(p_tenant uuid, p_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); sugg jsonb; n_del int; n_add int := 0; s jsonb;
begin
  if v_role not in ('owner','admin','accountant') then raise exception 'Only the owner, admins and accountants can edit frameworks' using errcode = '42501'; end if;
  if p_key not in ('bcg','ge_nine_box') then raise exception 'Nothing to refresh on this framework'; end if;
  sugg := intelligence.framework_suggest_lines(p_tenant, p_key);
  delete from intelligence.framework_items where id in (select intelligence.fw_stale(p_tenant, p_key, sugg));
  get diagnostics n_del = row_count;
  for s in select value from jsonb_array_elements(sugg) loop
    continue when exists (select 1 from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = p_key and i.title = s->>'title');
    insert into intelligence.framework_items (tenant_id, framework, section, title, note, score, score2, extra, sort, created_by, updated_by)
    values (p_tenant, p_key, s->>'section', left(s->>'title', 300), left(s->>'note', 2000), (s->>'score')::numeric, (s->>'score2')::numeric,
            coalesce(s->'extra', '{}'::jsonb) || '{"auto":true}'::jsonb,
            coalesce((select max(sort) + 1 from intelligence.framework_items where tenant_id = p_tenant and framework = p_key), 0), auth.uid(), auth.uid());
    n_add := n_add + 1;
  end loop;
  return jsonb_build_object('removed', n_del, 'added', n_add);
end $$;

revoke all on function analytics.framework_refresh_auto(uuid,text) from public, anon;
grant execute on function analytics.framework_refresh_auto(uuid,text) to authenticated;
revoke all on function intelligence.fw_is_auto(text,text,jsonb) from public, anon, authenticated;
revoke all on function intelligence.fw_stale(uuid,text,jsonb) from public, anon, authenticated;
notify pgrst, 'reload schema';
