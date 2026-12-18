-- 8479: Knowledge base databases (Notion / Confluence style). A database is a docs.kb_pages row with kind 'database'.
--   * docs.kb_db_fields: the columns of a database (up to 50), typed: text, number, date, select, multi_select, person,
--     checkbox, url, email, status, page (another KB page), erp (customer / supplier / item / project), created_by,
--     created_at, edited_by, edited_at. Created / edited fields read the row's own columns, nothing is stored for them.
--   * docs.kb_db_rows: the rows (up to 10,000 per database). values = { field id: value }. A row can get its own KB page
--     (row_page_id) for long text.
--   * docs.kb_db_views: saved views per database: table, board, calendar, list, gallery, each with filters, sorts,
--     group-by and visible fields in config.
-- Reading goes through docs.kb_readable (member, page roles, space view roles); every change needs edit rights on the
-- database page (docs.kb_require_page_edit, which covers editor role, space edit roles and page restrictions).
-- ERP record names are only returned when the viewer may see that module (docs.kb_embed_can, 8476).
-- Rules only, no AI. Additive: one column + check on docs.kb_pages, three new tables, new functions.
-- Undo: supabase/rollback/8479_kb_databases_down.sql

-- ---------- page kind (the whiteboard build, 8478, writes the identical statements) ----------

alter table docs.kb_pages add column if not exists kind text not null default 'page';
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'kb_pages_kind_check' and conrelid = 'docs.kb_pages'::regclass) then
    alter table docs.kb_pages add constraint kb_pages_kind_check check (kind in ('page', 'whiteboard', 'database'));
  end if;
end $$;

-- ---------- tables ----------

create table if not exists docs.kb_db_fields (
  id uuid primary key default gen_random_uuid(),
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 80),
  type text not null check (type in ('text', 'number', 'date', 'select', 'multi_select', 'person', 'checkbox', 'url', 'email',
    'status', 'page', 'erp', 'created_by', 'created_at', 'edited_by', 'edited_at')),
  options jsonb not null default '{}'::jsonb check (jsonb_typeof(options) = 'object' and octet_length(options::text) <= 20000),
  position integer not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists kb_db_fields_page_idx on docs.kb_db_fields (page_id, position);
create index if not exists kb_db_fields_tenant_idx on docs.kb_db_fields (tenant_id);

create table if not exists docs.kb_db_rows (
  id uuid primary key default gen_random_uuid(),
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  "values" jsonb not null default '{}'::jsonb check (jsonb_typeof("values") = 'object' and octet_length("values"::text) <= 40000),
  position double precision not null default 0,
  row_page_id uuid references docs.kb_pages(id) on delete set null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);
create index if not exists kb_db_rows_page_idx on docs.kb_db_rows (page_id, position);
create index if not exists kb_db_rows_tenant_idx on docs.kb_db_rows (tenant_id);
create index if not exists kb_db_rows_row_page_idx on docs.kb_db_rows (row_page_id);
create index if not exists kb_db_rows_created_by_idx on docs.kb_db_rows (created_by);
create index if not exists kb_db_rows_updated_by_idx on docs.kb_db_rows (updated_by);

create table if not exists docs.kb_db_views (
  id uuid primary key default gen_random_uuid(),
  page_id uuid not null references docs.kb_pages(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 80),
  type text not null default 'table' check (type in ('table', 'board', 'calendar', 'list', 'gallery')),
  config jsonb not null default '{}'::jsonb check (jsonb_typeof(config) = 'object' and octet_length(config::text) <= 20000),
  position integer not null default 0,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists kb_db_views_page_idx on docs.kb_db_views (page_id, position);
create index if not exists kb_db_views_tenant_idx on docs.kb_db_views (tenant_id);
create index if not exists kb_db_views_created_by_idx on docs.kb_db_views (created_by);

-- Only the functions below touch these tables
alter table docs.kb_db_fields enable row level security;
alter table docs.kb_db_rows enable row level security;
alter table docs.kb_db_views enable row level security;
revoke all on docs.kb_db_fields, docs.kb_db_rows, docs.kb_db_views from public, anon, authenticated;

-- ---------- internal helpers ----------

create or replace function docs.kb_db_max_fields() returns integer language sql immutable set search_path to '' as $$ select 50 $$;
create or replace function docs.kb_db_max_rows() returns integer language sql immutable set search_path to '' as $$ select 10000 $$;
create or replace function docs.kb_db_max_views() returns integer language sql immutable set search_path to '' as $$ select 30 $$;

-- The database page, if the caller may read it
create or replace function docs.kb_db_page(p_tenant uuid, p_page uuid)
returns docs.kb_pages language plpgsql stable security definer set search_path to '' as $$
declare v_page docs.kb_pages := docs.kb_readable(p_tenant, p_page);
begin
  if v_page.kind <> 'database' then raise exception 'That page is not a database'; end if;
  return v_page;
end $$;

-- The database page, if the caller may change it
create or replace function docs.kb_db_edit(p_tenant uuid, p_page uuid)
returns docs.kb_pages language plpgsql stable security definer set search_path to '' as $$
declare v_page docs.kb_pages := docs.kb_db_page(p_tenant, p_page);
begin
  perform docs.kb_require_page_edit(p_tenant, p_page);
  if v_page.archived_at is not null then raise exception 'This database is archived. Bring it back to change it.'; end if;
  return v_page;
end $$;

-- Keep only values for this database's own stored fields; drop empty ones
create or replace function docs.kb_db_clean_values(p_page uuid, p_values jsonb)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb)
  from jsonb_each(case when jsonb_typeof(p_values) = 'object' then p_values else '{}'::jsonb end) e
  join docs.kb_db_fields f on f.id::text = e.key and f.page_id = p_page
  where f.type not in ('created_by', 'created_at', 'edited_by', 'edited_at')
    and e.value <> 'null'::jsonb and e.value <> '""'::jsonb and e.value <> '[]'::jsonb;
$$;

create or replace function docs.kb_db_row_json(r docs.kb_db_rows)
returns jsonb language sql stable set search_path to '' as $$
  select jsonb_build_object('id', r.id, 'values', r."values", 'position', r.position, 'row_page_id', r.row_page_id,
    'created_by', r.created_by, 'created_at', r.created_at, 'updated_by', r.updated_by, 'updated_at', r.updated_at);
$$;

-- Starter fields and views for a new database
create or replace function docs.kb_db_seed(p_tenant uuid, p_page uuid, p_template text)
returns void language plpgsql security definer set search_path to '' as $$
declare
  v_fields jsonb;
  v_status jsonb := jsonb_build_object('choices', jsonb_build_array(
    jsonb_build_object('id', 'todo', 'label', 'To do', 'color', 'grey'),
    jsonb_build_object('id', 'doing', 'label', 'In progress', 'color', 'blue'),
    jsonb_build_object('id', 'done', 'label', 'Done', 'color', 'green')));
  f jsonb;
  v_pos integer := 0;
  v_ids jsonb := '{}'::jsonb;
  v_id uuid;
begin
  v_fields := case p_template
    when 'tasks' then jsonb_build_array(
      jsonb_build_object('name', 'Task', 'type', 'text'),
      jsonb_build_object('name', 'Status', 'type', 'status', 'options', v_status),
      jsonb_build_object('name', 'Owner', 'type', 'person'),
      jsonb_build_object('name', 'Due', 'type', 'date'),
      jsonb_build_object('name', 'Priority', 'type', 'select', 'options', jsonb_build_object('choices', jsonb_build_array(
        jsonb_build_object('id', 'high', 'label', 'High', 'color', 'red'),
        jsonb_build_object('id', 'medium', 'label', 'Medium', 'color', 'yellow'),
        jsonb_build_object('id', 'low', 'label', 'Low', 'color', 'grey')))),
      jsonb_build_object('name', 'Project', 'type', 'erp', 'options', jsonb_build_object('record', 'project')))
    when 'contacts' then jsonb_build_array(
      jsonb_build_object('name', 'Name', 'type', 'text'),
      jsonb_build_object('name', 'Company', 'type', 'erp', 'options', jsonb_build_object('record', 'customer')),
      jsonb_build_object('name', 'Email', 'type', 'email'),
      jsonb_build_object('name', 'Stage', 'type', 'status', 'options', jsonb_build_object('choices', jsonb_build_array(
        jsonb_build_object('id', 'lead', 'label', 'Lead', 'color', 'grey'),
        jsonb_build_object('id', 'talking', 'label', 'Talking', 'color', 'blue'),
        jsonb_build_object('id', 'won', 'label', 'Won', 'color', 'green'),
        jsonb_build_object('id', 'lost', 'label', 'Lost', 'color', 'red')))),
      jsonb_build_object('name', 'Deal size', 'type', 'number', 'options', jsonb_build_object('format', 'money')),
      jsonb_build_object('name', 'Next call', 'type', 'date'),
      jsonb_build_object('name', 'Owner', 'type', 'person'))
    when 'content' then jsonb_build_array(
      jsonb_build_object('name', 'Title', 'type', 'text'),
      jsonb_build_object('name', 'Publish on', 'type', 'date'),
      jsonb_build_object('name', 'Status', 'type', 'status', 'options', v_status),
      jsonb_build_object('name', 'Channel', 'type', 'multi_select', 'options', jsonb_build_object('choices', jsonb_build_array(
        jsonb_build_object('id', 'blog', 'label', 'Blog', 'color', 'purple'),
        jsonb_build_object('id', 'email', 'label', 'Email', 'color', 'blue'),
        jsonb_build_object('id', 'social', 'label', 'Social', 'color', 'green')))),
      jsonb_build_object('name', 'Writer', 'type', 'person'),
      jsonb_build_object('name', 'Link', 'type', 'url'))
    when 'meetings' then jsonb_build_array(
      jsonb_build_object('name', 'Meeting', 'type', 'text'),
      jsonb_build_object('name', 'Date', 'type', 'date'),
      jsonb_build_object('name', 'Type', 'type', 'select', 'options', jsonb_build_object('choices', jsonb_build_array(
        jsonb_build_object('id', 'team', 'label', 'Team', 'color', 'blue'),
        jsonb_build_object('id', 'client', 'label', 'Client', 'color', 'green'),
        jsonb_build_object('id', 'one', 'label', 'One to one', 'color', 'purple')))),
      jsonb_build_object('name', 'Run by', 'type', 'person'),
      jsonb_build_object('name', 'Notes page', 'type', 'page'),
      jsonb_build_object('name', 'Actions done', 'type', 'checkbox'))
    else jsonb_build_array(
      jsonb_build_object('name', 'Name', 'type', 'text'),
      jsonb_build_object('name', 'Notes', 'type', 'text'),
      jsonb_build_object('name', 'Done', 'type', 'checkbox'))
  end;
  for f in select * from jsonb_array_elements(v_fields) loop
    insert into docs.kb_db_fields (page_id, tenant_id, name, type, options, position)
    values (p_page, p_tenant, f->>'name', f->>'type', coalesce(f->'options', '{}'::jsonb), v_pos)
    returning id into v_id;
    v_ids := v_ids || jsonb_build_object(f->>'name', v_id);
    v_pos := v_pos + 1;
  end loop;
  insert into docs.kb_db_views (page_id, tenant_id, name, type, config, position, created_by)
  values (p_page, p_tenant, 'All', 'table', '{}'::jsonb, 0, auth.uid());
  if p_template in ('tasks', 'content') then
    insert into docs.kb_db_views (page_id, tenant_id, name, type, config, position, created_by)
    values (p_page, p_tenant, 'Board', 'board', jsonb_build_object('group_by', v_ids->>'Status'), 1, auth.uid());
  end if;
  if p_template = 'contacts' then
    insert into docs.kb_db_views (page_id, tenant_id, name, type, config, position, created_by)
    values (p_page, p_tenant, 'Pipeline', 'board', jsonb_build_object('group_by', v_ids->>'Stage'), 1, auth.uid());
  end if;
  if p_template in ('content', 'meetings', 'tasks') then
    insert into docs.kb_db_views (page_id, tenant_id, name, type, config, position, created_by)
    values (p_page, p_tenant, 'Calendar', 'calendar',
      jsonb_build_object('date_field', coalesce(v_ids->>'Publish on', v_ids->>'Date', v_ids->>'Due')), 2, auth.uid());
  end if;
end $$;

-- ---------- callable functions ----------

-- Make a new database page. p_template: blank | tasks | contacts | content | meetings
create or replace function docs.kb_db_create(p_tenant uuid, p_title text, p_icon text default '', p_parent uuid default null,
  p_space uuid default null, p_template text default 'blank')
returns uuid language plpgsql security definer set search_path to '' as $$
declare
  v_id uuid;
  v_title text := left(btrim(coalesce(p_title, '')), 200);
  v_space uuid := p_space;
  v_roles text[] := '{}';
begin
  perform docs.require_editor(p_tenant);
  if v_title = '' then raise exception 'Give the database a name'; end if;
  if p_parent is not null then
    select space_id, roles into v_space, v_roles from docs.kb_readable(p_tenant, p_parent);
  elsif v_space is not null and not exists (select 1 from docs.kb_spaces where id = v_space and tenant_id = p_tenant) then
    raise exception 'That space was not found';
  end if;
  -- the page trigger checks edit rights on the parent page
  insert into docs.kb_pages (tenant_id, parent_id, space_id, kind, title, icon, body_html, body_text, roles, position, created_by, updated_by)
  values (p_tenant, p_parent, v_space, 'database', v_title, left(coalesce(p_icon, ''), 16), '', '', coalesce(v_roles, '{}'),
    (select coalesce(max(position), 0) + 1 from docs.kb_pages where tenant_id = p_tenant and parent_id is not distinct from p_parent),
    auth.uid(), auth.uid())
  returning id into v_id;
  perform docs.kb_db_seed(p_tenant, v_id,
    case when p_template in ('tasks', 'contacts', 'content', 'meetings') then p_template else 'blank' end);
  return v_id;
end $$;

-- Everything needed to show a database: fields, views, rows, plus names for linked pages and ERP records
-- the caller may see. ERP records in modules the caller cannot see come back as "denied".
create or replace function docs.kb_db_get(p_tenant uuid, p_page uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_page docs.kb_pages := docs.kb_db_page(p_tenant, p_page);
  v_fields jsonb;
  v_rows jsonb;
  v_pages jsonb;
  v_erp jsonb := '{}'::jsonb;
  v_can_acc boolean := docs.kb_embed_can(p_tenant, 'accounting');
  v_can_inv boolean := docs.kb_embed_can(p_tenant, 'inventory');
  v_can_proj boolean := docs.kb_embed_can(p_tenant, 'projects');
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'name', f.name, 'type', f.type, 'options', f.options, 'position', f.position)
    order by f.position, f.created_at), '[]'::jsonb) into v_fields
  from docs.kb_db_fields f where f.page_id = p_page;

  select coalesce(jsonb_agg(docs.kb_db_row_json(r) order by r.position, r.created_at), '[]'::jsonb) into v_rows
  from (select * from docs.kb_db_rows where page_id = p_page order by position, created_at limit docs.kb_db_max_rows()) r;

  -- linked KB pages the caller can read
  select coalesce(jsonb_object_agg(p.id, jsonb_build_object('title', p.title, 'icon', p.icon)), '{}'::jsonb) into v_pages
  from docs.kb_pages p
  where p.tenant_id = p_tenant and p.deleted_at is null and docs.roles_allow(p_tenant, p.roles)
    and docs.kb_space_viewable(p_tenant, p.space_id)
    and p.id in (
      select (e.value #>> '{}')::uuid from docs.kb_db_rows r
      join docs.kb_db_fields f on f.page_id = r.page_id and f.type = 'page'
      cross join lateral jsonb_each(r."values") e
      where r.page_id = p_page and e.key = f.id::text and (e.value #>> '{}') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      union select r.row_page_id from docs.kb_db_rows r where r.page_id = p_page and r.row_page_id is not null);

  -- linked ERP records: names only for modules the caller may see
  with refs as (
    select distinct coalesce(f.options->>'record', '') as kind, (e.value #>> '{}')::uuid as id
    from docs.kb_db_rows r
    join docs.kb_db_fields f on f.page_id = r.page_id and f.type = 'erp'
    cross join lateral jsonb_each(r."values") e
    where r.page_id = p_page and e.key = f.id::text and (e.value #>> '{}') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  )
  select coalesce(jsonb_object_agg(x.id, x.v), '{}'::jsonb) into v_erp from (
    select refs.id, case
      when refs.kind = 'customer' then case when v_can_acc then to_jsonb((select name from accounting.customers c where c.id = refs.id and c.tenant_id = p_tenant)) else '"denied"'::jsonb end
      when refs.kind = 'supplier' then case when v_can_acc then to_jsonb((select name from accounting.vendors s where s.id = refs.id and s.tenant_id = p_tenant)) else '"denied"'::jsonb end
      when refs.kind = 'item' then case when v_can_inv then to_jsonb((select name from inventory.items i where i.id = refs.id and i.tenant_id = p_tenant)) else '"denied"'::jsonb end
      when refs.kind = 'project' then case when v_can_proj then to_jsonb((select name from projects.projects pr where pr.id = refs.id and pr.tenant_id = p_tenant)) else '"denied"'::jsonb end
      else '"denied"'::jsonb end as v
    from refs) x;

  return jsonb_build_object(
    'page', jsonb_build_object('id', v_page.id, 'title', v_page.title, 'icon', v_page.icon, 'updated_at', v_page.updated_at,
      'archived', v_page.archived_at is not null),
    'can_edit', v_page.archived_at is null and docs.kb_user_can_edit(p_tenant, p_page, auth.uid())
      and coalesce((select role from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid()) in ('owner', 'admin', 'accountant'), false),
    'fields', v_fields,
    'views', (select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'type', v.type, 'config', v.config)
      order by v.position, v.created_at), '[]'::jsonb) from docs.kb_db_views v where v.page_id = p_page),
    'rows', v_rows,
    'total', (select count(*) from docs.kb_db_rows where page_id = p_page),
    'pages', v_pages,
    'erp', v_erp,
    'limits', jsonb_build_object('fields', docs.kb_db_max_fields(), 'rows', docs.kb_db_max_rows(), 'views', docs.kb_db_max_views()));
end $$;

-- Add (p_field null) or change a field
create or replace function docs.kb_db_field_save(p_tenant uuid, p_page uuid, p_field uuid, p_name text, p_type text, p_options jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_name text := left(btrim(coalesce(p_name, '')), 80);
  v_opts jsonb := case when jsonb_typeof(p_options) = 'object' then p_options else '{}'::jsonb end;
  v_old docs.kb_db_fields;
  v_id uuid;
begin
  perform docs.kb_db_edit(p_tenant, p_page);
  if v_name = '' then raise exception 'Give the field a name'; end if;
  if p_type = 'erp' and coalesce(v_opts->>'record', '') not in ('customer', 'supplier', 'item', 'project') then
    raise exception 'Choose which kind of record this field links to';
  end if;
  if p_field is null then
    if (select count(*) from docs.kb_db_fields where page_id = p_page) >= docs.kb_db_max_fields() then
      raise exception 'A database can have up to % fields', docs.kb_db_max_fields();
    end if;
    insert into docs.kb_db_fields (page_id, tenant_id, name, type, options, position)
    values (p_page, p_tenant, v_name, p_type, v_opts,
      (select coalesce(max(position), -1) + 1 from docs.kb_db_fields where page_id = p_page))
    returning id into v_id;
  else
    select * into v_old from docs.kb_db_fields where id = p_field and page_id = p_page for update;
    if not found then raise exception 'That field was not found'; end if;
    update docs.kb_db_fields set name = v_name, type = p_type, options = v_opts where id = p_field;
    -- a new type means old values no longer fit
    if v_old.type <> p_type then
      update docs.kb_db_rows set "values" = "values" - p_field::text where page_id = p_page and "values" ? p_field::text;
    end if;
    v_id := p_field;
  end if;
  update docs.kb_pages set updated_at = now() where id = p_page;
  return (select jsonb_build_object('id', f.id, 'name', f.name, 'type', f.type, 'options', f.options, 'position', f.position)
    from docs.kb_db_fields f where f.id = v_id);
end $$;

create or replace function docs.kb_db_field_delete(p_tenant uuid, p_page uuid, p_field uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform docs.kb_db_edit(p_tenant, p_page);
  if (select count(*) from docs.kb_db_fields where page_id = p_page) <= 1 then raise exception 'A database needs at least one field'; end if;
  delete from docs.kb_db_fields where id = p_field and page_id = p_page;
  if not found then raise exception 'That field was not found'; end if;
  update docs.kb_db_rows set "values" = "values" - p_field::text where page_id = p_page and "values" ? p_field::text;
end $$;

-- Put the fields in this order
create or replace function docs.kb_db_fields_order(p_tenant uuid, p_page uuid, p_ids uuid[])
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform docs.kb_db_edit(p_tenant, p_page);
  update docs.kb_db_fields f set position = x.n - 1
  from unnest(p_ids) with ordinality as x(id, n)
  where f.id = x.id and f.page_id = p_page;
end $$;

-- Add (p_row null) or change a row. p_values is a patch: only the fields given change; null clears a field.
-- p_base is the updated_at the editor started from: if someone else saved after it, nothing is saved and the
-- current row comes back with conflict = true.
create or replace function docs.kb_db_row_save(p_tenant uuid, p_page uuid, p_row uuid, p_values jsonb,
  p_base timestamptz default null, p_position double precision default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_row docs.kb_db_rows;
  v_patch jsonb := case when jsonb_typeof(p_values) = 'object' then p_values else '{}'::jsonb end;
  v_clear text[];
begin
  perform docs.kb_db_edit(p_tenant, p_page);
  select coalesce(array_agg(key), '{}') into v_clear from jsonb_each(v_patch)
    where value = 'null'::jsonb or value = '""'::jsonb or value = '[]'::jsonb;
  if p_row is null then
    if (select count(*) from docs.kb_db_rows where page_id = p_page) >= docs.kb_db_max_rows() then
      raise exception 'A database can have up to % rows', docs.kb_db_max_rows();
    end if;
    insert into docs.kb_db_rows (page_id, tenant_id, "values", position, created_by, updated_by)
    values (p_page, p_tenant, docs.kb_db_clean_values(p_page, v_patch),
      coalesce(p_position, (select coalesce(max(position), 0) + 1 from docs.kb_db_rows where page_id = p_page)), auth.uid(), auth.uid())
    returning * into v_row;
  else
    select * into v_row from docs.kb_db_rows where id = p_row and page_id = p_page for update;
    if not found then raise exception 'That row was deleted by someone else'; end if;
    if p_base is not null and v_row.updated_at > p_base and v_row.updated_by is distinct from auth.uid() then
      return docs.kb_db_row_json(v_row) || jsonb_build_object('conflict', true, 'changed_by', coalesce(docs.sop_person(v_row.updated_by), 'Someone'));
    end if;
    update docs.kb_db_rows set
      "values" = docs.kb_db_clean_values(p_page, ("values" - v_clear) || v_patch),
      position = coalesce(p_position, position),
      updated_by = auth.uid(), updated_at = now()
    where id = p_row returning * into v_row;
  end if;
  return docs.kb_db_row_json(v_row);
end $$;

-- Add many rows at once (CSV import): p_rows is a list of { field id: value }. Up to 2,000 per call.
create or replace function docs.kb_db_rows_import(p_tenant uuid, p_page uuid, p_rows jsonb)
returns integer language plpgsql security definer set search_path to '' as $$
declare
  v_have integer;
  v_count integer;
  v_start double precision;
begin
  perform docs.kb_db_edit(p_tenant, p_page);
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'Nothing to import'; end if;
  if jsonb_array_length(p_rows) > 2000 then raise exception 'Import up to 2,000 rows at a time'; end if;
  select count(*), coalesce(max(position), 0) into v_have, v_start from docs.kb_db_rows where page_id = p_page;
  if v_have + jsonb_array_length(p_rows) > docs.kb_db_max_rows() then
    raise exception 'This would go over % rows. There is room for % more.', docs.kb_db_max_rows(), docs.kb_db_max_rows() - v_have;
  end if;
  insert into docs.kb_db_rows (page_id, tenant_id, "values", position, created_by, updated_by)
  select p_page, p_tenant, docs.kb_db_clean_values(p_page, e.value), v_start + e.n, auth.uid(), auth.uid()
  from jsonb_array_elements(p_rows) with ordinality as e(value, n);
  get diagnostics v_count = row_count;
  update docs.kb_pages set updated_at = now() where id = p_page;
  return v_count;
end $$;

create or replace function docs.kb_db_rows_delete(p_tenant uuid, p_page uuid, p_rows uuid[])
returns integer language plpgsql security definer set search_path to '' as $$
declare v_count integer;
begin
  perform docs.kb_db_edit(p_tenant, p_page);
  delete from docs.kb_db_rows where page_id = p_page and id = any (p_rows);
  get diagnostics v_count = row_count;
  return v_count;
end $$;

-- Give a row its own knowledge base page (inside the database page), or return the one it has
create or replace function docs.kb_db_row_page(p_tenant uuid, p_page uuid, p_row uuid, p_title text)
returns uuid language plpgsql security definer set search_path to '' as $$
declare
  v_db docs.kb_pages := docs.kb_db_edit(p_tenant, p_page);
  v_row docs.kb_db_rows;
  v_id uuid;
begin
  select * into v_row from docs.kb_db_rows where id = p_row and page_id = p_page for update;
  if not found then raise exception 'That row was not found'; end if;
  if v_row.row_page_id is not null and exists (select 1 from docs.kb_pages where id = v_row.row_page_id and deleted_at is null) then
    return v_row.row_page_id;
  end if;
  insert into docs.kb_pages (tenant_id, parent_id, space_id, title, icon, body_html, body_text, roles, position, created_by, updated_by)
  values (p_tenant, p_page, v_db.space_id, coalesce(nullif(left(btrim(coalesce(p_title, '')), 200), ''), 'Untitled row'), '', '', '',
    v_db.roles, (select coalesce(max(position), 0) + 1 from docs.kb_pages where parent_id = p_page), auth.uid(), auth.uid())
  returning id into v_id;
  update docs.kb_db_rows set row_page_id = v_id where id = p_row;
  return v_id;
end $$;

-- Add (p_view null) or change a saved view
create or replace function docs.kb_db_view_save(p_tenant uuid, p_page uuid, p_view uuid, p_name text, p_type text, p_config jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_name text := left(btrim(coalesce(p_name, '')), 80);
  v_conf jsonb := case when jsonb_typeof(p_config) = 'object' then p_config else '{}'::jsonb end;
  v_id uuid;
begin
  perform docs.kb_db_edit(p_tenant, p_page);
  if v_name = '' then raise exception 'Give the view a name'; end if;
  if p_view is null then
    if (select count(*) from docs.kb_db_views where page_id = p_page) >= docs.kb_db_max_views() then
      raise exception 'A database can have up to % views', docs.kb_db_max_views();
    end if;
    insert into docs.kb_db_views (page_id, tenant_id, name, type, config, position, created_by)
    values (p_page, p_tenant, v_name, p_type, v_conf,
      (select coalesce(max(position), -1) + 1 from docs.kb_db_views where page_id = p_page), auth.uid())
    returning id into v_id;
  else
    update docs.kb_db_views set name = v_name, type = p_type, config = v_conf where id = p_view and page_id = p_page
    returning id into v_id;
    if v_id is null then raise exception 'That view was not found'; end if;
  end if;
  return (select jsonb_build_object('id', v.id, 'name', v.name, 'type', v.type, 'config', v.config) from docs.kb_db_views v where v.id = v_id);
end $$;

create or replace function docs.kb_db_view_delete(p_tenant uuid, p_page uuid, p_view uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform docs.kb_db_edit(p_tenant, p_page);
  if (select count(*) from docs.kb_db_views where page_id = p_page) <= 1 then raise exception 'A database needs at least one view'; end if;
  delete from docs.kb_db_views where id = p_view and page_id = p_page;
end $$;

-- Databases the caller can read (for the "insert a database" picker)
create or replace function docs.kb_db_list(p_tenant uuid, p_q text default '')
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_like text := '%' || replace(replace(replace(left(coalesce(btrim(p_q), ''), 80), '\', '\\'), '%', '\%'), '_', '\_') || '%';
begin
  perform docs.require_member(p_tenant);
  return (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
    select p.id, p.title, p.icon,
      (select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'type', v.type) order by v.position), '[]'::jsonb)
         from docs.kb_db_views v where v.page_id = p.id) as views
    from docs.kb_pages p
    where p.tenant_id = p_tenant and p.kind = 'database' and p.deleted_at is null
      and docs.roles_allow(p_tenant, p.roles) and docs.kb_space_viewable(p_tenant, p.space_id) and p.title ilike v_like
    order by p.title limit 20) x);
end $$;

revoke all on function docs.kb_db_max_fields(), docs.kb_db_max_rows(), docs.kb_db_max_views(), docs.kb_db_page(uuid, uuid),
  docs.kb_db_edit(uuid, uuid), docs.kb_db_clean_values(uuid, jsonb), docs.kb_db_row_json(docs.kb_db_rows), docs.kb_db_seed(uuid, uuid, text)
  from public, anon, authenticated;
revoke all on function docs.kb_db_create(uuid, text, text, uuid, uuid, text), docs.kb_db_get(uuid, uuid),
  docs.kb_db_field_save(uuid, uuid, uuid, text, text, jsonb), docs.kb_db_field_delete(uuid, uuid, uuid),
  docs.kb_db_fields_order(uuid, uuid, uuid[]), docs.kb_db_row_save(uuid, uuid, uuid, jsonb, timestamptz, double precision),
  docs.kb_db_rows_import(uuid, uuid, jsonb), docs.kb_db_rows_delete(uuid, uuid, uuid[]), docs.kb_db_row_page(uuid, uuid, uuid, text),
  docs.kb_db_view_save(uuid, uuid, uuid, text, text, jsonb), docs.kb_db_view_delete(uuid, uuid, uuid), docs.kb_db_list(uuid, text)
  from public, anon;
grant execute on function docs.kb_db_create(uuid, text, text, uuid, uuid, text), docs.kb_db_get(uuid, uuid),
  docs.kb_db_field_save(uuid, uuid, uuid, text, text, jsonb), docs.kb_db_field_delete(uuid, uuid, uuid),
  docs.kb_db_fields_order(uuid, uuid, uuid[]), docs.kb_db_row_save(uuid, uuid, uuid, jsonb, timestamptz, double precision),
  docs.kb_db_rows_import(uuid, uuid, jsonb), docs.kb_db_rows_delete(uuid, uuid, uuid[]), docs.kb_db_row_page(uuid, uuid, uuid, text),
  docs.kb_db_view_save(uuid, uuid, uuid, text, text, jsonb), docs.kb_db_view_delete(uuid, uuid, uuid), docs.kb_db_list(uuid, text)
  to authenticated;

notify pgrst, 'reload schema';
