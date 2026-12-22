-- 8800: Visitor blocking. Stops visitors by address, address range, country, browser, operating system, internet
-- provider or the website they came from.
--
-- Two scopes share the same tables: tenant_id null = the platform (ErpJoy staff, whole app), otherwise one company
-- (its shop, web forms, booking, chat and landing pages, plus its own website through frontend/public/embed/shield.js).
--
-- Enforced by frontend/proxy.ts, which loads the rules with the 'guard' server key, keeps them for a minute and lets
-- people in when the rules can't be loaded. It covers web pages. Calls made straight to the database API are not
-- stopped here; those are protected by sign-in and row level security.
--
-- Staff sign-in rules (Access page) and sign-in lockouts (8765, 8766) are separate and unchanged.
-- Blocked visits keep the visitor's address for 90 days, then they are deleted (cron job shield-hits-purge).
--
-- NOT APPLIED. Live database apply needs the founder's yes. Additive only. Undo:
--   select cron.unschedule('shield-hits-purge');
--   drop function if exists grc.shield_access(uuid), grc.shield_overview(uuid, int, text), grc.shield_save_settings(uuid, jsonb),
--     grc.shield_add_rules(uuid, text, text[], text, text, int), grc.shield_rule_active(uuid, uuid, boolean),
--     grc.shield_rule_delete(uuid, uuid), grc.shield_new_key(uuid), grc.shield_ip_history(uuid, text),
--     public.guard_shield_load(text, text, text), public.guard_shield_log(text, uuid, jsonb),
--     public.guard_shield_network(text, bigint, text, text[]), security.shield_scope(uuid), security.shield_clean(text, text),
--     security.shield_clean_url(text), security.shield_purge(),
--     security.shield_covers(text, inet), security.shield_platform_guard(), public.guard_shield_ranges(text, bigint);
--   drop table if exists security.shield_hits, security.shield_rules, security.shield_settings, security.shield_networks;

-- ============================================================ tables
create table if not exists security.shield_settings (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid references public.tenants(id) on delete cascade,
  enabled boolean not null default false,
  country_mode text not null default 'block' check (country_mode in ('block', 'allow')),
  redirect_url text check (length(redirect_url) <= 500),
  pages jsonb not null default '{}'::jsonb check (length(pages::text) <= 20000),
  site_key text not null unique default 'ejw_' || encode(extensions.gen_random_bytes(12), 'hex') check (site_key ~ '^ejw_[0-9a-f]{24}$'),
  domains text[] not null default '{}' check (cardinality(domains) <= 20),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  unique nulls not distinct (tenant_id)
);

create table if not exists security.shield_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('ip', 'range', 'country', 'browser', 'os', 'isp', 'referrer', 'allow')),
  value text not null check (length(value) between 1 and 253),
  redirect_url text check (length(redirect_url) <= 500),
  note text check (length(note) <= 200),
  active boolean not null default true,
  expires_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now(),
  unique nulls not distinct (tenant_id, kind, value)
);

-- The address ranges an internet provider announces, downloaded once and refreshed weekly. Shared by every company.
create table if not exists security.shield_networks (
  asn bigint primary key check (asn between 1 and 4294967295),
  holder text not null check (length(holder) <= 200),
  ranges text[] not null check (cardinality(ranges) between 1 and 30000),
  refreshed_at timestamptz not null default now()
);

-- One row per hour, address and rule, so a flood raises a number instead of filling the table
create table if not exists security.shield_hits (
  id bigint generated always as identity primary key,
  tenant_id uuid references public.tenants(id) on delete cascade,
  hour timestamptz not null,
  ip inet not null,
  kind text not null,
  value text not null,
  country text, browser text, os text, referrer text, path text,
  hits int not null default 1,
  last_at timestamptz not null default now(),
  unique nulls not distinct (tenant_id, hour, ip, kind, value)
);
create index if not exists shield_hits_hour on security.shield_hits (hour);

alter table security.shield_settings enable row level security;
alter table security.shield_rules enable row level security;
alter table security.shield_networks enable row level security;
alter table security.shield_hits enable row level security;
revoke all on security.shield_settings, security.shield_rules, security.shield_networks, security.shield_hits from public, anon, authenticated;

-- ============================================================ helpers
-- Null = platform staff with two-step sign-in; a company = its owners and admins
create or replace function security.shield_scope(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if p_tenant is null then perform sysadmin.require_admin(); return; end if;
  perform security.require_role(p_tenant, array['owner', 'admin']);
  if not access.signin_ok(p_tenant) then
    raise exception 'Your company''s sign-in rules don''t allow this right now' using errcode = '42501';
  end if;
end $$;

create or replace function security.shield_clean_url(p_url text)
returns text language plpgsql immutable set search_path to '' as $$
declare v text := nullif(btrim(coalesce(p_url, '')), '');
begin
  if v is null then return null; end if;
  if length(v) > 500 or v !~* '^https://[a-z0-9.-]+\.[a-z]{2,}(:[0-9]{1,5})?([/?#][^\s"<>\\]*)?$' then
    raise exception 'The redirect must be a full address that starts with https://';
  end if;
  if coalesce(substring(v from '^https://[^/?#:]+:([0-9]+)')::int, 443) not between 1 and 65535 then
    raise exception 'The port number in that redirect is not valid';
  end if;
  return v;
end $$;

-- One tidy spelling per rule, or a plain message about what is wrong with it
create or replace function security.shield_clean(p_kind text, p_value text)
returns text language plpgsql immutable set search_path to '' as $$
declare v text := btrim(coalesce(p_value, '')); a inet; b inet; n inet;
begin
  if v = '' or length(v) > 253 then raise exception 'Type something to add'; end if;
  if p_kind = 'country' then
    if upper(v) !~ '^[A-Z]{2}$' then raise exception '% is not a two-letter country code', v; end if;
    return upper(v);
  elsif p_kind = 'browser' then
    if v <> all (array['Chrome', 'Edge', 'Firefox', 'Safari', 'Opera', 'Samsung Internet', 'Internet Explorer', 'Yandex',
                       'UC Browser', 'Vivaldi', 'DuckDuckGo', 'Script or bot', 'Unknown']) then raise exception '% is not a browser on the list', v; end if;
    return v;
  elsif p_kind = 'os' then
    if v <> all (array['Windows', 'macOS', 'Linux', 'Android', 'iOS', 'ChromeOS', 'Unknown']) then
      raise exception '% is not an operating system on the list', v; end if;
    return v;
  elsif p_kind = 'isp' then
    if upper(v) !~ '^(AS)?[0-9]{1,10}$' then raise exception '% is not a network number like AS15169', v; end if;
    return 'AS' || ltrim(regexp_replace(upper(v), '^AS', ''), '0');
  elsif p_kind = 'referrer' then
    v := crm.track_clean_domain(v);
    if v is null then raise exception '% is not a website address like example.com', p_value; end if;
    return v;
  elsif p_kind in ('ip', 'range', 'allow') then
    begin
      if v ~ '^[^-]+-[^-]+$' then
        a := btrim(split_part(v, '-', 1))::inet; b := btrim(split_part(v, '-', 2))::inet;
      else
        n := v::inet;
      end if;
    exception when others then raise exception '% is not a valid address or range', p_value; end;
    if a is not null then
      if p_kind = 'ip' then raise exception 'Add % as a range, not a single address', p_value; end if;
      if family(a) <> 4 or family(b) <> 4 or masklen(a) <> 32 or masklen(b) <> 32 then
        raise exception 'Write newer (IPv6) ranges with a slash, like 2001:db8::/32'; end if;
      if a > b then raise exception 'The first address in % must be the lower one', p_value; end if;
      if b - a >= 16777216 then raise exception '% covers too many addresses', p_value; end if;
      return host(a) || '-' || host(b);
    end if;
    -- ::ffff:1.2.3.4 is an ordinary IPv4 address in IPv6 spelling
    if family(n) = 6 and n <<= '::ffff:0:0/96'::inet then n := (replace(host(n), '::ffff:', '') || '/' || (masklen(n) - 96))::inet; end if;
    if masklen(n) = (case family(n) when 4 then 32 else 128 end) then
      if p_kind = 'range' then raise exception '% is one address, not a range', p_value; end if;
      return host(n);
    end if;
    if p_kind = 'ip' then raise exception 'Add % as a range, not a single address', p_value; end if;
    if masklen(n) < (case family(n) when 4 then 8 else 16 end) then raise exception '% covers too many addresses', p_value; end if;
    return network(n)::text;
  end if;
  raise exception 'Unknown kind of rule';
end $$;

create or replace function security.shield_covers(p_value text, p_ip inet)
returns boolean language sql immutable set search_path to '' as $$
  select case when p_value ~ '-' then family(p_ip) = 4 and p_ip between split_part(p_value, '-', 1)::inet and split_part(p_value, '-', 2)::inet
              else p_value::inet >>= p_ip end
$$;

-- After every platform change: the person making it must still be able to get in, or nobody could undo it.
-- Only an allow rule without an end date counts as protection. Country, browser and system are checked by the screen.
create or replace function security.shield_platform_guard()
returns void language plpgsql stable security definer set search_path to '' as $$
declare v_ip inet := access.request_ip();
begin
  if v_ip is null or not exists (select 1 from security.shield_settings s where s.tenant_id is null and s.enabled) then return; end if;
  if exists (select 1 from security.shield_rules r where r.tenant_id is null and r.active and r.expires_at is null
              and case when r.kind = 'allow' then security.shield_covers(r.value, v_ip) end) then return; end if;
  if exists (select 1 from security.shield_rules r where r.tenant_id is null and r.active and (r.expires_at is null or r.expires_at > now())
              and case when r.kind in ('ip', 'range') then security.shield_covers(r.value, v_ip)
                       when r.kind = 'isp' then exists (select 1 from security.shield_networks n, unnest(n.ranges) x where 'AS' || n.asn = r.value and x::inet >>= v_ip) end) then
    raise exception 'This would lock you out. Add your own address (%) to the allow list first, with no end date.', host(v_ip);
  end if;
end $$;

-- ============================================================ screens (platform: p_tenant null)
create or replace function grc.shield_access(p_tenant uuid)
returns boolean language plpgsql stable security definer set search_path to '' as $$
begin
  perform security.shield_scope(p_tenant);
  return true;
end $$;

create or replace function grc.shield_overview(p_tenant uuid, p_days int default 30, p_ip text default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s security.shield_settings; v_days int := least(greatest(coalesce(p_days, 30), 1), 90);
  v_from timestamptz := date_trunc('day', now(), 'UTC') - make_interval(days => v_days - 1);
  v_ip inet := case when pg_input_is_valid(p_ip, 'inet') then p_ip::inet end;
begin
  perform security.shield_scope(p_tenant);
  select * into s from security.shield_settings x where x.tenant_id is not distinct from p_tenant;
  return jsonb_build_object(
    'settings', jsonb_build_object('enabled', coalesce(s.enabled, false), 'country_mode', coalesce(s.country_mode, 'block'),
      'redirect_url', s.redirect_url, 'pages', coalesce(s.pages, '{}'::jsonb), 'site_key', s.site_key,
      'domains', to_jsonb(coalesce(s.domains, '{}'))),
    'rules', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind, 'value', r.value, 'name', n.holder,
        'covers_you', r.kind = 'isp' and exists (select 1 from unnest(n.ranges) x where x::inet >>= v_ip),
        'redirect_url', r.redirect_url, 'note', r.note, 'active', r.active, 'expires_at', r.expires_at,
        'expired', coalesce(r.expires_at <= now(), false), 'created_at', r.created_at,
        'by', (select u.email from auth.users u where u.id = r.created_by)) order by r.created_at desc, r.value)
      from security.shield_rules r
      left join security.shield_networks n on r.kind = 'isp' and 'AS' || n.asn = r.value
      where r.tenant_id is not distinct from p_tenant), '[]'::jsonb),
    'stats', (with h as materialized (select * from security.shield_hits x where x.tenant_id is not distinct from p_tenant and x.hour >= v_from)
      select jsonb_build_object(
        'today', (select coalesce(sum(hits), 0) from h where hour >= date_trunc('day', now(), 'UTC')),
        'total', (select coalesce(sum(hits), 0) from h),
        'addresses', (select count(distinct ip) from h),
        'by_day', (select jsonb_agg(jsonb_build_object('day', d::date, 'hits', coalesce((select sum(hits) from h
             where hour >= d and hour < d + interval '1 day'), 0)) order by d) from generate_series(v_from, now(), interval '1 day') d),
        'by_kind', (select coalesce(jsonb_agg(jsonb_build_object('name', kind, 'hits', c) order by c desc), '[]') from (select kind, sum(hits) c from h group by 1) q),
        'by_country', (select coalesce(jsonb_agg(jsonb_build_object('name', country, 'hits', c) order by c desc), '[]') from
             (select coalesce(country, '??') country, sum(hits) c from h group by 1 order by 2 desc limit 8) q),
        'top_ips', (select coalesce(jsonb_agg(jsonb_build_object('name', ip, 'hits', c) order by c desc), '[]') from
             (select host(ip) ip, sum(hits) c from h group by 1 order by 2 desc limit 8) q),
        'recent', (select coalesce(jsonb_agg(to_jsonb(q) order by q.last_at desc), '[]') from
             (select id, host(ip) ip, kind, value, country, browser, os, referrer, path, hits, last_at from h order by last_at desc limit 50) q))));
end $$;

create or replace function grc.shield_save_settings(p_tenant uuid, p jsonb)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare v_domains text[]; v_pages jsonb := '{}'; k text; v_bad text; v_url text;
begin
  perform security.shield_scope(p_tenant);
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'Nothing to save'; end if;
  v_url := security.shield_clean_url(p ->> 'redirect_url');
  if p ? 'domains' then
    if jsonb_typeof(p -> 'domains') <> 'array' then raise exception 'List your website domains'; end if;
    select min(x) into v_bad from jsonb_array_elements_text(p -> 'domains') x where btrim(x) <> '' and crm.track_clean_domain(x) is null;
    if v_bad is not null then raise exception '% is not a website address like example.com', v_bad; end if;
    select coalesce(array_agg(distinct crm.track_clean_domain(x)), '{}') into v_domains
      from jsonb_array_elements_text(p -> 'domains') x where btrim(x) <> '';
    if cardinality(v_domains) > 20 then raise exception 'List at most 20 website domains'; end if;
  end if;
  if p ? 'pages' then
    if jsonb_typeof(p -> 'pages') <> 'object' then raise exception 'Those block pages could not be read'; end if;
    foreach k in array array['default', 'ip', 'range', 'country', 'browser', 'os', 'isp', 'referrer'] loop
      if btrim(coalesce(p -> 'pages' -> k ->> 'title', '')) <> '' or btrim(coalesce(p -> 'pages' -> k ->> 'message', '')) <> '' then
        v_pages := v_pages || jsonb_build_object(k, jsonb_build_object(
          'title', left(btrim(coalesce(p -> 'pages' -> k ->> 'title', '')), 120), 'message', left(btrim(coalesce(p -> 'pages' -> k ->> 'message', '')), 1000)));
      end if;
    end loop;
  end if;
  insert into security.shield_settings (tenant_id) values (p_tenant) on conflict (tenant_id) do nothing;
  update security.shield_settings s set
    enabled = coalesce((p ->> 'enabled')::boolean, s.enabled),
    country_mode = coalesce(p ->> 'country_mode', s.country_mode),
    redirect_url = case when p ? 'redirect_url' then v_url else s.redirect_url end,
    pages = case when p ? 'pages' then v_pages else s.pages end,
    domains = coalesce(v_domains, s.domains),
    updated_by = (select auth.uid()), updated_at = now()
  where s.tenant_id is not distinct from p_tenant;
  if p_tenant is null then
    if v_url ~* '^https://(app|api)\.(erpjoy|get-ly)\.com' then raise exception 'Send blocked visitors to a page outside the app, because the whole app is closed to them'; end if;
    perform security.shield_platform_guard();
    perform sysadmin.log('shield.settings', null, null, p - 'pages');
  end if;
end $$;

-- Adds one or many values of one kind. A value already on the list is switched back on with the new details.
create or replace function grc.shield_add_rules(p_tenant uuid, p_kind text, p_values text[], p_redirect text default null,
  p_note text default null, p_days int default null)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare v text; c text; n int := 0; v_url text := security.shield_clean_url(p_redirect);
begin
  perform security.shield_scope(p_tenant);
  if coalesce(cardinality(p_values), 0) = 0 then raise exception 'Type something to add'; end if;
  if cardinality(p_values) > 500 then raise exception 'Add at most 500 at a time'; end if;
  if p_days is not null and p_days not between 1 and 3650 then raise exception 'Choose between 1 and 3650 days'; end if;
  insert into security.shield_settings (tenant_id) values (p_tenant) on conflict (tenant_id) do nothing;
  -- One company at a time through here, so the limit below holds
  perform 1 from security.shield_settings s where s.tenant_id is not distinct from p_tenant for update;
  foreach v in array p_values loop
    c := security.shield_clean(p_kind, v);
    if p_kind = 'isp' and not exists (select 1 from security.shield_networks x where 'AS' || x.asn = c) then
      raise exception 'Find the provider first, so its address ranges can be downloaded';
    end if;
    insert into security.shield_rules as r (tenant_id, kind, value, redirect_url, note, expires_at, created_by)
    values (p_tenant, p_kind, c, case when p_kind <> 'allow' then v_url end, nullif(left(btrim(coalesce(p_note, '')), 200), ''),
            now() + make_interval(days => p_days), (select auth.uid()))
    on conflict (tenant_id, kind, value) do update set redirect_url = excluded.redirect_url, note = excluded.note,
      expires_at = excluded.expires_at, active = true, created_by = excluded.created_by;
    n := n + 1;
  end loop;
  if (select count(*) from security.shield_rules r where r.tenant_id is not distinct from p_tenant) > 5000 then
    raise exception 'You can keep up to 5,000 rules. Use a range to cover many addresses at once.';
  end if;
  if (select count(*) from security.shield_rules r where r.tenant_id is not distinct from p_tenant and r.kind = 'isp') > 20 then
    raise exception 'You can block up to 20 internet providers';
  end if;
  if p_tenant is null then
    if v_url ~* '^https://(app|api)\.(erpjoy|get-ly)\.com' then raise exception 'Send blocked visitors to a page outside the app, because the whole app is closed to them'; end if;
    perform security.shield_platform_guard();
    perform sysadmin.log('shield.add', null, null, jsonb_build_object('kind', p_kind, 'values', to_jsonb(p_values[1:20]), 'count', n));
  end if;
  return n;
end $$;

create or replace function grc.shield_rule_active(p_tenant uuid, p_id uuid, p_active boolean)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform security.shield_scope(p_tenant);
  -- Switching an expired rule back on clears its end date, otherwise it would stay off
  update security.shield_rules r set active = coalesce(p_active, false),
    expires_at = case when p_active and r.expires_at <= now() then null else r.expires_at end
   where r.id = p_id and r.tenant_id is not distinct from p_tenant;
  if not found then raise exception 'Not found'; end if;
  if p_tenant is null then
    perform security.shield_platform_guard();
    perform sysadmin.log('shield.switch', null, null, jsonb_build_object('rule', p_id, 'active', p_active));
  end if;
end $$;

create or replace function grc.shield_rule_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare r security.shield_rules;
begin
  perform security.shield_scope(p_tenant);
  delete from security.shield_rules x where x.id = p_id and x.tenant_id is not distinct from p_tenant returning * into r;
  if r.id is null then raise exception 'Not found'; end if;
  if p_tenant is null then
    perform security.shield_platform_guard();
    perform sysadmin.log('shield.remove', null, null, jsonb_build_object('kind', r.kind, 'value', r.value));
  end if;
end $$;

create or replace function grc.shield_new_key(p_tenant uuid)
returns text language plpgsql volatile security definer set search_path to '' as $$
declare v text := 'ejw_' || encode(extensions.gen_random_bytes(12), 'hex');
begin
  perform security.shield_scope(p_tenant);
  if p_tenant is null then raise exception 'Not found'; end if;
  insert into security.shield_settings (tenant_id, site_key) values (p_tenant, v)
  on conflict (tenant_id) do update set site_key = excluded.site_key, updated_at = now();
  return v;
end $$;

-- For the address look-up: how often this address was stopped here in the last 90 days
create or replace function grc.shield_ip_history(p_tenant uuid, p_ip text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_ip inet;
begin
  perform security.shield_scope(p_tenant);
  begin v_ip := btrim(p_ip)::inet; exception when others then raise exception 'That is not a valid address'; end;
  return (select jsonb_build_object('hits', coalesce(sum(h.hits), 0), 'last_at', max(h.last_at))
            from security.shield_hits h where h.tenant_id is not distinct from p_tenant and h.ip = v_ip);
end $$;

-- ============================================================ server only ('guard' key), used by proxy.ts
create or replace function public.guard_shield_load(p_key text, p_kind text, p_ref text default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_tenant uuid; s security.shield_settings;
begin
  if sysadmin.server_key_check(p_key) is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_kind <> 'platform' then
    if coalesce(p_ref, '') = '' then return null; end if;
    if p_kind = 'shop' then select x.tenant_id into v_tenant from commerce.settings x where x.slug = p_ref;
    elsif p_kind = 'form' then select x.tenant_id into v_tenant from crm.web_forms x where x.form_key = p_ref;
    elsif p_kind = 'booking' then select x.tenant_id into v_tenant from scheduler.settings x where x.booking_key = p_ref;
    elsif p_kind = 'field_booking' then select x.tenant_id into v_tenant from field.booking_settings x where x.key = p_ref;
    elsif p_kind = 'chat' then select x.tenant_id into v_tenant from chat.settings x where x.public_key::text = p_ref;
    elsif p_kind = 'landing' then select x.tenant_id into v_tenant from marketing.landing_pages x where x.slug = p_ref;
    elsif p_kind = 'site' then select x.tenant_id into v_tenant from security.shield_settings x where x.site_key = p_ref;
    end if;
    if v_tenant is null then return null; end if;
  end if;
  select * into s from security.shield_settings x where x.tenant_id is not distinct from v_tenant;
  if s.id is null or not s.enabled then return null; end if;
  return jsonb_build_object('tenant', v_tenant, 'enabled', true, 'country_mode', s.country_mode, 'redirect_url', s.redirect_url,
    'pages', s.pages, 'domains', to_jsonb(s.domains),
    'rules', coalesce((select jsonb_agg(jsonb_build_object('kind', r.kind, 'value', r.value, 'redirect_url', r.redirect_url, 'expires_at', r.expires_at))
       from security.shield_rules r where r.tenant_id is not distinct from v_tenant and r.active and (r.expires_at is null or r.expires_at > now())), '[]'::jsonb),
    'networks', coalesce((select jsonb_object_agg(r.value, jsonb_build_object('holder', n.holder, 'refreshed_at', n.refreshed_at))
       from security.shield_rules r join security.shield_networks n on 'AS' || n.asn = r.value
      where r.kind = 'isp' and r.tenant_id is not distinct from v_tenant and r.active and (r.expires_at is null or r.expires_at > now())), '{}'::jsonb));
end $$;

-- One provider's ranges. Asked for once per server and again only after a refresh, because the lists are long.
create or replace function public.guard_shield_ranges(p_key text, p_asn bigint)
returns text[] language plpgsql stable security definer set search_path to '' as $$
begin
  if sysadmin.server_key_check(p_key) is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  return (select n.ranges from security.shield_networks n where n.asn = p_asn);
end $$;

create or replace function public.guard_shield_log(p_key text, p_tenant uuid, p_hits jsonb)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare v_full boolean;
begin
  if sysadmin.server_key_check(p_key) is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  if jsonb_typeof(p_hits) is distinct from 'array' or jsonb_array_length(p_hits) > 500 then return; end if;
  -- A flood from many addresses stops adding rows after 5,000 an hour; rows already there keep counting
  v_full := (select count(*) from security.shield_hits h where h.tenant_id is not distinct from p_tenant and h.hour = date_trunc('hour', now())) >= 5000;
  insert into security.shield_hits as t (tenant_id, hour, ip, kind, value, country, browser, os, referrer, path, hits)
  select distinct on (x.ip::inet, x.kind, x.value) p_tenant, date_trunc('hour', now()), x.ip::inet, left(x.kind, 20), left(x.value, 253),
         left(x.country, 2), left(x.browser, 40), left(x.os, 40), left(x.referrer, 253), left(x.path, 200), least(greatest(coalesce(x.hits, 1), 1), 1000000)
    from jsonb_to_recordset(p_hits) x(ip text, kind text, value text, country text, browser text, os text, referrer text, path text, hits int)
   where pg_input_is_valid(x.ip, 'inet') and x.kind is not null and x.value is not null
     and (not v_full or exists (select 1 from security.shield_hits h where h.tenant_id is not distinct from p_tenant and h.hour = date_trunc('hour', now())
            and h.ip = (case when pg_input_is_valid(x.ip, 'inet') then x.ip::inet end) and h.kind = left(x.kind, 20) and h.value = left(x.value, 253)))
  on conflict (tenant_id, hour, ip, kind, value) do update set hits = t.hits + excluded.hits, last_at = now(), path = excluded.path;
end $$;

create or replace function public.guard_shield_network(p_key text, p_asn bigint, p_holder text, p_ranges text[])
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  if sysadmin.server_key_check(p_key) is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  insert into security.shield_networks (asn, holder, ranges) values (p_asn, left(coalesce(nullif(btrim(p_holder), ''), 'AS' || p_asn), 200), p_ranges)
  on conflict (asn) do update set holder = excluded.holder, ranges = excluded.ranges, refreshed_at = now();
end $$;

-- ============================================================ keep 90 days
create or replace function security.shield_purge()
returns void language sql volatile security definer set search_path to '' as $$
  delete from security.shield_hits where hour < now() - interval '90 days';
$$;
select cron.schedule('shield-hits-purge', '52 3 * * *', 'select security.shield_purge()')
 where not exists (select 1 from cron.job where jobname = 'shield-hits-purge');

-- ============================================================ grants
revoke all on function security.shield_scope(uuid), security.shield_clean(text, text), security.shield_clean_url(text), security.shield_purge(),
  security.shield_covers(text, inet), security.shield_platform_guard(), public.guard_shield_ranges(text, bigint),
  grc.shield_access(uuid), grc.shield_overview(uuid, int, text), grc.shield_save_settings(uuid, jsonb),
  grc.shield_add_rules(uuid, text, text[], text, text, int), grc.shield_rule_active(uuid, uuid, boolean),
  grc.shield_rule_delete(uuid, uuid), grc.shield_new_key(uuid), grc.shield_ip_history(uuid, text),
  public.guard_shield_load(text, text, text), public.guard_shield_log(text, uuid, jsonb),
  public.guard_shield_network(text, bigint, text, text[]) from public, anon, authenticated;
grant execute on function grc.shield_access(uuid), grc.shield_overview(uuid, int, text), grc.shield_save_settings(uuid, jsonb),
  grc.shield_add_rules(uuid, text, text[], text, text, int), grc.shield_rule_active(uuid, uuid, boolean),
  grc.shield_rule_delete(uuid, uuid), grc.shield_new_key(uuid), grc.shield_ip_history(uuid, text) to authenticated;
-- Called with the anon key plus the server key; the server key is the real gate
grant execute on function public.guard_shield_ranges(text, bigint), public.guard_shield_load(text, text, text), public.guard_shield_log(text, uuid, jsonb),
  public.guard_shield_network(text, bigint, text, text[]) to anon;
