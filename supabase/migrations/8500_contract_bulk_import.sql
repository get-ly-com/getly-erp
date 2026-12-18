-- 8500 Bulk import of old signed contracts (Ironclad gap plan, phase 1; docs/CONTRACTS-IRONCLAD-GAPS-PLAN.md).
--
-- A company drops in its old PDFs / Word files at Contracts > Import. The browser reads the text and pulls out the
-- key terms with plain rules (frontend/lib/contractExtract.ts, no AI), uploads the file to the private
-- contract-imports bucket at <tenant>/<batch>/<uuid>-<name>, and saves one item per file here for review.
-- Nothing becomes a contract until a person accepts it. Accepting creates a revenue.contracts row that is already
-- signed: status active, or expired when the end date has passed and it does not renew by itself. The file's text
-- becomes the contract body (searchable, versioned as version 1 "Imported").
--   accounting.contract_imports       one row per batch (a drop of files)
--   accounting.contract_import_items  one row per file: what we read, confidence per field, review status
-- Same file twice (same SHA-256) in one company is refused, so a re-drop does not make duplicates.
-- Scanned PDFs with no text layer are saved as needs_ocr and can still be accepted by typing the terms in.
-- Tenant tables: read through RLS on public.tenant_members; every change goes through the SECURITY DEFINER
-- functions below, which call accounting.require_member. Rules only, no AI. Additive only.
-- Undo: drop function accounting.contract_import_start(uuid, text), accounting.contract_import_add(uuid, uuid, text, text, bigint, text, text, jsonb, boolean),
--       accounting.contract_import_list(uuid, uuid), accounting.contract_import_accept(uuid, uuid, jsonb),
--       accounting.contract_import_reject(uuid, uuid, text), accounting.contract_import_file_ok(text);
--       drop table accounting.contract_import_items, accounting.contract_imports;
--       drop the four contract_imports_* storage policies; delete from storage.buckets where id = 'contract-imports'.

create table if not exists accounting.contract_imports (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 120),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists ix_contract_imports_tenant on accounting.contract_imports (tenant_id, created_at desc);

create table if not exists accounting.contract_import_items (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  import_id uuid not null references accounting.contract_imports(id) on delete cascade,
  file_name text not null check (length(btrim(file_name)) between 1 and 200),
  storage_path text not null check (length(storage_path) <= 500),
  size_bytes bigint not null check (size_bytes between 1 and 20971520),
  sha256 text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  text_content text not null default '' check (length(text_content) <= 200000),
  fields jsonb not null default '{}'::jsonb check (jsonb_typeof(fields) = 'object'),
  status text not null default 'pending' check (status in ('pending', 'needs_ocr', 'accepted', 'rejected')),
  contract_id uuid references revenue.contracts(id) on delete set null,
  review_note text check (length(review_note) <= 500),
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index if not exists uq_contract_import_items_sha on accounting.contract_import_items (tenant_id, sha256);
create index if not exists ix_contract_import_items_batch on accounting.contract_import_items (import_id, created_at);

alter table accounting.contract_imports enable row level security;
alter table accounting.contract_import_items enable row level security;
drop policy if exists contract_imports_read on accounting.contract_imports;
create policy contract_imports_read on accounting.contract_imports for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = contract_imports.tenant_id and m.user_id = auth.uid()));
drop policy if exists contract_import_items_read on accounting.contract_import_items;
create policy contract_import_items_read on accounting.contract_import_items for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = contract_import_items.tenant_id and m.user_id = auth.uid()));
revoke all on accounting.contract_imports, accounting.contract_import_items from anon;
revoke insert, update, delete on accounting.contract_imports, accounting.contract_import_items from authenticated;
grant select on accounting.contract_imports, accounting.contract_import_items to authenticated;

-- Private bucket. Path <tenant>/<batch>/<file>: you can read and upload only inside a company you belong to and
-- only into one of its own batches. Files are never deleted by the browser; rejecting keeps the file for the record.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('contract-imports', 'contract-imports', false, 20971520,
  array['application/pdf', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', 'text/plain'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

create or replace function accounting.contract_import_file_ok(p_name text)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((
    select exists (
      select 1 from accounting.contract_imports i
      join public.tenant_members m on m.tenant_id = i.tenant_id and m.user_id = auth.uid()
      where i.tenant_id::text = split_part(p_name, '/', 1) and i.id::text = split_part(p_name, '/', 2)
    )
    where p_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}/[^/]{1,240}$'
  ), false);
$$;

drop policy if exists contract_imports_file_read on storage.objects;
create policy contract_imports_file_read on storage.objects for select to authenticated
  using (bucket_id = 'contract-imports' and accounting.contract_import_file_ok(name));
drop policy if exists contract_imports_file_upload on storage.objects;
create policy contract_imports_file_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'contract-imports' and accounting.contract_import_file_ok(name));

create or replace function accounting.contract_import_start(p_tenant uuid, p_name text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform accounting.require_member(p_tenant);
  insert into accounting.contract_imports (tenant_id, name, created_by)
  values (p_tenant, coalesce(nullif(left(btrim(coalesce(p_name, '')), 120), ''), 'Import ' || to_char(now(), 'DD Mon YYYY HH24:MI')), auth.uid())
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function accounting.contract_import_add(p_tenant uuid, p_import uuid, p_path text, p_file_name text,
  p_size bigint, p_sha256 text, p_text text, p_fields jsonb, p_needs_ocr boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_dupe text;
begin
  perform accounting.require_member(p_tenant);
  if not exists (select 1 from accounting.contract_imports where id = p_import and tenant_id = p_tenant) then
    raise exception 'Import not found';
  end if;
  if coalesce(p_path, '') not like p_tenant::text || '/' || p_import::text || '/%' then
    raise exception 'That file is not in this import';
  end if;
  if not exists (select 1 from storage.objects where bucket_id = 'contract-imports' and name = p_path) then
    raise exception 'The file was not uploaded';
  end if;
  if p_fields is null or jsonb_typeof(p_fields) <> 'object' then raise exception 'What we read must be an object'; end if;
  select file_name into v_dupe from accounting.contract_import_items where tenant_id = p_tenant and sha256 = lower(p_sha256);
  if v_dupe is not null then raise exception 'Already imported as %', v_dupe; end if;
  insert into accounting.contract_import_items (tenant_id, import_id, file_name, storage_path, size_bytes, sha256, text_content, fields, status)
  values (p_tenant, p_import, left(btrim(p_file_name), 200), p_path, p_size, lower(p_sha256), left(coalesce(p_text, ''), 200000),
    p_fields, case when coalesce(p_needs_ocr, false) then 'needs_ocr' else 'pending' end)
  returning id into v_id;
  return v_id;
end;
$$;

-- Batches newest first with counts; with p_import, that batch's items (without the full text).
create or replace function accounting.contract_import_list(p_tenant uuid, p_import uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform accounting.require_member(p_tenant);
  return jsonb_build_object(
    'imports', coalesce((
      select jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'created_at', i.created_at,
        'total', (select count(*) from accounting.contract_import_items x where x.import_id = i.id),
        'to_review', (select count(*) from accounting.contract_import_items x where x.import_id = i.id and x.status in ('pending', 'needs_ocr')),
        'accepted', (select count(*) from accounting.contract_import_items x where x.import_id = i.id and x.status = 'accepted'))
        order by i.created_at desc)
      from (select * from accounting.contract_imports where tenant_id = p_tenant order by created_at desc limit 50) i), '[]'::jsonb),
    'items', case when p_import is null then '[]'::jsonb else coalesce((
      select jsonb_agg(jsonb_build_object('id', x.id, 'file_name', x.file_name, 'storage_path', x.storage_path, 'size_bytes', x.size_bytes,
        'fields', x.fields, 'status', x.status, 'contract_id', x.contract_id, 'review_note', x.review_note,
        'text_preview', left(x.text_content, 4000), 'created_at', x.created_at) order by x.created_at)
      from accounting.contract_import_items x where x.import_id = p_import and x.tenant_id = p_tenant), '[]'::jsonb) end);
end;
$$;

-- Turns one reviewed item into a signed contract. p_data holds the values the person confirmed (flat, not confidences).
create or replace function accounting.contract_import_accept(p_tenant uuid, p_item uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  it accounting.contract_import_items;
  v_title text := btrim(coalesce(p_data->>'title', ''));
  v_party text := btrim(coalesce(p_data->>'counterparty', ''));
  v_kind text := coalesce(nullif(p_data->>'kind', ''), 'other');
  v_start date;
  v_end date;
  v_value numeric := nullif(p_data->>'value', '')::numeric;
  v_currency text := upper(nullif(btrim(coalesce(p_data->>'currency', '')), ''));
  v_notice int := coalesce(nullif(p_data->>'notice_days', '')::int, 30);
  v_renew boolean := coalesce((p_data->>'auto_renew')::boolean, false);
  v_months int := coalesce(nullif(p_data->>'renewal_months', '')::int, 12);
  v_law text := nullif(left(btrim(coalesce(p_data->>'governing_law', '')), 120), '');
  v_status text;
  v_id uuid;
begin
  perform accounting.require_member(p_tenant);
  select * into it from accounting.contract_import_items where id = p_item and tenant_id = p_tenant for update;
  if not found then raise exception 'Import item not found'; end if;
  if it.status = 'accepted' then raise exception 'This file is already a contract'; end if;
  begin
    v_start := nullif(p_data->>'start_date', '')::date;
    v_end := nullif(p_data->>'end_date', '')::date;
  exception when others then raise exception 'Dates must look like 2024-03-01';
  end;
  if v_title = '' or length(v_title) > 200 then raise exception 'Give the contract a title (up to 200 characters)'; end if;
  if v_party = '' or length(v_party) > 200 then raise exception 'Say who the contract is with'; end if;
  if v_kind not in ('customer', 'vendor', 'nda', 'partner', 'employment', 'other') then raise exception 'Choose the kind of contract'; end if;
  if v_end is not null and v_start is not null and v_end < v_start then raise exception 'The end date can''t be before the start date'; end if;
  if v_value is not null and v_value < 0 then raise exception 'The value can''t be negative'; end if;
  if v_value is not null and v_currency is null then v_currency := accounting.base_currency(p_tenant); end if;
  if v_currency is not null and v_currency !~ '^[A-Z]{3}$' then raise exception 'Currency must be a 3-letter code'; end if;
  if v_notice not between 0 and 730 then raise exception 'Notice must be 0 to 730 days'; end if;
  if v_months not between 1 and 120 then raise exception 'Renewal period must be 1 to 120 months'; end if;

  v_status := case when v_end is not null and v_end < current_date and not v_renew then 'expired' else 'active' end;
  insert into revenue.contracts (tenant_id, number, title, kind, counterparty, variables, body, status, value, currency,
    start_date, end_date, notice_days, auto_renew, renewal_months, owner_id, signed_at, created_by)
  values (p_tenant, revenue.next_number(p_tenant, 'contracts'), v_title, v_kind, v_party,
    jsonb_strip_nulls(jsonb_build_object('imported_from', it.file_name, 'import_item_id', it.id, 'governing_law', v_law)),
    it.text_content, v_status, v_value, case when v_value is not null then v_currency end,
    v_start, v_end, v_notice, v_renew, v_months, auth.uid(), coalesce(v_start::timestamptz, now()), auth.uid())
  returning id into v_id;
  insert into revenue.contract_versions (tenant_id, contract_id, version, title, body, variables, note, created_by)
  values (p_tenant, v_id, 1, v_title, it.text_content, '{}'::jsonb, 'Imported from ' || it.file_name, auth.uid());
  perform revenue.contract_event(v_id, 'created', 'Imported from ' || it.file_name);

  update accounting.contract_import_items
  set status = 'accepted', contract_id = v_id, reviewed_by = auth.uid(), reviewed_at = now(), review_note = null
  where id = p_item;
  return v_id;
end;
$$;

create or replace function accounting.contract_import_reject(p_tenant uuid, p_item uuid, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform accounting.require_member(p_tenant);
  update accounting.contract_import_items
  set status = 'rejected', review_note = nullif(left(btrim(coalesce(p_note, '')), 500), ''), reviewed_by = auth.uid(), reviewed_at = now()
  where id = p_item and tenant_id = p_tenant and status in ('pending', 'needs_ocr');
  if not found then raise exception 'Import item not found or already decided'; end if;
end;
$$;

revoke all on function accounting.contract_import_file_ok(text), accounting.contract_import_start(uuid, text),
  accounting.contract_import_add(uuid, uuid, text, text, bigint, text, text, jsonb, boolean),
  accounting.contract_import_list(uuid, uuid), accounting.contract_import_accept(uuid, uuid, jsonb),
  accounting.contract_import_reject(uuid, uuid, text) from public, anon;
grant execute on function accounting.contract_import_file_ok(text), accounting.contract_import_start(uuid, text),
  accounting.contract_import_add(uuid, uuid, text, text, bigint, text, text, jsonb, boolean),
  accounting.contract_import_list(uuid, uuid), accounting.contract_import_accept(uuid, uuid, jsonb),
  accounting.contract_import_reject(uuid, uuid, text) to authenticated;
