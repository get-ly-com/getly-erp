-- 8550 Clickwrap (Ironclad gap, next round): "I agree" terms with proof of who accepted which version.
--
-- A company keeps terms documents (Terms of service, Privacy policy, Reseller terms...). Each has published versions
-- that never change once out, a sha256 of the exact wording, and a public key that is safe to put in a web page.
-- Their website, signup or shop shows a checkbox; ticking it records an acceptance: who (email and/or their own id),
-- which version, the wording's hash, when, from which address, browser and page.
-- A "major" version means everyone has to accept again; a minor one (typo fix) doesn't.
-- Public use goes through /api/docs/clickwrap (per-address limits, CORS) to the public.clickwrap_* functions here.
-- Acceptances can't be edited by anyone. Rules only, no AI. Additive.
-- Undo: drop the clickwrap_* functions in public and revenue; drop table revenue.clickwrap_acceptances,
--   revenue.clickwrap_versions, revenue.clickwrap_terms.

create table if not exists revenue.clickwrap_terms (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 1 and 120),
  public_key text not null unique,
  active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists clickwrap_terms_tenant_idx on revenue.clickwrap_terms (tenant_id);

create table if not exists revenue.clickwrap_versions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  terms_id uuid not null references revenue.clickwrap_terms(id) on delete cascade,
  version int not null check (version >= 1),
  body text not null check (length(body) between 1 and 200000),
  summary text check (summary is null or length(summary) <= 500),
  major boolean not null default true,
  sha256 text not null,
  published_by uuid references auth.users(id) on delete set null,
  published_at timestamptz not null default now(),
  unique (terms_id, version)
);

create table if not exists revenue.clickwrap_acceptances (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  terms_id uuid not null references revenue.clickwrap_terms(id) on delete cascade,
  version_id uuid not null references revenue.clickwrap_versions(id) on delete cascade,
  version int not null,
  sha256 text not null,
  signer_email text check (signer_email is null or length(signer_email) <= 254),
  signer_name text check (signer_name is null or length(signer_name) <= 200),
  external_id text check (external_id is null or length(external_id) <= 200),
  ip text check (ip is null or length(ip) <= 64),
  user_agent text check (user_agent is null or length(user_agent) <= 500),
  page_url text check (page_url is null or length(page_url) <= 1000),
  origin text check (origin is null or length(origin) <= 300),
  accepted_at timestamptz not null default now(),
  check (signer_email is not null or external_id is not null)
);
create index if not exists clickwrap_acc_terms_idx on revenue.clickwrap_acceptances (terms_id, accepted_at desc);
create index if not exists clickwrap_acc_email_idx on revenue.clickwrap_acceptances (terms_id, signer_email);
create index if not exists clickwrap_acc_ext_idx on revenue.clickwrap_acceptances (terms_id, external_id);

alter table revenue.clickwrap_terms enable row level security;
alter table revenue.clickwrap_versions enable row level security;
alter table revenue.clickwrap_acceptances enable row level security;
revoke all on revenue.clickwrap_terms, revenue.clickwrap_versions, revenue.clickwrap_acceptances from public, anon, authenticated;

-- Proof stays proof: published wording and acceptances can't be changed (deleting the whole company still cascades)
create or replace function revenue.clickwrap_frozen()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'Published terms and acceptances can''t be changed';
end;
$$;
drop trigger if exists clickwrap_versions_frozen on revenue.clickwrap_versions;
create trigger clickwrap_versions_frozen before update on revenue.clickwrap_versions for each row execute function revenue.clickwrap_frozen();
drop trigger if exists clickwrap_acceptances_frozen on revenue.clickwrap_acceptances;
create trigger clickwrap_acceptances_frozen before update on revenue.clickwrap_acceptances for each row execute function revenue.clickwrap_frozen();

create or replace function revenue.clickwrap_hash(p_text text)
returns text language sql immutable set search_path = '' as $$
  select encode(extensions.digest(convert_to(coalesce(p_text, ''), 'UTF8'), 'sha256'), 'hex');
$$;

-- The version people must have accepted: the latest major one (minor versions after it don't ask again)
create or replace function revenue.clickwrap_required_version(p_terms uuid)
returns int language sql stable set search_path = '' as $$
  select coalesce(max(version) filter (where major), min(version)) from revenue.clickwrap_versions where terms_id = p_terms;
$$;

-- Owners and admins manage terms
create or replace function revenue.clickwrap_require_admin(p_tenant uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  perform accounting.require_member(p_tenant);
  if coalesce(revenue.my_role(p_tenant), '') not in ('owner', 'admin') then
    raise exception 'Only an owner or admin can change terms';
  end if;
end;
$$;

-- ---------- Team screens ----------

create or replace function revenue.clickwrap_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform revenue.require_reader(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', t.id, 'name', t.name, 'public_key', t.public_key, 'active', t.active, 'created_at', t.created_at,
      'version', v.version, 'version_id', v.id, 'published_at', v.published_at, 'summary', v.summary,
      'required_version', revenue.clickwrap_required_version(t.id),
      'acceptances', (select count(*) from revenue.clickwrap_acceptances a where a.terms_id = t.id),
      'on_required', (select count(distinct coalesce(a.signer_email, a.external_id)) from revenue.clickwrap_acceptances a
        where a.terms_id = t.id and a.version >= revenue.clickwrap_required_version(t.id)),
      'people', (select count(distinct coalesce(a.signer_email, a.external_id)) from revenue.clickwrap_acceptances a where a.terms_id = t.id)
    ) order by t.created_at)
    from revenue.clickwrap_terms t
    left join lateral (select * from revenue.clickwrap_versions x where x.terms_id = t.id order by x.version desc limit 1) v on true
    where t.tenant_id = p_tenant), '[]'::jsonb);
end;
$$;

create or replace function revenue.clickwrap_save_terms(p_tenant uuid, p_id uuid, p_name text, p_active boolean default true)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id; v_name text := btrim(coalesce(p_name, ''));
begin
  perform revenue.clickwrap_require_admin(p_tenant);
  if v_name = '' or length(v_name) > 120 then raise exception 'Give the terms a name (up to 120 characters)'; end if;
  if v_id is null then
    if (select count(*) from revenue.clickwrap_terms where tenant_id = p_tenant) >= 50 then raise exception 'Up to 50 sets of terms'; end if;
    insert into revenue.clickwrap_terms (tenant_id, name, public_key, active, created_by)
    values (p_tenant, v_name, 'cw_' || translate(encode(extensions.gen_random_bytes(18), 'base64'), '+/=', '-_'), coalesce(p_active, true), auth.uid())
    returning id into v_id;
  else
    update revenue.clickwrap_terms set name = v_name, active = coalesce(p_active, active) where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'Terms not found'; end if;
  end if;
  return v_id;
end;
$$;

-- Publish new wording as the next version. Major = everyone accepts again.
create or replace function revenue.clickwrap_publish(p_tenant uuid, p_terms uuid, p_body text, p_summary text, p_major boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_body text := btrim(coalesce(p_body, '')); v_next int; v_last revenue.clickwrap_versions; v_id uuid; v_hash text;
begin
  perform revenue.clickwrap_require_admin(p_tenant);
  if not exists (select 1 from revenue.clickwrap_terms where id = p_terms and tenant_id = p_tenant) then raise exception 'Terms not found'; end if;
  if v_body = '' then raise exception 'Write the terms first'; end if;
  if length(v_body) > 200000 then raise exception 'Keep the terms under 200,000 characters'; end if;
  perform 1 from revenue.clickwrap_terms where id = p_terms for update;
  select * into v_last from revenue.clickwrap_versions where terms_id = p_terms order by version desc limit 1;
  v_hash := revenue.clickwrap_hash(v_body);
  if v_last.id is not null and v_last.sha256 = v_hash then raise exception 'This is the same wording as version %', v_last.version; end if;
  v_next := coalesce(v_last.version, 0) + 1;
  insert into revenue.clickwrap_versions (tenant_id, terms_id, version, body, summary, major, sha256, published_by)
  values (p_tenant, p_terms, v_next, v_body, nullif(left(btrim(coalesce(p_summary, '')), 500), ''),
    case when v_next = 1 then true else coalesce(p_major, true) end, v_hash, auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'version', v_next, 'sha256', v_hash);
end;
$$;

create or replace function revenue.clickwrap_versions_list(p_tenant uuid, p_terms uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform revenue.require_reader(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'version', v.version, 'summary', v.summary, 'major', v.major,
      'sha256', v.sha256, 'published_at', v.published_at, 'body', v.body,
      'acceptances', (select count(*) from revenue.clickwrap_acceptances a where a.version_id = v.id)) order by v.version desc)
    from revenue.clickwrap_versions v where v.terms_id = p_terms and v.tenant_id = p_tenant), '[]'::jsonb);
end;
$$;

-- The acceptance log, newest first, searchable by email, name or their id
create or replace function revenue.clickwrap_acceptances_list(p_tenant uuid, p_terms uuid, p_search text default null, p_limit int default 100, p_offset int default 0)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_q text := nullif(lower(btrim(coalesce(p_search, ''))), '');
begin
  perform revenue.require_reader(p_tenant);
  return jsonb_build_object(
    'total', (select count(*) from revenue.clickwrap_acceptances a where a.terms_id = p_terms and a.tenant_id = p_tenant
      and (v_q is null or strpos(lower(concat_ws(' ', a.signer_email, a.signer_name, a.external_id)), v_q) > 0)),
    'rows', coalesce((select jsonb_agg(x) from (
      select a.id, a.version, a.sha256, a.signer_email, a.signer_name, a.external_id, a.ip, a.user_agent, a.page_url, a.origin, a.accepted_at
      from revenue.clickwrap_acceptances a where a.terms_id = p_terms and a.tenant_id = p_tenant
        and (v_q is null or strpos(lower(concat_ws(' ', a.signer_email, a.signer_name, a.external_id)), v_q) > 0)
      order by a.accepted_at desc limit least(greatest(coalesce(p_limit, 100), 1), 1000) offset greatest(coalesce(p_offset, 0), 0)) x), '[]'::jsonb));
end;
$$;

-- ---------- Public (through /api/docs/clickwrap) ----------

-- The live wording for a key
create or replace function public.clickwrap_get(p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare t revenue.clickwrap_terms; v revenue.clickwrap_versions;
begin
  select * into t from revenue.clickwrap_terms where public_key = p_key and active;
  if t.id is null then raise exception 'These terms aren''t available'; end if;
  select * into v from revenue.clickwrap_versions where terms_id = t.id order by version desc limit 1;
  if v.id is null then raise exception 'These terms aren''t published yet'; end if;
  return jsonb_build_object('company', (select name from public.tenants where id = t.tenant_id), 'name', t.name,
    'version', v.version, 'version_id', v.id, 'sha256', v.sha256, 'published_at', v.published_at, 'summary', v.summary, 'body', v.body);
end;
$$;

-- Has this person accepted the version they need? Says only yes or no.
create or replace function public.clickwrap_status(p_key text, p_email text, p_external_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare t revenue.clickwrap_terms; v_req int; v_email text := nullif(lower(btrim(coalesce(p_email, ''))), ''); v_ext text := nullif(btrim(coalesce(p_external_id, '')), '');
begin
  select * into t from revenue.clickwrap_terms where public_key = p_key and active;
  if t.id is null then raise exception 'These terms aren''t available'; end if;
  if v_email is null and v_ext is null then raise exception 'Give an email or an id'; end if;
  v_req := revenue.clickwrap_required_version(t.id);
  return jsonb_build_object('accepted', exists (select 1 from revenue.clickwrap_acceptances a where a.terms_id = t.id and a.version >= v_req
    and ((v_email is not null and a.signer_email = v_email) or (v_ext is not null and a.external_id = v_ext))),
    'version', (select max(version) from revenue.clickwrap_versions where terms_id = t.id));
end;
$$;

-- Record a tick. Only the live version can be accepted; the same person ticking the same version again returns the first receipt.
create or replace function public.clickwrap_accept(p_key text, p_version_id uuid, p_email text, p_name text, p_external_id text,
  p_ip text, p_user_agent text, p_page_url text, p_origin text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t revenue.clickwrap_terms; v revenue.clickwrap_versions; a revenue.clickwrap_acceptances;
  v_email text := nullif(lower(btrim(coalesce(p_email, ''))), ''); v_ext text := nullif(btrim(coalesce(p_external_id, '')), '');
begin
  select * into t from revenue.clickwrap_terms where public_key = p_key and active;
  if t.id is null then raise exception 'These terms aren''t available'; end if;
  select * into v from revenue.clickwrap_versions where terms_id = t.id order by version desc limit 1;
  if v.id is null then raise exception 'These terms aren''t published yet'; end if;
  if p_version_id is distinct from v.id then raise exception 'The terms have changed. Please read the new version and accept again.'; end if;
  if v_email is null and v_ext is null then raise exception 'Give an email or an id'; end if;
  if v_email is not null and (length(v_email) > 254 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$') then raise exception 'Enter a valid email'; end if;
  if v_ext is not null and length(v_ext) > 200 then raise exception 'The id is too long'; end if;
  select * into a from revenue.clickwrap_acceptances x where x.version_id = v.id
    and ((v_email is not null and x.signer_email = v_email) or (v_email is null and x.signer_email is null and x.external_id = v_ext))
    order by x.accepted_at limit 1;
  if a.id is null then
    insert into revenue.clickwrap_acceptances (tenant_id, terms_id, version_id, version, sha256, signer_email, signer_name, external_id,
      ip, user_agent, page_url, origin)
    values (t.tenant_id, t.id, v.id, v.version, v.sha256, v_email, nullif(left(btrim(coalesce(p_name, '')), 200), ''), v_ext,
      nullif(left(btrim(coalesce(p_ip, '')), 64), ''), nullif(left(coalesce(p_user_agent, ''), 500), ''),
      nullif(left(coalesce(p_page_url, ''), 1000), ''), nullif(left(coalesce(p_origin, ''), 300), ''))
    returning * into a;
  end if;
  return jsonb_build_object('receipt', a.id, 'version', a.version, 'sha256', a.sha256, 'accepted_at', a.accepted_at, 'name', t.name);
end;
$$;

revoke all on function revenue.clickwrap_frozen(), revenue.clickwrap_hash(text), revenue.clickwrap_required_version(uuid),
  revenue.clickwrap_require_admin(uuid) from public, anon, authenticated;
revoke all on function revenue.clickwrap_list(uuid), revenue.clickwrap_save_terms(uuid, uuid, text, boolean),
  revenue.clickwrap_publish(uuid, uuid, text, text, boolean), revenue.clickwrap_versions_list(uuid, uuid),
  revenue.clickwrap_acceptances_list(uuid, uuid, text, int, int) from public, anon;
grant execute on function revenue.clickwrap_list(uuid), revenue.clickwrap_save_terms(uuid, uuid, text, boolean),
  revenue.clickwrap_publish(uuid, uuid, text, text, boolean), revenue.clickwrap_versions_list(uuid, uuid),
  revenue.clickwrap_acceptances_list(uuid, uuid, text, int, int) to authenticated;
revoke all on function public.clickwrap_get(text), public.clickwrap_status(text, text, text),
  public.clickwrap_accept(text, uuid, text, text, text, text, text, text, text) from public;
grant execute on function public.clickwrap_get(text), public.clickwrap_status(text, text, text),
  public.clickwrap_accept(text, uuid, text, text, text, text, text, text, text) to anon, authenticated;

notify pgrst, 'reload schema';
