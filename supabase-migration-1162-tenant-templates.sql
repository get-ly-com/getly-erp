-- 1162: the company's own copies of templates (Templates page).
-- Ready-made templates come from core.my_templates; a manager can save an edited copy,
-- which then shows instead of the ready-made one. Reset deletes the copy.

create table if not exists core.tenant_templates (
  tenant_id  uuid not null,
  module_key text not null,
  kind       text not null,
  key        text not null,
  title      text not null check (length(title) between 1 and 200),
  body       jsonb not null check (jsonb_typeof(body) = 'object' and length(body::text) <= 20000),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, module_key, kind, key)
);
alter table core.tenant_templates enable row level security;
revoke all on core.tenant_templates from public, anon, authenticated;

-- Everything the Templates page needs in one call.
create or replace function core.templates_page(p_tenant uuid, p_module text default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_code text; v_name text; v_items jsonb;
begin
  perform accounting.require_member(p_tenant);
  select c.primary_code into v_code from core.tenant_classification c where c.tenant_id = p_tenant;
  if v_code is null then
    select x.code into v_code from core.tenant_industry ti
      join core.industry_taxonomy x on x.pack = ti.code where ti.tenant_id = p_tenant order by x.level, x.sort limit 1;
  end if;
  select name into v_name from core.industry_taxonomy where code = v_code;

  select coalesce(jsonb_agg(jsonb_build_object(
      'module', t.module_key, 'module_name', coalesce(m.name, t.module_key), 'path', m.path,
      'kind', t.kind, 'key', t.key,
      'title', coalesce(s.title, t.title), 'body', coalesce(s.body, t.body),
      'source', t.source, 'saved', s.key is not null, 'saved_at', s.updated_at)
      order by coalesce(m.name, t.module_key), t.kind, t.title), '[]')
    into v_items
    from core.my_templates(p_tenant, p_module) t
    left join explain.modules m on m.key = t.module_key
    left join core.tenant_templates s on s.tenant_id = p_tenant and s.module_key = t.module_key and s.kind = t.kind and s.key = t.key;

  return jsonb_build_object('trade', v_name, 'code', v_code,
    'can_edit', accounting.is_manager_bool(p_tenant),
    'items', v_items);
end $$;

-- Manager check without raising
create or replace function accounting.is_manager_bool(p_tenant uuid)
returns boolean language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  return true;
exception when others then return false;
end $$;

create or replace function core.save_template(p_tenant uuid, p_module text, p_kind text, p_key text, p_title text, p_body jsonb)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  if not exists (select 1 from core.module_templates where module_key = p_module and kind = p_kind and key = p_key) then
    raise exception 'Unknown template';
  end if;
  insert into core.tenant_templates(tenant_id, module_key, kind, key, title, body, updated_by)
  values (p_tenant, p_module, p_kind, p_key, btrim(p_title), p_body, auth.uid())
  on conflict (tenant_id, module_key, kind, key)
  do update set title = excluded.title, body = excluded.body, updated_by = excluded.updated_by, updated_at = now();
end $$;

create or replace function core.reset_template(p_tenant uuid, p_module text, p_kind text, p_key text)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  delete from core.tenant_templates where tenant_id = p_tenant and module_key = p_module and kind = p_kind and key = p_key;
end $$;

revoke all on function core.templates_page(uuid, text), core.save_template(uuid, text, text, text, text, jsonb),
  core.reset_template(uuid, text, text, text), accounting.is_manager_bool(uuid) from public;
grant execute on function core.templates_page(uuid, text), core.save_template(uuid, text, text, text, text, jsonb),
  core.reset_template(uuid, text, text, text) to authenticated;
