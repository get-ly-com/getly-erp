-- 8980: Spreadsheets inside Documents. A company can write, organise, link and share worksheets in the app.
--   * docs.sheets          one row per spreadsheet; content is the editor's own JSON (sheets -> cells), max 5 MB
--   * docs.sheet_folders   folder tree, any depth up to 8
--   * docs.sheet_links     the records a spreadsheet belongs to: contract, proposal (quote), estimate, project,
--                          invoice, expense, lead
--   * docs.sheet_shares    staff it is shared with, to view or to edit
--   * docs.sheet_clients   customers who see it in the client portal (read only)
--   * docs.sheet_embeds    secret links that show it on a web page (read only). Only the sha256 is stored
--   * docs.sheet_versions  earlier versions, last 30, so any save can be undone
--   * docs.sheet_settings  share alerts and the email wording, whether embeds are allowed
--
-- Who can see one: its owner, people it is shared with, everyone when it is set to "company", and company
-- owners and admins (the same rule as Documents). Who can change it: its owner, people given edit, everyone who is
-- not a viewer when company access is "edit", and company owners and admins. Viewers never change anything.
-- The Access layer (docs.view / docs.edit) is asked every time. A linked record's name is only shown to people
-- who can see that record itself.
-- Saves carry the version they started from; a save over somebody else's newer work is refused, not merged.
-- What leaves the company (portal, embed) is values only: no formulas, no cell notes, no hidden sheets, and
-- nothing from hidden rows or columns.
-- Rules only, no AI. Additive only. NOT APPLIED: the live database needs the founder's CONFIRM.
-- Undo: supabase/rollback/8980_spreadsheets_down.sql

-- ---------- tables ----------

create table if not exists docs.sheet_folders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  parent_id uuid references docs.sheet_folders(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists sheet_folders_tenant_idx on docs.sheet_folders (tenant_id);
create index if not exists sheet_folders_parent_idx on docs.sheet_folders (parent_id);
create index if not exists sheet_folders_created_by_idx on docs.sheet_folders (created_by);

create table if not exists docs.sheets (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  folder_id uuid references docs.sheet_folders(id) on delete set null,
  name text not null check (length(btrim(name)) between 1 and 120),
  tags text[] not null default '{}' check (cardinality(tags) <= 20),
  company_access text not null default 'none' check (company_access in ('none', 'view', 'edit')),
  content jsonb not null default '[]'::jsonb check (jsonb_typeof(content) = 'array'),
  version integer not null default 1,
  owner_id uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz
);
create index if not exists sheets_tenant_idx on docs.sheets (tenant_id, updated_at desc);
create index if not exists sheets_folder_idx on docs.sheets (folder_id);
create index if not exists sheets_owner_idx on docs.sheets (owner_id);
create index if not exists sheets_updated_by_idx on docs.sheets (updated_by);

create table if not exists docs.sheet_links (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  sheet_id uuid not null references docs.sheets(id) on delete cascade,
  kind text not null check (kind in ('contract', 'proposal', 'estimate', 'project', 'invoice', 'expense', 'lead')),
  record_id uuid not null,
  created_at timestamptz not null default now(),
  primary key (sheet_id, kind, record_id)
);
create index if not exists sheet_links_record_idx on docs.sheet_links (tenant_id, kind, record_id);

create table if not exists docs.sheet_shares (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  sheet_id uuid not null references docs.sheets(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  can_edit boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (sheet_id, user_id)
);
create index if not exists sheet_shares_user_idx on docs.sheet_shares (user_id, tenant_id);
create index if not exists sheet_shares_tenant_idx on docs.sheet_shares (tenant_id);

create table if not exists docs.sheet_clients (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  sheet_id uuid not null references docs.sheets(id) on delete cascade,
  customer_id uuid not null references accounting.customers(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (sheet_id, customer_id)
);
create index if not exists sheet_clients_customer_idx on docs.sheet_clients (tenant_id, customer_id);
create index if not exists sheet_clients_customer_fk_idx on docs.sheet_clients (customer_id);

create table if not exists docs.sheet_embeds (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  sheet_id uuid not null references docs.sheets(id) on delete cascade,
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  revoked_at timestamptz
);
create index if not exists sheet_embeds_sheet_idx on docs.sheet_embeds (sheet_id);
create index if not exists sheet_embeds_tenant_idx on docs.sheet_embeds (tenant_id);
create index if not exists sheet_embeds_created_by_idx on docs.sheet_embeds (created_by);

create table if not exists docs.sheet_versions (
  sheet_id uuid not null references docs.sheets(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  version integer not null,
  content jsonb not null,
  saved_by uuid references auth.users(id) on delete set null,
  saved_at timestamptz not null,
  primary key (sheet_id, version)
);
create index if not exists sheet_versions_tenant_idx on docs.sheet_versions (tenant_id);
create index if not exists sheet_versions_saved_by_idx on docs.sheet_versions (saved_by);

create table if not exists docs.sheet_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  alert_app boolean not null default true,
  alert_email boolean not null default true,
  embeds_allowed boolean not null default true,
  email_subject text not null default '{sender} shared "{sheet}" with you' check (length(btrim(email_subject)) between 1 and 200),
  email_body text not null default E'Hello {person},\n\n{sender} shared the spreadsheet "{sheet}" with you.\n\nOpen it here: {link}\n\n{company}'
    check (length(btrim(email_body)) between 1 and 4000 and position('{link}' in email_body) > 0),
  updated_at timestamptz not null default now()
);

-- Read and written only through the functions below.
alter table docs.sheet_folders enable row level security;
alter table docs.sheets enable row level security;
alter table docs.sheet_links enable row level security;
alter table docs.sheet_shares enable row level security;
alter table docs.sheet_clients enable row level security;
alter table docs.sheet_embeds enable row level security;
alter table docs.sheet_versions enable row level security;
alter table docs.sheet_settings enable row level security;
revoke all on docs.sheet_folders, docs.sheets, docs.sheet_links, docs.sheet_shares, docs.sheet_clients, docs.sheet_embeds,
  docs.sheet_versions, docs.sheet_settings from public, anon, authenticated;

-- ---------- internal helpers (not callable by users) ----------

-- The caller's role, if they may use Documents at all
create or replace function docs.sheet_member(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text := docs.require_member(p_tenant);
begin
  if not access.signin_ok(p_tenant) or access.gate(p_tenant, 'docs.view') = 'deny' then
    raise exception 'You don''t have access to spreadsheets' using errcode = '42501';
  end if;
  return v_role;
end $$;

-- May the caller change spreadsheets in general? Viewers can't, unless Access gives them docs.edit
create or replace function docs.sheet_writer(p_tenant uuid)
returns boolean language plpgsql stable security definer set search_path to '' as $$
declare v_role text := docs.sheet_member(p_tenant); v_gate text := access.gate(p_tenant, 'docs.edit');
begin
  return v_gate <> 'deny' and (v_role <> 'viewer' or v_gate = 'allow');
end $$;

create or replace function docs.sheet_require_writer(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not docs.sheet_writer(p_tenant) then
    raise exception 'Your role can view spreadsheets but not change them';
  end if;
end $$;

-- 'edit', 'view' or null for the caller. p_role and p_writer are worked out once per call, not once per row
-- Takes the few values it needs, not the row: a row would drag every sheet's whole content along into lists
create or replace function docs.sheet_right(p_id uuid, p_owner uuid, p_company text, p_role text, p_writer boolean)
returns text language sql stable security definer set search_path to '' as $$
  select case
    when p_role in ('owner', 'admin') or p_owner = auth.uid() or p_company = 'edit'
      or exists (select 1 from docs.sheet_shares x where x.sheet_id = p_id and x.user_id = auth.uid() and x.can_edit)
      then case when p_writer then 'edit' else 'view' end
    when p_company = 'view' or exists (select 1 from docs.sheet_shares x where x.sheet_id = p_id and x.user_id = auth.uid())
      then 'view'
  end;
$$;

-- The spreadsheet, if the caller may read it (or change it, with p_edit). p_lock holds the row for a save
create or replace function docs.sheet_get(p_tenant uuid, p_sheet uuid, p_edit boolean, p_lock boolean default false)
returns docs.sheets language plpgsql security definer set search_path to '' as $$
declare v_role text := docs.sheet_member(p_tenant); v_writer boolean := docs.sheet_writer(p_tenant); s docs.sheets; v_right text;
begin
  if p_lock then
    select * into s from docs.sheets where id = p_sheet and tenant_id = p_tenant for update;
  else
    select * into s from docs.sheets where id = p_sheet and tenant_id = p_tenant;
  end if;
  if s.id is not null then v_right := docs.sheet_right(s.id, s.owner_id, s.company_access, v_role, v_writer); end if;
  -- In the bin: only people who could change it still find it
  if v_right is null or (s.deleted_at is not null and v_right <> 'edit') then raise exception 'That spreadsheet was not found'; end if;
  if p_edit and v_right <> 'edit' then raise exception 'You can view this spreadsheet but not change it'; end if;
  if p_edit and s.deleted_at is not null then raise exception 'This spreadsheet is in the bin. Restore it first'; end if;
  return s;
end $$;

create or replace function docs.sheet_person(p_user uuid)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce(nullif(btrim(u.raw_user_meta_data ->> 'full_name'), ''), nullif(btrim(u.raw_user_meta_data ->> 'name'), ''), split_part(u.email, '@', 1))
  from auth.users u where u.id = p_user;
$$;

create or replace function docs.sheet_rules(p_tenant uuid)
returns docs.sheet_settings language plpgsql stable security definer set search_path to '' as $$
declare r docs.sheet_settings;
begin
  select * into r from docs.sheet_settings where tenant_id = p_tenant;
  if r.tenant_id is null then
    r.tenant_id := p_tenant; r.alert_app := true; r.alert_email := true; r.embeds_allowed := true;
    r.email_subject := '{sender} shared "{sheet}" with you';
    r.email_body := E'Hello {person},\n\n{sender} shared the spreadsheet "{sheet}" with you.\n\nOpen it here: {link}\n\n{company}';
  end if;
  return r;
end $$;

-- Records the caller may see, as id and label. The same limits as the tables' own row rules: the Access layer's
-- view permission, and "own or team records only" for leads and contracts. Used for both search and labels.
create or replace function docs.sheet_records(p_tenant uuid, p_kind text, p_query text, p_ids uuid[], p_limit integer)
returns table (id uuid, label text) language plpgsql stable security definer set search_path to '' as $$
declare
  v_module text := case p_kind when 'contract' then 'revenue' when 'proposal' then 'crm' when 'lead' then 'crm' when 'estimate' then 'field'
    when 'project' then 'projects' when 'invoice' then 'accounting' when 'expense' then 'accounting' end;
  v_like text := '%' || replace(replace(replace(lower(btrim(coalesce(p_query, ''))), '\', '\\'), '%', '\%'), '_', '\_') || '%';
begin
  if v_module is null then raise exception 'Unknown record type'; end if;
  if access.gate(p_tenant, v_module || '.view') = 'deny' then return; end if;
  if p_kind = 'contract' then
    return query select c.id, 'Contract ' || c.number || ' · ' || c.title from revenue.contracts c
      where c.tenant_id = p_tenant and (p_ids is null or c.id = any (p_ids)) and lower(c.number || ' ' || c.title || ' ' || coalesce(c.counterparty, '')) like v_like
        and (p_tenant not in (select r.t from access.restricted_tenants('revenue.view') r) or c.owner_id = auth.uid()
          or exists (select 1 from access.visible_owners('revenue.view') o where o.t = p_tenant and o.u = c.owner_id))
      order by c.created_at desc limit p_limit;
  elsif p_kind = 'lead' then
    return query select l.id, 'Lead · ' || l.name || coalesce(' (' || nullif(l.company_name, '') || ')', '') from crm.leads l
      where l.tenant_id = p_tenant and (p_ids is null or l.id = any (p_ids)) and lower(l.name || ' ' || coalesce(l.company_name, '')) like v_like
        and (p_tenant not in (select r.t from access.restricted_tenants('crm.view') r) or l.owner_id = auth.uid()
          or exists (select 1 from access.visible_owners('crm.view') o where o.t = p_tenant and o.u = l.owner_id))
      order by l.created_at desc limit p_limit;
  elsif p_kind = 'proposal' then
    return query select q.id, 'Quote ' || q.quote_number from crm.quotes q
      where q.tenant_id = p_tenant and (p_ids is null or q.id = any (p_ids)) and lower(q.quote_number) like v_like
      order by q.created_at desc limit p_limit;
  elsif p_kind = 'estimate' then
    return query select e.id, 'Estimate ' || e.number || coalesce(' · ' || nullif(e.title, ''), '') from field.estimates e
      where e.tenant_id = p_tenant and (p_ids is null or e.id = any (p_ids)) and lower(e.number || ' ' || coalesce(e.title, '') || ' ' || coalesce(e.customer_name, '')) like v_like
      order by e.created_at desc limit p_limit;
  elsif p_kind = 'project' then
    return query select p.id, 'Project · ' || p.name from projects.projects p
      where p.tenant_id = p_tenant and (p_ids is null or p.id = any (p_ids)) and lower(coalesce(p.number, '') || ' ' || p.name) like v_like
      order by p.created_at desc limit p_limit;
  elsif p_kind = 'invoice' then
    return query select i.id, 'Invoice ' || i.invoice_number || coalesce(' · ' || nullif(i.customer_name, ''), '') from accounting.invoices i
      where i.tenant_id = p_tenant and (p_ids is null or i.id = any (p_ids)) and lower(i.invoice_number || ' ' || coalesce(i.customer_name, '')) like v_like
      order by i.created_at desc limit p_limit;
  else
    return query select x.id, 'Expense ' || to_char(coalesce(x.expense_date, x.created_at::date), 'YYYY-MM-DD') || coalesce(' · ' || nullif(left(x.description, 60), ''), '') from accounting.expenses x
      where x.tenant_id = p_tenant and (p_ids is null or x.id = any (p_ids)) and lower(coalesce(x.description, '') || ' ' || coalesce(x.category, '')) like v_like
      order by x.created_at desc limit p_limit;
  end if;
end $$;

-- What a client or a web page gets: plain values and looks. Hidden sheets are dropped, cells in hidden rows and
-- columns are dropped, and formulas, cell notes, dropdown lists, filters and links are left out.
create or replace function docs.sheet_public_content(p_content jsonb)
returns jsonb language sql immutable set search_path to '' as $$
  -- Named parts only, so anything the editor adds later stays inside until it is allowed here. Highlight rules can
  -- hold formulas and limits, so only colour scales, data bars and icons go out
  with tabs as materialized (
    select ord, s, case when jsonb_typeof(s -> 'config') = 'object' then s -> 'config' else '{}'::jsonb end cfg,
      coalesce(s -> 'config' -> 'rowhidden', '{}'::jsonb) rh, coalesce(s -> 'config' -> 'colhidden', '{}'::jsonb) ch
    from jsonb_array_elements(case when jsonb_typeof(p_content) = 'array' then p_content else '[]'::jsonb end) with ordinality as x(s, ord)
    where coalesce(s ->> 'hide', '0') not in ('1', 'true'))
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'name', s -> 'name', 'id', s -> 'id', 'order', s -> 'order', 'row', s -> 'row', 'column', s -> 'column',
      'defaultRowHeight', s -> 'defaultRowHeight', 'defaultColWidth', s -> 'defaultColWidth',
      'showGridLines', s -> 'showGridLines', 'frozen', s -> 'frozen',
      'config', jsonb_build_object('merge', cfg -> 'merge', 'rowlen', cfg -> 'rowlen', 'columnlen', cfg -> 'columnlen', 'rowhidden', cfg -> 'rowhidden',
        'colhidden', cfg -> 'colhidden', 'borderInfo', cfg -> 'borderInfo', 'customHeight', cfg -> 'customHeight', 'customWidth', cfg -> 'customWidth'),
      'luckysheet_conditionformat_save', (
        select jsonb_agg(jsonb_build_object('type', f -> 'type', 'cellrange', f -> 'cellrange', 'format', f -> 'format'))
        from jsonb_array_elements(case when jsonb_typeof(s -> 'luckysheet_conditionformat_save') = 'array' then s -> 'luckysheet_conditionformat_save' else '[]'::jsonb end) f
        where f ->> 'type' in ('dataBar', 'colorGradation', 'icons'))))
    || jsonb_build_object('celldata', coalesce((
      select jsonb_agg(jsonb_build_object('r', c -> 'r', 'c', c -> 'c', 'v', case when jsonb_typeof(c -> 'v') <> 'object' then c -> 'v' else
        -- A number format of ;;; hides the value on screen, so the value stays inside too
        jsonb_strip_nulls(case when c #>> '{v,ct,fa}' like ';;;%' then '{}'::jsonb else jsonb_build_object('v', c #> '{v,v}', 'm', c #> '{v,m}') end
          || jsonb_build_object('ct', c #> '{v,ct}', 'bg', c #> '{v,bg}', 'ff', c #> '{v,ff}', 'fc', c #> '{v,fc}', 'bl', c #> '{v,bl}', 'it', c #> '{v,it}', 'fs', c #> '{v,fs}', 'cl', c #> '{v,cl}', 'un', c #> '{v,un}', 'ht', c #> '{v,ht}', 'vt', c #> '{v,vt}', 'tr', c #> '{v,tr}', 'rt', c #> '{v,rt}', 'tb', c #> '{v,tb}', 'mc', c #> '{v,mc}')) end))
      from jsonb_array_elements(case when jsonb_typeof(s -> 'celldata') = 'array' then s -> 'celldata' else '[]'::jsonb end) c
      where not rh ? (c ->> 'r') and not ch ? (c ->> 'c')), '[]'::jsonb))
    order by ord), '[]'::jsonb)
  from tabs;
$$;

-- Keeps the state before a change. Autosaves by one person within ten minutes share one earlier version
create or replace function docs.sheet_keep_version(s docs.sheets, p_always boolean)
returns void language plpgsql security definer set search_path to '' as $$
begin
  if not p_always and s.updated_by is not distinct from auth.uid()
     and exists (select 1 from docs.sheet_versions v where v.sheet_id = s.id and v.saved_at > now() - interval '10 minutes') then
    return;
  end if;
  insert into docs.sheet_versions (sheet_id, tenant_id, version, content, saved_by, saved_at)
  values (s.id, s.tenant_id, s.version, s.content, s.updated_by, now()) on conflict do nothing;
  delete from docs.sheet_versions v where v.sheet_id = s.id
    and v.version not in (select k.version from docs.sheet_versions k where k.sheet_id = s.id order by k.version desc limit 30);
end $$;

create or replace function docs.sheet_number(p jsonb)
returns numeric language sql immutable set search_path to '' as $$ select case when jsonb_typeof(p) = 'number' then (p #>> '{}')::numeric else 0 end $$;

create or replace function docs.sheet_check_content(p_content jsonb)
returns void language plpgsql immutable set search_path to '' as $$
begin
  if p_content is null or jsonb_typeof(p_content) <> 'array' or jsonb_array_length(p_content) < 1 then raise exception 'That spreadsheet could not be read'; end if;
  if jsonb_array_length(p_content) > 50 then raise exception 'A spreadsheet can have up to 50 sheets'; end if;
  -- The editor allows 5 MB. Written out here the same content is a little longer (a space after every comma and colon)
  if octet_length(p_content::text) > 7340032 then raise exception 'This spreadsheet is over the 5 MB limit. Split it into two'; end if;
  -- The editor draws every cell of a sheet, used or not, so a few bytes could otherwise ask a browser for billions
  if (select sum(greatest(docs.sheet_number(s -> 'row'), m.r + 1, 1) * greatest(docs.sheet_number(s -> 'column'), m.c + 1, 1))
      from jsonb_array_elements(p_content) s cross join lateral (
        select coalesce(max(docs.sheet_number(x -> 'r')), 0) r, coalesce(max(docs.sheet_number(x -> 'c')), 0) c
        from jsonb_array_elements(case when jsonb_typeof(s -> 'celldata') = 'array' then s -> 'celldata' else '[]'::jsonb end) x) m) > 2000000 then
    raise exception 'This spreadsheet has too many rows and columns. Delete the ones you don''t use';
  end if;
end $$;

create or replace function docs.sheet_clean_tags(p_tags jsonb)
returns text[] language sql immutable set search_path to '' as $$
  select coalesce((array_agg(t order by t))[1:20], '{}') from (
    select distinct left(regexp_replace(lower(btrim(x)), '\s+', ' ', 'g'), 40) t
    from jsonb_array_elements_text(case when jsonb_typeof(p_tags) = 'array' then p_tags else '[]'::jsonb end) x) y where t <> '';
$$;

-- ---------- folders ----------

create or replace function docs.sheet_folder_save(p_tenant uuid, p_folder uuid, p_name text, p_parent uuid)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_at uuid := p_parent; v_depth int := 1;
begin
  perform docs.sheet_require_writer(p_tenant);
  if length(btrim(coalesce(p_name, ''))) not between 1 and 80 then raise exception 'Give the folder a name of up to 80 characters'; end if;
  -- One tree change at a time per company, so two moves can't make a loop between them
  perform pg_advisory_xact_lock(hashtextextended('sheet_folders:' || p_tenant, 0));
  while v_at is not null loop
    if v_at = p_folder then raise exception 'A folder can''t go inside itself'; end if;
    v_depth := v_depth + 1;
    if v_depth > 8 then raise exception 'Folders can go 8 levels deep'; end if;
    select f.parent_id into v_at from docs.sheet_folders f where f.id = v_at and f.tenant_id = p_tenant;
    if not found then raise exception 'That folder was not found'; end if;
  end loop;
  if p_folder is null then
    if (select count(*) from docs.sheet_folders where tenant_id = p_tenant) >= 500 then raise exception 'A company can have up to 500 folders'; end if;
    insert into docs.sheet_folders (tenant_id, parent_id, name, created_by) values (p_tenant, p_parent, btrim(p_name), auth.uid()) returning id into v_id;
  else
    update docs.sheet_folders set name = btrim(p_name), parent_id = p_parent where id = p_folder and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'That folder was not found'; end if;
  end if;
  return v_id;
end $$;

-- Takes the folder away and keeps what was in it: its folders and spreadsheets move up one level
create or replace function docs.sheet_folder_delete(p_tenant uuid, p_folder uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare f docs.sheet_folders;
begin
  perform docs.sheet_require_writer(p_tenant);
  perform pg_advisory_xact_lock(hashtextextended('sheet_folders:' || p_tenant, 0));
  select * into f from docs.sheet_folders where id = p_folder and tenant_id = p_tenant;
  if f.id is null then raise exception 'That folder was not found'; end if;
  if f.created_by is distinct from auth.uid() and docs.role_in(p_tenant) not in ('owner', 'admin') then
    raise exception 'Only the person who made this folder, or an admin, can delete it';
  end if;
  update docs.sheet_folders set parent_id = f.parent_id where parent_id = f.id;
  update docs.sheets set folder_id = f.parent_id where folder_id = f.id;
  delete from docs.sheet_folders where id = f.id;
end $$;

-- ---------- spreadsheets ----------

create or replace function docs.sheet_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := docs.sheet_member(p_tenant); v_writer boolean := docs.sheet_writer(p_tenant); v_projects jsonb;
begin
  -- Project names once, for the "by project" view: only projects the caller may see
  select coalesce(jsonb_object_agg(r.id, r.label), '{}'::jsonb) into v_projects
  from docs.sheet_records(p_tenant, 'project', null,
    array(select distinct l.record_id from docs.sheet_links l where l.tenant_id = p_tenant and l.kind = 'project'), 5000) r;
  return jsonb_build_object(
    'can_write', v_writer, 'is_admin', v_role in ('owner', 'admin'),
    'folders', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'parent_id', f.parent_id, 'name', f.name,
        'can_delete', v_writer and (f.created_by = auth.uid() or v_role in ('owner', 'admin'))) order by lower(f.name))
      from docs.sheet_folders f where f.tenant_id = p_tenant), '[]'::jsonb),
    'sheets', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'folder_id', x.folder_id, 'tags', x.tags,
        'right', x.r, 'mine', x.owner_id is not distinct from auth.uid(), 'owner', docs.sheet_person(x.owner_id), 'updated_at', x.updated_at,
        'updated_by', docs.sheet_person(x.updated_by), 'company_access', x.company_access, 'deleted', x.deleted_at is not null,
        'shared', x.company_access <> 'none' or exists (select 1 from docs.sheet_shares z where z.sheet_id = x.id),
        'outside', exists (select 1 from docs.sheet_clients z where z.sheet_id = x.id) or exists (select 1 from docs.sheet_embeds z where z.sheet_id = x.id and z.revoked_at is null),
        'projects', (select coalesce(jsonb_agg(jsonb_build_object('id', l.record_id, 'name', v_projects ->> l.record_id::text)), '[]'::jsonb)
          from docs.sheet_links l where l.sheet_id = x.id and l.kind = 'project' and v_projects ? l.record_id::text)) order by x.updated_at desc)
      from (select s.id, s.name, s.folder_id, s.tags, s.owner_id, s.updated_at, s.updated_by, s.company_access, s.deleted_at, docs.sheet_right(s.id, s.owner_id, s.company_access, v_role, v_writer) r
            from docs.sheets s where s.tenant_id = p_tenant) x where x.r is not null and (x.deleted_at is null or x.r = 'edit')), '[]'::jsonb));
end $$;

create or replace function docs.sheet_create(p_tenant uuid, p_name text, p_folder uuid, p_content jsonb, p_kind text default null, p_record uuid default null)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform docs.sheet_require_writer(p_tenant);
  perform docs.sheet_check_content(p_content);
  if length(btrim(coalesce(p_name, ''))) not between 1 and 120 then raise exception 'Give the spreadsheet a name of up to 120 characters'; end if;
  if p_folder is not null and not exists (select 1 from docs.sheet_folders where id = p_folder and tenant_id = p_tenant) then raise exception 'That folder was not found'; end if;
  if (select count(*) from docs.sheets where tenant_id = p_tenant) >= 5000 then raise exception 'A company can have up to 5,000 spreadsheets'; end if;
  insert into docs.sheets (tenant_id, folder_id, name, content, owner_id, updated_by)
  values (p_tenant, p_folder, btrim(p_name), p_content, auth.uid(), auth.uid()) returning id into v_id;
  if p_kind is not null then perform docs.sheet_link(p_tenant, v_id, p_kind, p_record, true); end if;
  return v_id;
end $$;

create or replace function docs.sheet_open(p_tenant uuid, p_sheet uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_get(p_tenant, p_sheet, false);
begin
  return jsonb_build_object('id', s.id, 'name', s.name, 'content', s.content, 'version', s.version, 'folder_id', s.folder_id, 'tags', s.tags,
    'right', docs.sheet_right(s.id, s.owner_id, s.company_access, docs.role_in(p_tenant), docs.sheet_writer(p_tenant)), 'updated_at', s.updated_at,
    'updated_by', docs.sheet_person(s.updated_by), 'deleted', s.deleted_at is not null);
end $$;

-- A light question the open editor asks now and then: has somebody else saved?
create or replace function docs.sheet_version(p_tenant uuid, p_sheet uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_get(p_tenant, p_sheet, false);
begin
  return jsonb_build_object('version', s.version, 'by', docs.sheet_person(s.updated_by), 'at', s.updated_at);
end $$;

-- Saves over version p_base. If somebody saved since, nothing is written and the answer says who and when
create or replace function docs.sheet_save(p_tenant uuid, p_sheet uuid, p_base integer, p_content jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare s docs.sheets;
begin
  perform docs.sheet_check_content(p_content);
  s := docs.sheet_get(p_tenant, p_sheet, true, true);
  -- The same content again: an earlier save got through but its answer was lost on the way back
  if s.content = p_content then return jsonb_build_object('ok', true, 'version', s.version); end if;
  if s.version is distinct from p_base then
    return jsonb_build_object('ok', false, 'version', s.version, 'by', docs.sheet_person(s.updated_by), 'at', s.updated_at);
  end if;
  perform docs.sheet_keep_version(s, false);
  update docs.sheets set content = p_content, version = version + 1, updated_by = auth.uid(), updated_at = now() where id = s.id;
  return jsonb_build_object('ok', true, 'version', s.version + 1);
end $$;

-- Name, folder and tags. Only the keys that are sent change
create or replace function docs.sheet_update(p_tenant uuid, p_sheet uuid, p_data jsonb)
returns void language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_get(p_tenant, p_sheet, true, true); v_folder uuid;
begin
  if p_data ? 'name' and length(btrim(coalesce(p_data ->> 'name', ''))) not between 1 and 120 then raise exception 'Give the spreadsheet a name of up to 120 characters'; end if;
  v_folder := case when p_data ? 'folder_id' then nullif(p_data ->> 'folder_id', '')::uuid else s.folder_id end;
  if v_folder is not null and not exists (select 1 from docs.sheet_folders where id = v_folder and tenant_id = p_tenant) then raise exception 'That folder was not found'; end if;
  update docs.sheets set name = case when p_data ? 'name' then btrim(p_data ->> 'name') else name end, folder_id = v_folder,
    tags = case when p_data ? 'tags' then docs.sheet_clean_tags(p_data -> 'tags') else tags end where id = s.id;
end $$;

-- Only its owner or a company admin can bin, restore or delete for good, or change who sees it
create or replace function docs.sheet_owned(p_tenant uuid, p_sheet uuid)
returns docs.sheets language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_get(p_tenant, p_sheet, false, true);
begin
  perform docs.sheet_require_writer(p_tenant);
  if s.owner_id is distinct from auth.uid() and docs.role_in(p_tenant) not in ('owner', 'admin') then
    raise exception 'Only the owner of this spreadsheet, or an admin, can do that';
  end if;
  return s;
end $$;

create or replace function docs.sheet_bin(p_tenant uuid, p_sheet uuid, p_action text)
returns void language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_owned(p_tenant, p_sheet);
begin
  if p_action = 'bin' then update docs.sheets set deleted_at = coalesce(deleted_at, now()) where id = s.id;
  elsif p_action = 'restore' then update docs.sheets set deleted_at = null where id = s.id;
  elsif p_action = 'erase' then
    if s.deleted_at is null then raise exception 'Move it to the bin first'; end if;
    delete from docs.sheets where id = s.id;
  else raise exception 'Unknown action'; end if;
end $$;

-- ---------- versions ----------

create or replace function docs.sheet_versions_list(p_tenant uuid, p_sheet uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_get(p_tenant, p_sheet, true);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('version', v.version, 'by', docs.sheet_person(v.saved_by), 'at', v.saved_at) order by v.version desc)
    from docs.sheet_versions v where v.sheet_id = s.id), '[]'::jsonb);
end $$;

create or replace function docs.sheet_version_restore(p_tenant uuid, p_sheet uuid, p_version integer)
returns void language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_get(p_tenant, p_sheet, true, true); v_old jsonb;
begin
  select v.content into v_old from docs.sheet_versions v where v.sheet_id = s.id and v.version = p_version;
  if v_old is null then raise exception 'That version is no longer kept'; end if;
  perform docs.sheet_keep_version(s, true);
  update docs.sheets set content = v_old, version = version + 1, updated_by = auth.uid(), updated_at = now() where id = s.id;
end $$;

-- ---------- share and relate ----------

create or replace function docs.sheet_record_search(p_tenant uuid, p_kind text, p_query text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.sheet_member(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'label', r.label)) from docs.sheet_records(p_tenant, p_kind, p_query, null, 20) r), '[]'::jsonb);
end $$;

create or replace function docs.sheet_customer_search(p_tenant uuid, p_query text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.sheet_require_writer(p_tenant);
  if access.gate(p_tenant, 'accounting.view') = 'deny' then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(x) from (select jsonb_build_object('id', c.id, 'label', c.name, 'portal',
      exists (select 1 from marketing.portal_users u where u.tenant_id = p_tenant and u.customer_id = c.id and u.kind = 'customer' and u.status = 'active')) x
    from accounting.customers c where c.tenant_id = p_tenant and c.is_active and position(lower(btrim(coalesce(p_query, ''))) in lower(c.name)) > 0
    order by lower(c.name) limit 20) y), '[]'::jsonb);
end $$;

create or replace function docs.sheet_link(p_tenant uuid, p_sheet uuid, p_kind text, p_record uuid, p_on boolean)
returns void language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_get(p_tenant, p_sheet, true, true);
begin
  -- Only a record the caller can see can be linked or unlinked
  if not exists (select 1 from docs.sheet_records(p_tenant, p_kind, null, array[p_record], 1)) then raise exception 'That record was not found'; end if;
  if p_on then
    if (select count(*) from docs.sheet_links where sheet_id = s.id) >= 50 then raise exception 'A spreadsheet can be linked to up to 50 records'; end if;
    insert into docs.sheet_links (tenant_id, sheet_id, kind, record_id) values (p_tenant, s.id, p_kind, p_record) on conflict do nothing;
  else
    delete from docs.sheet_links where sheet_id = s.id and kind = p_kind and record_id = p_record;
  end if;
end $$;

-- The spreadsheets that belong to one record, for the panel on that record's page
create or replace function docs.sheet_for_record_list(p_tenant uuid, p_kind text, p_record uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := docs.sheet_member(p_tenant); v_writer boolean := docs.sheet_writer(p_tenant);
begin
  if not exists (select 1 from docs.sheet_records(p_tenant, p_kind, null, array[p_record], 1)) then
    return jsonb_build_object('can_write', false, 'sheets', '[]'::jsonb);
  end if;
  return jsonb_build_object('can_write', v_writer, 'sheets', coalesce((
    select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'updated_at', s.updated_at, 'updated_by', docs.sheet_person(s.updated_by)) order by s.updated_at desc)
    from docs.sheet_links l join docs.sheets s on s.id = l.sheet_id
    where l.tenant_id = p_tenant and l.kind = p_kind and l.record_id = p_record and s.deleted_at is null and docs.sheet_right(s.id, s.owner_id, s.company_access, v_role, v_writer) is not null), '[]'::jsonb));
end $$;

create or replace function docs.sheet_panel(p_tenant uuid, p_sheet uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_get(p_tenant, p_sheet, false); v_owns boolean;
begin
  v_owns := docs.sheet_writer(p_tenant) and (s.owner_id is not distinct from auth.uid() or docs.role_in(p_tenant) in ('owner', 'admin'));
  return jsonb_build_object('can_share', v_owns, 'company_access', s.company_access, 'embeds_allowed', (docs.sheet_rules(p_tenant)).embeds_allowed,
    'owner', docs.sheet_person(s.owner_id),
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', m.user_id, 'name', docs.sheet_person(m.user_id), 'role', m.role,
        'access', case when x.user_id is null then 'none' when x.can_edit then 'edit' else 'view' end) order by lower(docs.sheet_person(m.user_id)))
      from public.tenant_members m left join docs.sheet_shares x on x.sheet_id = s.id and x.user_id = m.user_id
      where m.tenant_id = p_tenant and m.user_id is distinct from s.owner_id and (v_owns or x.user_id is not null)), '[]'::jsonb),
    'clients', case when v_owns then coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'label', c.name) order by lower(c.name))
      from docs.sheet_clients x join accounting.customers c on c.id = x.customer_id where x.sheet_id = s.id), '[]'::jsonb) else '[]'::jsonb end,
    'embeds', case when v_owns then coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'at', e.created_at, 'by', docs.sheet_person(e.created_by)) order by e.created_at desc)
      from docs.sheet_embeds e where e.sheet_id = s.id and e.revoked_at is null), '[]'::jsonb) else '[]'::jsonb end,
    'links', coalesce((select jsonb_agg(jsonb_build_object('kind', k.kind, 'id', r.id, 'label', r.label) order by k.kind, r.label)
      from (select l.kind, array_agg(l.record_id) ids from docs.sheet_links l where l.sheet_id = s.id group by l.kind) k
      cross join lateral docs.sheet_records(p_tenant, k.kind, null, k.ids, 50) r), '[]'::jsonb));
end $$;

-- Fills the company's own wording
create or replace function docs.sheet_words(p_text text, p_person text, p_sender text, p_sheet text, p_company text, p_link text)
returns text language sql immutable set search_path to '' as $$
  select replace(replace(replace(replace(replace(p_text, '{link}', p_link), '{company}', coalesce(p_company, '')), '{sheet}', p_sheet), '{sender}', coalesce(p_sender, '')), '{person}', coalesce(p_person, ''));
$$;

-- p_access: 'none', 'view' or 'edit'. Somebody who gets access for the first time is told, in the app and by email
create or replace function docs.sheet_share(p_tenant uuid, p_sheet uuid, p_user uuid, p_access text)
returns void language plpgsql security definer set search_path to '' as $$
declare
  s docs.sheets := docs.sheet_owned(p_tenant, p_sheet); v_rules docs.sheet_settings := docs.sheet_rules(p_tenant);
  v_new boolean; v_to text; v_company text; v_text text; v_path text := '/dashboard/docs/sheets/' || p_sheet;
begin
  if p_access is null or p_access not in ('none', 'view', 'edit') then raise exception 'Choose view or edit'; end if;
  if p_access = 'none' then delete from docs.sheet_shares where sheet_id = s.id and user_id = p_user; return; end if;
  if s.deleted_at is not null then raise exception 'This spreadsheet is in the bin. Restore it first'; end if;
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = p_user) then raise exception 'That person was not found'; end if;
  v_new := not exists (select 1 from docs.sheet_shares where sheet_id = s.id and user_id = p_user);
  insert into docs.sheet_shares (tenant_id, sheet_id, user_id, can_edit) values (p_tenant, s.id, p_user, p_access = 'edit')
    on conflict (sheet_id, user_id) do update set can_edit = excluded.can_edit;
  if not v_new or p_user = auth.uid() then return; end if;
  if v_rules.alert_app then
    perform revenue.notify(p_tenant, array[p_user], coalesce(docs.sheet_person(auth.uid()), 'Someone') || ' shared a spreadsheet with you', s.name, v_path, null);
  end if;
  if v_rules.alert_email then
    select u.email into v_to from auth.users u where u.id = p_user;
    if coalesce(v_to, '') ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
      select t.name into v_company from public.tenants t where t.id = p_tenant;
      v_text := docs.sheet_words(v_rules.email_body, docs.sheet_person(p_user), docs.sheet_person(auth.uid()), s.name, v_company, 'https://app.erpjoy.com' || v_path);
      insert into marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
      values (p_tenant, 'transactional', 'email', v_to, null,
        left(regexp_replace(docs.sheet_words(v_rules.email_subject, docs.sheet_person(p_user), docs.sheet_person(auth.uid()), s.name, v_company, ''), '[\r\n]+', ' ', 'g'), 200), v_text,
        '<div style="font-family:Arial,sans-serif;font-size:14px;color:#1f2328;line-height:1.5">' || replace(marketing.esc(v_text), E'\n', '<br>')
          || '<p style="margin:16px 0"><a href="https://app.erpjoy.com' || v_path || '" style="background:#1f2328;color:#fff;padding:8px 14px;border-radius:6px;text-decoration:none">Open spreadsheet</a></p></div>', auth.uid());
    end if;
  end if;
end $$;

create or replace function docs.sheet_company_access(p_tenant uuid, p_sheet uuid, p_access text)
returns void language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_owned(p_tenant, p_sheet);
begin
  if p_access is null or p_access not in ('none', 'view', 'edit') then raise exception 'Choose who can see it'; end if;
  update docs.sheets set company_access = p_access where id = s.id;
end $$;

create or replace function docs.sheet_client(p_tenant uuid, p_sheet uuid, p_customer uuid, p_on boolean)
returns void language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_owned(p_tenant, p_sheet);
begin
  if not p_on then delete from docs.sheet_clients where sheet_id = s.id and customer_id = p_customer; return; end if;
  if s.deleted_at is not null then raise exception 'This spreadsheet is in the bin. Restore it first'; end if;
  if access.gate(p_tenant, 'accounting.view') = 'deny' or not exists (select 1 from accounting.customers c where c.id = p_customer and c.tenant_id = p_tenant) then
    raise exception 'That customer was not found';
  end if;
  insert into docs.sheet_clients (tenant_id, sheet_id, customer_id) values (p_tenant, s.id, p_customer) on conflict do nothing;
end $$;

-- The secret leaves the database only here, once
create or replace function docs.sheet_embed_create(p_tenant uuid, p_sheet uuid)
returns text language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_owned(p_tenant, p_sheet); v_token text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  if s.deleted_at is not null then raise exception 'This spreadsheet is in the bin. Restore it first'; end if;
  if not (docs.sheet_rules(p_tenant)).embeds_allowed then raise exception 'Your company has switched off showing spreadsheets on web pages'; end if;
  if (select count(*) from docs.sheet_embeds where sheet_id = s.id and revoked_at is null) >= 10 then raise exception 'A spreadsheet can have up to 10 embed codes. Stop one first'; end if;
  insert into docs.sheet_embeds (tenant_id, sheet_id, token_hash, created_by) values (p_tenant, s.id, encode(sha256(convert_to(v_token, 'UTF8')), 'hex'), auth.uid());
  return v_token;
end $$;

create or replace function docs.sheet_embed_stop(p_tenant uuid, p_sheet uuid, p_embed uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare s docs.sheets := docs.sheet_owned(p_tenant, p_sheet);
begin
  update docs.sheet_embeds set revoked_at = now() where id = p_embed and sheet_id = s.id and revoked_at is null;
  if not found then raise exception 'That embed code was already stopped'; end if;
end $$;

-- ---------- settings (owners and admins) ----------

create or replace function docs.sheet_settings_read(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.sheet_member(p_tenant);
  if docs.role_in(p_tenant) not in ('owner', 'admin') then raise exception 'Only owners and admins can do that'; end if;
  return to_jsonb(docs.sheet_rules(p_tenant)) - array['tenant_id', 'updated_at'];
end $$;

create or replace function docs.sheet_settings_save(p_tenant uuid, p_data jsonb)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform docs.sheet_require_writer(p_tenant);
  if docs.role_in(p_tenant) not in ('owner', 'admin') then raise exception 'Only owners and admins can do that'; end if;
  if length(btrim(coalesce(p_data ->> 'email_subject', ''))) not between 1 and 200 then raise exception 'Write an email subject of up to 200 characters'; end if;
  if length(btrim(coalesce(p_data ->> 'email_body', ''))) not between 1 and 4000 then raise exception 'Write an email of up to 4,000 characters'; end if;
  if position('{link}' in p_data ->> 'email_body') = 0 then raise exception 'Keep {link} in the email, so people can open the spreadsheet'; end if;
  insert into docs.sheet_settings (tenant_id, alert_app, alert_email, embeds_allowed, email_subject, email_body)
  values (p_tenant, coalesce((p_data ->> 'alert_app')::boolean, true), coalesce((p_data ->> 'alert_email')::boolean, true),
    coalesce((p_data ->> 'embeds_allowed')::boolean, true), btrim(p_data ->> 'email_subject'), btrim(p_data ->> 'email_body'))
  on conflict (tenant_id) do update set alert_app = excluded.alert_app, alert_email = excluded.alert_email, embeds_allowed = excluded.embeds_allowed,
    email_subject = excluded.email_subject, email_body = excluded.email_body, updated_at = now();
end $$;

-- ---------- outside the company: client portal and embeds ----------

create or replace function marketing.portal_sheets(p_session text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare me record;
begin
  select * into me from marketing.portal_who(p_session);
  if me.w_kind <> 'customer' or me.w_customer is null then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'updated_at', s.updated_at) order by s.updated_at desc)
    from docs.sheet_clients c join docs.sheets s on s.id = c.sheet_id
    where c.tenant_id = me.w_tenant and c.customer_id = me.w_customer and s.tenant_id = me.w_tenant and s.deleted_at is null), '[]'::jsonb);
end $$;

create or replace function marketing.portal_sheet(p_session text, p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare me record; v jsonb;
begin
  select * into me from marketing.portal_who(p_session);
  if me.w_kind = 'customer' and me.w_customer is not null then
    select jsonb_build_object('name', s.name, 'updated_at', s.updated_at, 'content', docs.sheet_public_content(s.content)) into v
    from docs.sheet_clients c join docs.sheets s on s.id = c.sheet_id
    where c.sheet_id = p_id and c.tenant_id = me.w_tenant and c.customer_id = me.w_customer and s.tenant_id = me.w_tenant and s.deleted_at is null;
  end if;
  if v is null then raise exception 'That spreadsheet is no longer shared with you'; end if;
  return v;
end $$;

-- p_seen: the version the page already shows, so a page that keeps itself fresh gets the cells only when they changed
create or replace function marketing.sheet_embed_open(p_token text, p_seen integer default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb;
begin
  if coalesce(p_token, '') ~ '^[0-9a-f]{64}$' then
    select jsonb_build_object('name', s.name, 'updated_at', s.updated_at, 'version', s.version)
      || case when s.version is not distinct from p_seen then '{}'::jsonb else jsonb_build_object('content', docs.sheet_public_content(s.content)) end into v
    from docs.sheet_embeds e join docs.sheets s on s.id = e.sheet_id
    where e.token_hash = encode(sha256(convert_to(p_token, 'UTF8')), 'hex') and e.revoked_at is null and s.deleted_at is null
      and (docs.sheet_rules(e.tenant_id)).embeds_allowed;
  end if;
  if v is null then raise exception 'This spreadsheet is no longer shown here'; end if;
  return v;
end $$;

-- ---------- who may call what ----------

do $$
declare f record;
  v_app text[] := array['sheet_folder_save', 'sheet_folder_delete', 'sheet_list', 'sheet_create', 'sheet_open', 'sheet_version', 'sheet_save', 'sheet_update',
    'sheet_bin', 'sheet_versions_list', 'sheet_version_restore', 'sheet_record_search', 'sheet_customer_search', 'sheet_link', 'sheet_for_record_list',
    'sheet_panel', 'sheet_share', 'sheet_company_access', 'sheet_client', 'sheet_embed_create', 'sheet_embed_stop', 'sheet_settings_read', 'sheet_settings_save'];
begin
  for f in select p.oid::regprocedure sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'docs' and p.proname like 'sheet\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname = any (v_app) then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;
revoke all on function marketing.portal_sheets(text), marketing.portal_sheet(text, uuid), marketing.sheet_embed_open(text, integer) from public;
grant execute on function marketing.portal_sheets(text), marketing.portal_sheet(text, uuid), marketing.sheet_embed_open(text, integer) to anon, authenticated;

notify pgrst, 'reload schema';
