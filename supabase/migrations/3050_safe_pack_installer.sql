-- 3050: Safe pack installer and deployment choice.
-- Country and industry packs could only be installed in one go ("fill missing only") with no way to see first
-- what would change and no way to take it back. This adds, on the existing accounting pack tables:
--   * Preview: exactly what installing a pack would add, keep, change or leave alone, per object. Nothing is written.
--   * Install runs: each install is a run (pack code + version, who approved it, step by step status). A failed
--     run can be resumed from the failed step. The approval is tied to the preview, so what runs is what was shown.
--   * Undo: a run can be undone. Only rows that run created (or settings it changed) are touched, and only if
--     nobody has used or edited them since. Otherwise nothing changes and the blockers are listed.
--   * Compatibility check before installing a newer (or older) version of a pack already installed.
--   * Deployment choice: SaaS is what every company runs on now. Dedicated cloud, private cloud, on-premises
--     and hybrid are recorded as requests for the Get-ly team, who can link an encrypted customer build
--     (guard.installs) to the request once it exists.
-- The install logic mirrors accounting.install_country_pack / install_industry_pack (left unchanged); the same
-- code path makes the preview and the install, so they cannot disagree. Rules only, no AI.
-- Additive only. Undo: supabase/rollback/3050_safe_pack_installer_down.sql

-- ---------------------------------------------------------------- tables
create table if not exists accounting.pack_runs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('country', 'industry')),
  code text not null,
  pack_version integer not null,
  from_version integer,
  status text not null default 'approved' check (status in ('approved', 'running', 'failed', 'done', 'undone', 'cancelled')),
  steps jsonb not null default '[]',
  preview jsonb not null default '{}',
  preview_hash text not null,
  note text check (note is null or length(note) <= 500),
  approved_by uuid,
  approved_at timestamptz not null default now(),
  installed_by uuid,
  started_at timestamptz,
  finished_at timestamptz,
  last_error text,
  undone_by uuid,
  undone_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists pack_runs_tenant_idx on accounting.pack_runs (tenant_id, kind, code, created_at desc);
-- one unfinished run per pack per company
create unique index if not exists pack_runs_open_uq on accounting.pack_runs (tenant_id, kind, code)
  where status in ('approved', 'running', 'failed');

create table if not exists accounting.pack_run_items (
  id bigint generated always as identity primary key,
  run_id uuid not null references accounting.pack_runs(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  step text not null,
  obj text not null,
  label text not null,
  tbl text not null,
  ref_id uuid,
  ref_key text,
  action text not null check (action in ('insert', 'update')),
  before jsonb,
  after jsonb,
  undone_at timestamptz
);
create index if not exists pack_run_items_run_idx on accounting.pack_run_items (run_id, id);
create index if not exists pack_run_items_tenant_idx on accounting.pack_run_items (tenant_id);

create table if not exists accounting.deployment_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  mode text not null check (mode in ('dedicated_cloud', 'private_cloud', 'on_prem', 'hybrid')),
  status text not null default 'requested' check (status in ('requested', 'in_review', 'planned', 'live', 'declined', 'withdrawn')),
  details jsonb not null default '{}',
  note text check (note is null or length(note) <= 2000),
  requested_by uuid,
  requested_at timestamptz not null default now(),
  team_note text check (team_note is null or length(team_note) <= 2000),
  guard_install_id text references guard.installs(id) on delete set null,
  updated_at timestamptz not null default now()
);
create index if not exists deployment_requests_tenant_idx on accounting.deployment_requests (tenant_id, requested_at desc);
create unique index if not exists deployment_requests_open_uq on accounting.deployment_requests (tenant_id)
  where status in ('requested', 'in_review', 'planned');

-- Read and written only through the functions below.
alter table accounting.pack_runs enable row level security;
alter table accounting.pack_run_items enable row level security;
alter table accounting.deployment_requests enable row level security;
revoke all on accounting.pack_runs, accounting.pack_run_items, accounting.deployment_requests from public, anon, authenticated;

-- ---------------------------------------------------------------- internal helpers (not callable by users)

-- Current row of an object the installer touched, as json (null when it no longer exists).
create or replace function accounting.pack_row(p_tbl text, p_tenant uuid, p_id uuid, p_key text)
returns jsonb language sql stable security invoker set search_path to '' as $$
  select case p_tbl
    when 'accounting.accounts' then (select to_jsonb(t) from accounting.accounts t where t.id = p_id and t.tenant_id = p_tenant)
    when 'accounting.books' then (select to_jsonb(t) from accounting.books t where t.id = p_id and t.tenant_id = p_tenant)
    when 'accounting.tax_jurisdictions' then (select to_jsonb(t) from accounting.tax_jurisdictions t where t.id = p_id and t.tenant_id = p_tenant)
    when 'accounting.tax_categories' then (select to_jsonb(t) from accounting.tax_categories t where t.id = p_id and t.tenant_id = p_tenant)
    when 'accounting.tax_jurisdiction_rates' then (select to_jsonb(t) from accounting.tax_jurisdiction_rates t where t.id = p_id and t.tenant_id = p_tenant)
    when 'accounting.tax_rates' then (select to_jsonb(t) from accounting.tax_rates t where t.id = p_id and t.tenant_id = p_tenant)
    when 'accounting.wht_rules' then (select to_jsonb(t) from accounting.wht_rules t where t.id = p_id and t.tenant_id = p_tenant)
    when 'hr.holidays' then (select to_jsonb(t) from hr.holidays t where t.id = p_id and t.tenant_id = p_tenant)
    when 'inventory.items' then (select to_jsonb(t) from inventory.items t where t.id = p_id and t.tenant_id = p_tenant)
    when 'accounting.tenant_modules' then (select to_jsonb(t) from accounting.tenant_modules t where t.tenant_id = p_tenant and t.module_key = p_key)
    when 'accounting.tax_settings' then (select to_jsonb(t) from accounting.tax_settings t where t.tenant_id = p_tenant)
    when 'accounting.settings' then (select to_jsonb(t) from accounting.settings t where t.tenant_id = p_tenant)
    when 'core.tenant_industry' then (select to_jsonb(t) from core.tenant_industry t where t.tenant_id = p_tenant)
    when 'accounting.tenant_packs' then (select to_jsonb(t) from accounting.tenant_packs t where t.id = p_id and t.tenant_id = p_tenant)
  end;
$$;

-- Removes one row the installer created. Only the tables the installer inserts into.
create or replace function accounting.pack_row_delete(p_tbl text, p_tenant uuid, p_id uuid, p_key text)
returns void language plpgsql security invoker set search_path to '' as $$
begin
  case p_tbl
    when 'accounting.accounts' then delete from accounting.accounts where id = p_id and tenant_id = p_tenant;
    when 'accounting.books' then delete from accounting.books where id = p_id and tenant_id = p_tenant;
    when 'accounting.tax_jurisdictions' then delete from accounting.tax_jurisdictions where id = p_id and tenant_id = p_tenant;
    when 'accounting.tax_categories' then delete from accounting.tax_categories where id = p_id and tenant_id = p_tenant;
    when 'accounting.tax_jurisdiction_rates' then delete from accounting.tax_jurisdiction_rates where id = p_id and tenant_id = p_tenant;
    when 'accounting.tax_rates' then delete from accounting.tax_rates where id = p_id and tenant_id = p_tenant;
    when 'accounting.wht_rules' then delete from accounting.wht_rules where id = p_id and tenant_id = p_tenant;
    when 'hr.holidays' then delete from hr.holidays where id = p_id and tenant_id = p_tenant;
    when 'inventory.items' then delete from inventory.items where id = p_id and tenant_id = p_tenant;
    when 'accounting.tenant_modules' then delete from accounting.tenant_modules where tenant_id = p_tenant and module_key = p_key;
    when 'accounting.tax_settings' then delete from accounting.tax_settings where tenant_id = p_tenant;
    else raise exception 'The installer cannot remove rows from %', p_tbl;
  end case;
end;
$$;

-- Where a row is referenced from anywhere else in the database (every foreign key pointing at its table,
-- whatever its delete rule), leaving out rows created by the same run. Returns the referencing table names.
create or replace function accounting.pack_row_uses(p_tbl text, p_id uuid, p_run uuid)
returns text[] language plpgsql stable security invoker set search_path to '' as $$
declare c record; v_hit boolean; v_mine uuid[]; v_out text[] := '{}';
begin
  for c in
    select format('%I.%I', sn.nspname, sc.relname) src, sc.relname, a.attname col,
      exists (select 1 from pg_catalog.pg_attribute ia where ia.attrelid = con.conrelid and ia.attname = 'id'
        and ia.atttypid = 'uuid'::regtype and not ia.attisdropped) has_id
    from pg_catalog.pg_constraint con
    join pg_catalog.pg_class sc on sc.oid = con.conrelid
    join pg_catalog.pg_namespace sn on sn.oid = sc.relnamespace
    join pg_catalog.pg_attribute a on a.attrelid = con.conrelid and a.attnum = con.conkey[1]
    where con.contype = 'f' and con.confrelid = p_tbl::regclass and cardinality(con.conkey) = 1
  loop
    v_mine := array(select i.ref_id from accounting.pack_run_items i
      where i.run_id = p_run and i.tbl = c.src and i.ref_id is not null and i.undone_at is null);
    if c.has_id then
      execute format('select exists (select 1 from %s where %I = $1 and not (id = any ($2)))', c.src, c.col) into v_hit using p_id, v_mine;
    else
      execute format('select exists (select 1 from %s where %I = $1)', c.src, c.col) into v_hit using p_id;
    end if;
    if v_hit and not (replace(c.relname, '_', ' ') = any (v_out)) then v_out := v_out || replace(c.relname, '_', ' '); end if;
  end loop;
  return v_out;
end;
$$;

create or replace function accounting.pack_note(p_run uuid, p_tenant uuid, p_step text, p_obj text, p_label text,
  p_tbl text, p_id uuid, p_key text, p_action text, p_before jsonb)
returns void language sql security invoker set search_path to '' as $$
  insert into accounting.pack_run_items (run_id, tenant_id, step, obj, label, tbl, ref_id, ref_key, action, before)
  values (p_run, p_tenant, p_step, p_obj, left(p_label, 300), p_tbl, p_id, p_key, p_action, p_before);
$$;

-- Snapshot of what each touched row looks like once the step (or run) is finished. Undo compares with this.
create or replace function accounting.pack_snap(p_run uuid, p_step text)
returns void language sql security invoker set search_path to '' as $$
  update accounting.pack_run_items i set after = accounting.pack_row(i.tbl, i.tenant_id, i.ref_id, i.ref_key)
  where i.run_id = p_run and (p_step is null or i.step = p_step) and i.undone_at is null;
$$;

create or replace function accounting.pack_line(p_step text, p_obj text, p_label text, p_action text, p_detail text)
returns jsonb language sql immutable security invoker set search_path to '' as $$
  select jsonb_build_array(jsonb_build_object('step', p_step, 'obj', p_obj, 'label', p_label, 'action', p_action, 'detail', p_detail));
$$;

-- ---------------------------------------------------------------- country pack plan
-- p_run null: preview only, writes nothing. p_run set: applies the step p_step and records what it created.
-- Same decisions as accounting.install_country_pack.
create or replace function accounting.pack_plan_country(p_tenant uuid, p_code text, p_step text, p_run uuid)
returns jsonb language plpgsql security invoker set search_path to '' as $$
declare
  cp accounting.country_packs; p jsonb; v_out jsonb := '[]'; v_apply boolean := p_run is not null;
  v_cur text; v_has boolean; v_old_cur text; v_journals boolean; v_book uuid; v_book_cur text; v_id uuid;
  v_old numeric; v_new numeric; v_jur uuid; v_tax jsonb; v_rate jsonb; v_cat text; v_cats text[] := '{}'; v_rcats text[] := '{}';
  v_names text[] := '{}'; v_name text; v_label text; w jsonb; v_wht_adds int := 0; h jsonb; v_dates date[] := '{}'; v_hname text;
  v_d date; v_code text; v_any_rate boolean;
begin
  select * into cp from accounting.country_packs where country = upper(coalesce(p_code, ''));
  if cp.country is null then raise exception 'There is no pack for that country yet'; end if;
  p := cp.pack;
  v_cur := p #>> '{locale,currency}';
  v_journals := exists (select 1 from accounting.journal_entries j where j.tenant_id = p_tenant);

  -- base currency: only while nothing is posted, and only from unset/USD
  if p_step is null or p_step = 'currency' then
    if v_cur is null then
      v_out := v_out || accounting.pack_line('currency', 'currency', 'Base currency', 'skip', 'The pack has no currency');
    else
      v_has := false; v_old_cur := null;
      select true, s.base_currency into v_has, v_old_cur from accounting.settings s where s.tenant_id = p_tenant;
      v_has := coalesce(v_has, false);
      if coalesce(v_old_cur, 'USD') = v_cur then
        v_out := v_out || accounting.pack_line('currency', 'currency', 'Base currency ' || v_cur, 'exists', 'Already ' || v_cur);
      elsif not v_journals and (not v_has or v_old_cur = 'USD') then
        v_out := v_out || accounting.pack_line('currency', 'currency', 'Base currency ' || v_cur, 'change',
          'Set to ' || v_cur || ' (now ' || coalesce(v_old_cur, 'USD') || '). Your main ledger follows.');
        if v_apply then
          if v_has then
            update accounting.settings set base_currency = v_cur, updated_at = now() where tenant_id = p_tenant;
          else
            insert into accounting.settings (tenant_id, base_currency) values (p_tenant, v_cur);
          end if;
          perform accounting.pack_note(p_run, p_tenant, 'currency', 'currency', 'Base currency ' || v_cur, 'accounting.settings',
            null, null, 'update', jsonb_build_object('base_currency', coalesce(v_old_cur, 'USD')));
          v_book := null;
          select b.id, b.currency into v_book, v_book_cur from accounting.books b where b.tenant_id = p_tenant and b.is_primary;
          if v_book is not null and v_book_cur <> v_cur then
            update accounting.books set currency = v_cur where id = v_book;
            perform accounting.pack_note(p_run, p_tenant, 'currency', 'book_currency', 'Main ledger currency ' || v_cur, 'accounting.books',
              v_book, null, 'update', jsonb_build_object('currency', v_book_cur));
          end if;
        end if;
      else
        v_out := v_out || accounting.pack_line('currency', 'currency', 'Base currency ' || v_cur, 'conflict',
          'Your base currency is ' || v_old_cur || '. It stays' || case when v_journals then ' because entries are already posted.' else '.' end);
      end if;
    end if;
  end if;

  -- corporate tax rate, only when the company has no tax settings yet
  if p_step is null or p_step = 'corporate_tax' then
    v_new := nullif(p #>> '{corporate_tax,rate}', '')::numeric;
    if v_new is not null then
      v_has := false; v_old := null;
      select true, t.corporate_rate into v_has, v_old from accounting.tax_settings t where t.tenant_id = p_tenant;
      if coalesce(v_has, false) then
        if v_old = v_new then
          v_out := v_out || accounting.pack_line('corporate_tax', 'corporate_tax', 'Corporate tax ' || trim_scale(v_new) || '%', 'exists', 'Already set');
        else
          v_out := v_out || accounting.pack_line('corporate_tax', 'corporate_tax', 'Corporate tax ' || trim_scale(v_new) || '%', 'conflict',
            'Yours: ' || coalesce(trim_scale(v_old) || '%', 'not set') || '. Your tax settings stay as they are.');
        end if;
      else
        v_out := v_out || accounting.pack_line('corporate_tax', 'corporate_tax', 'Corporate tax ' || trim_scale(v_new) || '%', 'add', null);
        if v_apply then
          insert into accounting.tax_settings (tenant_id, corporate_rate) values (p_tenant, v_new) on conflict (tenant_id) do nothing;
          if found then
            perform accounting.pack_note(p_run, p_tenant, 'corporate_tax', 'corporate_tax', 'Corporate tax ' || trim_scale(v_new) || '%',
              'accounting.tax_settings', null, p_tenant::text, 'insert', null);
          end if;
        end if;
      end if;
    end if;
  end if;

  -- local statutory book next to the primary (IFRS) one
  if p_step is null or p_step = 'local_book' then
    if coalesce((p #>> '{gaap,local_book_needed}')::boolean, false) then
      if not exists (select 1 from accounting.books b where b.tenant_id = p_tenant and b.is_primary) then
        v_out := v_out || accounting.pack_line('local_book', 'book:primary', 'Main ledger (IFRS)', 'add', 'Needed before a local book can be opened');
        if v_apply then
          v_id := accounting.ensure_primary_book(p_tenant);
          perform accounting.pack_note(p_run, p_tenant, 'local_book', 'book:primary', 'Main ledger (IFRS)', 'accounting.books', v_id, null, 'insert', null);
        end if;
      end if;
      v_code := 'LOCAL-' || cp.country;
      v_label := coalesce(p #>> '{gaap,framework}', 'Local GAAP') || ' (' || cp.name || ')';
      if exists (select 1 from accounting.books b where b.tenant_id = p_tenant and b.code = v_code) then
        v_out := v_out || accounting.pack_line('local_book', 'book:' || v_code, 'Local book: ' || v_label, 'exists', null);
      else
        v_out := v_out || accounting.pack_line('local_book', 'book:' || v_code, 'Local book: ' || v_label, 'add', null);
        if v_apply then
          v_id := null;
          insert into accounting.books (tenant_id, code, name, basis, currency, notes)
          values (p_tenant, v_code, v_label, 'local_gaap', coalesce(v_cur, accounting.base_currency(p_tenant), 'USD'),
            'Opened by the ' || cp.name || ' country pack. Local statutory accounts map to ERP accounts as listed in the pack.')
          on conflict (tenant_id, code) do nothing returning id into v_id;
          if v_id is not null then
            perform accounting.pack_note(p_run, p_tenant, 'local_book', 'book:' || v_code, 'Local book: ' || v_label, 'accounting.books', v_id, null, 'insert', null);
          end if;
        end if;
      end if;
    else
      v_out := v_out || accounting.pack_line('local_book', 'book:local', 'Local statutory book', 'skip', 'Not needed for this country');
    end if;
  end if;

  -- tax engine rates and the simple invoice tax list
  v_any_rate := exists (select 1 from jsonb_array_elements(coalesce(p->'taxes', '[]')) t, jsonb_array_elements(coalesce(t->'rates', '[]')) r
    where r->>'rate' is not null);
  if v_any_rate and (p_step is null or p_step in ('tax_engine', 'invoice_rates')) then
    select id into v_jur from accounting.tax_jurisdictions
      where country = cp.country and level = 'country' and (tenant_id is null or tenant_id = p_tenant)
      order by (tenant_id is null) desc limit 1;
    if v_jur is null then
      select id into v_jur from accounting.tax_jurisdictions where tenant_id = p_tenant and code = cp.country;
    end if;
    if v_jur is null and (p_step is null or p_step = 'tax_engine') then
      v_out := v_out || accounting.pack_line('tax_engine', 'jurisdiction:' || cp.country, 'Tax area: ' || cp.name, 'add', null);
      if v_apply then
        insert into accounting.tax_jurisdictions (tenant_id, code, name, level, country, tax_name)
        values (p_tenant, cp.country, cp.name, 'country', cp.country, coalesce(p #>> '{taxes,0,name}', 'Sales tax'))
        returning id into v_jur;
        perform accounting.pack_note(p_run, p_tenant, 'tax_engine', 'jurisdiction:' || cp.country, 'Tax area: ' || cp.name,
          'accounting.tax_jurisdictions', v_jur, null, 'insert', null);
      end if;
    end if;

    for v_tax in select * from jsonb_array_elements(coalesce(p->'taxes', '[]')) loop
      for v_rate in select * from jsonb_array_elements(coalesce(v_tax->'rates', '[]')) loop
        continue when v_rate->>'rate' is null;
        v_new := (v_rate->>'rate')::numeric;
        v_cat := lower(regexp_replace(coalesce(nullif(v_rate->>'category', ''), 'standard'), '[^a-zA-Z0-9]+', '_', 'g'));
        if (select count(*) from jsonb_array_elements(v_tax->'rates') r2 where r2->>'category' is not distinct from v_rate->>'category') > 1 then
          v_cat := rtrim(v_cat || '_' || replace(trim_scale(v_new)::text, '.', '_'), '_');
        end if;
        if coalesce(v_tax->>'kind', 'other') not in ('vat', 'gst', 'sales_tax') then
          v_cat := lower(regexp_replace(coalesce(v_tax->>'code', 'tax'), '[^a-zA-Z0-9]+', '_', 'g')) || '_' || v_cat;
        end if;
        v_label := coalesce(v_tax->>'name', 'Tax') || ' ' || replace(v_cat, '_', ' ') || ' ' || trim_scale(v_new) || '%';

        if p_step is null or p_step = 'tax_engine' then
          if not (v_cat = any (v_cats)) then
            v_cats := v_cats || v_cat;
            if not exists (select 1 from accounting.tax_categories where code = v_cat and (tenant_id is null or tenant_id = p_tenant)) then
              v_out := v_out || accounting.pack_line('tax_engine', 'tax_category:' || v_cat, 'Tax category: ' || initcap(replace(v_cat, '_', ' ')), 'add', null);
              if v_apply then
                v_id := null;
                insert into accounting.tax_categories (tenant_id, code, name, fallback, description)
                values (p_tenant, v_cat, initcap(replace(v_cat, '_', ' ')),
                  case when v_cat like '%exempt%' then 'exempt' when v_cat like '%zero%' then 'zero' else 'standard' end,
                  'Added by the ' || cp.name || ' country pack')
                on conflict do nothing returning id into v_id;
                if v_id is not null then
                  perform accounting.pack_note(p_run, p_tenant, 'tax_engine', 'tax_category:' || v_cat, 'Tax category: ' || initcap(replace(v_cat, '_', ' ')),
                    'accounting.tax_categories', v_id, null, 'insert', null);
                end if;
              end if;
            end if;
          end if;
          if not (v_cat = any (v_rcats)) then
            v_rcats := v_rcats || v_cat;
            v_old := null; v_has := false;
            if v_jur is not null then
              select true, r.rate into v_has, v_old from accounting.tax_jurisdiction_rates r
                where r.jurisdiction_id = v_jur and r.category_code = v_cat and (r.tenant_id is null or r.tenant_id = p_tenant)
                order by r.effective_from desc limit 1;
            end if;
            if coalesce(v_has, false) then
              if v_old = v_new then
                v_out := v_out || accounting.pack_line('tax_engine', 'tax_rate:' || v_cat, v_label, 'exists', null);
              else
                v_out := v_out || accounting.pack_line('tax_engine', 'tax_rate:' || v_cat, v_label, 'conflict',
                  'Yours: ' || coalesce(trim_scale(v_old) || '%', 'no rate') || '. Yours stays.');
              end if;
            else
              v_out := v_out || accounting.pack_line('tax_engine', 'tax_rate:' || v_cat, v_label, 'add',
                case when cp.status = 'starter' then 'Starter rate: check it with your accountant' end);
              if v_apply then
                insert into accounting.tax_jurisdiction_rates (tenant_id, jurisdiction_id, category_code, rate, effective_from, note, is_starter)
                values (p_tenant, v_jur, v_cat, v_new, coalesce(nullif(v_rate->>'from', '')::date, '2000-01-01'),
                  coalesce(v_tax->>'name', 'Tax') || ' from the ' || cp.name || ' country pack', cp.status = 'starter')
                returning id into v_id;
                perform accounting.pack_note(p_run, p_tenant, 'tax_engine', 'tax_rate:' || v_cat, v_label,
                  'accounting.tax_jurisdiction_rates', v_id, null, 'insert', null);
              end if;
            end if;
          end if;
        end if;

        if (p_step is null or p_step = 'invoice_rates') and v_cat not like '%exempt%' then
          v_name := coalesce(v_tax->>'name', 'Tax') || ' ' || trim_scale(v_new)::text || '%'
            || case when coalesce(v_rate->>'category', 'standard') = 'standard' then '' else ' (' || (v_rate->>'category') || ')' end;
          if not (v_name = any (v_names)) then
            v_names := v_names || v_name;
            if exists (select 1 from accounting.tax_rates t where t.tenant_id = p_tenant and t.name = v_name) then
              v_out := v_out || accounting.pack_line('invoice_rates', 'invoice_rate:' || v_name, 'Invoice tax rate: ' || v_name, 'exists', null);
            else
              v_out := v_out || accounting.pack_line('invoice_rates', 'invoice_rate:' || v_name, 'Invoice tax rate: ' || v_name, 'add', null);
              if v_apply then
                insert into accounting.tax_rates (tenant_id, name, rate) values (p_tenant, v_name, v_new) returning id into v_id;
                perform accounting.pack_note(p_run, p_tenant, 'invoice_rates', 'invoice_rate:' || v_name, 'Invoice tax rate: ' || v_name,
                  'accounting.tax_rates', v_id, null, 'insert', null);
              end if;
            end if;
          end if;
        end if;
      end loop;
    end loop;
  elsif not v_any_rate and (p_step is null or p_step = 'tax_engine') then
    v_out := v_out || accounting.pack_line('tax_engine', 'tax_rates', 'National tax rates', 'skip',
      'The pack has no national rates (for example, sales tax set per state)');
  end if;

  -- withholding tax rules (rates above zero only) and the payable account
  if p_step is null or p_step = 'withholding' then
    v_names := '{}';
    for w in select * from jsonb_array_elements(coalesce(p->'withholding', '[]')) loop
      v_name := cp.country || ' WHT: ' || replace(coalesce(w->>'service', 'services'), '_', ' ');
      v_new := nullif(w->>'rate', '')::numeric;
      if v_new is null or v_new <= 0 or v_new >= 100 then
        v_out := v_out || accounting.pack_line('withholding', 'wht:' || v_name, v_name, 'skip',
          case when v_new is null then 'No confirmed rate in the pack' else 'Rate ' || trim_scale(v_new) || '% is not added' end);
        continue;
      end if;
      continue when v_name = any (v_names);
      v_names := v_names || v_name;
      v_has := false; v_old := null;
      select true, r.rate into v_has, v_old from accounting.wht_rules r where r.tenant_id = p_tenant and r.name = v_name limit 1;
      if coalesce(v_has, false) then
        if v_old = v_new then
          v_out := v_out || accounting.pack_line('withholding', 'wht:' || v_name, v_name || ' ' || trim_scale(v_new) || '%', 'exists', null);
        else
          v_out := v_out || accounting.pack_line('withholding', 'wht:' || v_name, v_name || ' ' || trim_scale(v_new) || '%', 'conflict',
            'Yours: ' || coalesce(trim_scale(v_old) || '%', 'no rate') || '. Yours stays.');
        end if;
      else
        v_wht_adds := v_wht_adds + 1;
        v_out := v_out || accounting.pack_line('withholding', 'wht:' || v_name, v_name || ' ' || trim_scale(v_new) || '%', 'add', null);
        if v_apply then
          insert into accounting.wht_rules (tenant_id, name, vendor_type, service_category, rate)
          values (p_tenant, v_name, case when coalesce(w->>'service', '') like 'non_resident%' then 'non_resident' end,
            nullif(w->>'service', ''), v_new)
          returning id into v_id;
          perform accounting.pack_note(p_run, p_tenant, 'withholding', 'wht:' || v_name, v_name || ' ' || trim_scale(v_new) || '%',
            'accounting.wht_rules', v_id, null, 'insert', null);
        end if;
      end if;
    end loop;
    if v_wht_adds > 0 then
      if exists (select 1 from accounting.accounts a where a.tenant_id = p_tenant and a.code = '2170') then
        v_out := v_out || accounting.pack_line('withholding', 'account:2170', 'Account 2170 Withholding Tax Payable', 'exists', null);
      else
        v_out := v_out || accounting.pack_line('withholding', 'account:2170', 'Account 2170 Withholding Tax Payable', 'add', null);
        if v_apply then
          v_id := null;
          insert into accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
          values (p_tenant, '2170', 'Withholding Tax Payable', 'liability', true, false)
          on conflict (tenant_id, code) do nothing returning id into v_id;
          if v_id is not null then
            perform accounting.pack_note(p_run, p_tenant, 'withholding', 'account:2170', 'Account 2170 Withholding Tax Payable',
              'accounting.accounts', v_id, null, 'insert', null);
          end if;
        end if;
      end if;
    end if;
  end if;

  -- public holidays
  if p_step is null or p_step = 'holidays' then
    for h in select * from jsonb_array_elements(coalesce(p->'holidays', '[]')) loop
      continue when coalesce(h->>'date', '') !~ '^\d{4}-\d{2}-\d{2}$' or nullif(h->>'name', '') is null;
      v_d := (h->>'date')::date;
      continue when v_d = any (v_dates);
      v_dates := v_dates || v_d;
      v_label := left(h->>'name', 200) || ' (' || to_char(v_d, 'FMDD Mon YYYY') || ')';
      v_hname := null;
      select x.name into v_hname from hr.holidays x where x.tenant_id = p_tenant and x.holiday_date = v_d;
      if v_hname is not null then
        if lower(v_hname) = lower(left(h->>'name', 200)) then
          v_out := v_out || accounting.pack_line('holidays', 'holiday:' || v_d, v_label, 'exists', null);
        else
          v_out := v_out || accounting.pack_line('holidays', 'holiday:' || v_d, v_label, 'conflict', 'You have "' || v_hname || '" on that day. It stays.');
        end if;
      else
        v_out := v_out || accounting.pack_line('holidays', 'holiday:' || v_d, v_label, 'add', null);
        if v_apply then
          v_id := null;
          insert into hr.holidays (tenant_id, holiday_date, name) values (p_tenant, v_d, left(h->>'name', 200))
          on conflict (tenant_id, holiday_date) do nothing returning id into v_id;
          if v_id is not null then
            perform accounting.pack_note(p_run, p_tenant, 'holidays', 'holiday:' || v_d, v_label, 'hr.holidays', v_id, null, 'insert', null);
          end if;
        end if;
      end if;
    end loop;
  end if;

  return v_out;
end;
$$;

-- ---------------------------------------------------------------- industry pack plan
-- Same decisions as accounting.install_industry_pack.
create or replace function accounting.pack_plan_industry(p_tenant uuid, p_code text, p_step text, p_run uuid)
returns jsonb language plpgsql security invoker set search_path to '' as $$
declare
  ip accounting.industry_packs; v_out jsonb := '[]'; v_apply boolean := p_run is not null;
  m text; v_en boolean; a jsonb; i jsonb; v_names text[] := '{}'; v_codes text[] := '{}'; v_x text; v_id uuid;
  ti core.tenant_industry; v_label text; v_old_name text;
begin
  select * into ip from accounting.industry_packs where code = lower(coalesce(p_code, ''));
  if ip.code is null then raise exception 'That industry was not found'; end if;

  if p_step is null or p_step = 'modules' then
    for m in select distinct x from jsonb_array_elements_text(coalesce(ip.pack->'modules', '[]')) x loop
      v_en := null;
      select t.enabled into v_en from accounting.tenant_modules t where t.tenant_id = p_tenant and t.module_key = m;
      if v_en is true then
        v_out := v_out || accounting.pack_line('modules', 'module:' || m, 'Module: ' || m, 'exists', 'Already on');
      elsif v_en is false then
        v_out := v_out || accounting.pack_line('modules', 'module:' || m, 'Module: ' || m, 'conflict', 'You turned it off. It stays off.');
      else
        v_out := v_out || accounting.pack_line('modules', 'module:' || m, 'Module: ' || m, 'add', 'Turned on');
        if v_apply then
          insert into accounting.tenant_modules (tenant_id, module_key, enabled, source) values (p_tenant, m, true, 'industry:' || ip.code)
          on conflict (tenant_id, module_key) do nothing;
          if found then
            perform accounting.pack_note(p_run, p_tenant, 'modules', 'module:' || m, 'Module: ' || m, 'accounting.tenant_modules', null, m, 'insert', null);
          end if;
        end if;
      end if;
    end loop;
  end if;

  if p_step is null or p_step = 'accounts' then
    for a in select * from jsonb_array_elements(coalesce(ip.pack->'accounts', '[]')) loop
      continue when nullif(a->>'code', '') is null or nullif(a->>'name', '') is null;
      continue when lower(a->>'name') = any (v_names) or (a->>'code') = any (v_codes);
      v_names := v_names || lower(a->>'name'); v_codes := v_codes || (a->>'code');
      v_label := 'Account ' || (a->>'code') || ' ' || (a->>'name');
      v_x := null;
      select x.code into v_x from accounting.accounts x where x.tenant_id = p_tenant and lower(x.name) = lower(a->>'name') limit 1;
      if v_x is not null then
        v_out := v_out || accounting.pack_line('accounts', 'account:' || (a->>'code'), v_label, 'exists',
          case when v_x <> a->>'code' then 'You have it as ' || v_x end);
        continue;
      end if;
      v_old_name := null;
      select x.name into v_old_name from accounting.accounts x where x.tenant_id = p_tenant and x.code = a->>'code';
      if v_old_name is not null then
        v_out := v_out || accounting.pack_line('accounts', 'account:' || (a->>'code'), v_label, 'conflict',
          'Code ' || (a->>'code') || ' is already "' || v_old_name || '". This account is not added.');
      else
        v_out := v_out || accounting.pack_line('accounts', 'account:' || (a->>'code'), v_label, 'add', initcap(coalesce(a->>'type', '')));
        if v_apply then
          v_id := null;
          insert into accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
          values (p_tenant, a->>'code', a->>'name', a->>'type', false, false)
          on conflict (tenant_id, code) do nothing returning id into v_id;
          if v_id is not null then
            perform accounting.pack_note(p_run, p_tenant, 'accounts', 'account:' || (a->>'code'), v_label, 'accounting.accounts', v_id, null, 'insert', null);
          end if;
        end if;
      end if;
    end loop;
  end if;

  if p_step is null or p_step = 'items' then
    v_codes := '{}';
    for i in select * from jsonb_array_elements(coalesce(ip.pack->'items', '[]')) loop
      continue when nullif(i->>'sku', '') is null or nullif(i->>'name', '') is null;
      continue when (i->>'sku') = any (v_codes);
      v_codes := v_codes || (i->>'sku');
      v_label := 'Item ' || (i->>'name') || ' (' || (i->>'sku') || ')';
      v_old_name := null;
      select x.name into v_old_name from inventory.items x where x.tenant_id = p_tenant and x.sku = i->>'sku';
      if v_old_name is not null then
        if lower(v_old_name) = lower(i->>'name') then
          v_out := v_out || accounting.pack_line('items', 'item:' || (i->>'sku'), v_label, 'exists', null);
        else
          v_out := v_out || accounting.pack_line('items', 'item:' || (i->>'sku'), v_label, 'conflict',
            'Code ' || (i->>'sku') || ' is already "' || v_old_name || '". This item is not added.');
        end if;
      else
        v_out := v_out || accounting.pack_line('items', 'item:' || (i->>'sku'), v_label, 'add', null);
        if v_apply then
          v_id := null;
          insert into inventory.items (tenant_id, sku, name, price, unit)
          values (p_tenant, i->>'sku', i->>'name', coalesce(nullif(i->>'price', '')::numeric, 0), nullif(i->>'unit', ''))
          on conflict do nothing returning id into v_id;
          if v_id is not null then
            perform accounting.pack_note(p_run, p_tenant, 'items', 'item:' || (i->>'sku'), v_label, 'inventory.items', v_id, null, 'insert', null);
          end if;
        end if;
      end if;
    end loop;
  end if;

  if p_step is null or p_step = 'industry' then
    select * into ti from core.tenant_industry where tenant_id = p_tenant;
    if ti.tenant_id is not null and ti.code = ip.code then
      v_out := v_out || accounting.pack_line('industry', 'industry', 'Company industry: ' || ip.name, 'exists', null);
    else
      v_out := v_out || accounting.pack_line('industry', 'industry', 'Company industry: ' || ip.name,
        case when ti.tenant_id is null then 'add' else 'change' end,
        case when ti.tenant_id is null then null
          else 'Now ' || coalesce((select x.name from accounting.industry_packs x where x.code = ti.code), ti.code)
            || '. The industry setup checklist starts again for the new industry.' end);
      if v_apply then
        insert into core.tenant_industry (tenant_id, code, set_by) values (p_tenant, ip.code, auth.uid())
        on conflict (tenant_id) do update set code = excluded.code, set_by = excluded.set_by, set_at = now(),
          done = case when core.tenant_industry.code = excluded.code then core.tenant_industry.done else '{}' end,
          hidden = case when core.tenant_industry.code = excluded.code then core.tenant_industry.hidden else false end;
        perform accounting.pack_note(p_run, p_tenant, 'industry', 'industry', 'Company industry: ' || ip.name, 'core.tenant_industry',
          null, p_tenant::text, 'update', jsonb_build_object('row', case when ti.tenant_id is null then null else to_jsonb(ti) end));
      end if;
    end if;
  end if;

  return v_out;
end;
$$;

-- The pack version record (accounting.tenant_packs), last step of every run
create or replace function accounting.pack_plan_record(p_tenant uuid, p_kind text, p_code text, p_version integer, p_run uuid)
returns jsonb language plpgsql security invoker set search_path to '' as $$
declare tp accounting.tenant_packs; v_out jsonb; v_id uuid; v_res jsonb;
begin
  select * into tp from accounting.tenant_packs where tenant_id = p_tenant and kind = p_kind and code = p_code;
  if tp.id is null then
    v_out := accounting.pack_line('record', 'pack', 'Pack version ' || p_version, 'add', 'Recorded as installed');
  elsif tp.version = p_version then
    v_out := accounting.pack_line('record', 'pack', 'Pack version ' || p_version, 'exists', 'Already recorded at this version');
  else
    v_out := accounting.pack_line('record', 'pack', 'Pack version ' || p_version, 'change', 'Version ' || tp.version || ' becomes ' || p_version);
  end if;
  if p_run is not null then
    select jsonb_build_object('added_by_installer', count(*) filter (where action = 'insert'),
      'settings_changed', count(*) filter (where action = 'update')) into v_res
    from accounting.pack_run_items where run_id = p_run;
    insert into accounting.tenant_packs (tenant_id, kind, code, version, installed_by, result)
    values (p_tenant, p_kind, p_code, p_version, auth.uid(), v_res)
    on conflict (tenant_id, kind, code) do update set version = excluded.version, installed_at = now(),
      installed_by = excluded.installed_by, result = excluded.result
    returning id into v_id;
    perform accounting.pack_note(p_run, p_tenant, 'record', 'pack', 'Pack version ' || p_version, 'accounting.tenant_packs',
      v_id, null, 'update', jsonb_build_object('row', case when tp.id is null then null else to_jsonb(tp) end));
  end if;
  return v_out;
end;
$$;

-- The whole plan for a pack, preview only (writes nothing)
create or replace function accounting.pack_plan(p_tenant uuid, p_kind text, p_code text)
returns jsonb language plpgsql security invoker set search_path to '' as $$
declare v_out jsonb; v_code text; v_ver integer;
begin
  if p_kind = 'country' then
    v_code := upper(coalesce(p_code, ''));
    select version into v_ver from accounting.country_packs where country = v_code;
    v_out := accounting.pack_plan_country(p_tenant, v_code, null, null);
  elsif p_kind = 'industry' then
    v_code := lower(coalesce(p_code, ''));
    select version into v_ver from accounting.industry_packs where code = v_code;
    v_out := accounting.pack_plan_industry(p_tenant, v_code, null, null);
  else
    raise exception 'Pick a country or an industry pack';
  end if;
  return v_out || accounting.pack_plan_record(p_tenant, p_kind, v_code, v_ver, null);
end;
$$;

create or replace function accounting.pack_steps(p_kind text)
returns jsonb language sql immutable security invoker set search_path to '' as $$
  select case p_kind
    when 'country' then '[{"key":"currency","label":"Base currency"},{"key":"corporate_tax","label":"Corporate tax rate"},
      {"key":"local_book","label":"Local statutory book"},{"key":"tax_engine","label":"Tax rates for the tax engine"},
      {"key":"invoice_rates","label":"Tax rates on invoices"},{"key":"withholding","label":"Withholding tax rules"},
      {"key":"holidays","label":"Public holidays"},{"key":"record","label":"Save the pack version"}]'::jsonb
    else '[{"key":"modules","label":"Modules"},{"key":"accounts","label":"Chart of accounts"},{"key":"items","label":"Starter items"},
      {"key":"industry","label":"Company industry"},{"key":"record","label":"Save the pack version"}]'::jsonb
  end;
$$;

-- One step of a run, applied and recorded (p_run is always set here)
create or replace function accounting.pack_plan_step(p_tenant uuid, p_kind text, p_code text, p_step text, p_run uuid)
returns jsonb language plpgsql security invoker set search_path to '' as $$
declare v_code text; v_ver integer;
begin
  if p_step = 'record' then
    if p_kind = 'country' then
      v_code := upper(p_code); select version into v_ver from accounting.country_packs where country = v_code;
    else
      v_code := lower(p_code); select version into v_ver from accounting.industry_packs where code = v_code;
    end if;
    return accounting.pack_plan_record(p_tenant, p_kind, v_code, v_ver, p_run);
  elsif p_kind = 'country' then
    return accounting.pack_plan_country(p_tenant, p_code, p_step, p_run);
  else
    return accounting.pack_plan_industry(p_tenant, p_code, p_step, p_run);
  end if;
end;
$$;

-- Summary counts of a plan
create or replace function accounting.pack_counts(p_items jsonb)
returns jsonb language sql immutable security invoker set search_path to '' as $$
  select jsonb_build_object(
    'add', count(*) filter (where x->>'action' = 'add'),
    'change', count(*) filter (where x->>'action' = 'change'),
    'exists', count(*) filter (where x->>'action' = 'exists'),
    'conflict', count(*) filter (where x->>'action' = 'conflict'),
    'skip', count(*) filter (where x->>'action' = 'skip'))
  from jsonb_array_elements(coalesce(p_items, '[]')) x;
$$;

-- Compatibility of installing this pack now (shared by the user functions below; no access check here)
create or replace function accounting.pack_compat_core(p_tenant uuid, p_kind text, p_code text, p_items jsonb)
returns jsonb language plpgsql stable security invoker set search_path to '' as $$
declare
  v_code text; v_ver integer; v_name text; tp accounting.tenant_packs; v_open accounting.pack_runs;
  v_block jsonb := '[]'; v_warn jsonb := '[]'; v_state text; v_objs text[]; r record;
begin
  if p_kind = 'country' then
    v_code := upper(coalesce(p_code, ''));
    select version, name into v_ver, v_name from accounting.country_packs where country = v_code;
  else
    v_code := lower(coalesce(p_code, ''));
    select version, name into v_ver, v_name from accounting.industry_packs where code = v_code;
  end if;
  if v_ver is null then raise exception 'That pack was not found'; end if;
  select * into tp from accounting.tenant_packs where tenant_id = p_tenant and kind = p_kind and code = v_code;
  v_state := case when tp.id is null then 'new' when tp.version = v_ver then 'same' when tp.version < v_ver then 'upgrade' else 'older' end;

  select * into v_open from accounting.pack_runs where tenant_id = p_tenant and kind = p_kind and code = v_code
    and status in ('approved', 'running', 'failed') limit 1;
  if v_open.id is not null then
    v_block := v_block || jsonb_build_array(case v_open.status
      when 'failed' then 'An earlier install of this pack stopped part way. Resume it or undo it first.'
      when 'running' then 'An install of this pack is running now.'
      else 'An install of this pack is approved and waiting. Install it or cancel it first.' end);
  end if;
  if v_state = 'older' then
    v_block := v_block || jsonb_build_array('You have version ' || tp.version || ' but the pack is now version ' || v_ver
      || ' (older). Ask the Get-ly team before installing it.');
  end if;

  if (select count(*) from jsonb_array_elements(p_items) x where x->>'action' = 'conflict') > 0 then
    v_warn := v_warn || jsonb_build_array((select count(*) from jsonb_array_elements(p_items) x where x->>'action' = 'conflict')
      || ' thing(s) in the pack differ from what you already have. Yours are kept; see the preview.');
  end if;
  if exists (select 1 from jsonb_array_elements(p_items) x where x->>'action' = 'change' and x->>'step' = 'industry') then
    v_warn := v_warn || jsonb_build_array('This changes your company industry, and its setup checklist starts again.');
  end if;
  if p_kind = 'country' and exists (select 1 from accounting.country_packs where country = v_code and status = 'starter') then
    v_warn := v_warn || jsonb_build_array('This is a starter pack written from public sources. Check the rates with your accountant.');
  end if;

  -- things an earlier run of this pack added that the current version no longer has: they stay
  v_objs := array(select x->>'obj' from jsonb_array_elements(p_items) x);
  for r in
    select i.label, x.pack_version from accounting.pack_run_items i join accounting.pack_runs x on x.id = i.run_id
    where x.tenant_id = p_tenant and x.kind = p_kind and x.code = v_code and x.status = 'done'
      and i.action = 'insert' and i.undone_at is null and not (i.obj = any (v_objs))
      and accounting.pack_row(i.tbl, p_tenant, i.ref_id, i.ref_key) is not null
    order by i.id limit 20
  loop
    v_warn := v_warn || jsonb_build_array(r.label || ' came with version ' || r.pack_version
      || ' and is not in version ' || v_ver || '. It stays; undo that install to remove it.');
  end loop;

  return jsonb_build_object('kind', p_kind, 'code', v_code, 'name', v_name, 'pack_version', v_ver,
    'installed_version', tp.version, 'installed_at', tp.installed_at, 'state', v_state,
    'blockers', v_block, 'warnings', v_warn, 'can_install', jsonb_array_length(v_block) = 0,
    'open_run', v_open.id, 'open_status', v_open.status);
end;
$$;

-- ---------------------------------------------------------------- user functions

-- What installing a pack would do, per object, and whether it can be installed now. Writes nothing.
create or replace function accounting.pack_preview(p_tenant uuid, p_kind text, p_code text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_items jsonb; v_compat jsonb;
begin
  perform accounting.require_member(p_tenant);
  if p_kind not in ('country', 'industry') then raise exception 'Pick a country or an industry pack'; end if;
  v_items := accounting.pack_plan(p_tenant, p_kind, p_code);
  v_compat := accounting.pack_compat_core(p_tenant, p_kind, p_code, v_items);
  return v_compat || jsonb_build_object('items', v_items, 'counts', accounting.pack_counts(v_items), 'steps', accounting.pack_steps(p_kind),
    'hash', md5(jsonb_build_object('v', v_compat->'pack_version', 'items', v_items)::text));
end;
$$;

-- Compatibility only (for a newer version of a pack already installed)
create or replace function accounting.pack_compat(p_tenant uuid, p_kind text, p_code text)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_member(p_tenant);
  if p_kind not in ('country', 'industry') then raise exception 'Pick a country or an industry pack'; end if;
  return accounting.pack_compat_core(p_tenant, p_kind, p_code, accounting.pack_plan(p_tenant, p_kind, p_code));
end;
$$;

-- Approve exactly what was previewed. Refused when the pack or the company's data changed since the preview.
create or replace function accounting.pack_run_approve(p_tenant uuid, p_kind text, p_code text, p_hash text, p_note text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_items jsonb; v_compat jsonb; v_hash text; v_id uuid;
begin
  perform accounting.require_manager(p_tenant);
  if p_kind not in ('country', 'industry') then raise exception 'Pick a country or an industry pack'; end if;
  v_items := accounting.pack_plan(p_tenant, p_kind, p_code);
  v_compat := accounting.pack_compat_core(p_tenant, p_kind, p_code, v_items);
  v_hash := md5(jsonb_build_object('v', v_compat->'pack_version', 'items', v_items)::text);
  if p_hash is distinct from v_hash then
    raise exception 'The pack or your data changed since you previewed it. Preview it again before approving.';
  end if;
  if not (v_compat->>'can_install')::boolean then raise exception '%', v_compat->'blockers'->>0; end if;
  insert into accounting.pack_runs (tenant_id, kind, code, pack_version, from_version, steps, preview, preview_hash, note, approved_by)
  values (p_tenant, p_kind, v_compat->>'code', (v_compat->>'pack_version')::int, nullif(v_compat->>'installed_version', '')::int,
    (select jsonb_agg(s || jsonb_build_object('status', 'pending')) from jsonb_array_elements(accounting.pack_steps(p_kind)) s),
    jsonb_build_object('counts', accounting.pack_counts(v_items), 'items', v_items), v_hash, nullif(btrim(p_note), ''), auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'status', 'approved');
end;
$$;

-- Run (or resume) an approved install. Each step runs on its own: a failing step is rolled back and marked
-- failed with the reason, steps before it stay done, and calling this again resumes from the failed step.
create or replace function accounting.pack_run_install(p_tenant uuid, p_run uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r accounting.pack_runs; v_ver integer; s jsonb; i integer := 0; v_items jsonb; v_msg text;
begin
  perform accounting.require_manager(p_tenant);
  select * into r from accounting.pack_runs where id = p_run and tenant_id = p_tenant for update;
  if r.id is null then raise exception 'Not found'; end if;
  if r.status not in ('approved', 'failed') then raise exception 'This install is already %', r.status; end if;
  if r.kind = 'country' then select version into v_ver from accounting.country_packs where country = r.code;
  else select version into v_ver from accounting.industry_packs where code = r.code; end if;
  if v_ver is distinct from r.pack_version then
    raise exception 'The pack changed to version % after this install was approved. Undo this install and preview the new version.', v_ver;
  end if;

  update accounting.pack_runs set status = 'running', installed_by = auth.uid(), started_at = coalesce(started_at, now()), last_error = null
  where id = p_run;

  for s in select * from jsonb_array_elements(r.steps) loop
    if s->>'status' <> 'done' then
      begin
        v_items := accounting.pack_plan_step(p_tenant, r.kind, r.code, s->>'key', p_run);
        perform accounting.pack_snap(p_run, s->>'key');
        update accounting.pack_runs set steps = jsonb_set(steps, array[i::text], s || jsonb_build_object('status', 'done',
          'added', (select count(*) from accounting.pack_run_items x where x.run_id = p_run and x.step = s->>'key' and x.action = 'insert'),
          'changed', (select count(*) from accounting.pack_run_items x where x.run_id = p_run and x.step = s->>'key' and x.action = 'update'),
          'kept', (select count(*) from jsonb_array_elements(v_items) y where y->>'action' in ('exists', 'conflict')),
          'error', null, 'at', now()))
        where id = p_run;
      exception when others then
        get stacked diagnostics v_msg = message_text;
        update accounting.pack_runs set status = 'failed', last_error = v_msg,
          steps = jsonb_set(steps, array[i::text], s || jsonb_build_object('status', 'failed', 'error', v_msg, 'at', now()))
        where id = p_run;
        return jsonb_build_object('id', p_run, 'status', 'failed', 'step', s->>'label', 'error', v_msg);
      end;
    end if;
    i := i + 1;
  end loop;

  perform accounting.pack_snap(p_run, null);
  update accounting.pack_runs set status = 'done', finished_at = now() where id = p_run;
  return jsonb_build_object('id', p_run, 'status', 'done',
    'added', (select count(*) from accounting.pack_run_items x where x.run_id = p_run and x.action = 'insert'),
    'changed', (select count(*) from accounting.pack_run_items x where x.run_id = p_run and x.action = 'update' and x.step <> 'record'));
end;
$$;

-- Undo a run. Only what the run created or changed, and only if nobody has used or edited it since.
-- With p_check_only, says whether it can be undone (and why not) without changing anything.
create or replace function accounting.pack_run_undo(p_tenant uuid, p_run uuid, p_check_only boolean default false)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  r accounting.pack_runs; it record; v_cur jsonb; v_block jsonb := '[]'; v_uses text[]; k text;
  v_removed int := 0; v_restored int := 0; v_left int := 0; v_n int := 0; v_journals boolean; v_rates uuid[];
begin
  perform accounting.require_manager(p_tenant);
  select * into r from accounting.pack_runs where id = p_run and tenant_id = p_tenant for update;
  if r.id is null then raise exception 'Not found'; end if;
  if r.status in ('undone', 'cancelled') then raise exception 'This install was already undone'; end if;
  if r.status = 'running' then raise exception 'This install is still running'; end if;
  if r.status = 'approved' then
    if p_check_only then return jsonb_build_object('can_undo', true, 'blockers', '[]'::jsonb, 'items', 0); end if;
    update accounting.pack_runs set status = 'cancelled', undone_by = auth.uid(), undone_at = now() where id = p_run;
    return jsonb_build_object('undone', true, 'cancelled', true, 'removed', 0, 'restored', 0);
  end if;

  if exists (select 1 from accounting.pack_runs x where x.tenant_id = p_tenant and x.kind = r.kind and x.code = r.code
      and x.created_at > r.created_at and x.status in ('running', 'failed', 'done')) then
    v_block := v_block || jsonb_build_array(jsonb_build_object('label', 'A later install of this pack',
      'reason', 'Undo the later install of this pack first'));
  end if;
  v_journals := exists (select 1 from accounting.journal_entries j where j.tenant_id = p_tenant);
  v_rates := array(select i.ref_id from accounting.pack_run_items i where i.run_id = p_run
    and i.tbl = 'accounting.tax_jurisdiction_rates' and i.ref_id is not null);

  for it in select * from accounting.pack_run_items where run_id = p_run and undone_at is null and step <> 'record' order by id desc loop
    v_cur := accounting.pack_row(it.tbl, p_tenant, it.ref_id, it.ref_key);
    continue when v_cur is null;  -- already gone
    v_n := v_n + 1;
    if it.action = 'insert' then
      if v_cur is distinct from it.after then
        v_block := v_block || jsonb_build_array(jsonb_build_object('label', it.label, 'reason', 'Edited since it was installed'));
      end if;
      if it.ref_id is not null then
        v_uses := accounting.pack_row_uses(it.tbl, it.ref_id, p_run);
        if cardinality(v_uses) > 0 then
          v_block := v_block || jsonb_build_array(jsonb_build_object('label', it.label, 'reason', 'In use in: ' || array_to_string(v_uses, ', ')));
        end if;
      end if;
      if it.tbl = 'accounting.tax_categories' and exists (select 1 from accounting.tax_jurisdiction_rates jr
          where jr.tenant_id = p_tenant and jr.category_code = v_cur->>'code' and not (jr.id = any (v_rates))) then
        v_block := v_block || jsonb_build_array(jsonb_build_object('label', it.label, 'reason', 'Used by tax rates you added'));
      end if;
    elsif it.tbl = 'core.tenant_industry' then
      if v_cur is distinct from it.after then
        v_block := v_block || jsonb_build_array(jsonb_build_object('label', it.label, 'reason', 'Changed since (industry or its checklist)'));
      end if;
    else
      for k in select jsonb_object_keys(it.before) loop
        if (v_cur->k) is distinct from (it.after->k) then
          v_block := v_block || jsonb_build_array(jsonb_build_object('label', it.label, 'reason', 'Changed since it was installed'));
          exit;
        end if;
      end loop;
      if v_journals and it.tbl in ('accounting.settings', 'accounting.books') then
        v_block := v_block || jsonb_build_array(jsonb_build_object('label', it.label, 'reason', 'Entries are now posted in this currency'));
      end if;
    end if;
  end loop;

  if jsonb_array_length(v_block) > 0 then
    return jsonb_build_object('undone', false, 'can_undo', false, 'blockers', v_block);
  end if;
  if p_check_only then return jsonb_build_object('can_undo', true, 'blockers', '[]'::jsonb, 'items', v_n); end if;

  begin
    for it in select * from accounting.pack_run_items where run_id = p_run and undone_at is null order by id desc loop
      v_cur := accounting.pack_row(it.tbl, p_tenant, it.ref_id, it.ref_key);
      if it.step = 'record' then
        if v_cur is not null and v_cur is not distinct from it.after then
          if jsonb_typeof(it.before->'row') is distinct from 'object' then
            delete from accounting.tenant_packs where id = it.ref_id and tenant_id = p_tenant;
          else
            update accounting.tenant_packs set version = (it.before #>> '{row,version}')::int,
              installed_at = (it.before #>> '{row,installed_at}')::timestamptz,
              installed_by = (it.before #>> '{row,installed_by}')::uuid, result = coalesce(it.before #> '{row,result}', '{}')
            where id = it.ref_id and tenant_id = p_tenant;
          end if;
          v_restored := v_restored + 1;
        else
          v_left := v_left + 1;
        end if;
      elsif v_cur is null then
        null;
      elsif it.action = 'insert' then
        perform accounting.pack_row_delete(it.tbl, p_tenant, it.ref_id, it.ref_key);
        v_removed := v_removed + 1;
      elsif it.tbl = 'accounting.settings' then
        update accounting.settings set base_currency = it.before->>'base_currency', updated_at = now() where tenant_id = p_tenant;
        v_restored := v_restored + 1;
      elsif it.tbl = 'accounting.books' then
        update accounting.books set currency = it.before->>'currency' where id = it.ref_id and tenant_id = p_tenant;
        v_restored := v_restored + 1;
      elsif it.tbl = 'core.tenant_industry' then
        if jsonb_typeof(it.before->'row') is distinct from 'object' then
          delete from core.tenant_industry where tenant_id = p_tenant;
        else
          update core.tenant_industry t set code = x.code, done = x.done, hidden = x.hidden, set_by = x.set_by, set_at = x.set_at, template = x.template
          from jsonb_populate_record(null::core.tenant_industry, it.before->'row') x where t.tenant_id = p_tenant;
        end if;
        v_restored := v_restored + 1;
      end if;
      update accounting.pack_run_items set undone_at = now() where id = it.id;
    end loop;
  exception when foreign_key_violation or raise_exception then
    raise exception 'Something this install added is now in use, so nothing was undone';
  end;

  update accounting.pack_runs set status = 'undone', undone_by = auth.uid(), undone_at = now() where id = p_run;
  return jsonb_build_object('undone', true, 'removed', v_removed, 'restored', v_restored, 'record_left', v_left > 0);
end;
$$;

-- Install history: runs (with steps) and packs installed before runs were kept
create or replace function accounting.pack_runs_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.require_member(p_tenant);
  return jsonb_build_object(
    'runs', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind, 'code', r.code,
        'name', coalesce((select c.name from accounting.country_packs c where r.kind = 'country' and c.country = r.code),
                         (select x.name from accounting.industry_packs x where r.kind = 'industry' and x.code = r.code), r.code),
        'pack_version', r.pack_version, 'from_version', r.from_version, 'status', r.status, 'steps', r.steps,
        'counts', r.preview->'counts', 'note', r.note, 'last_error', r.last_error,
        'approved_by', discuss.display_name(p_tenant, r.approved_by), 'approved_at', r.approved_at,
        'installed_by', discuss.display_name(p_tenant, r.installed_by), 'started_at', r.started_at, 'finished_at', r.finished_at,
        'undone_by', discuss.display_name(p_tenant, r.undone_by), 'undone_at', r.undone_at,
        'added', (select count(*) from accounting.pack_run_items i where i.run_id = r.id and i.action = 'insert'),
        'changed', (select count(*) from accounting.pack_run_items i where i.run_id = r.id and i.action = 'update' and i.step <> 'record'))
      order by r.created_at desc) from accounting.pack_runs r where r.tenant_id = p_tenant), '[]'),
    'legacy', coalesce((select jsonb_agg(jsonb_build_object('kind', tp.kind, 'code', tp.code, 'version', tp.version,
        'installed_at', tp.installed_at) order by tp.installed_at desc)
      from accounting.tenant_packs tp where tp.tenant_id = p_tenant
        and not exists (select 1 from accounting.pack_runs r where r.tenant_id = p_tenant and r.kind = tp.kind and r.code = tp.code
          and r.status = 'done')), '[]'));
end;
$$;

-- What one run created or changed, with what the preview showed at approval
create or replace function accounting.pack_run_detail(p_tenant uuid, p_run uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r accounting.pack_runs;
begin
  perform accounting.require_member(p_tenant);
  select * into r from accounting.pack_runs where id = p_run and tenant_id = p_tenant;
  if r.id is null then raise exception 'Not found'; end if;
  return jsonb_build_object('id', r.id, 'status', r.status, 'steps', r.steps, 'preview', r.preview->'items',
    'items', coalesce((select jsonb_agg(jsonb_build_object('step', i.step, 'label', i.label, 'action', i.action,
        'undone', i.undone_at is not null,
        'gone', i.step <> 'record' and accounting.pack_row(i.tbl, p_tenant, i.ref_id, i.ref_key) is null) order by i.id)
      from accounting.pack_run_items i where i.run_id = r.id), '[]'));
end;
$$;

-- ---------------------------------------------------------------- deployment choice

-- How this company runs, and its requests for another kind of deployment. Only SaaS is self-serve.
create or replace function accounting.deployment_get(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_live accounting.deployment_requests;
begin
  perform accounting.require_member(p_tenant);
  select * into v_live from accounting.deployment_requests where tenant_id = p_tenant and status = 'live' order by updated_at desc limit 1;
  return jsonb_build_object(
    'current', coalesce(v_live.mode, 'saas'),
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'mode', d.mode, 'status', d.status, 'details', d.details,
        'note', d.note, 'team_note', d.team_note, 'requested_at', d.requested_at, 'updated_at', d.updated_at,
        'requested_by', discuss.display_name(p_tenant, d.requested_by),
        'build', (select jsonb_build_object('status', g.status, 'last_seen', g.last_seen) from guard.installs g where g.id = d.guard_install_id))
      order by d.requested_at desc) from accounting.deployment_requests d where d.tenant_id = p_tenant), '[]'));
end;
$$;

create or replace function accounting.deployment_request(p_tenant uuid, p_mode text, p_details jsonb default '{}', p_note text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_details jsonb;
begin
  perform accounting.require_manager(p_tenant);
  if p_mode = 'saas' then raise exception 'Your company already runs on Get-ly SaaS. Nothing to request.'; end if;
  if p_mode is null or p_mode not in ('dedicated_cloud', 'private_cloud', 'on_prem', 'hybrid') then raise exception 'Pick a deployment type'; end if;
  if exists (select 1 from accounting.deployment_requests where tenant_id = p_tenant and status in ('requested', 'in_review', 'planned')) then
    raise exception 'You already have an open request. Withdraw it first to ask for something else.';
  end if;
  -- keep only the known fields, as short text
  select coalesce(jsonb_object_agg(k, left(p_details->>k, 200)), '{}') into v_details
  from unnest(array['region', 'users', 'data_residency', 'cloud_provider', 'timeline', 'it_contact_role']) k
  where nullif(btrim(coalesce(p_details->>k, '')), '') is not null;
  insert into accounting.deployment_requests (tenant_id, mode, details, note, requested_by)
  values (p_tenant, p_mode, v_details, nullif(left(btrim(coalesce(p_note, '')), 2000), ''), auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'status', 'requested');
end;
$$;

create or replace function accounting.deployment_withdraw(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  update accounting.deployment_requests set status = 'withdrawn', updated_at = now()
  where id = p_id and tenant_id = p_tenant and status in ('requested', 'in_review', 'planned');
  if not found then raise exception 'That request is not open'; end if;
end;
$$;

-- Get-ly team (platform admins): every request, and moving one along / linking an encrypted build
create or replace function public.platform_deployment_requests()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  return coalesce((select jsonb_agg(to_jsonb(d) || jsonb_build_object('company', t.name) order by d.requested_at desc)
    from accounting.deployment_requests d join public.tenants t on t.id = d.tenant_id), '[]');
end;
$$;

create or replace function public.platform_deployment_request_set(p_id uuid, p_status text, p_team_note text default null, p_guard_install text default null)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  if p_status not in ('requested', 'in_review', 'planned', 'live', 'declined', 'withdrawn') then raise exception 'Unknown status'; end if;
  if p_guard_install is not null and not exists (select 1 from guard.installs where id = p_guard_install) then
    raise exception 'No customer build with that install id';
  end if;
  update accounting.deployment_requests set status = p_status, team_note = coalesce(nullif(btrim(p_team_note), ''), team_note),
    guard_install_id = coalesce(p_guard_install, guard_install_id), updated_at = now()
  where id = p_id;
  if not found then raise exception 'Not found'; end if;
end;
$$;

-- ---------------------------------------------------------------- grants
revoke all on function accounting.pack_row(text, uuid, uuid, text), accounting.pack_row_delete(text, uuid, uuid, text),
  accounting.pack_row_uses(text, uuid, uuid), accounting.pack_note(uuid, uuid, text, text, text, text, uuid, text, text, jsonb),
  accounting.pack_snap(uuid, text), accounting.pack_line(text, text, text, text, text),
  accounting.pack_plan_country(uuid, text, text, uuid), accounting.pack_plan_industry(uuid, text, text, uuid),
  accounting.pack_plan_record(uuid, text, text, integer, uuid), accounting.pack_plan(uuid, text, text),
  accounting.pack_plan_step(uuid, text, text, text, uuid), accounting.pack_steps(text), accounting.pack_counts(jsonb),
  accounting.pack_compat_core(uuid, text, text, jsonb)
  from public, anon, authenticated;

revoke all on function accounting.pack_preview(uuid, text, text), accounting.pack_compat(uuid, text, text),
  accounting.pack_run_approve(uuid, text, text, text, text), accounting.pack_run_install(uuid, uuid),
  accounting.pack_run_undo(uuid, uuid, boolean), accounting.pack_runs_list(uuid), accounting.pack_run_detail(uuid, uuid),
  accounting.deployment_get(uuid), accounting.deployment_request(uuid, text, jsonb, text), accounting.deployment_withdraw(uuid, uuid),
  public.platform_deployment_requests(), public.platform_deployment_request_set(uuid, text, text, text)
  from public, anon;
grant execute on function accounting.pack_preview(uuid, text, text), accounting.pack_compat(uuid, text, text),
  accounting.pack_run_approve(uuid, text, text, text, text), accounting.pack_run_install(uuid, uuid),
  accounting.pack_run_undo(uuid, uuid, boolean), accounting.pack_runs_list(uuid), accounting.pack_run_detail(uuid, uuid),
  accounting.deployment_get(uuid), accounting.deployment_request(uuid, text, jsonb, text), accounting.deployment_withdraw(uuid, uuid),
  public.platform_deployment_requests(), public.platform_deployment_request_set(uuid, text, text, text)
  to authenticated;

notify pgrst, 'reload schema';
