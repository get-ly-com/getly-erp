-- 8040 Tax authority links (framework).
--
-- One place to record each tax authority the company deals with (HMRC MTD, ZATCA, FTA, IRS, GST portal, ...), how it is
-- reached (online API, upload portal, paper), whether the link is in test or live mode, and every filing or check sent
-- through it. No credentials are stored here: credential_label is a name for where the key is kept (for example a vault
-- entry), never the key itself. A rule-based readiness check says, with a reason, which links are not ready to file.
-- Also creates the shared role helper used by 8041-8044.
-- Rules only, no AI. Tenant members can read; owners, admins and accountants can change.

-- Shared: the caller's role in the company. p_edit = true needs owner, admin or accountant.
create or replace function accounting.tc8040_role(p_tenant uuid, p_edit boolean default false)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  if (select auth.uid()) is null then
    raise exception 'Please sign in' using errcode = '42501';
  end if;
  select m.role into v_role from public.tenant_members m
   where m.tenant_id = p_tenant and m.user_id = (select auth.uid()) limit 1;
  if v_role is null then
    raise exception 'You are not part of this company' using errcode = '42501';
  end if;
  if p_edit and v_role not in ('owner', 'admin', 'accountant') then
    raise exception 'Only owners, admins and accountants can change tax settings' using errcode = '42501';
  end if;
  return v_role;
end $$;
revoke all on function accounting.tc8040_role(uuid, boolean) from public, anon;
grant execute on function accounting.tc8040_role(uuid, boolean) to authenticated;

create table if not exists accounting.tax_authority_links (
  id               uuid primary key default gen_random_uuid(),
  tenant_id        uuid not null references public.tenants(id) on delete cascade,
  country          text not null check (country ~ '^[A-Z]{2}$'),
  authority        text not null check (length(authority) between 1 and 120),
  purpose          text not null default 'vat' check (purpose in ('vat', 'sales_tax', 'income_tax', 'payroll', 'customs', 'einvoice', 'other')),
  channel          text not null default 'api' check (channel in ('api', 'portal', 'paper')),
  mode             text not null default 'test' check (mode in ('test', 'live')),
  registration_no  text check (registration_no is null or length(registration_no) <= 60),
  endpoint_url     text check (endpoint_url is null or (length(endpoint_url) <= 300 and endpoint_url ~ '^https://')),
  credential_label text check (credential_label is null or length(credential_label) <= 120),
  credential_expires date,
  is_active        boolean not null default true,
  note             text check (note is null or length(note) <= 500),
  created_by       uuid references auth.users(id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index if not exists ix_tax_authority_links_tenant on accounting.tax_authority_links (tenant_id);

create table if not exists accounting.tax_authority_submissions (
  id           uuid primary key default gen_random_uuid(),
  tenant_id    uuid not null references public.tenants(id) on delete cascade,
  link_id      uuid not null references accounting.tax_authority_links(id) on delete cascade,
  kind         text not null check (kind in ('return', 'einvoice', 'check', 'payment', 'other')),
  period       text check (period is null or length(period) <= 40),
  status       text not null default 'sent' check (status in ('draft', 'sent', 'accepted', 'rejected', 'failed')),
  reference    text check (reference is null or length(reference) <= 120),
  message      text check (message is null or length(message) <= 1000),
  sent_by      uuid references auth.users(id) on delete set null,
  sent_at      timestamptz not null default now()
);
create index if not exists ix_tax_authority_submissions_tenant on accounting.tax_authority_submissions (tenant_id, sent_at desc);
create index if not exists ix_tax_authority_submissions_link on accounting.tax_authority_submissions (link_id);

alter table accounting.tax_authority_links enable row level security;
alter table accounting.tax_authority_submissions enable row level security;
revoke all on accounting.tax_authority_links, accounting.tax_authority_submissions from public, anon, authenticated;
grant select on accounting.tax_authority_links, accounting.tax_authority_submissions to authenticated;
drop policy if exists tax_authority_links_read on accounting.tax_authority_links;
create policy tax_authority_links_read on accounting.tax_authority_links for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = tax_authority_links.tenant_id and m.user_id = (select auth.uid())));
drop policy if exists tax_authority_submissions_read on accounting.tax_authority_submissions;
create policy tax_authority_submissions_read on accounting.tax_authority_submissions for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = tax_authority_submissions.tenant_id and m.user_id = (select auth.uid())));

-- Readiness rules for one link, as a list of reasons (empty = ready)
create or replace function accounting.tc8040_reasons(l accounting.tax_authority_links, p_last_status text)
returns jsonb language sql stable set search_path to '' as $$
  select coalesce(jsonb_agg(r), '[]'::jsonb) from (
    select 'Switched off' r where not l.is_active
    union all select 'No tax registration number saved' where l.registration_no is null
    union all select 'Online link has no web address' where l.channel = 'api' and l.endpoint_url is null
    union all select 'Online link has no saved key location' where l.channel = 'api' and l.credential_label is null
    union all select 'Key expired on ' || to_char(l.credential_expires, 'DD Mon YYYY') where l.credential_expires < current_date
    union all select 'Key expires within 30 days' where l.credential_expires between current_date and current_date + 30
    union all select 'Still in test mode' where l.mode = 'test'
    union all select 'Last submission was ' || p_last_status where p_last_status in ('rejected', 'failed')
  ) x
$$;

create or replace function accounting.tax_authority_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.tc8040_role(p_tenant, false);
  return jsonb_build_object(
    'links', coalesce((select jsonb_agg(jsonb_build_object(
        'id', l.id, 'country', l.country, 'authority', l.authority, 'purpose', l.purpose, 'channel', l.channel, 'mode', l.mode,
        'registration_no', l.registration_no, 'endpoint_url', l.endpoint_url, 'credential_label', l.credential_label,
        'credential_expires', l.credential_expires, 'is_active', l.is_active, 'note', l.note,
        'last_sent', s.sent_at, 'last_status', s.status, 'sent_count', s.cnt,
        'reasons', accounting.tc8040_reasons(l, s.status)) order by l.country, l.authority)
      from accounting.tax_authority_links l
      left join lateral (select x.sent_at, x.status, count(*) over () cnt from accounting.tax_authority_submissions x
                          where x.link_id = l.id order by x.sent_at desc limit 1) s on true
     where l.tenant_id = p_tenant), '[]'::jsonb),
    'submissions', coalesce((select jsonb_agg(jsonb_build_object(
        'id', s.id, 'link_id', s.link_id, 'authority', l.authority, 'country', l.country, 'kind', s.kind, 'period', s.period,
        'status', s.status, 'reference', s.reference, 'message', s.message, 'sent_at', s.sent_at) order by s.sent_at desc)
      from (select * from accounting.tax_authority_submissions where tenant_id = p_tenant order by sent_at desc limit 100) s
      join accounting.tax_authority_links l on l.id = s.link_id), '[]'::jsonb));
end $$;

create or replace function accounting.tax_authority_save(p_tenant uuid, p_link jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid := nullif(p_link->>'id', '')::uuid;
begin
  perform accounting.tc8040_role(p_tenant, true);
  if v_id is null then
    insert into accounting.tax_authority_links (tenant_id, country, authority, purpose, channel, mode, registration_no, endpoint_url,
                                                credential_label, credential_expires, is_active, note, created_by)
    values (p_tenant, upper(trim(p_link->>'country')), trim(p_link->>'authority'), coalesce(p_link->>'purpose', 'vat'),
            coalesce(p_link->>'channel', 'api'), coalesce(p_link->>'mode', 'test'), nullif(trim(p_link->>'registration_no'), ''),
            nullif(trim(p_link->>'endpoint_url'), ''), nullif(trim(p_link->>'credential_label'), ''),
            nullif(p_link->>'credential_expires', '')::date, coalesce((p_link->>'is_active')::boolean, true),
            nullif(trim(p_link->>'note'), ''), (select auth.uid()))
    returning id into v_id;
  else
    update accounting.tax_authority_links set
      country = upper(trim(p_link->>'country')), authority = trim(p_link->>'authority'), purpose = coalesce(p_link->>'purpose', purpose),
      channel = coalesce(p_link->>'channel', channel), mode = coalesce(p_link->>'mode', mode),
      registration_no = nullif(trim(p_link->>'registration_no'), ''), endpoint_url = nullif(trim(p_link->>'endpoint_url'), ''),
      credential_label = nullif(trim(p_link->>'credential_label'), ''), credential_expires = nullif(p_link->>'credential_expires', '')::date,
      is_active = coalesce((p_link->>'is_active')::boolean, is_active), note = nullif(trim(p_link->>'note'), ''), updated_at = now()
     where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'That tax authority link was not found' using errcode = 'P0002'; end if;
  end if;
  return v_id;
end $$;

create or replace function accounting.tax_authority_log(p_tenant uuid, p_link uuid, p_kind text, p_period text, p_status text,
                                                       p_reference text default null, p_message text default null)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform accounting.tc8040_role(p_tenant, true);
  if not exists (select 1 from accounting.tax_authority_links where id = p_link and tenant_id = p_tenant) then
    raise exception 'That tax authority link was not found' using errcode = 'P0002';
  end if;
  insert into accounting.tax_authority_submissions (tenant_id, link_id, kind, period, status, reference, message, sent_by)
  values (p_tenant, p_link, p_kind, nullif(trim(p_period), ''), p_status, nullif(trim(p_reference), ''), nullif(trim(p_message), ''), (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

create or replace function accounting.tax_authority_delete(p_tenant uuid, p_link uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform accounting.tc8040_role(p_tenant, true);
  delete from accounting.tax_authority_links where id = p_link and tenant_id = p_tenant;
end $$;

revoke all on function accounting.tc8040_reasons(accounting.tax_authority_links, text) from public, anon;
revoke all on function accounting.tax_authority_overview(uuid) from public, anon;
revoke all on function accounting.tax_authority_save(uuid, jsonb) from public, anon;
revoke all on function accounting.tax_authority_log(uuid, uuid, text, text, text, text, text) from public, anon;
revoke all on function accounting.tax_authority_delete(uuid, uuid) from public, anon;
grant execute on function accounting.tax_authority_overview(uuid) to authenticated;
grant execute on function accounting.tax_authority_save(uuid, jsonb) to authenticated;
grant execute on function accounting.tax_authority_log(uuid, uuid, text, text, text, text, text) to authenticated;
grant execute on function accounting.tax_authority_delete(uuid, uuid) to authenticated;
