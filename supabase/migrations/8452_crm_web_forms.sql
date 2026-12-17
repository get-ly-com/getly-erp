-- 8452 Lead forms for a company's own website (HubSpot forms style, CRM gap register).
--
-- A company builds a form in CRM > Forms (name, email, phone, company, message, plus its own text / long text / choice /
-- tick-box fields, each optional or required), then pastes one script tag onto its own website. /embed/form.js draws the
-- form on that page and posts to /api/forms/<key>, which calls public.web_form_submit below.
--   crm.web_forms             one row per form; form_key is the unguessable public id used in the script tag
--   crm.web_form_submissions  every accepted submission, with the consent wording the visitor ticked (if any)
-- A submission matches a contact by exact lower-case email, or creates a contact plus a lead (status new, linked
-- to the new contact, from_form true, like public.capture_lead in migration 017 for its source/reporting), assigns the
-- form's owner, logs a note on the timeline, enrolls the form's sequence (new contacts only: a stranger typing an
-- existing contact's email must not start emails to them), and calls crm.track_identify (visitor tracking build)
-- only when that function exists.
-- Tenant tables use RLS through public.tenant_members; changes go through the RPCs below (crm.g8230_member role check).
-- The two public functions are SECURITY DEFINER and need the messaging server key (analytics.check_key, like
-- crm.email_sync_srv_*), so only the API route can call them: nobody can skip its honeypot, rate limits or origin
-- check by calling the database directly. They only answer for an active form by its key and return nothing about
-- the company beyond the form definition (plus its allowed websites, which the route uses for CORS and never passes on).
-- Rules only, no AI. Additive only.
-- Undo: drop function public.web_form_submit(text, text, jsonb, jsonb), public.web_form_public(text, text), crm.g8452_* ;
--       drop table crm.web_form_submissions, crm.web_forms.

create table if not exists crm.web_forms (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  form_key text not null unique default replace(gen_random_uuid()::text, '-', ''),
  name text not null check (length(btrim(name)) between 1 and 120),
  fields jsonb not null default '[]'::jsonb check (jsonb_typeof(fields) = 'array'),
  submit_label text not null default 'Send' check (length(submit_label) between 1 and 40),
  thanks_message text not null default 'Thank you. We will be in touch soon.' check (length(thanks_message) between 1 and 1000),
  redirect_url text check (redirect_url is null or (redirect_url ~ '^https://' and length(redirect_url) <= 500)),
  owner_id uuid references auth.users(id) on delete set null,
  sequence_id uuid references crm.sequences(id) on delete set null,
  allowed_domains text[] not null default '{}',
  active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists uq_crm_web_forms_name on crm.web_forms (tenant_id, lower(name));

create table if not exists crm.web_form_submissions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  form_id uuid not null references crm.web_forms(id) on delete cascade,
  contact_id uuid references crm.contacts(id) on delete set null,
  lead_id uuid references crm.leads(id) on delete set null,
  new_contact boolean not null default false,
  data jsonb not null default '{}'::jsonb,
  email text,
  origin_host text,
  page_url text,
  ip_hash text,
  user_agent text,
  visitor_id text,
  consent_given boolean not null default false,
  consent_text text,
  consent_at timestamptz,
  enrolled boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists idx_crm_wfs_form on crm.web_form_submissions (form_id, created_at desc);
create index if not exists idx_crm_wfs_tenant on crm.web_form_submissions (tenant_id, created_at desc);

alter table crm.web_forms enable row level security;
alter table crm.web_form_submissions enable row level security;
drop policy if exists web_forms_read on crm.web_forms;
create policy web_forms_read on crm.web_forms for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = web_forms.tenant_id and m.user_id = auth.uid()));
drop policy if exists web_form_submissions_read on crm.web_form_submissions;
create policy web_form_submissions_read on crm.web_form_submissions for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = web_form_submissions.tenant_id and m.user_id = auth.uid()));
revoke all on crm.web_forms, crm.web_form_submissions from anon;
revoke insert, update, delete on crm.web_forms, crm.web_form_submissions from authenticated;
grant select on crm.web_forms, crm.web_form_submissions to authenticated;

-- Checks and cleans a form's field list. Kinds: text, email, phone, textarea, select, checkbox.
-- The built-in keys name, email, phone, company, message keep their meaning; others are the company's own fields.
create or replace function crm.g8452_clean_fields(p_fields jsonb)
returns jsonb language plpgsql immutable set search_path to '' as $$
declare f jsonb; v_key text; v_kind text; v_label text; v_opts jsonb; v_out jsonb := '[]'::jsonb; v_seen text[] := '{}';
  v_consents int := 0;
begin
  if p_fields is null or jsonb_typeof(p_fields) <> 'array' then raise exception 'Fields are not valid'; end if;
  if jsonb_array_length(p_fields) = 0 then raise exception 'Add at least one field'; end if;
  if jsonb_array_length(p_fields) > 25 then raise exception 'A form can have up to 25 fields'; end if;
  for f in select value from jsonb_array_elements(p_fields) loop
    v_key := lower(btrim(coalesce(f->>'key', '')));
    v_kind := coalesce(f->>'kind', 'text');
    v_label := btrim(coalesce(f->>'label', ''));
    if v_key !~ '^[a-z][a-z0-9_]{0,39}$' then raise exception 'Each field needs a short id (letters, numbers, _)'; end if;
    if v_key = any(v_seen) then raise exception 'Two fields share the id %', v_key; end if;
    if v_key in ('visitor_id', 'website', 'page_url') then raise exception 'The id % is reserved', v_key; end if;
    v_seen := v_seen || v_key;
    if v_kind not in ('text', 'email', 'phone', 'textarea', 'select', 'checkbox') then raise exception 'Unknown field type %', v_kind; end if;
    if v_key = 'email' and v_kind <> 'email' then raise exception 'The email field must be an email type'; end if;
    if length(v_label) = 0 or length(v_label) > 300 then raise exception 'Each field needs a label (up to 300 characters)'; end if;
    v_opts := '[]'::jsonb;
    if v_kind = 'select' then
      select coalesce(jsonb_agg(distinct left(btrim(value), 120)), '[]'::jsonb) into v_opts
        from jsonb_array_elements_text(case when jsonb_typeof(f->'options') = 'array' then f->'options' else '[]'::jsonb end)
       where length(btrim(value)) > 0;
      if jsonb_array_length(v_opts) = 0 then raise exception 'Add at least one choice to %', v_label; end if;
      if jsonb_array_length(v_opts) > 50 then raise exception 'A choice field can have up to 50 choices'; end if;
    end if;
    if coalesce((f->>'consent')::boolean, false) then
      if v_kind <> 'checkbox' then raise exception 'Only a tick box can record consent'; end if;
      v_consents := v_consents + 1;
    end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'key', v_key, 'kind', v_kind, 'label', v_label,
      'required', coalesce((f->>'required')::boolean, false),
      'placeholder', left(btrim(coalesce(f->>'placeholder', '')), 120),
      'options', v_opts,
      'consent', coalesce((f->>'consent')::boolean, false)));
  end loop;
  if v_consents > 1 then raise exception 'Use one consent tick box per form'; end if;
  if not ('email' = any(v_seen) or 'phone' = any(v_seen)) then raise exception 'Add an email or phone field so you can reply'; end if;
  return v_out;
end $$;

-- Website addresses: bare host names, lower case, no scheme/path ("example.com" also allows "www.example.com").
create or replace function crm.g8452_clean_domains(p_domains jsonb)
returns text[] language plpgsql immutable set search_path to '' as $$
declare v text; v_out text[] := '{}';
begin
  if p_domains is null or jsonb_typeof(p_domains) <> 'array' then return v_out; end if;
  for v in select value from jsonb_array_elements_text(p_domains) loop
    v := lower(btrim(v));
    v := regexp_replace(v, '^[a-z]+://', '');
    v := regexp_replace(v, '[/:?#].*$', '');
    continue when v = '';
    if v !~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' and v <> 'localhost' then
      raise exception '% is not a website address', v;
    end if;
    if not v = any(v_out) then v_out := v_out || v; end if;
  end loop;
  if array_length(v_out, 1) > 20 then raise exception 'Up to 20 websites per form'; end if;
  return v_out;
end $$;

create or replace function crm.g8452_host_allowed(p_host text, p_domains text[])
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_host, '') <> '' and exists (
    select 1 from unnest(coalesce(p_domains, '{}'::text[])) d
     where lower(p_host) = d or lower(p_host) like '%.' || d);
$$;

create or replace function crm.g8452_save_form(p_tenant uuid, p_id uuid, p_form jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid; v_name text := btrim(coalesce(p_form->>'name', '')); v_owner uuid; v_seq uuid; v_redirect text;
  v_fields jsonb; v_domains text[];
begin
  perform crm.g8230_member(p_tenant, true);
  if length(v_name) = 0 or length(v_name) > 120 then raise exception 'Give the form a name'; end if;
  v_fields := crm.g8452_clean_fields(p_form->'fields');
  v_domains := crm.g8452_clean_domains(p_form->'allowed_domains');
  v_owner := nullif(p_form->>'owner_id', '')::uuid;
  if v_owner is not null and not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = v_owner) then
    raise exception 'That owner is not in this company';
  end if;
  v_seq := nullif(p_form->>'sequence_id', '')::uuid;
  if v_seq is not null and not exists (select 1 from crm.sequences s where s.id = v_seq and s.tenant_id = p_tenant) then
    raise exception 'Sequence not found';
  end if;
  v_redirect := nullif(btrim(coalesce(p_form->>'redirect_url', '')), '');
  if v_redirect is not null and (v_redirect !~ '^https://[^[:space:]<>"]+$' or length(v_redirect) > 500) then
    raise exception 'The thank-you page must be a full https:// address';
  end if;
  if p_id is null then
    insert into crm.web_forms (tenant_id, name, fields, submit_label, thanks_message, redirect_url, owner_id, sequence_id,
                               allowed_domains, active, created_by)
    values (p_tenant, v_name, v_fields, left(coalesce(nullif(btrim(p_form->>'submit_label'), ''), 'Send'), 40),
            left(coalesce(nullif(btrim(p_form->>'thanks_message'), ''), 'Thank you. We will be in touch soon.'), 1000),
            v_redirect, v_owner, v_seq, v_domains, coalesce((p_form->>'active')::boolean, true), auth.uid())
    returning id into v_id;
  else
    update crm.web_forms set name = v_name, fields = v_fields,
           submit_label = left(coalesce(nullif(btrim(p_form->>'submit_label'), ''), 'Send'), 40),
           thanks_message = left(coalesce(nullif(btrim(p_form->>'thanks_message'), ''), 'Thank you. We will be in touch soon.'), 1000),
           redirect_url = v_redirect, owner_id = v_owner, sequence_id = v_seq, allowed_domains = v_domains,
           active = coalesce((p_form->>'active')::boolean, true), updated_at = now()
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Form not found'; end if;
  end if;
  return v_id;
exception when unique_violation then raise exception 'You already have a form with that name';
end $$;

create or replace function crm.g8452_delete_form(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.g8230_member(p_tenant, true);
  delete from crm.web_forms where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Form not found'; end if;
end $$;

-- A new public key: the old script tag stops working (use when a form is being abused).
create or replace function crm.g8452_new_key(p_tenant uuid, p_id uuid)
returns text language plpgsql volatile security definer set search_path to '' as $$
declare v_key text := replace(gen_random_uuid()::text, '-', '');
begin
  perform crm.g8230_member(p_tenant, true);
  update crm.web_forms set form_key = v_key, updated_at = now() where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Form not found'; end if;
  return v_key;
end $$;

create or replace function crm.g8452_forms(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform crm.g8230_member(p_tenant, false);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', f.id, 'form_key', f.form_key, 'name', f.name, 'fields', f.fields, 'submit_label', f.submit_label,
      'thanks_message', f.thanks_message, 'redirect_url', f.redirect_url, 'owner_id', f.owner_id, 'sequence_id', f.sequence_id,
      'allowed_domains', to_jsonb(f.allowed_domains), 'active', f.active, 'updated_at', f.updated_at,
      'submissions', (select count(*) from crm.web_form_submissions s where s.form_id = f.id),
      'last_30_days', (select count(*) from crm.web_form_submissions s where s.form_id = f.id and s.created_at > now() - interval '30 days'),
      'last_submission', (select max(s.created_at) from crm.web_form_submissions s where s.form_id = f.id)
    ) order by f.name) from crm.web_forms f where f.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function crm.g8452_submissions(p_tenant uuid, p_form uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform crm.g8230_member(p_tenant, false);
  return coalesce((
    select jsonb_agg(x.j order by x.created_at desc) from (
      select s.created_at, jsonb_build_object('id', s.id, 'created_at', s.created_at, 'email', s.email, 'data', s.data,
        'contact_id', s.contact_id, 'contact_name', c.name, 'new_contact', s.new_contact, 'origin_host', s.origin_host,
        'consent_given', s.consent_given, 'enrolled', s.enrolled) j
      from crm.web_form_submissions s left join crm.contacts c on c.id = s.contact_id
      where s.tenant_id = p_tenant and s.form_id = p_form
      order by s.created_at desc limit 200) x), '[]'::jsonb);
end $$;

-- Earlier drafts of these two functions had no server key
drop function if exists public.web_form_public(text);
drop function if exists public.web_form_submit(text, jsonb, jsonb);

-- SERVER KEY: the form definition only (no owner, sequence, counts or company details). allowed_domains is returned so
-- the API route can answer CORS; the route does not pass it on to the browser.
create or replace function public.web_form_public(p_server_key text, p_key text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.check_key(p_server_key);
  return (select jsonb_build_object('name', f.name, 'fields', f.fields, 'submit_label', f.submit_label,
         'thanks_message', f.thanks_message, 'redirect_url', f.redirect_url, 'allowed_domains', to_jsonb(f.allowed_domains))
    from crm.web_forms f
   where f.form_key = p_key and f.active and p_key ~ '^[0-9a-f]{32}$');
end $$;

-- SERVER KEY: accept one submission. p_data = field values by key; p_meta = origin_host, page_url, ip_hash, user_agent,
-- visitor_id (all set by the API route). Every field is checked again here against the stored definition.
create or replace function public.web_form_submit(p_server_key text, p_key text, p_data jsonb, p_meta jsonb default '{}'::jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_form crm.web_forms; f jsonb; v_key text; v_kind text; v_raw jsonb; v_val text; v_clean jsonb := '{}'::jsonb;
  v_email text; v_name text; v_phone text; v_company text; v_message text; v_lines text := '';
  v_consent boolean := false; v_consent_text text; v_contact uuid; v_lead uuid; v_new boolean := false; v_owner uuid;
  v_enrolled boolean := false; v_host text := lower(left(coalesce(p_meta->>'origin_host', ''), 253));
  v_visitor text := nullif(left(coalesce(p_meta->>'visitor_id', ''), 64), '');
begin
  perform analytics.check_key(p_server_key);
  if p_key is null or p_key !~ '^[0-9a-f]{32}$' then raise exception 'This form is not available'; end if;
  select * into v_form from crm.web_forms w where w.form_key = p_key and w.active;
  if not found then raise exception 'This form is not available'; end if;
  if not crm.g8452_host_allowed(v_host, v_form.allowed_domains) then
    raise exception 'This form is not set up for this website' using errcode = '42501';
  end if;
  if p_data is null or jsonb_typeof(p_data) <> 'object' then raise exception 'The form was empty'; end if;
  if v_visitor is not null and v_visitor !~ '^[A-Za-z0-9_-]{8,64}$' then v_visitor := null; end if;

  -- A spam attack stops here instead of filling the database
  if (select count(*) from crm.web_form_submissions s where s.form_id = v_form.id and s.created_at > now() - interval '1 day') >= 1000 then
    raise exception 'This form is busy. Please try again tomorrow.';
  end if;

  for f in select value from jsonb_array_elements(v_form.fields) loop
    v_key := f->>'key'; v_kind := f->>'kind'; v_raw := p_data->v_key;
    if v_kind = 'checkbox' then
      v_val := case when v_raw = 'true'::jsonb or (jsonb_typeof(v_raw) = 'string' and v_raw #>> '{}' in ('true', 'on', 'yes', '1')) then 'true' else null end;
    else
      v_val := nullif(btrim(coalesce(case when jsonb_typeof(v_raw) in ('string', 'number') then v_raw #>> '{}' end, '')), '');
    end if;
    if v_val is null then
      if (f->>'required')::boolean then raise exception '% is required', f->>'label'; end if;
      continue;
    end if;
    if v_kind = 'email' then
      v_val := lower(v_val);
      if length(v_val) > 254 or v_val !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then raise exception 'Enter a valid email'; end if;
    elsif v_kind = 'phone' then
      if length(v_val) > 40 or v_val !~ '^[0-9+()./ -]{4,40}$' then raise exception 'Enter a valid phone number'; end if;
    elsif v_kind = 'textarea' then
      if length(v_val) > 5000 then raise exception '% is too long', f->>'label'; end if;
    elsif v_kind = 'select' then
      if not (f->'options') ? v_val then raise exception 'Choose one of the options for %', f->>'label'; end if;
    elsif v_kind = 'text' then
      if length(v_val) > 500 then raise exception '% is too long', f->>'label'; end if;
    end if;
    v_clean := v_clean || jsonb_build_object(v_key, case when v_kind = 'checkbox' then to_jsonb(true) else to_jsonb(v_val) end);
    if v_kind = 'checkbox' and (f->>'consent')::boolean then v_consent := true; v_consent_text := f->>'label'; end if;
    v_lines := v_lines || (f->>'label') || ': ' || case when v_kind = 'checkbox' then 'Yes' else v_val end || E'\n';
  end loop;

  v_email := nullif(v_clean->>'email', '');
  v_phone := nullif(v_clean->>'phone', '');
  v_company := left(nullif(v_clean->>'company', ''), 200);
  v_message := nullif(v_clean->>'message', '');
  v_name := left(coalesce(nullif(v_clean->>'name', ''), split_part(coalesce(v_email, ''), '@', 1), v_phone, 'Website visitor'), 200);
  if v_name = '' then v_name := 'Website visitor'; end if;
  if v_email is null and v_phone is null then raise exception 'Enter an email or phone number'; end if;

  perform set_config('crm.trusted', 'on', true);

  if v_email is not null then
    select c.id, c.owner_id into v_contact, v_owner from crm.contacts c
     where c.tenant_id = v_form.tenant_id and lower(c.email) = v_email order by c.created_at limit 1;
  end if;

  if v_contact is null then
    v_new := true;
    v_owner := coalesce(v_form.owner_id, crm.next_owner(v_form.tenant_id));
    -- crm.contacts has no company column (dropped in migration 015); the company name stays on the lead
    insert into crm.contacts (tenant_id, name, email, phone, owner_id, source)
    values (v_form.tenant_id, v_name, v_email, v_phone, v_owner, 'Web form: ' || v_form.name)
    returning id into v_contact;
    insert into crm.leads (tenant_id, name, email, phone, company_name, notes, source, from_form, owner_id,
                           status, converted_contact_id)
    -- status 'new' so sales see it in the open-leads queue; the contact link stops Convert making a duplicate
    values (v_form.tenant_id, v_name, v_email, v_phone, v_company, v_message, 'Web form: ' || v_form.name, true, v_owner,
            'new', v_contact)
    returning id into v_lead;
  elsif v_owner is null and v_form.owner_id is not null then
    v_owner := v_form.owner_id;
    update crm.contacts set owner_id = v_owner, updated_at = now() where id = v_contact and owner_id is null;
  end if;

  insert into crm.activities (tenant_id, kind, subject, body, contact_id, lead_id, owner_id)
  values (v_form.tenant_id, 'note', left('Filled in the web form “' || v_form.name || '”', 200),
          left(v_lines || case when v_host <> '' then 'Website: ' || v_host else '' end, 8000), v_contact, v_lead, v_owner);

  -- Only a contact this form just created is enrolled; an existing contact matched by email is not (anyone can type it)
  if v_new and v_form.sequence_id is not null
     and exists (select 1 from crm.sequences s where s.id = v_form.sequence_id and s.tenant_id = v_form.tenant_id and s.active)
     and not exists (select 1 from crm.sequence_enrollments e where e.sequence_id = v_form.sequence_id and e.contact_id = v_contact
                      and e.status in ('active', 'paused'))
     and not crm.sequence_suppressed(v_form.tenant_id, v_contact)
     and (v_email is not null or not exists (select 1 from crm.sequence_steps st where st.sequence_id = v_form.sequence_id and st.kind = 'email'))
  then
    insert into crm.sequence_enrollments (tenant_id, sequence_id, contact_id, next_run_at, enrolled_by)
    values (v_form.tenant_id, v_form.sequence_id, v_contact, now(), null);
    v_enrolled := true;
  end if;

  insert into crm.web_form_submissions (tenant_id, form_id, contact_id, lead_id, new_contact, data, email, origin_host, page_url,
                                        ip_hash, user_agent, visitor_id, consent_given, consent_text, consent_at, enrolled)
  values (v_form.tenant_id, v_form.id, v_contact, v_lead, v_new, v_clean, v_email, nullif(v_host, ''),
          nullif(left(coalesce(p_meta->>'page_url', ''), 500), ''), nullif(left(coalesce(p_meta->>'ip_hash', ''), 64), ''),
          nullif(left(coalesce(p_meta->>'user_agent', ''), 300), ''), v_visitor, v_consent,
          case when v_consent then v_consent_text end, case when v_consent then now() end, v_enrolled);

  -- Visitor tracking (separate build) links the anonymous visitor to this contact, only if it is installed. It never
  -- moves a visitor already linked to a different contact.
  if v_visitor is not null and to_regprocedure('crm.track_identify(uuid,text,uuid)') is not null then
    begin
      execute 'select crm.track_identify($1, $2, $3)' using v_form.tenant_id, v_visitor, v_contact;
    exception when others then null; -- tracking must never lose a lead
    end;
  end if;

  return jsonb_build_object('thanks_message', v_form.thanks_message, 'redirect_url', v_form.redirect_url);
end $$;

revoke all on function crm.g8452_clean_fields(jsonb), crm.g8452_clean_domains(jsonb), crm.g8452_host_allowed(text, text[]),
  crm.g8452_save_form(uuid, uuid, jsonb), crm.g8452_delete_form(uuid, uuid), crm.g8452_new_key(uuid, uuid),
  crm.g8452_forms(uuid), crm.g8452_submissions(uuid, uuid),
  public.web_form_public(text, text), public.web_form_submit(text, text, jsonb, jsonb) from public, anon, authenticated;
grant execute on function crm.g8452_save_form(uuid, uuid, jsonb), crm.g8452_delete_form(uuid, uuid), crm.g8452_new_key(uuid, uuid),
  crm.g8452_forms(uuid), crm.g8452_submissions(uuid, uuid) to authenticated;
-- The API route calls these with the anon key plus the server key; the server key is the real gate
grant execute on function public.web_form_public(text, text), public.web_form_submit(text, text, jsonb, jsonb) to anon;
