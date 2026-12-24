-- Tables, rules and functions as they were on live on 2026-12-23 (shape only, no data), with small stand-ins for the rest.
create schema hr; create schema projects; create schema accounting; create schema distribution; create schema sysadmin; create schema access; create schema einvoice; create schema core; create schema platform; create schema planning;
grant usage on schema hr, projects, accounting, distribution, core, planning, public, storage to authenticated;
-- as on live: calls without a sign-in reach these only
grant usage on schema projects, distribution, planning, public, storage to anon;
set check_function_bodies = off;
create table if not exists storage.objects (id uuid default gen_random_uuid() primary key, bucket_id text, name text, metadata jsonb, created_at timestamptz default now(), unique (bucket_id, name));
alter table storage.objects enable row level security;
grant insert, select on storage.objects to anon, authenticated;
create or replace function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated;
create function access.signin_ok(uuid) returns boolean language sql as $$ select true $$;
create function access.check(p uuid, a boolean, ok boolean, msg text) returns void language plpgsql as $$ begin if not ok then raise exception '%', msg using errcode = '42501'; end if; end $$;
create function platform.track(text, uuid) returns void language sql as $$ $$;
create function accounting.base_currency(uuid) returns text language sql as $$ select 'GBP' $$;
create function accounting.set_base_currency(uuid, text) returns void language sql as $$ $$;
create function accounting.require_member(uuid) returns text language sql as $$ select 'owner' $$;
create function accounting.bill_capture_match(uuid, uuid) returns void language sql as $$ $$;
create function accounting.sheet_feed_serve(p_token_hash text, p_ip text) returns jsonb language sql as $$ select jsonb_build_object('status', 'ok', 'hash', p_token_hash) $$;
create function distribution._guard() returns void language sql as $$ $$;
create function public.is_test_company(uuid) returns boolean language sql as $$ select false $$;
create table accounting.bill_capture_settings (tenant_id uuid not null, inbox_token text not null, created_at timestamp without time zone default now() not null, updated_at timestamp without time zone default now() not null);
create table accounting.bill_capture_whatsapp_senders (phone text not null, tenant_id uuid not null, created_at timestamp without time zone default now() not null);
create table accounting.bill_captures (id uuid default gen_random_uuid() not null primary key, tenant_id uuid not null, storage_path text not null, file_name text not null, mime_type text not null, size_bytes bigint not null, source text default 'upload'::text not null, status text default 'new'::text not null, extraction jsonb, fields jsonb, confidence jsonb, vendor_id uuid, vendor_score numeric(4,3), po_id uuid, account_id uuid, duplicate_bill_id uuid, duplicate_capture_id uuid, duplicate_reason text, review_notes text[] default '{}'::text[] not null, bill_id uuid, error text, reject_reason text, uploaded_by uuid default auth.uid(), created_at timestamp without time zone default now() not null, updated_at timestamp without time zone default now() not null, kind text default 'bill'::text not null, expense_id uuid, sender text);
create table distribution.autopilot_settings (id boolean default true not null primary key, enabled boolean default false not null, route_leads boolean default true not null, rescue_stale_days integer default 21 not null, dormant_days integer default 60 not null, auto_tier boolean default true not null, accrue_commissions boolean default true not null, updated_at timestamp with time zone default now() not null, feed_signups boolean default false not null);
create table hr.departments (id uuid default gen_random_uuid() not null primary key, tenant_id uuid not null, name text not null, created_at timestamp without time zone default now() not null);
create table hr.employees (id uuid default gen_random_uuid() not null primary key, tenant_id uuid not null, employee_number integer not null, first_name text not null, last_name text default ''::text not null, email text, phone text, job_title text, department_id uuid, manager_id uuid, user_id uuid, employment_type text default 'full_time'::text not null, start_date date not null, end_date date, cost_center_id uuid, created_at timestamp without time zone default now() not null, updated_at timestamp without time zone default now() not null, work_location text);
create table hr.okr_key_results (id uuid default gen_random_uuid() not null primary key, tenant_id uuid not null, objective_id uuid not null, title text not null, unit text, direction text default 'up'::text not null, start_value numeric default 0 not null, target_value numeric not null, current_value numeric default 0 not null, weight numeric default 1 not null, confidence integer, owner_employee_id uuid, created_at timestamp with time zone default now() not null, updated_at timestamp with time zone default now() not null);
create table hr.okr_objectives (id uuid default gen_random_uuid() not null primary key, tenant_id uuid not null, title text not null, description text, level text default 'company'::text not null, department_id uuid, owner_employee_id uuid, parent_id uuid, period_label text, period_start date not null, period_end date not null, created_by uuid default auth.uid(), created_at timestamp with time zone default now() not null, updated_at timestamp with time zone default now() not null);
create table projects.projects (id uuid default gen_random_uuid() not null primary key, tenant_id uuid not null, number text not null, name text not null, description text, customer_id uuid, company_id uuid, deal_id uuid, manager_id uuid, status text default 'planned'::text not null, start_date date, end_date date, billing_type text default 'time_materials'::text not null, fixed_price numeric(14,2), hourly_rate numeric(12,2), budget_hours numeric(10,2), budget_amount numeric(14,2), share_token text, created_by uuid, created_at timestamp without time zone default now() not null, updated_at timestamp without time zone default now() not null, done_at timestamp without time zone, kind text, template_id uuid, share_options jsonb, share_expires_at timestamp without time zone);
create table projects.stages (id uuid default gen_random_uuid() not null primary key, tenant_id uuid not null, project_id uuid not null, name text not null, "position" integer default 0 not null, is_done boolean default false not null);
create table projects.tasks (id uuid default gen_random_uuid() not null primary key, tenant_id uuid not null, project_id uuid not null, stage_id uuid not null, milestone_id uuid, title text not null, description text, assignees uuid[] default '{}'::uuid[] not null, start_date date, due_date date, priority text default 'normal'::text not null, tags text[] default '{}'::text[] not null, estimated_hours numeric(8,2), checklist jsonb default '[]'::jsonb not null, blocked_by uuid[] default '{}'::uuid[] not null, "position" integer default 0 not null, done_at timestamp without time zone, created_by uuid, created_at timestamp without time zone default now() not null, updated_at timestamp without time zone default now() not null, owner_role text, customer_visible boolean, recurrence jsonb, series_id uuid, occurrence integer, parent_id uuid, custom jsonb default '{}'::jsonb not null);
create table projects.time_entries (id uuid default gen_random_uuid() not null primary key, tenant_id uuid not null, project_id uuid not null, task_id uuid, user_id uuid not null, entry_date date not null, hours numeric(6,2) not null, note text, billable boolean default true not null, rate numeric(12,2) default 0 not null, status text default 'draft'::text not null, decided_by uuid, decided_at timestamp without time zone, decision_note text, invoice_id uuid, created_by uuid, created_at timestamp without time zone default now() not null, updated_at timestamp without time zone default now() not null);
create table public.tenant_members (tenant_id uuid not null, user_id uuid not null, role text default 'owner'::text not null, created_at timestamp without time zone default now());
create table public.tenants (id uuid default gen_random_uuid() not null primary key, name text not null, created_at timestamp without time zone default now(), is_active boolean default true);
create table sysadmin.module_calls (schema_name text not null, name text not null, kind text not null, modules text[] not null);
create table sysadmin.server_key_policy (id boolean default true not null primary key, legacy_allowed boolean default true not null, updated_at timestamp with time zone default now() not null);
create table sysadmin.server_keys (name text not null, key_sha256 bytea not null, scopes text[] not null, created_at timestamp with time zone default now() not null, retired_at timestamp with time zone);
alter table sysadmin.server_keys add constraint server_keys_key_sha256_key UNIQUE (key_sha256);
alter table accounting.bill_captures add constraint bill_captures_storage_path_key UNIQUE (storage_path);
alter table accounting.bill_captures add constraint bill_captures_kind_check CHECK ((kind = ANY (ARRAY['bill'::text, 'expense'::text])));
alter table accounting.bill_captures add constraint bill_captures_mime_type_check CHECK ((mime_type = ANY (ARRAY['application/pdf'::text, 'image/jpeg'::text, 'image/png'::text, 'application/xml'::text])));
alter table accounting.bill_captures add constraint bill_captures_reject_reason_check CHECK ((length(reject_reason) <= 500));
alter table accounting.bill_captures add constraint bill_captures_sender_check CHECK ((length(sender) <= 320));
alter table accounting.bill_captures add constraint bill_captures_size_bytes_check CHECK (((size_bytes > 0) AND (size_bytes <= 10485760)));
alter table accounting.bill_captures add constraint bill_captures_source_check CHECK ((source = ANY (ARRAY['upload'::text, 'email'::text, 'einvoice'::text, 'whatsapp'::text])));
alter table accounting.bill_captures add constraint bill_captures_status_check CHECK ((status = ANY (ARRAY['new'::text, 'extracted'::text, 'needs_review'::text, 'created'::text, 'rejected'::text])));
alter table accounting.bill_captures add constraint bill_captures_storage_path_check CHECK ((length(storage_path) <= 500));
alter table projects.tasks add constraint tasks_check CHECK (((due_date IS NULL) OR (start_date IS NULL) OR (due_date >= start_date)));
alter table projects.tasks add constraint tasks_checklist_check CHECK ((jsonb_typeof(checklist) = 'array'::text));
alter table projects.tasks add constraint tasks_description_check CHECK ((length(description) <= 10000));
alter table projects.tasks add constraint tasks_estimated_hours_check CHECK ((estimated_hours >= (0)::numeric));
alter table projects.tasks add constraint tasks_occurrence_check CHECK (((occurrence IS NULL) OR ((occurrence >= 1) AND (occurrence <= 100000))));
alter table projects.tasks add constraint tasks_priority_check CHECK ((priority = ANY (ARRAY['low'::text, 'normal'::text, 'high'::text, 'urgent'::text])));
alter table projects.tasks add constraint tasks_recurrence_check CHECK (((recurrence IS NULL) OR (jsonb_typeof(recurrence) = 'object'::text)));
alter table projects.tasks add constraint tasks_title_check CHECK (((length(btrim(title)) >= 1) AND (length(btrim(title)) <= 300)));
alter table sysadmin.server_keys add constraint server_keys_key_sha256_check CHECK ((length(key_sha256) = 32));
alter table sysadmin.server_keys add constraint server_keys_scopes_check CHECK ((cardinality(scopes) > 0));
alter table hr.okr_key_results add constraint okr_key_results_check CHECK ((((direction = 'up'::text) AND (target_value >= start_value)) OR ((direction = 'down'::text) AND (target_value <= start_value))));
alter table hr.okr_key_results add constraint okr_key_results_confidence_check CHECK (((confidence >= 1) AND (confidence <= 10)));
alter table hr.okr_key_results add constraint okr_key_results_direction_check CHECK ((direction = ANY (ARRAY['up'::text, 'down'::text])));
alter table hr.okr_key_results add constraint okr_key_results_title_check CHECK (((char_length(btrim(title)) >= 1) AND (char_length(btrim(title)) <= 200)));
alter table hr.okr_key_results add constraint okr_key_results_unit_check CHECK ((char_length(unit) <= 30));
alter table hr.okr_key_results add constraint okr_key_results_weight_check CHECK (((weight > (0)::numeric) AND (weight <= (100)::numeric)));
alter table hr.okr_objectives add constraint okr_objectives_check CHECK ((period_end >= period_start));
alter table hr.okr_objectives add constraint okr_objectives_check1 CHECK (((parent_id IS NULL) OR (parent_id <> id)));
alter table hr.okr_objectives add constraint okr_objectives_description_check CHECK ((char_length(description) <= 2000));
alter table hr.okr_objectives add constraint okr_objectives_level_check CHECK ((level = ANY (ARRAY['company'::text, 'team'::text, 'person'::text])));
alter table hr.okr_objectives add constraint okr_objectives_period_label_check CHECK ((char_length(period_label) <= 40));
alter table hr.okr_objectives add constraint okr_objectives_title_check CHECK (((char_length(btrim(title)) >= 1) AND (char_length(btrim(title)) <= 200)));
alter table accounting.bill_captures add constraint bill_captures_error_check CHECK ((length(error) <= 500));
alter table sysadmin.module_calls add constraint module_calls_kind_check CHECK ((kind = ANY (ARRAY['f'::text, 't'::text])));
alter table accounting.bill_captures add constraint bill_captures_file_name_check CHECK (((length(btrim(file_name)) >= 1) AND (length(btrim(file_name)) <= 200)));
alter table sysadmin.module_calls add primary key (schema_name, name, kind);
alter table projects.tasks add foreign key (parent_id) references projects.tasks(id) on delete cascade;
alter table hr.okr_key_results add foreign key (objective_id) references hr.okr_objectives(id) on delete cascade;
alter table hr.okr_objectives add foreign key (parent_id) references hr.okr_objectives(id) on delete set null;
create function public.create_tenant(p_name text) returns public.tenants language plpgsql security definer set search_path = '' as $$
declare t public.tenants; begin insert into public.tenants (name) values (p_name) returning * into t; insert into public.tenant_members (tenant_id, user_id) values (t.id, auth.uid()); return t; end $$;
CREATE OR REPLACE FUNCTION distribution.admin_save_settings(p jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform distribution._guard();
  update distribution.autopilot_settings set
    enabled = coalesce((p->>'enabled')::boolean, enabled),
    route_leads = coalesce((p->>'route_leads')::boolean, route_leads),
    rescue_stale_days = greatest(coalesce((p->>'rescue_stale_days')::int, rescue_stale_days), 1),
    dormant_days = greatest(coalesce((p->>'dormant_days')::int, dormant_days), 7),
    auto_tier = coalesce((p->>'auto_tier')::boolean, auto_tier),
    accrue_commissions = coalesce((p->>'accrue_commissions')::boolean, accrue_commissions),
    feed_signups = coalesce((p->>'feed_signups')::boolean, feed_signups),
    updated_at = now();
end $function$
;
CREATE OR REPLACE FUNCTION accounting.bill_capture_srv_add(p_tenant uuid, p_path text, p_name text, p_source text, p_sender text, p_kind text DEFAULT 'bill'::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_meta jsonb;
  v_id uuid;
BEGIN
  IF p_source NOT IN ('email', 'whatsapp') THEN RAISE EXCEPTION 'Unknown source'; END IF;
  IF p_path IS NULL OR split_part(p_path, '/', 1) <> p_tenant::text THEN RAISE EXCEPTION 'Wrong folder'; END IF;
  SELECT o.metadata INTO v_meta FROM storage.objects o WHERE o.bucket_id = 'bill-inbox' AND o.name = p_path;
  IF v_meta IS NULL THEN RAISE EXCEPTION 'Upload the file first'; END IF;
  INSERT INTO accounting.bill_captures (tenant_id, storage_path, file_name, mime_type, size_bytes, source, sender, kind, uploaded_by)
  VALUES (p_tenant, p_path, left(coalesce(nullif(btrim(p_name), ''), 'Bill'), 200), v_meta->>'mimetype',
    (v_meta->>'size')::bigint, p_source, left(p_sender, 320), CASE WHEN p_kind = 'expense' THEN 'expense' ELSE 'bill' END, NULL)
  RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id, 'status', 'new');
END;
$function$
;
CREATE OR REPLACE FUNCTION accounting.bill_capture_srv_save(p_tenant uuid, p_capture uuid, p_data jsonb, p_confidence jsonb, p_error text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  c accounting.bill_captures;
BEGIN
  SELECT * INTO c FROM accounting.bill_captures WHERE id = p_capture AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF c.status IN ('created', 'rejected') THEN RAISE EXCEPTION 'Already dealt with'; END IF;
  IF p_error IS NOT NULL OR p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN
    UPDATE accounting.bill_captures SET status = 'needs_review', error = left(coalesce(p_error, 'Nothing could be read'), 500),
      fields = coalesce(fields, '{"lines": []}'::jsonb), review_notes = ARRAY['The document couldn''t be read. Type the details in by hand.'],
      updated_at = now() WHERE id = c.id;
  ELSE
    UPDATE accounting.bill_captures SET extraction = p_data, fields = p_data,
      confidence = CASE WHEN jsonb_typeof(p_confidence) = 'object' THEN p_confidence ELSE '{}' END,
      error = NULL, vendor_id = NULL, vendor_score = NULL, po_id = NULL, account_id = NULL, updated_at = now()
    WHERE id = c.id;
    PERFORM accounting.bill_capture_match(p_tenant, c.id);
  END IF;
  RETURN (SELECT json_build_object('id', id, 'status', status) FROM accounting.bill_captures WHERE id = c.id);
END;
$function$
;
CREATE OR REPLACE FUNCTION accounting.bill_capture_srv_tenant_by_phone(p_phone text)
 RETURNS uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT tenant_id FROM accounting.bill_capture_whatsapp_senders WHERE phone = regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
$function$
;
CREATE OR REPLACE FUNCTION accounting.bill_capture_srv_tenant_by_token(p_token text)
 RETURNS uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT tenant_id FROM accounting.bill_capture_settings WHERE inbox_token = lower(p_token);
$function$
;
CREATE OR REPLACE FUNCTION core.clone_company(p_source uuid, p_name text, p_country text DEFAULT NULL::text, p_currency text DEFAULT NULL::text, p_parts text[] DEFAULT NULL::text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  parts text[] := coalesce(p_parts, ARRAY['accounts','cost_centers','payment_terms','tax_rates','roles','items','services','email_templates','price_book','departments']);
  t public.tenants;
  dst uuid;
  n jsonb := '{}';
  c int;
  v_country text := upper(nullif(btrim(coalesce(p_country, '')), ''));
  v_currency text := upper(nullif(btrim(coalesce(p_currency, '')), ''));
  v_notes text[] := ARRAY[]::text[];
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_source AND m.user_id = auth.uid() AND m.role = 'owner') THEN
    RAISE EXCEPTION 'Only the owner can copy this company';
  END IF;
  IF length(btrim(coalesce(p_name, ''))) < 2 THEN RAISE EXCEPTION 'Give the new company a name'; END IF;
  IF v_country IS NOT NULL AND v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use a two-letter country code, like AE or GB'; END IF;
  IF v_currency IS NOT NULL AND v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Use a three-letter currency code, like AED or GBP'; END IF;

  t := public.create_tenant(p_name);
  dst := t.id;

  CREATE TEMP TABLE IF NOT EXISTS clone_map (kind text, old_id uuid, new_id uuid, PRIMARY KEY (kind, old_id)) ON COMMIT DROP;
  DELETE FROM clone_map;

  IF 'accounts' = ANY (parts) THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_active, is_cash)
    SELECT dst, a.code, a.name, a.type, false, a.is_active, a.is_cash
    FROM accounting.accounts a
    WHERE a.tenant_id = p_source AND NOT EXISTS (SELECT 1 FROM accounting.accounts x WHERE x.tenant_id = dst AND x.code = a.code);
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('accounts', c);
  END IF;

  IF 'cost_centers' = ANY (parts) THEN
    INSERT INTO accounting.cost_centers (tenant_id, code, name, is_active)
    SELECT dst, code, name, is_active FROM accounting.cost_centers s
    WHERE s.tenant_id = p_source AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers x WHERE x.tenant_id = dst AND x.code = s.code);
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('cost_centers', c);
  END IF;

  IF 'payment_terms' = ANY (parts) THEN
    INSERT INTO accounting.payment_terms (tenant_id, term_code, description, net_days, discount_percent, discount_days, is_active, notes)
    SELECT dst, term_code, description, net_days, discount_percent, discount_days, is_active, notes FROM accounting.payment_terms s
    WHERE s.tenant_id = p_source AND NOT EXISTS (SELECT 1 FROM accounting.payment_terms x WHERE x.tenant_id = dst AND x.term_code = s.term_code);
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('payment_terms', c);
  END IF;

  IF 'tax_rates' = ANY (parts) THEN
    IF v_country IS NULL THEN
      INSERT INTO accounting.tax_rates (tenant_id, name, rate, is_active)
      SELECT dst, name, rate, is_active FROM accounting.tax_rates s
      WHERE s.tenant_id = p_source AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates x WHERE x.tenant_id = dst AND x.name = s.name);
      GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('tax_rates', c);
    ELSE
      v_notes := array_append(v_notes, ('Tax rates come from the new country''s pack, not the old company.')::text);
    END IF;
  END IF;

  IF 'roles' = ANY (parts) THEN
    INSERT INTO clone_map SELECT 'role', id, gen_random_uuid() FROM access.roles WHERE tenant_id = p_source;
    INSERT INTO access.roles (id, tenant_id, name, description, tier, inherits_from, industry, mfa_required, created_by)
    SELECT m.new_id, dst, r.name, r.description, r.tier, NULL, r.industry, r.mfa_required, auth.uid()
    FROM access.roles r JOIN clone_map m ON m.kind = 'role' AND m.old_id = r.id
    WHERE NOT EXISTS (SELECT 1 FROM access.roles x WHERE x.tenant_id = dst AND x.name = r.name);
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('roles', c);
    DELETE FROM clone_map m WHERE m.kind = 'role' AND NOT EXISTS (SELECT 1 FROM access.roles x WHERE x.id = m.new_id);
    UPDATE access.roles r SET inherits_from = mp.new_id
      FROM access.roles src, clone_map m, clone_map mp
      WHERE m.kind = 'role' AND r.id = m.new_id AND src.id = m.old_id
        AND mp.kind = 'role' AND mp.old_id = src.inherits_from;
    INSERT INTO access.role_permissions (role_id, perm_key, effect, scope, conditions)
    SELECT m.new_id, p.perm_key, p.effect, p.scope, p.conditions
    FROM access.role_permissions p JOIN clone_map m ON m.kind = 'role' AND m.old_id = p.role_id
    ON CONFLICT DO NOTHING;
    INSERT INTO access.field_rules (role_id, module, field, mode)
    SELECT m.new_id, f.module, f.field, f.mode
    FROM access.field_rules f JOIN clone_map m ON m.kind = 'role' AND m.old_id = f.role_id
    ON CONFLICT DO NOTHING;
    INSERT INTO access.role_home (role_id, tenant_id, tiles, updated_by)
    SELECT m.new_id, dst, h.tiles, auth.uid()
    FROM access.role_home h JOIN clone_map m ON m.kind = 'role' AND m.old_id = h.role_id
    ON CONFLICT DO NOTHING;
  END IF;

  IF 'items' = ANY (parts) THEN
    INSERT INTO clone_map SELECT 'category', id, gen_random_uuid() FROM inventory.categories WHERE tenant_id = p_source;
    INSERT INTO inventory.categories (id, tenant_id, name)
    SELECT m.new_id, dst, s.name FROM inventory.categories s JOIN clone_map m ON m.kind = 'category' AND m.old_id = s.id;
    INSERT INTO clone_map SELECT 'item', id, gen_random_uuid() FROM inventory.items WHERE tenant_id = p_source;
    INSERT INTO inventory.items (id, tenant_id, sku, name, quantity, price, reorder_level, reorder_to, category_id, unit, barcode, tracks_lots, weight_kg)
    SELECT m.new_id, dst, s.sku, s.name, 0, s.price, s.reorder_level, s.reorder_to, mc.new_id, s.unit, s.barcode, s.tracks_lots, s.weight_kg
    FROM inventory.items s
    JOIN clone_map m ON m.kind = 'item' AND m.old_id = s.id
    LEFT JOIN clone_map mc ON mc.kind = 'category' AND mc.old_id = s.category_id;
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('items', c);
    IF v_currency IS NOT NULL AND v_currency IS DISTINCT FROM accounting.base_currency(p_source) THEN
      v_notes := array_append(v_notes, (('Prices were copied as numbers from ' || accounting.base_currency(p_source) || '. Check them in ' || v_currency || '.'))::text);
    END IF;
  END IF;

  IF 'services' = ANY (parts) THEN
    INSERT INTO scheduler.services (tenant_id, name, description, duration_minutes, buffer_minutes, price, location_type, location_detail,
                                    is_active, capacity, questions, recall_months, late_cancel_hours, late_cancel_fee, no_show_fee, deposit_pct, credits_per_booking)
    SELECT dst, name, description, duration_minutes, buffer_minutes, price, location_type, location_detail,
           is_active, capacity, questions, recall_months, late_cancel_hours, late_cancel_fee, no_show_fee, deposit_pct, credits_per_booking
    FROM scheduler.services WHERE tenant_id = p_source;
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('services', c);
  END IF;

  IF 'email_templates' = ANY (parts) THEN
    INSERT INTO crm.email_templates (tenant_id, name, subject, body, created_by)
    SELECT dst, name, subject, body, auth.uid() FROM crm.email_templates WHERE tenant_id = p_source;
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('email_templates', c);
  END IF;

  IF 'price_book' = ANY (parts) THEN
    INSERT INTO field.pb_services (tenant_id, code, name, customer_description, category, family, tier, price, labour_hours, active, created_by)
    SELECT dst, code, name, customer_description, category, family, tier, price, labour_hours, active, auth.uid()
    FROM field.pb_services WHERE tenant_id = p_source;
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('price_book', c);
    IF 'items' = ANY (parts) THEN
      INSERT INTO field.pb_materials (tenant_id, item_id, markup_pct, active)
      SELECT dst, m.new_id, s.markup_pct, s.active FROM field.pb_materials s JOIN clone_map m ON m.kind = 'item' AND m.old_id = s.item_id
      WHERE s.tenant_id = p_source;
    END IF;
  END IF;

  IF 'departments' = ANY (parts) THEN
    INSERT INTO hr.departments (tenant_id, name)
    SELECT dst, s.name FROM hr.departments s
    WHERE s.tenant_id = p_source AND NOT EXISTS (SELECT 1 FROM hr.departments x WHERE x.tenant_id = dst AND x.name = s.name);
    GET DIAGNOSTICS c = ROW_COUNT; n := n || jsonb_build_object('departments', c);
  END IF;

  IF v_country IS NOT NULL THEN
    BEGIN PERFORM accounting.install_country_pack(dst, v_country); n := n || jsonb_build_object('country_pack', v_country);
    EXCEPTION WHEN others THEN v_notes := array_append(v_notes, ('Tax pack: ' || SQLERRM)::text); END;
    BEGIN PERFORM hr.add_rule_pack(dst, v_country); n := n || jsonb_build_object('payroll_rules', v_country);
    EXCEPTION WHEN others THEN v_notes := array_append(v_notes, ('Payroll rules: ' || SQLERRM)::text); END;
  END IF;
  IF v_currency IS NOT NULL THEN
    BEGIN PERFORM accounting.set_base_currency(dst, v_currency); n := n || jsonb_build_object('currency', v_currency);
    EXCEPTION WHEN others THEN v_notes := array_append(v_notes, ('Currency: ' || SQLERRM)::text); END;
  ELSE
    BEGIN PERFORM accounting.set_base_currency(dst, accounting.base_currency(p_source));
    EXCEPTION WHEN others THEN NULL; END;
  END IF;

  RETURN jsonb_build_object('tenant_id', dst, 'name', t.name, 'copied', n, 'notes', to_jsonb(v_notes));
END $function$
;
CREATE OR REPLACE FUNCTION projects.health_board(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_rows jsonb := '[]'; r record;
begin
  perform projects.require_member(p_tenant);
  for r in select id from projects.projects where tenant_id = p_tenant and status = 'active'
            order by end_date nulls last, created_at limit 60 loop
    v_rows := v_rows || jsonb_build_array(projects.health_one(p_tenant, r.id));
  end loop;
  return jsonb_build_object('rows', coalesce((select jsonb_agg(x order by (x->>'score')::int, x->>'name') from jsonb_array_elements(v_rows) x), '[]'::jsonb),
    'how', 'Starts at 100. Points come off for a late forecast end, overdue tasks, hours over budget, slip against the baseline and no recent time logged.');
end $function$
;
CREATE OR REPLACE FUNCTION projects.health_one(p_tenant uuid, p_project uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  p projects.projects; v_plan jsonb; v_score int := 100; v_why jsonb := '[]'; v_pen int;
  v_open int; v_late int; v_hours numeric; v_last date; v_base date; v_moved int;
begin
  select * into p from projects.projects where id = p_project and tenant_id = p_tenant;
  begin v_plan := projects.cp_compute(p_tenant, p_project); exception when others then v_plan := '{}'::jsonb; end;

  if coalesce((v_plan->>'days_late')::int, 0) > 0 then
    v_pen := least(30, 2 * (v_plan->>'days_late')::int); v_score := v_score - v_pen;
    v_why := v_why || jsonb_build_array(jsonb_build_object('points', -v_pen,
      'text', format('The schedule finishes %s days after the end date', v_plan->>'days_late')));
  end if;

  select count(*) filter (where not coalesce(s.is_done, false)),
         count(*) filter (where not coalesce(s.is_done, false) and k.due_date < current_date)
    into v_open, v_late
    from projects.tasks k left join projects.stages s on s.id = k.stage_id
   where k.project_id = p_project and k.tenant_id = p_tenant;
  if v_late > 0 then
    v_pen := least(30, ceil(30.0 * v_late / greatest(v_open, 1))::int); v_score := v_score - v_pen;
    v_why := v_why || jsonb_build_array(jsonb_build_object('points', -v_pen,
      'text', format('%s of %s open tasks are past their due date', v_late, v_open)));
  end if;

  select coalesce(sum(e.hours), 0), max(e.entry_date) into v_hours, v_last
    from projects.time_entries e where e.project_id = p_project and e.tenant_id = p_tenant and e.status <> 'rejected';
  if coalesce(p.budget_hours, 0) > 0 then
    if v_hours > p.budget_hours then
      v_pen := least(20, ceil(100 * (v_hours - p.budget_hours) / p.budget_hours)::int); v_score := v_score - v_pen;
      v_why := v_why || jsonb_build_array(jsonb_build_object('points', -v_pen,
        'text', format('%s hours logged against a budget of %s', round(v_hours, 1), p.budget_hours)));
    elsif v_hours >= 0.9 * p.budget_hours then
      v_score := v_score - 5;
      v_why := v_why || jsonb_build_array(jsonb_build_object('points', -5,
        'text', format('%s%% of the hour budget is used', round(100 * v_hours / p.budget_hours))));
    end if;
  end if;

  select b.plan_end into v_base from projects.baselines b
   where b.project_id = p_project and b.tenant_id = p_tenant order by b.is_primary desc, b.created_at desc limit 1;
  if v_base is not null and nullif(v_plan->>'plan_end', '') is not null then
    v_moved := (v_plan->>'plan_end')::date - v_base;
    if v_moved > 0 then
      v_pen := least(15, v_moved); v_score := v_score - v_pen;
      v_why := v_why || jsonb_build_array(jsonb_build_object('points', -v_pen,
        'text', format('The forecast end moved %s days since the baseline', v_moved)));
    end if;
  end if;

  if v_open > 0 and (v_last is null or v_last < current_date - 14) and coalesce(p.start_date, current_date) < current_date - 14 then
    v_score := v_score - 10;
    v_why := v_why || jsonb_build_array(jsonb_build_object('points', -10, 'text', 'No time logged in the last 14 days'));
  end if;

  v_score := greatest(0, v_score);
  return jsonb_build_object('id', p.id, 'name', p.name, 'number', p.number, 'score', v_score,
    'band', case when v_score >= 80 then 'healthy' when v_score >= 60 then 'watch' else 'at_risk' end,
    'open_tasks', v_open, 'late_tasks', v_late, 'plan_end', v_plan->'plan_end', 'end_date', p.end_date,
    'finish_chance', v_plan->'finish_chance', 'hours', v_hours, 'budget_hours', p.budget_hours,
    'why', case when jsonb_array_length(v_why) = 0 then jsonb_build_array(jsonb_build_object('points', 0, 'text', 'Nothing is pulling the score down')) else v_why end);
end $function$
;
CREATE OR REPLACE FUNCTION hr.is_manager(p_tenant uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin'));
$function$
;
CREATE OR REPLACE FUNCTION projects.is_manager(p_tenant uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin'));
$function$
;
CREATE OR REPLACE FUNCTION hr.is_member(p_tenant uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$
;
CREATE OR REPLACE FUNCTION projects.levelling(p_tenant uuid, p_project uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_plan jsonb; v_load jsonb; v_moves jsonb;
begin
  perform projects.require_member(p_tenant);
  v_plan := projects.cp_compute(p_tenant, p_project);

  with t as (
    select (x->>'id')::uuid id, x->>'title' title, (x->>'early_start')::date es, (x->>'early_finish')::date ef,
           (x->>'slack')::int slack, (x->>'critical')::boolean crit, (x->>'hours')::numeric hours,
           array(select jsonb_array_elements_text(x->'assignees')) who
      from jsonb_array_elements(v_plan->'rows') x
     where not (x->>'is_done')::boolean and (x->>'hours')::numeric > 0 and jsonb_array_length(x->'assignees') > 0),
  d as (
    select t.id, a.who, g::date as day, t.hours / ((t.ef - t.es) + 1) / cardinality(t.who) h
      from t cross join lateral unnest(t.who) a(who) cross join lateral generate_series(t.es, t.ef, interval '1 day') g),
  w as (
    select d.who, date_trunc('week', d.day)::date wk, sum(d.h) h from d group by d.who, date_trunc('week', d.day)),
  cap as (
    select distinct w.who, coalesce(projects.weekly_hours(p_tenant, w.who::uuid), 40) cap from w),
  over as (
    select w.who, w.wk, round(w.h, 1) h, c.cap from w join cap c on c.who = w.who),
  hot as (select * from over where h > cap),
  mv as (
    select distinct on (t.id) t.id, t.title, hot.who, hot.wk, hot.h, hot.cap, t.slack,
           least(t.slack, greatest(1, (hot.wk + 7) - t.es)) days
      from hot join d on d.who = hot.who and date_trunc('week', d.day)::date = hot.wk
      join t on t.id = d.id
     where not t.crit and t.slack > 0
     order by t.id, hot.h - hot.cap desc)
  select (select coalesce(jsonb_agg(jsonb_build_object('user_id', o.who, 'week', o.wk, 'hours', o.h, 'capacity', o.cap,
                   'overloaded', o.h > o.cap) order by o.who, o.wk), '[]'::jsonb) from over o),
         (select coalesce(jsonb_agg(jsonb_build_object('task_id', m.id, 'title', m.title, 'user_id', m.who, 'week', m.wk,
                   'days', m.days, 'slack', m.slack,
                   'why', format('%s hours booked that week against %s available. This task has %s days of slack, so moving it %s days does not change the end date.',
                                 m.h, m.cap, m.slack, m.days)) order by m.wk), '[]'::jsonb) from mv m)
    into v_load, v_moves;

  return jsonb_build_object('load', v_load, 'moves', v_moves, 'plan_end', v_plan->'plan_end',
    'can_edit', projects.is_manager(p_tenant),
    'how', 'Each open task''s estimated hours are spread evenly over its scheduled days and split between the people on it.');
end $function$
;
CREATE OR REPLACE FUNCTION hr.okr_objectives_alignment_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_cursor uuid := new.parent_id;
  v_tenant uuid;
  v_steps integer := 0;
begin
  if new.parent_id is null then
    return new;
  end if;

  select tenant_id into v_tenant from hr.okr_objectives where id = new.parent_id;
  if v_tenant is null or v_tenant <> new.tenant_id then
    raise exception 'Choose a parent objective from your company' using errcode = 'P0001';
  end if;

  while v_cursor is not null loop
    if v_cursor = new.id then
      raise exception 'That parent would make a loop in the alignment' using errcode = 'P0001';
    end if;
    v_steps := v_steps + 1;
    if v_steps > 1000 then
      raise exception 'The alignment is too deep or has a loop' using errcode = 'P0001';
    end if;
    select parent_id into v_cursor from hr.okr_objectives where id = v_cursor;
  end loop;

  return new;
end;
$function$
;
CREATE OR REPLACE FUNCTION hr.person_name(p_employee uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT btrim(first_name || ' ' || coalesce(last_name, '')) FROM hr.employees WHERE id = p_employee;
$function$
;
CREATE OR REPLACE FUNCTION projects.require_editor(p_tenant uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE my_role TEXT := projects.require_member(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, my_role <> 'viewer', 'Your role can only view this company');
  RETURN my_role;
END;
$function$
;
CREATE OR REPLACE FUNCTION projects.require_member(p_tenant uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  my_role TEXT := projects.role_of(p_tenant);
BEGIN
  IF my_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN my_role;
END;
$function$
;
CREATE OR REPLACE FUNCTION einvoice.require_server(p_key text, p_tenant uuid)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN
    RAISE EXCEPTION 'E-invoicing isn''t set up on this server yet' USING ERRCODE = '42501';
  END IF;
  IF public.is_test_company(p_tenant) THEN
    RAISE EXCEPTION 'This is a test company copy: nothing is sent to outside services from it.' USING ERRCODE = 'P0001';
  END IF;
  IF auth.uid() IS NOT NULL AND p_tenant IS NOT NULL THEN
    PERFORM accounting.require_member(p_tenant);
  END IF;
END;
$function$
;
CREATE OR REPLACE FUNCTION projects.role_of(p_tenant uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
$function$
;
CREATE OR REPLACE FUNCTION sysadmin.server_entry_fn()
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_ctx text; v_fn text;
BEGIN
  GET DIAGNOSTICS v_ctx = PG_CONTEXT;
  SELECT r.m[1] INTO v_fn
  FROM regexp_matches(v_ctx, 'PL/pgSQL function ([a-z_][a-z0-9_]*\.[a-z_][a-z0-9_]*)\(', 'g') WITH ORDINALITY AS r(m, i)
  ORDER BY r.i DESC LIMIT 1;
  RETURN v_fn;
END;
$function$
;
CREATE OR REPLACE FUNCTION sysadmin.server_key_check(p_key text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE k sysadmin.server_keys; v_fn text; v_hash bytea; v_legacy text;
BEGIN
  IF p_key IS NULL OR length(p_key) < 32 THEN RETURN NULL; END IF;
  v_hash := extensions.digest(p_key, 'sha256');

  SELECT * INTO k FROM sysadmin.server_keys WHERE key_sha256 = v_hash;
  IF FOUND THEN
    IF k.retired_at IS NOT NULL THEN RETURN NULL; END IF;
    v_fn := sysadmin.server_entry_fn();
    IF v_fn IS NOT NULL AND EXISTS (SELECT 1 FROM unnest(k.scopes) s WHERE starts_with(v_fn, s)) THEN
      RETURN k.name;
    END IF;
    RETURN NULL;
  END IF;

  IF coalesce((SELECT p.legacy_allowed FROM sysadmin.server_key_policy p WHERE p.id), true) THEN
    v_legacy := (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'einvoice_server_key' LIMIT 1);
    IF v_legacy IS NOT NULL AND length(v_legacy) >= 32 AND v_hash = extensions.digest(v_legacy, 'sha256') THEN
      RETURN 'legacy';
    END IF;
  END IF;
  RETURN NULL;
END;
$function$
;
create trigger okr_objectives_alignment before insert or update on hr.okr_objectives for each row execute function hr.okr_objectives_alignment_guard();
revoke all on all functions in schema hr, projects, accounting, distribution, core, sysadmin, einvoice from public;
grant execute on function hr.is_member(uuid), hr.is_manager(uuid), projects.is_manager(uuid), projects.health_board(uuid), core.clone_company(uuid, text, text, text, text[]), distribution.admin_save_settings(jsonb) to authenticated;
insert into distribution.autopilot_settings default values;
insert into sysadmin.server_key_policy values (true, false);
insert into sysadmin.server_keys (name, key_sha256, scopes) values
  ('automations', extensions.digest(repeat('a', 40), 'sha256'), '{core.auto_srv_}'), ('payments', extensions.digest(repeat('p', 40), 'sha256'), '{accounting.pay_srv_}');
insert into public.tenants (id, name) values ('00000000-0000-4000-8000-0000000000a1', 'A'), ('00000000-0000-4000-8000-0000000000b1', 'B');
insert into public.tenant_members (tenant_id, user_id, role) values
  ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-00000000000a', 'owner'), ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-00000000000c', 'accountant'),
  ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-00000000000d', 'viewer'), ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-00000000000b', 'owner');
insert into hr.employees (id, tenant_id, employee_number, first_name, start_date, user_id, manager_id) values
  ('00000000-0000-4000-8000-0000000000e1', '00000000-0000-4000-8000-0000000000a1', 1, 'Cara', '2025-01-01', '00000000-0000-4000-8000-00000000000c', null),
  ('00000000-0000-4000-8000-0000000000e2', '00000000-0000-4000-8000-0000000000a1', 2, 'Dan', '2025-01-01', '00000000-0000-4000-8000-00000000000d', null);
insert into hr.departments (tenant_id, name) values ('00000000-0000-4000-8000-0000000000a1', 'Sales');
insert into projects.projects (id, tenant_id, number, name, status, end_date) values ('00000000-0000-4000-8000-0000000000f1', '00000000-0000-4000-8000-0000000000a1', 'P1', 'Site', 'active', current_date + 3);
insert into projects.stages (id, tenant_id, project_id, name) values ('00000000-0000-4000-8000-0000000000f2', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000f1', 'To do');
insert into projects.tasks (id, tenant_id, project_id, stage_id, title, parent_id, blocked_by, estimated_hours) values
  ('00000000-0000-4000-8000-000000000101', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000f1', '00000000-0000-4000-8000-0000000000f2', 'Dig', null, '{}', 16),
  ('00000000-0000-4000-8000-000000000102', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000f1', '00000000-0000-4000-8000-0000000000f2', 'Pour', null, '{00000000-0000-4000-8000-000000000101}', 24),
  ('00000000-0000-4000-8000-000000000103', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000f1', '00000000-0000-4000-8000-0000000000f2', 'Order mix', '00000000-0000-4000-8000-000000000102', '{}', 8);
insert into accounting.bill_capture_settings (tenant_id, inbox_token) values ('00000000-0000-4000-8000-0000000000a1', 'inboxtoken1234');
insert into accounting.bill_capture_whatsapp_senders (phone, tenant_id) values ('971500000001', '00000000-0000-4000-8000-0000000000a1');
