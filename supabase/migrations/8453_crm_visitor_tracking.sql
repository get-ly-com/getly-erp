-- 8453 Website visitor tracking for known contacts (HubSpot tracking code style).
--
-- A company pastes one script (frontend/public/embed/t.js) on its own website. Each browser gets a random visitor id
-- (first-party cookie + localStorage "ej_vid"). Page views are recorded against that id. Once the visitor is
-- identified (a form submit or a website chat), crm.track_identify links the id to a CRM contact, and every past and
-- future page view of that visitor shows on the contact.
--
--   crm.track_sites      one per company: public site key, allowed domains, on/off, respect Do Not Track (default on),
--                        keep query strings (default off).
--   crm.track_visitors   visitor id -> contact (null while anonymous), first and last seen.
--   crm.page_views       url (no query string unless the site turns it on), title, referrer host only, utm tags, time.
--
-- Privacy: no IP address is stored anywhere here (the API route only uses a hash of it for its rate limit). No full
-- referrer, only its host. Query strings are dropped unless the company turns them on. Data older than 13 months is
-- removed every night (pg_cron job 'crm-track-retention').
--
-- Access: members read their company's rows (RLS) and the views through the functions below; owners and admins change
-- the settings. The public beacon goes through marketing.crm_track_hit, which needs the messaging server key
-- (analytics.check_key, like crm.email_sync_srv_*), so only the API route (lib/serverRpc) can call it and its rate
-- limits can't be skipped. It checks the site key, on/off and the allowed domains itself, and stops recording a site
-- that already has more than 50,000 page views in the last hour. crm.track_identify is service_role only and never
-- moves a visitor already linked to a different contact. Rules only, no AI. Additive only.

-- ============================================================ tables
create table if not exists crm.track_sites (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null unique references public.tenants(id) on delete cascade,
  site_key text not null unique check (site_key ~ '^ejs_[0-9a-f]{24}$'),
  allowed_domains text[] not null default '{}' check (cardinality(allowed_domains) <= 20),
  active boolean not null default true,
  respect_dnt boolean not null default true,
  keep_query boolean not null default false,
  updated_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists crm.track_visitors (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  visitor_id text not null check (visitor_id ~ '^[A-Za-z0-9_-]{16,64}$'),
  contact_id uuid references crm.contacts(id) on delete set null,
  identified_at timestamptz,
  first_seen timestamptz not null default now(),
  last_seen timestamptz not null default now(),
  primary key (tenant_id, visitor_id)
);
create index if not exists track_visitors_contact on crm.track_visitors (tenant_id, contact_id) where contact_id is not null;
create index if not exists track_visitors_last_seen on crm.track_visitors (last_seen);

create table if not exists crm.page_views (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  visitor_id text not null,
  url text not null check (length(url) <= 1000),
  title text check (length(title) <= 300),
  referrer_host text check (length(referrer_host) <= 255),
  utm_source text check (length(utm_source) <= 100),
  utm_medium text check (length(utm_medium) <= 100),
  utm_campaign text check (length(utm_campaign) <= 150),
  viewed_at timestamptz not null default now()
);
create index if not exists page_views_visitor on crm.page_views (tenant_id, visitor_id, viewed_at desc);
create index if not exists page_views_tenant_time on crm.page_views (tenant_id, viewed_at desc);
create index if not exists page_views_time on crm.page_views (viewed_at);

do $$
declare t text;
begin
  foreach t in array array['track_sites', 'track_visitors', 'page_views'] loop
    execute format('alter table crm.%I enable row level security', t);
    execute format('revoke all on crm.%I from public, anon, authenticated', t);
    execute format('grant select on crm.%I to authenticated', t);
    execute format('drop policy if exists %I on crm.%I', t || '_read', t);
    execute format('create policy %I on crm.%I for select to authenticated using (exists (select 1 from public.tenant_members m '
      || 'where m.tenant_id = %I.tenant_id and m.user_id = (select auth.uid())))', t || '_read', t, t);
  end loop;
end $$;

-- ============================================================ access helper
create or replace function crm.track_member(p_tenant uuid, p_admin boolean default false)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid())
                  and (not p_admin or m.role in ('owner', 'admin'))) then
    raise exception '%', case when p_admin then 'Only owners and admins can change website tracking' else 'Not allowed' end
      using errcode = '42501';
  end if;
end $$;

-- A domain as typed ("https://www.Shop.com/x") -> "shop.com"; null when it is not a plain host name
create or replace function crm.track_clean_domain(p_raw text)
returns text language sql immutable set search_path to '' as $$
  select case when d ~ '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$' and length(d) <= 253 then d end
  from (select regexp_replace(regexp_replace(lower(btrim(coalesce(p_raw, ''))), '^[a-z]+://', ''), '([/?#:].*)$|^www\.', '', 'g') d) x
$$;

-- ============================================================ manager screen
create or replace function crm.track_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s crm.track_sites;
begin
  perform crm.track_member(p_tenant);
  select * into s from crm.track_sites where tenant_id = p_tenant;
  return jsonb_build_object(
    'site', case when s.id is null then null else jsonb_build_object(
      'site_key', s.site_key, 'allowed_domains', to_jsonb(s.allowed_domains), 'active', s.active,
      'respect_dnt', s.respect_dnt, 'keep_query', s.keep_query, 'updated_at', s.updated_at) end,
    'can_edit', exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant
                          and m.user_id = (select auth.uid()) and m.role in ('owner', 'admin')),
    'views_30d', (select count(*) from crm.page_views where tenant_id = p_tenant and viewed_at > now() - interval '30 days'),
    'identified', (select count(*) from crm.track_visitors where tenant_id = p_tenant and contact_id is not null
                     and last_seen > now() - interval '30 days'),
    'anonymous', (select count(*) from crm.track_visitors where tenant_id = p_tenant and contact_id is null
                    and last_seen > now() - interval '30 days'),
    'top_pages', coalesce((select jsonb_agg(jsonb_build_object('url', url, 'title', title, 'views', n, 'visitors', v) order by n desc)
       from (select url, max(title) title, count(*) n, count(distinct visitor_id) v from crm.page_views
              where tenant_id = p_tenant and viewed_at > now() - interval '30 days'
              group by url order by count(*) desc limit 15) t), '[]'::jsonb));
end $$;

create or replace function crm.track_site_save(p_tenant uuid, p_domains text[], p_active boolean,
  p_respect_dnt boolean, p_keep_query boolean)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_domains text[];
begin
  perform crm.track_member(p_tenant, true);
  select coalesce(array_agg(distinct d order by d), '{}') into v_domains
    from (select crm.track_clean_domain(x) d from unnest(coalesce(p_domains, '{}')) x) y where d is not null;
  if cardinality(v_domains) > 20 then raise exception 'List at most 20 website domains'; end if;
  if coalesce(p_active, true) and cardinality(v_domains) = 0 then
    raise exception 'Add at least one website domain (like yourshop.com) before switching tracking on';
  end if;
  insert into crm.track_sites (tenant_id, site_key, allowed_domains, active, respect_dnt, keep_query, updated_by)
  values (p_tenant, 'ejs_' || encode(extensions.gen_random_bytes(12), 'hex'), v_domains, coalesce(p_active, true),
          coalesce(p_respect_dnt, true), coalesce(p_keep_query, false), (select auth.uid()))
  on conflict (tenant_id) do update set allowed_domains = excluded.allowed_domains, active = excluded.active,
    respect_dnt = excluded.respect_dnt, keep_query = excluded.keep_query, updated_by = excluded.updated_by, updated_at = now();
  return crm.track_overview(p_tenant);
end $$;

-- A new site key: the old snippet stops recording at once
create or replace function crm.track_new_key(p_tenant uuid)
returns text language plpgsql volatile security definer set search_path to '' as $$
declare v_key text := 'ejs_' || encode(extensions.gen_random_bytes(12), 'hex');
begin
  perform crm.track_member(p_tenant, true);
  update crm.track_sites set site_key = v_key, updated_by = (select auth.uid()), updated_at = now() where tenant_id = p_tenant;
  if not found then raise exception 'Save the tracking settings first'; end if;
  return v_key;
end $$;

-- A contact's recent page views (newest first)
create or replace function crm.track_contact_views(p_tenant uuid, p_contact uuid, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform crm.track_member(p_tenant);
  return jsonb_build_object(
    'total', (select count(*) from crm.page_views pv join crm.track_visitors tv
                on tv.tenant_id = pv.tenant_id and tv.visitor_id = pv.visitor_id
               where pv.tenant_id = p_tenant and tv.contact_id = p_contact),
    'first_seen', (select min(first_seen) from crm.track_visitors where tenant_id = p_tenant and contact_id = p_contact),
    'views', coalesce((select jsonb_agg(to_jsonb(r) order by r.viewed_at desc) from (
        select pv.url, pv.title, pv.referrer_host, pv.utm_source, pv.utm_medium, pv.utm_campaign, pv.viewed_at
          from crm.page_views pv join crm.track_visitors tv on tv.tenant_id = pv.tenant_id and tv.visitor_id = pv.visitor_id
         where pv.tenant_id = p_tenant and tv.contact_id = p_contact
         order by pv.viewed_at desc limit least(greatest(coalesce(p_limit, 50), 1), 200)) r), '[]'::jsonb));
end $$;

-- ============================================================ link a visitor to a contact (service_role only)
-- Used by the forms builder and the website chat once they know who the visitor is. Past views move with the id.
-- A visitor already linked to a different contact stays with that contact (a form typed with someone else's email
-- must not take over their history). Returns how many page views this visitor already has.
create or replace function crm.track_identify(p_tenant uuid, p_visitor_id text, p_contact_id uuid)
returns int language plpgsql volatile security definer set search_path to '' as $$
begin
  if p_tenant is null or p_contact_id is null or coalesce(p_visitor_id, '') !~ '^[A-Za-z0-9_-]{16,64}$' then
    raise exception 'A company, a visitor id and a contact are needed';
  end if;
  if not exists (select 1 from crm.contacts c where c.id = p_contact_id and c.tenant_id = p_tenant) then
    raise exception 'That contact is not in this company';
  end if;
  insert into crm.track_visitors (tenant_id, visitor_id, contact_id, identified_at)
  values (p_tenant, p_visitor_id, p_contact_id, now())
  on conflict (tenant_id, visitor_id) do update set contact_id = excluded.contact_id, identified_at = now()
    where crm.track_visitors.contact_id is null or crm.track_visitors.contact_id = excluded.contact_id;
  return (select count(*)::int from crm.page_views where tenant_id = p_tenant and visitor_id = p_visitor_id);
end $$;

-- ============================================================ public beacon (server key, via the API route)
-- Silently ignores anything it should not record (returns false); raises only on a bad server key or malformed input.
-- An earlier draft had no server key
drop function if exists marketing.crm_track_hit(text, text, text, text, text, text, text, text, text, boolean);
create or replace function marketing.crm_track_hit(p_key text, p_site_key text, p_host text, p_visitor text, p_url text,
  p_title text default null, p_referrer_host text default null, p_utm_source text default null,
  p_utm_medium text default null, p_utm_campaign text default null, p_dnt boolean default false)
returns boolean language plpgsql volatile security definer set search_path to '' as $$
declare s crm.track_sites; v_host text := crm.track_clean_domain(p_host); v_url text;
begin
  perform analytics.check_key(p_key);
  if coalesce(p_site_key, '') !~ '^ejs_[0-9a-f]{24}$' or coalesce(p_visitor, '') !~ '^[A-Za-z0-9_-]{16,64}$'
     or coalesce(p_url, '') !~* '^https?://' then
    raise exception 'Bad beacon';
  end if;
  select * into s from crm.track_sites where site_key = p_site_key;
  if s.id is null or not s.active or v_host is null then return false; end if;
  if s.respect_dnt and coalesce(p_dnt, false) then return false; end if;
  if not exists (select 1 from unnest(s.allowed_domains) d where v_host = d or v_host like '%.' || d) then return false; end if;
  -- Defense in depth behind the route's rate limits: a flood stops filling the table
  if (select count(*) from (select 1 from crm.page_views pv where pv.tenant_id = s.tenant_id
        and pv.viewed_at > now() - interval '1 hour' limit 50001) x) > 50000 then
    return false;
  end if;
  v_url := regexp_replace(p_url, '#.*$', '');
  if not s.keep_query then v_url := regexp_replace(v_url, '\?.*$', ''); end if;
  insert into crm.track_visitors as tv (tenant_id, visitor_id) values (s.tenant_id, p_visitor)
  on conflict (tenant_id, visitor_id) do update set last_seen = now();
  insert into crm.page_views (tenant_id, visitor_id, url, title, referrer_host, utm_source, utm_medium, utm_campaign)
  values (s.tenant_id, p_visitor, left(v_url, 1000), nullif(left(btrim(p_title), 300), ''),
          nullif(left(lower(btrim(p_referrer_host)), 255), ''), nullif(left(btrim(p_utm_source), 100), ''),
          nullif(left(btrim(p_utm_medium), 100), ''), nullif(left(btrim(p_utm_campaign), 150), ''));
  return true;
end $$;

-- ============================================================ retention: 13 months
create or replace function crm.track_cleanup()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare n int;
begin
  delete from crm.page_views where viewed_at < now() - interval '13 months';
  get diagnostics n = row_count;
  delete from crm.track_visitors where last_seen < now() - interval '13 months';
  return n;
end $$;

select cron.schedule('crm-track-retention', '17 3 * * *', 'select crm.track_cleanup()')
 where not exists (select 1 from cron.job where jobname = 'crm-track-retention');

-- ============================================================ grants
revoke all on function crm.track_member(uuid, boolean), crm.track_clean_domain(text), crm.track_overview(uuid),
  crm.track_site_save(uuid, text[], boolean, boolean, boolean), crm.track_new_key(uuid),
  crm.track_contact_views(uuid, uuid, int), crm.track_identify(uuid, text, uuid), crm.track_cleanup(),
  marketing.crm_track_hit(text, text, text, text, text, text, text, text, text, text, boolean) from public, anon, authenticated;

grant execute on function crm.track_overview(uuid), crm.track_site_save(uuid, text[], boolean, boolean, boolean),
  crm.track_new_key(uuid), crm.track_contact_views(uuid, uuid, int) to authenticated;
grant execute on function crm.track_identify(uuid, text, uuid) to service_role;
-- lib/serverRpc calls it with the anon key plus the server key; the server key is the real gate
grant execute on function marketing.crm_track_hit(text, text, text, text, text, text, text, text, text, text, boolean) to anon;
