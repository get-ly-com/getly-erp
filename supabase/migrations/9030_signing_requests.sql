-- 9030 Signing requests: emails to signers, start from an invoice, quote or contract, people who get a copy,
-- automatic reminders, company settings, and a signed copy that is checked on every download.
-- Adds to docs.sign_* (migrations 1146, 4282, 6412). Undo: supabase/rollback/8930_signing_requests_down.sql
begin;

-- ---------------------------------------------------------------- tables
create table docs.sign_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  allow_invoice boolean not null default true,
  allow_quote boolean not null default true,
  allow_contract boolean not null default true,
  allow_upload boolean not null default true,
  remind_days integer not null default 3 check (remind_days between 0 and 30),
  expire_days integer not null default 30 check (expire_days between 0 and 365),
  image_types text[] not null default '{png,jpg,jpeg,webp}',
  wording jsonb not null default '{}'::jsonb check (jsonb_typeof(wording) = 'object'),
  updated_by uuid,
  updated_at timestamptz not null default now()
);
alter table docs.sign_settings enable row level security;
revoke all on docs.sign_settings from public, anon, authenticated;

create table docs.sign_copies (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  request_id uuid not null references docs.sign_requests(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 120),
  email text not null check (length(email) <= 200),
  token text not null unique default docs.new_token() check (token ~ '^[0-9a-f]{64}$'),
  sent_at timestamptz,
  created_at timestamptz not null default now()
);
create index sign_copies_request on docs.sign_copies (request_id);
create index sign_copies_tenant on docs.sign_copies (tenant_id);
alter table docs.sign_copies enable row level security;
revoke all on docs.sign_copies from public, anon, authenticated;

alter table docs.sign_requests
  add column remind_days integer check (remind_days between 0 and 30),
  add column expire_days integer check (expire_days between 0 and 365),
  add column base_document_id uuid references docs.documents(id) on delete set null,
  add column prep jsonb not null default '{}'::jsonb,
  add column record_print text;
create index sign_requests_base_document on docs.sign_requests (base_document_id) where base_document_id is not null;
alter table docs.sign_signers
  add column invited_at timestamptz,
  add column auto_reminders integer not null default 0;

-- Widen three check lists, whatever their constraint names are
do $$
declare r record;
begin
  for r in select conrelid::regclass::text t, conname from pg_constraint
    where contype = 'c' and (
      (conrelid = 'docs.sign_requests'::regclass and pg_get_constraintdef(oid) like '%record_type%')
      or (conrelid = 'docs.sign_events'::regclass and pg_get_constraintdef(oid) like '%verify_sent%')
      or (conrelid = 'docs.sign_signers'::regclass and pg_get_constraintdef(oid) like '%signature_kind%'))
  loop
    execute format('alter table %s drop constraint %I', r.t, r.conname);
  end loop;
end $$;
alter table docs.sign_requests add constraint sign_requests_record_type_check check (record_type in
  ('quote', 'deal', 'contact', 'employee', 'offer', 'invoice', 'order', 'project', 'vendor', 'customer', 'contract'));
alter table docs.sign_events add constraint sign_events_event_check check (event in
  ('created', 'sent', 'viewed', 'signed', 'declined', 'cancelled', 'reminded', 'completed', 'certified', 'verify_sent', 'verified',
   'verify_failed', 'emailed', 'email_failed', 'downloaded', 'blocked', 'accepted', 'record_failed'));
-- 'recorded' is what docs.sign_record_signature writes; it was refused by the old list, so that function always failed
alter table docs.sign_signers add constraint sign_signers_signature_kind_check check (signature_kind in ('drawn', 'typed', 'recorded'));

-- ---------------------------------------------------------------- settings
create function docs.sign_settings_of(p_tenant uuid) returns docs.sign_settings
language plpgsql stable security definer set search_path to '' as $$
declare s docs.sign_settings;
begin
  select * into s from docs.sign_settings where tenant_id = p_tenant;
  if not found then
    s := row(p_tenant, true, true, true, true, 3, 30, array['png', 'jpg', 'jpeg', 'webp'], '{}', null, now())::docs.sign_settings;
  end if;
  return s;
end $$;

-- The words of each email. A company can change them; anything left empty uses these.
create function docs.sign_default_wording() returns jsonb language sql immutable set search_path to '' as $$
  select jsonb_build_object(
    'invite_subject', 'Please sign "{title}"',
    'invite_body', E'Hello {name},\n\n{company} asks you to sign "{title}".\n\n{message}\n\nRead and sign it here:\n{link}',
    'reminder_subject', 'Reminder: please sign "{title}"',
    'reminder_body', E'Hello {name},\n\n{company} is still waiting for you to sign "{title}".\n\nRead and sign it here:\n{link}',
    'done_subject', 'Signed copy: {title}',
    'done_body', E'Hello {name},\n\nEveryone has signed "{title}" from {company}.\n\nGet the signed copy, with its certificate, here:\n{link}');
$$;

-- Fills in one email's words in a single pass, so a name that contains {link} stays plain text
create function docs.sign_words(p_tenant uuid, p_part text, p_vars jsonb) returns text
language plpgsql stable security definer set search_path to '' as $$
declare
  -- Free companies use the standard wording, so a new sign-up cannot write its own mail from ErpJoy's address
  v_text text := coalesce(case when sysadmin.tenant_plan(p_tenant) <> 'free' then nullif(btrim((docs.sign_settings_of(p_tenant)).wording->>p_part), '') end, docs.sign_default_wording()->>p_part);
  v_out text := ''; v_bit text; v_first boolean := true; v_name text;
begin
  -- The link can never be left out
  if p_part like '%\_body' and position('{link}' in v_text) = 0 then v_text := v_text || E'\n\n{link}'; end if;
  foreach v_bit in array string_to_array(v_text, '{') loop
    if v_first then v_out := v_bit; v_first := false; continue; end if;
    v_name := split_part(v_bit, '}', 1);
    if position('}' in v_bit) > 0 and p_vars ? v_name then
      v_out := v_out || (p_vars->>v_name) || substr(v_bit, length(v_name) + 2);
    else
      v_out := v_out || '{' || v_bit;
    end if;
  end loop;
  return btrim(regexp_replace(v_out, E'\n{3,}', E'\n\n', 'g'), E' \n');
end $$;

create function docs.sign_settings_get(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return to_jsonb(docs.sign_settings_of(p_tenant)) - 'tenant_id' - 'updated_by'
    || jsonb_build_object('email_ready', docs.sign_email_ready() and not coalesce(demo.is_demo_tenant(p_tenant), false),
      'can_edit', docs.is_manager(p_tenant), 'default_wording', docs.sign_default_wording());
end $$;

create function docs.sign_settings_save(p_tenant uuid, p_data jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare
  s docs.sign_settings := docs.sign_settings_of(p_tenant);
  v_types text[];
  v_words jsonb := s.wording;
begin
  perform docs.require_manager(p_tenant);
  if jsonb_typeof(p_data->'wording') = 'object' then
    select coalesce(jsonb_object_agg(k, btrim(v)), '{}'::jsonb) into v_words from jsonb_each_text(p_data->'wording') w(k, v)
      where docs.sign_default_wording() ? k and btrim(coalesce(v, '')) <> '' and btrim(v) <> docs.sign_default_wording()->>k;
    if exists (select 1 from jsonb_each_text(v_words) w(k, v) where length(v) > case when k like '%\_subject' then 200 else 4000 end) then
      raise exception 'Email subjects can be up to 200 characters and messages up to 4,000';
    end if;
  end if;
  if p_data ? 'image_types' then
    select coalesce(array_agg(distinct t), '{}') into v_types
      from (select ltrim(lower(btrim(x)), '.') t from jsonb_array_elements_text(p_data->'image_types') x) q where t <> '';
    if exists (select 1 from unnest(v_types) t where t not in ('png', 'jpg', 'jpeg', 'webp', 'gif')) then
      raise exception 'Images can be PNG, JPG, WEBP or GIF';
    end if;
  else
    v_types := s.image_types;
  end if;
  if coalesce((p_data->>'remind_days')::int, s.remind_days) not between 0 and 30 then raise exception 'Reminders can be every 1 to 30 days, or 0 for none'; end if;
  if coalesce((p_data->>'expire_days')::int, s.expire_days) not between 0 and 365 then raise exception 'Links can last 1 to 365 days, or 0 for no end date'; end if;
  insert into docs.sign_settings as t (tenant_id, allow_invoice, allow_quote, allow_contract, allow_upload, remind_days, expire_days, image_types, wording, updated_by, updated_at)
  values (p_tenant, coalesce((p_data->>'allow_invoice')::boolean, s.allow_invoice), coalesce((p_data->>'allow_quote')::boolean, s.allow_quote),
    coalesce((p_data->>'allow_contract')::boolean, s.allow_contract), coalesce((p_data->>'allow_upload')::boolean, s.allow_upload),
    coalesce((p_data->>'remind_days')::int, s.remind_days), coalesce((p_data->>'expire_days')::int, s.expire_days), v_types, v_words, auth.uid(), now())
  on conflict (tenant_id) do update set allow_invoice = excluded.allow_invoice, allow_quote = excluded.allow_quote,
    allow_contract = excluded.allow_contract, allow_upload = excluded.allow_upload, remind_days = excluded.remind_days,
    expire_days = excluded.expire_days, image_types = excluded.image_types, wording = excluded.wording, updated_by = excluded.updated_by, updated_at = now();
  return docs.sign_settings_get(p_tenant);
end $$;

-- ---------------------------------------------------------------- invoices, quotes and contracts as the source
create function docs.sign_record_perm(p_tenant uuid, p_type text) returns void
language plpgsql stable security definer set search_path to '' as $$
begin
  if auth.uid() is null then return; end if;
  if access.gate(p_tenant, case p_type when 'invoice' then 'accounting.view' when 'quote' then 'crm.view' else 'contracts.view' end) = 'deny' then
    raise exception 'Your access does not include this %', p_type using errcode = '42501';
  end if;
end $$;

-- A fingerprint of the money and terms, so a record that changes after sending is noticed before it is marked accepted
create function docs.sign_record_print(p_tenant uuid, p_type text, p_id uuid) returns text
language sql stable security definer set search_path to '' as $$
  select docs.sign_sha(x::text) from (
    select jsonb_build_object('n', q.quote_number, 'l', q.line_items, 's', q.subtotal, 't', q.tax_amount, 'total', q.total, 'u', q.valid_until, 'notes', q.notes) x
      from crm.quotes q where p_type = 'quote' and q.id = p_id and q.tenant_id = p_tenant
    union all
    select jsonb_build_object('n', i.invoice_number, 'l', i.line_items, 's', i.subtotal, 't', i.tax_amount, 'total', i.amount, 'c', i.currency, 'd', i.due_date, 'desc', i.description)
      from accounting.invoices i where p_type = 'invoice' and i.id = p_id and i.tenant_id = p_tenant
    union all
    select jsonb_build_object('t', c.title, 'b', c.body, 'v', c.value, 'c', c.currency, 's', c.start_date, 'e', c.end_date)
      from revenue.contracts c where p_type = 'contract' and c.id = p_id and c.tenant_id = p_tenant) z;
$$;

create function docs.sign_record_get(p_tenant uuid, p_type text, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v jsonb;
begin
  perform docs.require_editor(p_tenant);
  if p_type is null or p_type not in ('invoice', 'quote', 'contract') then raise exception 'Choose an invoice, a quote or a contract'; end if;
  perform docs.sign_record_perm(p_tenant, p_type);
  if p_type = 'quote' then
    select jsonb_build_object('number', q.quote_number, 'title', 'Quote ' || q.quote_number, 'status', q.status, 'date', q.issue_date, 'until', q.valid_until,
      'currency', coalesce((select s.base_currency from accounting.settings s where s.tenant_id = p_tenant), 'USD'),
      'lines', q.line_items, 'subtotal', q.subtotal, 'tax', q.tax_amount, 'total', q.total, 'notes', q.notes,
      'customer', coalesce(co.name, ct.name), 'signer_name', ct.name, 'signer_email', ct.email)
    into v from crm.quotes q left join crm.contacts ct on ct.id = q.contact_id left join crm.companies co on co.id = q.company_id
    where q.id = p_id and q.tenant_id = p_tenant;
  elsif p_type = 'invoice' then
    select jsonb_build_object('number', i.invoice_number, 'title', 'Invoice ' || i.invoice_number, 'status', i.status, 'date', i.invoice_date, 'until', i.due_date,
      'currency', coalesce(i.currency, (select s.base_currency from accounting.settings s where s.tenant_id = p_tenant), 'USD'),
      'lines', i.line_items, 'subtotal', i.subtotal, 'tax', i.tax_amount, 'total', i.amount, 'notes', i.description,
      'customer', coalesce(cu.name, i.customer_name), 'signer_name', coalesce(i.customer_name, cu.name), 'signer_email', coalesce(i.customer_email, cu.email))
    into v from accounting.invoices i left join accounting.customers cu on cu.id = i.customer_id
    where i.id = p_id and i.tenant_id = p_tenant;
  else
    select jsonb_build_object('number', c.number, 'title', c.title, 'status', c.status, 'date', c.start_date, 'until', c.end_date,
      'currency', c.currency, 'total', c.value, 'body', c.body, 'customer', coalesce(c.counterparty, cu.name),
      'signer_name', coalesce(cu.name, c.counterparty), 'signer_email', cu.email)
    into v from revenue.contracts c left join accounting.customers cu on cu.id = c.customer_id
    where c.id = p_id and c.tenant_id = p_tenant;
  end if;
  if v is null then raise exception 'That % was not found', p_type; end if;
  return v || jsonb_build_object('type', p_type, 'id', p_id, 'print', docs.sign_record_print(p_tenant, p_type, p_id),
    'open_request', (select r.id from docs.sign_requests r where r.tenant_id = p_tenant and r.record_type = p_type and r.record_id = p_id
      and r.status in ('draft', 'sent') limit 1));
end $$;

create function docs.sign_sources(p_tenant uuid, p_type text, p_query text) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare q text := '%' || replace(replace(replace(btrim(coalesce(p_query, '')), '\', '\\'), '%', '\%'), '_', '\_') || '%';
begin
  perform docs.require_editor(p_tenant);
  if p_type is null or p_type not in ('invoice', 'quote', 'contract') then raise exception 'Choose an invoice, a quote or a contract'; end if;
  perform docs.sign_record_perm(p_tenant, p_type);
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.at desc), '[]'::jsonb) from (
    select * from (
      select a.id, a.quote_number as label, coalesce(co.name, ct.name, '') as who, a.status, a.created_at::timestamptz as at
        from crm.quotes a left join crm.companies co on co.id = a.company_id left join crm.contacts ct on ct.id = a.contact_id
        where p_type = 'quote' and a.tenant_id = p_tenant and a.status = 'sent'
      union all
      select i.id, i.invoice_number, coalesce(i.customer_name, ''), i.status, i.created_at::timestamptz
        from accounting.invoices i where p_type = 'invoice' and i.tenant_id = p_tenant and coalesce(i.status, '') not in ('draft', 'void', 'cancelled')
      union all
      select c.id, '#' || c.number || ' ' || c.title, coalesce(c.counterparty, ''), c.status, c.created_at
        from revenue.contracts c where p_type = 'contract' and c.tenant_id = p_tenant and c.status = 'approved') u
    where u.label ilike q or u.who ilike q order by u.at desc limit 50) x);
end $$;

-- Every way of starting or linking a request passes here: is this kind switched on, is the record real, is one already open?
create function docs.sign_request_guard() returns trigger
language plpgsql security definer set search_path to '' as $$
declare s docs.sign_settings; v_status text;
begin
  if new.record_id is null or new.record_type not in ('invoice', 'quote', 'contract') then return new; end if;
  if tg_op = 'UPDATE' and new.record_id is not distinct from old.record_id and new.record_type is not distinct from old.record_type then return new; end if;
  s := docs.sign_settings_of(new.tenant_id);
  if (new.record_type = 'invoice' and not s.allow_invoice) or (new.record_type = 'quote' and not s.allow_quote)
    or (new.record_type = 'contract' and not s.allow_contract) then
    raise exception 'Signing requests are switched off for %s. An owner or admin can change this in E-sign settings.', new.record_type;
  end if;
  perform docs.sign_record_perm(new.tenant_id, new.record_type);
  perform pg_advisory_xact_lock(hashtextextended('sign:' || new.record_type || ':' || new.record_id, 0));
  v_status := case new.record_type
    when 'quote' then (select status from crm.quotes where id = new.record_id and tenant_id = new.tenant_id)
    when 'invoice' then (select status from accounting.invoices where id = new.record_id and tenant_id = new.tenant_id)
    else (select status from revenue.contracts where id = new.record_id and tenant_id = new.tenant_id) end;
  if v_status is null then raise exception 'That % was not found', new.record_type; end if;
  if new.record_type = 'quote' and v_status <> 'sent' then
    raise exception 'Mark the quote as sent first. A quote that is % can''t go out for signing.', v_status;
  end if;
  if new.record_type = 'contract' and v_status not in ('approved', 'out_for_signature') then
    raise exception 'Approve the contract before sending it for signature';
  end if;
  if exists (select 1 from docs.sign_requests r where r.tenant_id = new.tenant_id and r.record_type = new.record_type
      and r.record_id = new.record_id and r.status in ('draft', 'sent') and r.id <> new.id) then
    raise exception 'This % already has an open signing request. Finish or cancel that one first.', new.record_type;
  end if;
  return new;
end $$;
create trigger sign_request_guard before insert or update of record_type, record_id on docs.sign_requests
  for each row execute function docs.sign_request_guard();

-- ---------------------------------------------------------------- start and change a request
create function docs.sign_apply_options(p_tenant uuid, p_request uuid, p_data jsonb) returns void
language plpgsql security definer set search_path to '' as $$
declare
  r docs.sign_requests := docs.sign_locked(p_tenant, p_request);
  c jsonb; v_email text; v_doc docs.documents; v_n int;
begin
  if r.status <> 'draft' then raise exception 'This request has been sent, so it can''t change. Cancel it and start a new one.'; end if;
  if docs.uuid_or_null(p_data->>'document_id') is not null and (p_data->>'document_id')::uuid is distinct from r.document_id then
    v_doc := docs.editable_document(p_tenant, (p_data->>'document_id')::uuid);
    if v_doc.deleted_at is not null or v_doc.mime_type <> 'application/pdf' then raise exception 'Choose a PDF that is not in Trash'; end if;
    update docs.sign_requests set document_id = v_doc.id, source_path = v_doc.storage_path, source_sha256 = v_doc.sha256 where id = p_request;
    -- A new page set for a priced record is as private as the first one
    if r.record_print is not null then
      update docs.documents set roles = '{admin,accountant}' where id = v_doc.id and tenant_id = p_tenant and created_by = auth.uid() and roles = '{}';
    end if;
  end if;
  if docs.uuid_or_null(p_data->>'base_document_id') is not null then
    v_doc := docs.editable_document(p_tenant, (p_data->>'base_document_id')::uuid);
  end if;
  if p_data ? 'prep' and (jsonb_typeof(p_data->'prep') <> 'object' or length((p_data->'prep')::text) > 200000) then
    raise exception 'There is too much text on the pages. Shorten it and try again.';
  end if;
  update docs.sign_requests set
    remind_days = case when p_data ? 'remind_days' then nullif(p_data->>'remind_days', '')::int else remind_days end,
    expire_days = case when p_data ? 'expire_days' then nullif(p_data->>'expire_days', '')::int else expire_days end,
    base_document_id = coalesce(docs.uuid_or_null(p_data->>'base_document_id'), base_document_id),
    prep = coalesce(p_data->'prep', prep), updated_at = now()
  where id = p_request;
  if jsonb_typeof(p_data->'copies') = 'array' then
    if jsonb_array_length(p_data->'copies') > 10 then raise exception 'Up to 10 people can get a copy'; end if;
    delete from docs.sign_copies where request_id = p_request;
    for c in select * from jsonb_array_elements(p_data->'copies') loop
      v_email := lower(btrim(coalesce(c->>'email', '')));
      if length(btrim(coalesce(c->>'name', ''))) not between 1 and 120 then raise exception 'Give everyone who gets a copy a name'; end if;
      if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v_email) > 200 then raise exception 'Check the email address for %', c->>'name'; end if;
      insert into docs.sign_copies (tenant_id, request_id, name, email) values (p_tenant, p_request, btrim(c->>'name'), v_email);
    end loop;
  end if;
  if jsonb_typeof(p_data->'signers') = 'array' then
    v_n := 0;
    for c in select * from jsonb_array_elements(p_data->'signers') loop
      v_n := v_n + 1;
      if c ? 'verify' then
        perform docs.sign_set_verification(p_tenant, p_request, v_n, case when coalesce((c->>'verify')::boolean, false) then 'email' else 'none' end);
      end if;
    end loop;
  end if;
end $$;

create function docs.sign_start(p_tenant uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare
  v_id uuid;
  v_type text := nullif(p_data->>'record_type', '');
  v_record uuid := docs.uuid_or_null(p_data->>'record_id');
  v_print text;
  v_ours boolean := v_type in ('invoice', 'quote', 'contract') and v_record is not null;
begin
  if v_ours then
    v_print := docs.sign_record_print(p_tenant, v_type, v_record);
    if v_print is distinct from p_data->>'record_print' then
      raise exception 'The % changed while you were preparing this. Start again so people sign the latest version.', v_type;
    end if;
  elsif not (docs.sign_settings_of(p_tenant)).allow_upload and coalesce((p_data->>'uploaded')::boolean, false) then
    raise exception 'Uploading a file to sign is switched off. An owner or admin can change this in E-sign settings.';
  end if;
  v_id := docs.sign_create(p_tenant, (case when v_ours then p_data - 'record_type' - 'record_id' else p_data end) - 'send');
  if v_ours then
    update docs.sign_requests set record_type = v_type, record_id = v_record, record_print = v_print where id = v_id;
    -- A PDF made from the record holds prices and names, so it is not for everyone in Documents. The signed copy inherits this.
    if coalesce((p_data->>'made')::boolean, false) then
      update docs.documents set roles = '{admin,accountant}'
      where tenant_id = p_tenant and created_by = auth.uid() and created_at > now() - interval '1 hour' and roles = '{}'
        and id in (docs.uuid_or_null(p_data->>'document_id'), docs.uuid_or_null(p_data->>'base_document_id'));
    end if;
  end if;
  perform docs.sign_apply_options(p_tenant, v_id, p_data - 'document_id');
  if v_type = 'contract' and v_ours then
    perform revenue.set_contract_status(p_tenant, v_record, 'link_signature', jsonb_build_object('sign_request_id', v_id));
  end if;
  return v_id;
end $$;

create function docs.sign_save(p_tenant uuid, p_request uuid, p_data jsonb) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform docs.sign_update(p_tenant, p_request, p_data);
  perform docs.sign_apply_options(p_tenant, p_request, p_data);
end $$;

create function docs.sign_more(p_tenant uuid, p_request uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare r docs.sign_requests; s docs.sign_settings := docs.sign_settings_of(p_tenant);
begin
  perform docs.require_editor(p_tenant);
  select * into r from docs.sign_requests where id = p_request and tenant_id = p_tenant;
  if not found then raise exception 'That signing request was not found'; end if;
  return jsonb_build_object('remind_days', coalesce(r.remind_days, s.remind_days), 'expire_days', coalesce(r.expire_days, s.expire_days),
    'base_document_id', r.base_document_id, 'prep', r.prep, 'final_sha256', r.final_sha256,
    'record_label', case r.record_type when 'quote' then (select 'Quote ' || quote_number from crm.quotes where id = r.record_id and tenant_id = p_tenant)
      when 'invoice' then (select 'Invoice ' || invoice_number from accounting.invoices where id = r.record_id and tenant_id = p_tenant)
      when 'contract' then (select 'Contract #' || number from revenue.contracts where id = r.record_id and tenant_id = p_tenant) end,
    'copies', (select coalesce(jsonb_agg(jsonb_build_object('name', c.name, 'email', c.email, 'sent_at', c.sent_at) order by c.created_at), '[]'::jsonb)
      from docs.sign_copies c where c.request_id = r.id),
    'verify', (select coalesce(jsonb_agg(v.position), '[]'::jsonb) from docs.sign_verify_settings v where v.request_id = r.id and v.method = 'email'));
end $$;

-- The document as it was before text or pages were added, to carry on with a draft
create function docs.sign_base_file(p_tenant uuid, p_request uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare r docs.sign_requests := docs.sign_locked(p_tenant, p_request); v_doc docs.documents;
begin
  if r.base_document_id is null then return null; end if;
  v_doc := docs.editable_document(p_tenant, r.base_document_id);
  return jsonb_build_object('path', v_doc.storage_path);
end $$;

-- ---------------------------------------------------------------- emailed codes also guard a signed document
-- A code used to be asked only until someone signed; after that a forwarded link opened everything. Now the code is needed
-- for as long as the link shows the document or the signed copy.
create function docs.sign_code_usable(s docs.sign_signers, r docs.sign_requests) returns boolean
language sql stable set search_path to '' as $$
  select s.status in ('ready', 'waiting', 'signed') and (r.status = 'completed' or (r.status = 'sent' and (r.expires_at is null or r.expires_at >= now())));
$$;
create function docs.sign_swap(p_name text, p_old text, p_new text) returns void language plpgsql set search_path to '' as $$
declare v_def text := pg_get_functiondef((select oid from pg_proc where pronamespace = 'docs'::regnamespace and proname = p_name));
begin
  if position(p_old in v_def) = 0 then raise exception 'docs.% is not the text this migration expects; look at it before going on', p_name; end if;
  execute replace(v_def, p_old, p_new);
end $$;
select docs.sign_swap('sign_verify_state', $q$r.status = 'sent' AND s.status IN ('ready', 'waiting') AND (r.expires_at IS NULL OR r.expires_at >= now())$q$, $q$docs.sign_code_usable(s, r)$q$);
select docs.sign_swap('sign_verify_state', $q$'signer_name', s.name,$q$, $q$'signer_name', s.name, 'signed', s.status = 'signed',$q$);
select docs.sign_swap('sign_verify_send', $q$IF r.status <> 'sent' OR s.status NOT IN ('ready', 'waiting') OR r.expires_at < now() THEN$q$, $q$IF NOT docs.sign_code_usable(s, r) THEN$q$);
select docs.sign_swap('sign_verify_check', $q$IF r.status <> 'sent' OR s.status NOT IN ('ready', 'waiting') OR r.expires_at < now() THEN$q$, $q$IF NOT docs.sign_code_usable(s, r) THEN$q$);
select docs.sign_swap('sign_open', $q$WHEN v_request.status = 'cancelled' THEN 'cancelled'$q$, $q$WHEN v_request.status = 'cancelled' AND v_request.closed_reason LIKE 'The link ran out%' THEN 'expired'
    WHEN v_request.status = 'cancelled' THEN 'cancelled'$q$);
select docs.sign_swap('sign_record_signature', $q$  if length(btrim(coalesce(p_reference, ''))) = 0 then$q$, $q$  if docs.sign_verify_method_of(v_signer) <> 'none' then
    raise exception '% must confirm an emailed code, so only they can sign', v_signer.name;
  end if;
  if length(btrim(coalesce(p_reference, ''))) = 0 then$q$);
drop function docs.sign_swap(text, text, text);

-- ---------------------------------------------------------------- emails
-- How many signing emails a company may send in a day. Free companies get few: anyone can open one, and the mail carries ErpJoy's name.
create function docs.sign_mail_limit(p_tenant uuid) returns int language sql stable security definer set search_path to '' as $$
  select case when sysadmin.tenant_plan(p_tenant) = 'free' then 20 else 500 end;
$$;
create index sign_events_emailed on docs.sign_events (created_at, tenant_id) where event = 'emailed';

-- Sends one signing email and writes it to the request's history. Emails sent at the same moment may pass the limit by a few.
create function docs.sign_mail(p_request docs.sign_requests, p_signer uuid, p_to text, p_subject text, p_text text) returns boolean
language plpgsql security definer set search_path to '' as $$
declare v_ok boolean := false; v_limit int := docs.sign_mail_limit(p_request.tenant_id); v_why text := 'Email is not set up for this company, so copy the link and send it yourself';
begin
  if coalesce(p_to, '') = '' then return false; end if;
  if (select count(*) from docs.sign_events e where e.tenant_id = p_request.tenant_id and e.event = 'emailed' and e.created_at > now() - interval '1 day') >= v_limit then
    v_why := 'The daily limit of ' || v_limit || ' signing emails was reached';
  elsif (select count(*) from docs.sign_events e where e.event = 'emailed' and e.created_at > now() - interval '1 day') >= 5000 then
    v_why := 'Too many signing emails are going out today, so copy the link and send it yourself';
  else
    begin
      v_ok := docs.share_mail(p_request.tenant_id, p_to, p_subject, p_text);
    exception when others then v_ok := false; v_why := 'The email could not be sent';
    end;
  end if;
  if v_ok then
    perform docs.sign_event(p_request, p_signer, 'emailed', left(p_subject, 150) || ' (to ' || docs.sign_mask_email(p_to) || ')');
  else
    perform docs.sign_event(p_request, p_signer, 'email_failed', 'Not emailed to ' || docs.sign_mask_email(p_to) || '. ' || v_why);
  end if;
  return v_ok;
end $$;

create function docs.sign_invite(p_signer uuid, p_kind text) returns boolean
language plpgsql security definer set search_path to '' as $$
declare s docs.sign_signers; r docs.sign_requests; v_vars jsonb; v_ok boolean;
begin
  select * into s from docs.sign_signers where id = p_signer;
  select * into r from docs.sign_requests where id = s.request_id;
  if r.status is distinct from 'sent' or s.status <> 'ready' or s.token is null or coalesce(s.email, '') = '' then return false; end if;
  v_vars := jsonb_build_object('name', s.name, 'title', r.title, 'message', r.message, 'link', 'https://app.erpjoy.com/sign/' || s.token,
    'company', (select name from public.tenants where id = r.tenant_id));
  v_ok := docs.sign_mail(r, s.id, s.email, docs.sign_words(r.tenant_id, p_kind || '_subject', v_vars),
    docs.sign_words(r.tenant_id, p_kind || '_body', v_vars) || E'\n\n'
      || case when r.expires_at is not null then 'The link works until ' || to_char(r.expires_at, 'FMDD Month YYYY') || E'.\n' else '' end
      || 'This link is only for you. Please do not forward it. If you were not expecting this, you can ignore it.');
  if v_ok and p_kind <> 'reminder' then update docs.sign_signers set invited_at = now() where id = s.id; end if;
  return v_ok;
end $$;

-- When it becomes someone's turn, email them. Runs at the end of the transaction, when the request is fully saved.
create function docs.sign_turn_mail() returns trigger
language plpgsql security definer set search_path to '' as $$
begin
  perform docs.sign_invite(new.id, 'invite');
  return null;
end $$;
create constraint trigger sign_turn_mail after update of status on docs.sign_signers deferrable initially deferred
  for each row when (old.status = 'waiting' and new.status = 'ready') execute function docs.sign_turn_mail();

create or replace function docs.sign_send(p_tenant uuid, p_request uuid) returns void
language plpgsql security definer set search_path to '' as $$
declare
  v_request docs.sign_requests := docs.sign_locked(p_tenant, p_request);
  v_missing text;
  v_days int;
begin
  if v_request.status <> 'draft' then raise exception 'This request has already been sent'; end if;
  if not exists (select 1 from docs.sign_signers where request_id = p_request) then raise exception 'Add at least one signer'; end if;
  select string_agg(s.name, ', ' order by s.position) into v_missing from docs.sign_signers s
  where s.request_id = p_request and not exists (select 1 from docs.sign_fields f where f.signer_id = s.id and f.kind in ('signature', 'initials'));
  if v_missing is not null then raise exception 'Place a signature or initials field for %', v_missing; end if;
  -- 4282: an emailed code needs an email address
  select string_agg(s.name, ', ' order by s.position) into v_missing from docs.sign_signers s
  join docs.sign_verify_settings vs on vs.request_id = s.request_id and vs.position = s.position
  where s.request_id = p_request and vs.method = 'email' and coalesce(s.email, '') = '';
  if v_missing is not null then raise exception 'Add an email address for % (they must confirm a code sent by email)', v_missing; end if;
  if v_request.record_print is not null and v_request.record_print is distinct from docs.sign_record_print(p_tenant, v_request.record_type, v_request.record_id) then
    raise exception 'The % changed after this draft was made. Cancel the draft and start again so people sign the latest version.', v_request.record_type;
  end if;
  v_days := coalesce(v_request.expire_days, (docs.sign_settings_of(p_tenant)).expire_days);
  update docs.sign_requests set status = 'sent', sent_at = now(), updated_at = now(),
    expires_at = coalesce(expires_at, case when v_days > 0 then now() + make_interval(days => v_days) end)
  where id = p_request returning * into v_request;
  update docs.sign_signers set token = docs.new_token(),
    status = case when not v_request.sequential or position = 1 then 'ready' else 'waiting' end
  where request_id = p_request;
  perform docs.sign_event(v_request, null, 'sent',
    (select count(*) from docs.sign_signers where request_id = p_request) || ' signer(s), ' ||
    case when v_request.sequential then 'in order' else 'in any order' end);
end $$;

create or replace function docs.sign_remind(p_tenant uuid, p_request uuid, p_signer uuid) returns json
language plpgsql security definer set search_path to '' as $$
declare
  v_request docs.sign_requests := docs.sign_locked(p_tenant, p_request);
  v_signer docs.sign_signers;
  v_ok boolean;
begin
  if v_request.status <> 'sent' then raise exception 'Only a request that is waiting for signatures can have reminders'; end if;
  select * into v_signer from docs.sign_signers where id = p_signer and request_id = p_request for update;
  if not found then raise exception 'That signer was not found'; end if;
  if v_signer.status <> 'ready' then raise exception '% isn''t due to sign yet, or already has', v_signer.name; end if;
  if v_signer.reminded_at > now() - interval '10 minutes' then
    raise exception 'You reminded % a few minutes ago. Give them a little time.', v_signer.name;
  end if;
  update docs.sign_signers set reminded_at = now() where id = p_signer;
  perform docs.sign_event(v_request, p_signer, 'reminded', 'Reminder for ' || v_signer.name);
  v_ok := docs.sign_invite(p_signer, 'reminder');
  return json_build_object('name', v_signer.name, 'phone', v_signer.phone, 'email', v_signer.email, 'token', v_signer.token, 'emailed', v_ok);
end $$;

-- Hourly: closes requests whose link ran out, and reminds people whose turn it is (daytime UTC, at most 10 each)
create function docs.sign_tick() returns jsonb
language plpgsql security definer set search_path to '' as $$
declare r docs.sign_requests; s record; v_closed int := 0; v_reminded int := 0;
begin
  for r in select * from docs.sign_requests where status = 'sent' and expires_at < now() order by expires_at limit 200 for update skip locked loop
    update docs.sign_requests set status = 'cancelled', closed_reason = 'The link ran out on ' || to_char(r.expires_at, 'FMDD Month YYYY'), updated_at = now() where id = r.id;
    perform docs.sign_event(r, null, 'cancelled', 'The link ran out before everyone signed');
    perform docs.sign_tell_owner(r, 'Signing request ran out', 'Not everyone signed "' || r.title || '" in time.');
    v_closed := v_closed + 1;
  end loop;
  if extract(hour from now() at time zone 'utc') between 7 and 16 then
    for s in select g.id, g.name, q as request from docs.sign_signers g join docs.sign_requests q on q.id = g.request_id
      where q.status = 'sent' and g.status = 'ready' and g.email <> '' and g.auto_reminders < 10
        and coalesce(q.remind_days, (docs.sign_settings_of(q.tenant_id)).remind_days) > 0
        and coalesce(g.reminded_at, g.invited_at, q.sent_at) < now() - make_interval(days => coalesce(q.remind_days, (docs.sign_settings_of(q.tenant_id)).remind_days))
      order by coalesce(g.reminded_at, g.invited_at, q.sent_at) limit 200 for update of g skip locked
    loop
      update docs.sign_signers set reminded_at = now(), auto_reminders = auto_reminders + 1 where id = s.id;
      if docs.sign_invite(s.id, 'reminder') then
        perform docs.sign_event(s.request, s.id, 'reminded', 'Automatic reminder for ' || s.name);
        v_reminded := v_reminded + 1;
      end if;
    end loop;
  end if;
  return jsonb_build_object('closed', v_closed, 'reminded', v_reminded);
end $$;

create function docs.sign_tell_owner(p_request docs.sign_requests, p_title text, p_body text) returns void
language plpgsql security definer set search_path to '' as $$
begin
  if p_request.created_by is null then return; end if;
  perform revenue.notify(p_request.tenant_id, array[p_request.created_by], p_title, p_body, '/dashboard/docs/sign', null);
exception when others then
  raise warning 'sign_tell_owner: %', sqlerrm;
end $$;

-- ---------------------------------------------------------------- when it closes
-- Marks the quote accepted (with the first signer's signature) or notes the invoice. A problem here never undoes a signature.
create function docs.sign_apply_record(p_request docs.sign_requests) returns void
language plpgsql security definer set search_path to '' as $$
declare q crm.quotes; g docs.sign_signers; v_value text; v_doc jsonb; v_names text; v_company uuid;
begin
  if p_request.record_id is null or p_request.record_type not in ('quote', 'invoice') then return; end if;
  if p_request.record_print is null then return; end if;
  if p_request.record_print is distinct from docs.sign_record_print(p_request.tenant_id, p_request.record_type, p_request.record_id) then
    raise exception 'The % changed after it was sent, so it was not updated. Check it against the signed copy.', p_request.record_type;
  end if;
  select string_agg(name, ', ' order by position) into v_names from docs.sign_signers where request_id = p_request.id;
  if p_request.record_type = 'invoice' then
    select c.id into v_company from accounting.invoices i join crm.companies c on c.customer_id = i.customer_id and c.tenant_id = i.tenant_id
      where i.id = p_request.record_id and i.tenant_id = p_request.tenant_id limit 1;
    if v_company is not null then
      insert into crm.activities (tenant_id, kind, subject, company_id)
      values (p_request.tenant_id, 'note', left((select 'Invoice ' || invoice_number from accounting.invoices where id = p_request.record_id) || ' signed by ' || v_names, 300), v_company);
    end if;
    perform docs.sign_event(p_request, null, 'accepted', 'The signed copy is filed with the invoice');
    return;
  end if;
  select * into q from crm.quotes where id = p_request.record_id and tenant_id = p_request.tenant_id for update;
  if q.status = 'accepted' then
    perform docs.sign_event(p_request, null, 'accepted', 'The quote was already accepted');
    return;
  end if;
  -- Only a customer's own signature accepts a quote; one that staff recorded is for a person to check
  if exists (select 1 from docs.sign_signers where request_id = p_request.id and signature_kind is distinct from 'drawn' and signature_kind is distinct from 'typed') then
    raise exception 'A signature was recorded by your team, so the quote was not marked accepted. Check it and accept the quote yourself.';
  end if;
  select * into g from docs.sign_signers where request_id = p_request.id order by position limit 1;
  select value into v_value from docs.sign_fields where signer_id = g.id and value is not null and kind in ('signature', 'initials') order by (kind = 'signature') desc limit 1;
  v_doc := crm.quote_canonical(q);
  insert into crm.quote_signatures (tenant_id, quote_id, signer_name, signer_email, typed_name, signature_png, ip, user_agent, document, document_hash, optional_lines)
  values (q.tenant_id, q.id, g.name, nullif(g.email, ''), case when v_value like 'data:%' or v_value is null then g.name else left(v_value, 200) end,
    case when v_value like 'data:%' and length(v_value) <= 280000 then v_value end, g.sign_ip, g.sign_agent, v_doc, docs.sign_sha(v_doc::text), '[]'::jsonb);
  perform crm.accept_quote_core(q);
  perform docs.sign_event(p_request, null, 'accepted', 'Quote ' || q.quote_number || ' marked accepted');
end $$;

create function docs.sign_closed() returns trigger
language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'completed' then
    begin
      perform docs.sign_apply_record(new);
    exception when others then
      perform docs.sign_event(new, null, 'record_failed', left(sqlerrm, 500));
      perform docs.sign_tell_owner(new, 'Signed, but check the ' || new.record_type, left(sqlerrm, 300));
    end;
    perform docs.sign_tell_owner(new, 'Everyone signed', '"' || new.title || '" is fully signed.');
  elsif new.status = 'declined' then
    perform docs.sign_tell_owner(new, 'Someone declined to sign', '"' || new.title || '": ' || coalesce(new.closed_reason, ''));
  end if;
  return null;
end $$;
create trigger sign_closed after update of status on docs.sign_requests
  for each row when (new.status is distinct from old.status and new.status in ('completed', 'declined')) execute function docs.sign_closed();

-- Once the signed PDF is saved, everyone who signed or should get a copy is emailed their own link to it
create function docs.sign_copy_mail() returns trigger
language plpgsql security definer set search_path to '' as $$
declare p record; v_vars jsonb; v_ok boolean;
begin
  for p in select id, name, email, token, true as signer from docs.sign_signers where request_id = new.id and email <> '' and token is not null
    union all select id, name, email, token, false from docs.sign_copies where request_id = new.id and sent_at is null loop
    v_vars := jsonb_build_object('name', p.name, 'title', new.title, 'message', new.message, 'link', 'https://app.erpjoy.com/sign/' || p.token,
      'company', (select name from public.tenants where id = new.tenant_id));
    v_ok := docs.sign_mail(new, case when p.signer then p.id end, p.email, docs.sign_words(new.tenant_id, 'done_subject', v_vars), docs.sign_words(new.tenant_id, 'done_body', v_vars));
    if v_ok and not p.signer then update docs.sign_copies set sent_at = now() where id = p.id; end if;
  end loop;
  return null;
end $$;
create trigger sign_copy_mail after update of final_document_id on docs.sign_requests
  for each row when (old.final_document_id is null and new.final_document_id is not null) execute function docs.sign_copy_mail();

-- ---------------------------------------------------------------- the signed copy, checked on every download
create function docs.sign_final_json(p_request uuid) returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('request_id', r.id, 'title', r.title, 'company', (select name from public.tenants where id = r.tenant_id),
    'sha256', r.final_sha256, 'path', (select v.storage_path from docs.versions v where v.document_id = r.final_document_id and v.version = 1),
    'completed_at', r.completed_at)
  from docs.sign_requests r where r.id = p_request and r.status = 'completed' and r.final_document_id is not null;
$$;

-- For the signing service: whose link is this, and which file may it fetch?
create function docs.sign_download_info(p_token text) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_request uuid; v_name text; v_kind text;
begin
  if p_token is null or p_token !~ '^[0-9a-f]{64}$' then return null; end if;
  select request_id, name, 'signer' into v_request, v_name, v_kind from docs.sign_signers where token = p_token and status = 'signed';
  if not found then select request_id, name, 'copy' into v_request, v_name, v_kind from docs.sign_copies where token = p_token; end if;
  if v_request is null then return null; end if;
  return docs.sign_final_json(v_request) || jsonb_build_object('name', v_name, 'kind', v_kind);
end $$;

create function docs.sign_download_log(p_token text, p_ok boolean, p_ip text, p_agent text) returns void
language plpgsql security definer set search_path to '' as $$
declare i jsonb := docs.sign_download_info(p_token); r docs.sign_requests;
begin
  if i is null then return; end if;
  select * into r from docs.sign_requests where id = (i->>'request_id')::uuid;
  perform docs.sign_event(r, (select id from docs.sign_signers where token = p_token), case when p_ok then 'downloaded' else 'blocked' end,
    (i->>'name') || case when p_ok then ' downloaded the signed copy' else ' was refused the signed copy: the file no longer matches its record' end, p_ip, p_agent);
end $$;

create function docs.sign_final_file(p_tenant uuid, p_request uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_editor(p_tenant);
  if not exists (select 1 from docs.sign_requests where id = p_request and tenant_id = p_tenant) then raise exception 'That signing request was not found'; end if;
  return docs.sign_final_json(p_request);
end $$;

create function docs.sign_final_note(p_tenant uuid, p_request uuid, p_ok boolean) returns void
language plpgsql security definer set search_path to '' as $$
declare r docs.sign_requests;
begin
  perform docs.require_editor(p_tenant);
  select * into r from docs.sign_requests where id = p_request and tenant_id = p_tenant;
  if not found then raise exception 'That signing request was not found'; end if;
  perform docs.sign_event(r, null, case when p_ok then 'downloaded' else 'blocked' end,
    case when p_ok then 'Signed copy downloaded by ' else 'Download refused, the file no longer matches its record: ' end
      || coalesce((select email from auth.users where id = auth.uid()), 'a team member'));
end $$;

-- ---------------------------------------------------------------- who may call what
do $$
declare f record;
begin
  for f in select p.oid::regprocedure::text sig, p.proname from pg_proc p where p.pronamespace = 'docs'::regnamespace and p.proname in
    ('sign_code_usable', 'sign_mail_limit', 'sign_settings_of', 'sign_default_wording', 'sign_words', 'sign_settings_get', 'sign_settings_save', 'sign_record_perm', 'sign_record_print', 'sign_record_get', 'sign_sources',
     'sign_request_guard', 'sign_apply_options', 'sign_start', 'sign_save', 'sign_more', 'sign_base_file', 'sign_mail', 'sign_invite', 'sign_turn_mail', 'sign_send',
     'sign_remind', 'sign_tick', 'sign_tell_owner', 'sign_apply_record', 'sign_closed', 'sign_copy_mail', 'sign_final_json', 'sign_download_info',
     'sign_download_log', 'sign_final_file', 'sign_final_note', 'sign_record_signature')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname in ('sign_settings_get', 'sign_settings_save', 'sign_record_get', 'sign_sources', 'sign_start', 'sign_save', 'sign_more', 'sign_base_file',
        'sign_send', 'sign_remind', 'sign_final_file', 'sign_final_note', 'sign_record_signature') then
      execute format('grant execute on function %s to authenticated', f.sig);
    elsif f.proname in ('sign_download_info', 'sign_download_log') then
      execute format('grant execute on function %s to service_role', f.sig);
    end if;
  end loop;
end $$;

select cron.schedule('docs-sign-tick', '20 * * * *', 'SELECT docs.sign_tick()');

commit;
notify pgrst, 'reload schema';
