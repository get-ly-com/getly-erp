-- 8810: Temporary access links. Let staff, a contractor or a customer into chosen parts of one company, for a set
-- time, without an account or a shared password.
--
-- How it works
--   * An owner or admin makes a link (areas, look only or look and edit, end time, optional PIN). The secret is 32
--     random bytes; only its sha256 is stored, and it sits after '#' in the address so it never reaches a server log.
--   * Opening the link signs the visitor in as a guest account made for that link alone. The guest is a viewer or
--     accountant member with every other module denied.
--   * EVERY request the guest makes to the data API runs temp_access.check_request() first (PostgREST db_pre_request):
--     link still on, not past its end, the person who vouched for it still an owner or admin, and the thing asked for
--     inside the chosen areas. Anything not listed is refused. Look-only requests run in a read-only transaction, so
--     nothing can be changed whatever a function allows. For everyone else the check is one text search, no table read.
--   * Files don't pass through the data API, so storage has its own rule (temp_access.file_ok).
--   * Ending a link (revoke, time up, or the voucher leaving) removes the membership and sessions. A timer tidies up
--     each minute, but the refusal doesn't wait for it.
--   * ErpJoy staff can ask for a link into a company; it stays off until an owner or admin there approves, the same
--     rule as support views.
--
-- Separate on purpose: everything is in schema temp_access plus public.temp_access_* and public.platform_temp_access_*.
-- No existing table or function is changed. Undo: supabase/rollback/8810_temp_access_links_down.sql

create schema if not exists temp_access;
revoke all on schema temp_access from public;
grant usage on schema temp_access to public;   -- the request check runs as whichever role is calling; tables stay closed

create table if not exists temp_access.settings (
  id boolean primary key default true check (id),
  enabled boolean not null default true,
  allow_edit boolean not null default true,
  pin_required boolean not null default false,
  max_days integer not null default 30 check (max_days between 1 and 365),
  max_links integer not null default 25 check (max_links between 1 and 500),
  free_max_days integer not null default 7 check (free_max_days between 1 and 365),
  free_max_links integer not null default 1 check (free_max_links between 0 and 500),
  updated_by uuid,
  updated_at timestamptz not null default now()
);
insert into temp_access.settings (id) values (true) on conflict do nothing;

-- The areas a link can open, and what each one covers. perm = key in access.permissions, schemas = data API schemas,
-- buckets = file stores. The gateway keeps the same area names (backend/services/api-gateway/temp-access.js).
create table if not exists temp_access.areas (
  key text primary key,
  name text not null,
  perms text[] not null,
  schemas text[] not null,
  buckets text[] not null default '{}',
  position integer not null
);
insert into temp_access.areas (key, name, perms, schemas, buckets, position) values
  ('crm',           'CRM',             '{crm}',           '{crm}',                 '{}', 1),
  ('projects',      'Projects',        '{projects}',      '{projects}',            '{project-files,site-diary}', 2),
  ('docs',          'Documents',       '{docs}',          '{docs}',                '{docs-files}', 3),
  ('accounting',    'Accounting',      '{accounting,einvoice}', '{accounting,einvoice}', '{bill-inbox,petty-cash,doc-logos}', 4),
  ('inventory',     'Inventory',       '{inventory,spend}', '{inventory,procure}',   '{}', 5),
  ('manufacturing', 'Manufacturing',   '{manufacturing}', '{mfg}',                 '{}', 6),
  ('field',         'Field service',   '{field}',         '{field}',               '{field-photos,ai-photos,trade-photos}', 7),
  ('scheduler',     'Scheduler',       '{scheduler}',     '{scheduler}',           '{}', 8),
  ('shop',          'Shop',            '{shop,commerce,pos}', '{commerce}',        '{shop-media}', 9),
  ('subscriptions', 'Subscriptions',   '{subscriptions}', '{billing}',             '{}', 10),
  ('marketing',     'Marketing',       '{marketing}',     '{marketing}',           '{}', 11),
  ('chat',          'Chat',            '{chat}',          '{chat}',                '{}', 12),
  ('hr',            'HR',              '{hr}',            '{hr}',                  '{hr-documents,hr-receipts}', 13),
  ('workforce',     'Hiring',          '{workforce}',     '{workforce}',           '{}', 14)
on conflict (key) do update set name = excluded.name, perms = excluded.perms, schemas = excluded.schemas,
  buckets = excluded.buckets, position = excluded.position;

create table if not exists temp_access.links (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 1 and 80),
  kind text not null check (kind in ('staff', 'customer', 'other')),
  note text check (length(note) <= 500),
  areas text[] not null check (cardinality(areas) between 1 and 20),
  level text not null check (level in ('view', 'edit')),
  token_hash bytea not null unique,
  pin_hash text,
  pin_fails integer not null default 0,
  pin_locked_until timestamptz,
  status text not null default 'active' check (status in ('pending', 'active', 'revoked', 'expired', 'declined')),
  created_by uuid references auth.users(id) on delete set null,
  from_platform boolean not null default false,
  vouched_by uuid references auth.users(id) on delete set null,   -- the owner or admin who answers for this link
  created_at timestamptz not null default now(),
  ends_at timestamptz not null,
  ended_at timestamptz,
  ended_by uuid references auth.users(id) on delete set null,
  end_reason text,
  guest_user uuid unique references auth.users(id) on delete set null,
  opens integer not null default 0,
  last_seen_at timestamptz
);
create index if not exists links_tenant on temp_access.links (tenant_id, created_at desc);
create index if not exists links_open on temp_access.links (ends_at) where status in ('active', 'pending');

-- Kept when a link ends. Only names of things are stored, never what was typed or shown.
create table if not exists temp_access.activity (
  id bigint generated always as identity primary key,
  link_id uuid not null references temp_access.links(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  at timestamptz not null default now(),
  kind text not null check (kind in ('created', 'approved', 'declined', 'changed', 'opened', 'refused', 'page', 'view', 'change', 'left', 'ended')),
  area text,
  what text,
  actor uuid,
  ip inet,
  device text
);
create index if not exists activity_link on temp_access.activity (link_id, id desc);
create index if not exists activity_tenant on temp_access.activity (tenant_id, id desc);
create index if not exists activity_at on temp_access.activity (at);

alter table temp_access.settings enable row level security;
alter table temp_access.areas enable row level security;
alter table temp_access.links enable row level security;
alter table temp_access.activity enable row level security;
revoke all on all tables in schema temp_access from public, anon, authenticated, service_role;

-- ================================================================ helpers
create or replace function temp_access.note(p_link temp_access.links, p_kind text, p_area text default null, p_what text default null)
returns void language plpgsql security definer set search_path to '' as $$
declare v_agent text;
begin
  begin v_agent := nullif(current_setting('request.headers', true), '')::jsonb ->> 'user-agent'; exception when others then v_agent := null; end;
  insert into temp_access.activity (link_id, tenant_id, kind, area, what, actor, ip, device)
  values (p_link.id, p_link.tenant_id, p_kind, p_area, left(p_what, 200), auth.uid(), access.request_ip(), left(v_agent, 300));
end $$;

-- Null when the link may be used now, otherwise why not
create or replace function temp_access.problem(p_link temp_access.links)
returns text language sql stable security definer set search_path to '' as $$
  select case
    when p_link.id is null then 'unknown'
    when p_link.status = 'pending' then 'pending'
    when p_link.status <> 'active' then p_link.status
    when p_link.ends_at <= now() then 'expired'
    when not (select enabled from temp_access.settings) then 'off'
    when not exists (select 1 from public.tenants t where t.id = p_link.tenant_id and t.is_active is not false) then 'off'
    when not exists (select 1 from public.tenant_members m where m.tenant_id = p_link.tenant_id
                       and m.user_id = p_link.vouched_by and m.role in ('owner', 'admin')) then 'unvouched'
  end;
$$;

create or replace function temp_access.end_link(p_id uuid, p_status text, p_reason text)
returns void language plpgsql security definer set search_path to '' as $$
declare l temp_access.links;
begin
  update temp_access.links set status = p_status, ended_at = now(), ended_by = auth.uid(), end_reason = p_reason
   where id = p_id and status in ('active', 'pending') returning * into l;
  if l.id is null then return; end if;
  if l.guest_user is not null then
    delete from public.tenant_members where user_id = l.guest_user;
    delete from access.overrides where user_id = l.guest_user;
    delete from auth.sessions where user_id = l.guest_user;
    update auth.users set banned_until = '2999-01-01', encrypted_password = '' where id = l.guest_user;
  end if;
  perform temp_access.note(l, case when p_status = 'declined' then 'declined' else 'ended' end, null, p_reason);
  perform access.log(l.tenant_id, 'temp_access_ended', null, l.guest_user, jsonb_build_object('link', l.id, 'name', l.name, 'why', p_reason));
end $$;

-- The timer: tidy up links that can no longer be used, and drop activity older than a year
create or replace function temp_access.tick()
returns integer language plpgsql security definer set search_path to '' as $$
declare r record; n integer := 0;
begin
  for r in select l.id, temp_access.problem(l) as why from temp_access.links l where l.status = 'active'
             and temp_access.problem(l) in ('expired', 'unvouched')
           union all select l.id, 'expired' from temp_access.links l where l.status = 'pending' and l.ends_at <= now() loop
    perform temp_access.end_link(r.id, 'expired', case r.why when 'expired' then 'Time ran out' else 'The person who approved it is no longer an owner or admin' end);
    n := n + 1;
  end loop;
  delete from temp_access.activity where at < now() - interval '1 year';
  return n;
end $$;

-- An owner or admin who passes the company's own sign-in rules (two-step, network, hours...)
create or replace function temp_access.require_manager(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text := access.require_manager(p_tenant);
begin
  if access.policy_block(p_tenant) is not null then
    raise exception '%', access.deny_message(p_tenant, null) using errcode = '42501';
  end if;
  return v_role;
end $$;

create or replace function temp_access.limits(p_tenant uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('enabled', s.enabled, 'allow_edit', s.allow_edit, 'pin_required', s.pin_required, 'free', p.free,
    'max_days', case when p.free then least(s.free_max_days, s.max_days) else s.max_days end,
    'max_links', case when p.free then least(s.free_max_links, s.max_links) else s.max_links end)
  from temp_access.settings s, (select sysadmin.tenant_plan(p_tenant) = 'free' as free) p;
$$;

-- What a screen may know about a link. Never the token, the PIN or their hashes.
create or replace function temp_access.show(p_link temp_access.links)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', p_link.id, 'name', p_link.name, 'kind', p_link.kind, 'note', p_link.note, 'areas', to_jsonb(p_link.areas),
    'level', p_link.level, 'has_pin', p_link.pin_hash is not null,
    'pin_locked', p_link.pin_fails >= 15 or coalesce(p_link.pin_locked_until > now(), false), 'pin_blocked', p_link.pin_fails >= 15,
    'status', case when p_link.status in ('active', 'pending') and p_link.ends_at <= now() then 'expired'
                   when p_link.status = 'active' and temp_access.problem(p_link) is not null then 'paused' else p_link.status end,
    'from_platform', p_link.from_platform, 'created_at', p_link.created_at, 'ends_at', p_link.ends_at, 'ended_at', p_link.ended_at,
    'end_reason', p_link.end_reason, 'opens', p_link.opens, 'last_seen_at', p_link.last_seen_at,
    'created_by', case when p_link.from_platform then 'ErpJoy staff' else (select u.email from auth.users u where u.id = p_link.created_by) end);
$$;

create or replace function temp_access.show_activity(p_link uuid, p_before bigint, p_changes boolean)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'at', x.at, 'kind', x.kind, 'area', x.area, 'what', x.what,
           'ip', host(x.ip), 'device', x.device,
           'by', case when x.actor is null or x.actor = l.guest_user then null
                      when x.actor in (select a.user_id from sysadmin.admins a) and not exists (select 1 from public.tenant_members m where m.tenant_id = l.tenant_id and m.user_id = x.actor) then 'ErpJoy staff'
                      else (select u.email from auth.users u where u.id = x.actor) end) order by x.id desc), '[]'::jsonb)
  from (select * from temp_access.activity a where a.link_id = p_link and (p_before is null or a.id < p_before)
          and (not coalesce(p_changes, false) or a.kind not in ('page', 'view')) order by a.id desc limit 100) x
  join temp_access.links l on l.id = x.link_id;
$$;

-- Checks the form and stores a link. Used by companies and by ErpJoy staff asking a company.
create or replace function temp_access.make(p_tenant uuid, p_name text, p_kind text, p_note text, p_areas text[], p_level text,
  p_ends timestamptz, p_pin text, p_platform boolean)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare lim jsonb := temp_access.limits(p_tenant); v_areas text[]; v_token text; l temp_access.links; v_pin text := nullif(btrim(coalesce(p_pin, '')), '');
begin
  if not (lim ->> 'enabled')::boolean then raise exception 'Temporary access is switched off for now'; end if;
  if length(btrim(coalesce(p_name, ''))) not between 1 and 80 then raise exception 'Say who the link is for (up to 80 characters)'; end if;
  if coalesce(p_kind, '') not in ('staff', 'customer', 'other') then raise exception 'Choose staff, customer or someone else'; end if;
  if coalesce(p_level, '') not in ('view', 'edit') then raise exception 'Choose look only or look and edit'; end if;
  if p_level = 'edit' and not (lim ->> 'allow_edit')::boolean then raise exception 'Only look-only links are allowed for now'; end if;
  select array_agg(a.key order by a.position) into v_areas from temp_access.areas a where a.key = any (coalesce(p_areas, '{}'));
  if v_areas is null then raise exception 'Choose at least one area'; end if;
  if cardinality(v_areas) <> (select count(distinct x) from unnest(p_areas) x) then raise exception 'One of those areas can''t be shared'; end if;
  if p_ends is null or p_ends < now() + interval '4 minutes' then raise exception 'Choose an end time at least 5 minutes from now'; end if;
  if p_ends > now() + make_interval(days => (lim ->> 'max_days')::int, mins => 5) then
    raise exception 'A link can last up to % days', lim ->> 'max_days'; end if;
  if v_pin is not null and v_pin !~ '^[0-9]{4,8}$' then raise exception 'A PIN is 4 to 8 digits'; end if;
  if v_pin is null and (lim ->> 'pin_required')::boolean then raise exception 'Every link needs a PIN'; end if;
  perform pg_advisory_xact_lock(hashtextextended('temp_access:' || p_tenant, 0));
  if (select count(*) from temp_access.links x where x.tenant_id = p_tenant and x.status in ('active', 'pending') and x.ends_at > now()) >= (lim ->> 'max_links')::int then
    raise exception '%', case when (lim ->> 'free')::boolean
      then format('The free plan allows %s temporary link(s) at a time. End one or upgrade.', lim ->> 'max_links')
      else format('You can have up to %s temporary links at a time. End one first.', lim ->> 'max_links') end;
  end if;
  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  insert into temp_access.links (tenant_id, name, kind, note, areas, level, token_hash, pin_hash, status, created_by, from_platform, vouched_by, ends_at)
  values (p_tenant, btrim(p_name), p_kind, nullif(left(btrim(coalesce(p_note, '')), 500), ''), v_areas, p_level, extensions.digest(v_token, 'sha256'),
    case when v_pin is not null then extensions.crypt(v_pin, extensions.gen_salt('bf', 8)) end,
    case when p_platform then 'pending' else 'active' end, auth.uid(), p_platform, case when p_platform then null else auth.uid() end, p_ends)
  returning * into l;
  perform temp_access.note(l, 'created');
  perform access.log(p_tenant, 'temp_access_created', null, null, jsonb_build_object('link', l.id, 'name', l.name, 'areas', l.areas, 'level', l.level, 'until', l.ends_at, 'from_erpjoy', p_platform));
  -- the only time the token leaves the database
  return jsonb_build_object('token', v_token, 'link', temp_access.show(l));
end $$;

-- ================================================================ the check on every request
create or replace function temp_access.guard(p_schema text, p_app jsonb)
returns void language plpgsql security definer set search_path to '' as $$
declare l temp_access.links; v_method text := current_setting('request.method', true); v_path text := current_setting('request.path', true);
  v_name text; v_rpc boolean; v_area text; v_change boolean; v_why text; v_claims jsonb := current_setting('request.jwt.claims', true)::jsonb; f record; v_writes boolean := true; v_tidy boolean := false;
begin
  select * into l from temp_access.links where guest_user = auth.uid();
  v_why := temp_access.problem(l);
  if v_why is not null then
    raise exception 'This temporary access has ended' using errcode = 'PT403', detail = v_why;
  end if;
  -- signed out elsewhere (a new PIN does that): the token may still be in date, the session is gone
  if not exists (select 1 from auth.sessions x where x.id = (v_claims ->> 'session_id')::uuid and x.user_id = l.guest_user) then
    raise exception 'Open your link again' using errcode = 'PT403', detail = 'signed_out';
  end if;
  -- a guest adding an authenticator of their own must not satisfy the company's two-step rule
  if v_claims ->> 'aal' = 'aal2' then raise exception 'Open your link again' using errcode = 'PT403', detail = 'signed_out'; end if;
  -- names are compared as plain text below, so an encoded one is refused
  if v_path like '%\%%' then raise exception 'Not found' using errcode = 'PT403'; end if;
  v_rpc := v_path like '/rpc/%';
  v_name := case when v_rpc then substr(v_path, 6) else ltrim(v_path, '/') end;

  if p_schema = 'public' then
    if v_rpc and v_name in ('temp_access_me', 'temp_access_boot', 'temp_access_page', 'temp_access_started', 'temp_access_leave') then return; end if;
    -- not the tenants or tenant_members tables: other public tables can be read through them (temp_access_boot answers instead)
    if v_rpc and v_name = 'access_me' then
      if current_setting('transaction_read_only') = 'off' then perform set_config('transaction_read_only', 'on', true); end if;
      return;
    end if;
  elsif p_schema = 'core' and v_rpc and v_name in ('my_modules', 'my_industry', 'industry_catalog') then
    if current_setting('transaction_read_only') = 'off' then perform set_config('transaction_read_only', 'on', true); end if;
    return;
  else
    select a.key into v_area from temp_access.areas a where a.key = any (l.areas) and p_schema = any (a.schemas) order by a.position limit 1;
  end if;
  if v_area is null then
    raise exception 'Your temporary access doesn''t include this' using errcode = 'PT403';
  end if;
  if l.level = 'view' and not v_rpc and v_method not in ('GET', 'HEAD') then
    raise exception 'Your temporary access is look only' using errcode = 'PT403';
  end if;
  -- no link can delete: many table rules let any member who can write also delete
  if v_method = 'DELETE' then raise exception 'Temporary access can''t delete anything' using errcode = 'PT403'; end if;
  if v_rpc then
    select coalesce(bool_or(p.provolatile = 'v'), false) as changes,
           coalesce(bool_or(p.provolatile = 'v' and (p.prosrc ~* '\m(insert\s+into\s+\w+\.|update\s+\w+\.|delete\s+from\s+\w+\.|perform\s+(?!platform\.track|\w+\.require|\w+\.is_|set_config|pg_))'
             or v_name !~ '(^|_)(list|get|overview|summary|detail|details|data|board|dashboard|history|stats|info|settings|report)$|^(list|get|find|search|my)_')), false) as writes,
           coalesce(bool_or(case when p.provolatile = 'v' then p.prosrc ~* '(gen_random_bytes|token|secret)' else p.prosrc ~* '''\w*(token|secret)''\s*,' end), false) as secrets
      into f from pg_catalog.pg_proc p where p.pronamespace = (select n.oid from pg_catalog.pg_namespace n where n.nspname = p_schema) and p.proname = v_name;
    if f.changes and v_name ~ '(^|_)(delete|del|remove|erase|purge|clear|discard|void|wipe|destroy|drop(?!_ship)|unlink)(_|$)' then
      raise exception 'Temporary access can''t delete anything' using errcode = 'PT403';
    end if;
    -- Screens that tidy up when somebody looks: add a missing default, mark a paid order, note that a patient record was seen.
    -- They run normally on a look-only link too. Named one by one after reading what each of them writes.
    v_tidy := p_schema || '.' || v_name = any (array['docs.workspaces_list', 'commerce.overview', 'commerce.list_orders', 'commerce.get_order',
      'commerce.instalments_overview', 'commerce.cd_overview', 'inventory.list_locations', 'scheduler.overview', 'scheduler.hotel_guests_list',
      'scheduler.clinic_patient_get', 'scheduler.clinic_patients_list', 'scheduler.hosp_board', 'scheduler.hosp_results_list', 'scheduler.hosp_stay_get',
      'scheduler.hosp_theatre_list', 'marketing.behavior_overview', 'projects.court_dates_list', 'billing.retries_list', 'hr.kudos_overview', 'hr.loans_overview',
      'hr.overtime_overview', 'hr.offboarding_get', 'hr.sg_alerts_list', 'procure.putaway_board', 'accounting.deposits_overview', 'accounting.fa_overview',
      'accounting.insurance_overview', 'accounting.teller_overview', 'accounting.get_proforma', 'accounting.proforma_overview', 'accounting.list_books',
      'accounting.sale_plans_overview', 'accounting.sod_overview', 'accounting.coll_chase_list']);
    v_writes := f.writes and not v_tidy;
    -- Nothing that makes or shows a public link, a portal, a feed or a key: those keep working after the access ends.
    -- Matching bank feed lines and linking two records are ordinary work. The other exceptions are everyday screens that only say whether a key is saved, show it to managers, or carry one invoice's pay link.
    if (f.secrets or (f.changes and v_name ~ '(^|_)(share|portal|token|feed|key|invite|relink|link)(_|$)'
           and v_name !~ '(feed_(line|lines|rule|rules|accept_sure|customer)|link_(bill|expense|po_to_project|contact))$|^(apply_feed_rules|feed_accept_sure)$'))
       and p_schema || '.' || v_name <> all (array['billing.subscription_detail', 'billing.dunning_list', 'projects.project_detail', 'projects.onboarding_detail',
         'projects.media_traffic', 'projects.gantt_link', 'commerce.get_order', 'commerce.channels_data', 'commerce.card_connector', 'procure.catalogue_overview',
         'crm.mailbox_list', 'crm.voice_settings_get', 'scheduler.hotel_overview', 'scheduler.fee_charges', 'accounting.feed_hub_overview', 'chat.email_inbox',
         'chat.whatsapp_status', 'chat.channel_links_list', 'marketing.sms_overview', 'marketing.wa_overview', 'inventory.link_barcode', 'inventory.count_link_barcode',
         'field.job_equipment_link']) then
      raise exception 'Temporary access can''t use public links, portals or keys' using errcode = 'PT403';
    end if;
  end if;
  -- GET requests are already read-only, so they can't be written down here; the pages opened are (temp_access_page)
  if current_setting('transaction_read_only') = 'on' then return; end if;

  -- judged by what the function does, not by its name
  v_change := l.level = 'edit' and v_writes;
  if v_change or not exists (select 1 from temp_access.activity x where x.link_id = l.id and x.kind = 'view' and x.what = v_name and x.at > now() - interval '5 minutes') then
    perform temp_access.note(l, case when v_change then 'change' else 'view' end, v_area, case when v_rpc then v_name else lower(v_method) || ' ' || v_name end);
  end if;
  if l.last_seen_at is null or l.last_seen_at < now() - interval '1 minute' then
    update temp_access.links set last_seen_at = now() where id = l.id;
  end if;
  if l.level = 'view' and not v_tidy then perform set_config('transaction_read_only', 'on', true); end if;
end $$;

-- Runs before every data API request, for every caller. It must stay this small: people who aren't link guests cost one
-- text search. No SET search_path on purpose: PostgREST puts the schema being called first in it, and reading that is
-- the one answer a caller can't fake with doubled-up headers. Every name below is written out in full.
create or replace function temp_access.check_request()
returns void language plpgsql stable security invoker as $$
declare c text := pg_catalog.current_setting('request.jwt.claims', true); v_app pg_catalog.jsonb;
begin
  if c is null or pg_catalog.strpos(c, '"temp_access"') = 0 then return; end if;
  v_app := (c::pg_catalog.jsonb -> 'app_metadata') -> 'temp_access';   -- signed by the sign-in service; people can't set it
  if v_app is null then return; end if;
  perform temp_access.guard((pg_catalog.parse_ident(pg_catalog.split_part(pg_catalog.current_setting('search_path'), ',', 1)))[1], v_app);
end $$;
alter function temp_access.check_request() volatile;

-- Files. For everyone but link guests this is true straight away.
create or replace function temp_access.file_ok(p_bucket text, p_write boolean)
returns boolean language plpgsql stable security definer set search_path to '' as $$
declare c text := current_setting('request.jwt.claims', true); l temp_access.links;
begin
  if c is null or strpos(c, '"temp_access"') = 0 or (c::jsonb #> '{app_metadata,temp_access}') is null then return true; end if;
  -- a signed file address keeps working after the link ends, so guests can't make one (the app fetches the file itself)
  if coalesce(current_setting('storage.operation', true), '') ~ 'sign' then return false; end if;
  select * into l from temp_access.links where guest_user = (c::jsonb ->> 'sub')::uuid;
  return temp_access.problem(l) is null and (not p_write or l.level = 'edit')
     and exists (select 1 from temp_access.areas a where a.key = any (l.areas) and p_bucket = any (a.buckets));
end $$;

create or replace function temp_access.not_guest()
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce(strpos(current_setting('request.jwt.claims', true), '"temp_access"'), 0) = 0
      or (nullif(current_setting('request.jwt.claims', true), '')::jsonb #> '{app_metadata,temp_access}') is null;
$$;

-- Live updates (the till's open tabs) skip the data API too
create or replace function temp_access.area_ok(p_area text)
returns boolean language plpgsql stable security definer set search_path to '' as $$
declare c text := current_setting('request.jwt.claims', true); l temp_access.links;
begin
  if c is null or strpos(c, '"temp_access"') = 0 or (c::jsonb #> '{app_metadata,temp_access}') is null then return true; end if;
  select * into l from temp_access.links where guest_user = (c::jsonb ->> 'sub')::uuid;
  return temp_access.problem(l) is null and p_area = any (l.areas);
end $$;

drop policy if exists temp_access_files_read on storage.objects;
create policy temp_access_files_read on storage.objects as restrictive for select to authenticated using (temp_access.file_ok(bucket_id, false));
drop policy if exists temp_access_files_add on storage.objects;
create policy temp_access_files_add on storage.objects as restrictive for insert to authenticated with check (temp_access.file_ok(bucket_id, true));
drop policy if exists temp_access_files_change on storage.objects;
create policy temp_access_files_change on storage.objects as restrictive for update to authenticated using (temp_access.file_ok(bucket_id, true));
drop policy if exists temp_access_files_remove on storage.objects;
create policy temp_access_files_remove on storage.objects as restrictive for delete to authenticated using (temp_access.not_guest());
do $$ begin
  if to_regclass('commerce.tab_items') is not null then
    drop policy if exists temp_access_live on commerce.tab_items;
    create policy temp_access_live on commerce.tab_items as restrictive for all to authenticated using ((select temp_access.area_ok('shop')));
  end if;
end $$;

-- Tables that hold the secret of a public link: guests can't read them directly. Quotes are left out, because the CRM reads
-- that table itself; a quote's secret only opens that one quote.
do $$ declare t record; begin
  for t in select distinct c.oid::regclass as name from pg_attribute a join pg_class c on c.oid = a.attrelid join pg_namespace n on n.oid = c.relnamespace
            where c.relkind in ('r', 'p') and c.relrowsecurity and a.attnum > 0 and not a.attisdropped and a.attname ~ '(token|secret)(_hash)?$'
              and n.nspname in (select unnest(x.schemas) from temp_access.areas x) and c.oid <> coalesce(to_regclass('crm.quotes'), 0)
              and has_column_privilege('authenticated', c.oid, a.attnum, 'select') loop
    execute format('drop policy if exists temp_access_secrets on %s', t.name);
    execute format('create policy temp_access_secrets on %s as restrictive for all to authenticated using ((select temp_access.not_guest()))', t.name);
  end loop;
end $$;

-- A guest account can't be changed from the outside: no password of its own, no other email, no other name.
-- Quietly kept as it was, so signing in still works. Everyone else is skipped by the WHEN below.
create or replace function temp_access.keep_guest()
returns trigger language plpgsql set search_path to '' as $$
begin
  if current_user = 'supabase_auth_admin' then
    new.encrypted_password := old.encrypted_password; new.email := old.email; new.email_change := old.email_change; new.phone := old.phone;
    new.phone_change := old.phone_change; new.raw_user_meta_data := old.raw_user_meta_data; new.raw_app_meta_data := old.raw_app_meta_data;
  end if;
  return new;
end $$;
drop trigger if exists temp_access_keep_guest on auth.users;
create trigger temp_access_keep_guest before update on auth.users for each row when (old.raw_app_meta_data ? 'temp_access') execute function temp_access.keep_guest();

-- ================================================================ opening a link (no sign-in needed; the link is the key)
create or replace function public.temp_access_open(p_token text, p_pin text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare l temp_access.links; v_why text; v_pass text; v_email text; v_role text;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{64}$' then return jsonb_build_object('ok', false, 'why', 'unknown'); end if;
  select * into l from temp_access.links where token_hash = extensions.digest(p_token, 'sha256') for update;
  v_why := temp_access.problem(l);
  if v_why is not null then
    if l.id is not null then perform temp_access.note(l, 'refused', null, v_why); end if;
    return jsonb_build_object('ok', false, 'why', v_why);
  end if;
  if l.pin_hash is not null then
    if l.pin_fails >= 15 then return jsonb_build_object('ok', false, 'why', 'pin_blocked'); end if;
    if l.pin_locked_until > now() then
      return jsonb_build_object('ok', false, 'why', 'pin_wait', 'minutes', ceil(extract(epoch from l.pin_locked_until - now()) / 60));
    end if;
    if nullif(btrim(coalesce(p_pin, '')), '') is null then return jsonb_build_object('ok', false, 'why', 'pin'); end if;
    if length(p_pin) > 20 or extensions.crypt(btrim(p_pin), l.pin_hash) <> l.pin_hash then
      -- answered, not raised: an error would undo the count
      update temp_access.links set pin_fails = pin_fails + 1,
        pin_locked_until = case when (pin_fails + 1) % 5 = 0 then now() + interval '15 minutes' else pin_locked_until end
        where id = l.id returning * into l;
      perform temp_access.note(l, 'refused', null, 'wrong PIN');
      return jsonb_build_object('ok', false, 'why', case when l.pin_fails >= 15 then 'pin_blocked' when l.pin_locked_until > now() then 'pin_wait' else 'pin_wrong' end,
        'minutes', 15, 'left', 5 - l.pin_fails % 5);
    end if;
  end if;

  v_email := 'guest-' || l.id || '@temp-access.invalid';
  -- One use: the browser signs in with it at once, then temp_access_started() throws it away
  v_pass := encode(extensions.gen_random_bytes(24), 'hex');
  if l.guest_user is null then
    l.guest_user := gen_random_uuid();
    insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
      created_at, updated_at, confirmation_token, recovery_token, email_change_token_new, email_change, email_change_token_current, reauthentication_token)
    values ('00000000-0000-0000-0000-000000000000', l.guest_user, 'authenticated', 'authenticated', v_email, extensions.crypt(v_pass, extensions.gen_salt('bf', 8)), now(),
      jsonb_build_object('provider', 'email', 'providers', jsonb_build_array('email'), 'temp_access', jsonb_build_object('link', l.id, 'areas', l.areas, 'level', l.level)),
      jsonb_build_object('full_name', l.name || ' (temporary access)'), now(), now(), '', '', '', '', '', '');
    insert into auth.identities (id, provider_id, user_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
    values (gen_random_uuid(), l.guest_user::text, l.guest_user, jsonb_build_object('sub', l.guest_user, 'email', v_email, 'email_verified', true), 'email', now(), now(), now());
    v_role := case l.level when 'edit' then 'accountant' else 'viewer' end;
    -- everything outside the chosen areas is denied, and so is everything but looking on a look-only link
    insert into access.overrides (tenant_id, user_id, perm_key, effect, reason, set_by)
      select distinct l.tenant_id, l.guest_user, p.module || '.*', 'deny', 'temporary access ' || l.id, l.vouched_by from access.permissions p
       where not exists (select 1 from temp_access.areas a where a.key = any (l.areas) and p.module = any (a.perms));
    insert into access.overrides (tenant_id, user_id, perm_key, effect, reason, set_by)
      select l.tenant_id, l.guest_user, p.key, 'deny', 'temporary access ' || l.id, l.vouched_by from access.permissions p
       where exists (select 1 from temp_access.areas a where a.key = any (l.areas) and p.module = any (a.perms))
         and (p.action in ('approve', 'delete', 'export', 'manage') or (l.level = 'view' and p.action <> 'view'));
    insert into public.tenant_members (tenant_id, user_id, role) values (l.tenant_id, l.guest_user, v_role);
  else
    update auth.users set encrypted_password = extensions.crypt(v_pass, extensions.gen_salt('bf', 8)) where id = l.guest_user;
  end if;
  update temp_access.links set guest_user = l.guest_user, opens = opens + 1, last_seen_at = now(), pin_fails = 0, pin_locked_until = null where id = l.id;
  perform temp_access.note(l, 'opened');
  if l.opens = 0 then
    perform access.log(l.tenant_id, 'temp_access_opened', null, l.guest_user, jsonb_build_object('link', l.id, 'name', l.name));
  end if;
  return jsonb_build_object('ok', true, 'email', v_email, 'password', v_pass, 'tenant', l.tenant_id, 'area', l.areas[1]);
end $$;

-- ================================================================ what a guest can ask about their own access
create or replace function public.temp_access_started()
returns void language plpgsql security definer set search_path to '' as $$
begin
  update auth.users set encrypted_password = '' where id = auth.uid()
     and exists (select 1 from temp_access.links l where l.guest_user = auth.uid());
end $$;

create or replace function public.temp_access_me()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare l temp_access.links;
begin
  select * into l from temp_access.links where guest_user = auth.uid();
  if l.id is null then return null; end if;
  return jsonb_build_object('name', l.name, 'level', l.level, 'ends_at', l.ends_at, 'now', now(), 'problem', temp_access.problem(l),
    'company', (select t.name from public.tenants t where t.id = l.tenant_id), 'tenant', l.tenant_id,
    'areas', (select jsonb_agg(jsonb_build_object('key', a.key, 'name', a.name) order by a.position) from temp_access.areas a where a.key = any (l.areas)),
    -- the company's own sign-in rules still apply to guests
    'blocked', case when access.policy_block(l.tenant_id) is not null then access.deny_message(l.tenant_id, null) end);
end $$;

-- The same shape core.boot gives the app, without the company's alerts and setup
create or replace function public.temp_access_boot()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare l temp_access.links; v_company jsonb;
begin
  select * into l from temp_access.links where guest_user = auth.uid();
  if l.id is null then raise exception 'Not found'; end if;
  v_company := jsonb_build_object('id', l.tenant_id, 'name', (select t.name from public.tenants t where t.id = l.tenant_id), 'role', access.base_role(l.tenant_id, auth.uid()));
  return jsonb_build_object('user', jsonb_build_object('id', auth.uid(), 'email', l.name, 'guest', true), 'tenant', v_company, 'tenants', jsonb_build_array(v_company),
    'base_currency', accounting.base_currency(l.tenant_id));
end $$;

create or replace function public.temp_access_page(p_path text)
returns void language plpgsql security definer set search_path to '' as $$
declare l temp_access.links;
begin
  select * into l from temp_access.links where guest_user = auth.uid();
  if temp_access.problem(l) is not null then return; end if;
  if coalesce(p_path, '') !~ '^/dashboard(/[A-Za-z0-9_\[\]-]{1,60}){0,6}$' then return; end if;
  if (select count(*) from temp_access.activity a where a.link_id = l.id and a.kind = 'page' and a.at > now() - interval '1 minute') >= 60 then return; end if;
  perform temp_access.note(l, 'page', null, p_path);
  update temp_access.links set last_seen_at = now() where id = l.id;
end $$;

create or replace function public.temp_access_leave()
returns void language plpgsql security definer set search_path to '' as $$
declare l temp_access.links;
begin
  select * into l from temp_access.links where guest_user = auth.uid();
  if l.id is not null then perform temp_access.note(l, 'left'); end if;
end $$;

-- ================================================================ company screen (owners and admins)
create or replace function public.temp_access_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_warn text;
begin
  perform temp_access.require_manager(p_tenant);
  select case when p.mfa_enforced and p.mfa_everyone then 'Your company asks everyone for two-step sign-in, so temporary links won''t open until that rule is limited to admins.'
              when to_jsonb(p) ->> 'new_device_mode' = 'enforce' then 'Your company asks for a second code on new devices, so temporary links won''t open while that rule is on.' end
    into v_warn from access.policy p where p.tenant_id = p_tenant;
  if integrations.sso_blocks(p_tenant) then v_warn := 'Your company requires single sign-on, so temporary links won''t open.'; end if;
  return jsonb_build_object('limits', temp_access.limits(p_tenant), 'warning', v_warn,
    'areas', (select jsonb_agg(jsonb_build_object('key', a.key, 'name', a.name) order by a.position) from temp_access.areas a),
    'links', coalesce((select jsonb_agg(temp_access.show(l) order by l.created_at desc) from
       (select * from temp_access.links x where x.tenant_id = p_tenant order by (x.status in ('active', 'pending')) desc, x.created_at desc limit 200) l), '[]'::jsonb));
end $$;

create or replace function public.temp_access_create(p_tenant uuid, p_name text, p_kind text, p_areas text[], p_level text, p_ends timestamptz,
  p_pin text default null, p_note text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  perform temp_access.require_manager(p_tenant);
  return temp_access.make(p_tenant, p_name, p_kind, p_note, p_areas, p_level, p_ends, p_pin, false);
end $$;

-- New end time, and/or a new PIN ('' removes it). Null leaves a setting alone.
create or replace function public.temp_access_change(p_tenant uuid, p_link uuid, p_ends timestamptz default null, p_pin text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare l temp_access.links; lim jsonb := temp_access.limits(p_tenant); v_did text[] := '{}';
begin
  perform temp_access.require_manager(p_tenant);
  select * into l from temp_access.links where id = p_link and tenant_id = p_tenant for update;
  if l.id is null then raise exception 'Not found'; end if;
  if l.status not in ('active', 'pending') or l.ends_at <= now() then raise exception 'This link has ended. Make a new one.'; end if;
  if p_ends is not null then
    if p_ends < now() + interval '4 minutes' then raise exception 'Choose an end time at least 5 minutes from now, or end the link'; end if;
    if p_ends > now() + make_interval(days => (lim ->> 'max_days')::int, mins => 5) then raise exception 'A link can last up to % days', lim ->> 'max_days'; end if;
    update temp_access.links set ends_at = p_ends where id = l.id returning * into l;
    v_did := v_did || 'end time'::text;
  end if;
  if p_pin is not null then
    if p_pin = '' and (lim ->> 'pin_required')::boolean then raise exception 'Every link needs a PIN'; end if;
    if p_pin <> '' and p_pin !~ '^[0-9]{4,8}$' then raise exception 'A PIN is 4 to 8 digits'; end if;
    update temp_access.links set pin_fails = 0, pin_locked_until = null,
      pin_hash = case when p_pin <> '' then extensions.crypt(p_pin, extensions.gen_salt('bf', 8)) end where id = l.id returning * into l;
    -- whoever is inside now has to open the link again, with the new PIN
    delete from auth.sessions where user_id = l.guest_user;
    update auth.users set encrypted_password = '' where id = l.guest_user;
    v_did := v_did || case when p_pin = '' then 'PIN removed' else 'new PIN' end::text;
  end if;
  if cardinality(v_did) = 0 then return temp_access.show(l); end if;
  perform temp_access.note(l, 'changed', null, array_to_string(v_did, ', '));
  perform access.log(p_tenant, 'temp_access_changed', null, null, jsonb_build_object('link', l.id, 'name', l.name, 'changed', v_did, 'until', l.ends_at));
  return temp_access.show(l);
end $$;

create or replace function public.temp_access_revoke(p_tenant uuid, p_link uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  -- not the sign-in rules: ending access must always work
  perform access.require_manager(p_tenant);
  if not exists (select 1 from temp_access.links where id = p_link and tenant_id = p_tenant) then raise exception 'Not found'; end if;
  perform temp_access.end_link(p_link, 'revoked', 'Ended by an owner or admin');
end $$;

-- Answer ErpJoy staff who asked for a link into this company
create or replace function public.temp_access_decide(p_tenant uuid, p_link uuid, p_approve boolean)
returns void language plpgsql security definer set search_path to '' as $$
declare l temp_access.links;
begin
  perform temp_access.require_manager(p_tenant);
  select * into l from temp_access.links where id = p_link and tenant_id = p_tenant and status = 'pending' for update;
  if l.id is null then raise exception 'That request is no longer waiting'; end if;
  if not coalesce(p_approve, false) then perform temp_access.end_link(l.id, 'declined', 'Turned down by the company'); return; end if;
  if l.ends_at <= now() then raise exception 'That request has run out'; end if;
  update temp_access.links set status = 'active', vouched_by = auth.uid() where id = l.id returning * into l;
  perform temp_access.note(l, 'approved');
  perform access.log(p_tenant, 'temp_access_approved', null, null, jsonb_build_object('link', l.id, 'name', l.name));
end $$;

create or replace function public.temp_access_activity(p_tenant uuid, p_link uuid, p_before bigint default null, p_changes boolean default false)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform temp_access.require_manager(p_tenant);
  if not exists (select 1 from temp_access.links where id = p_link and tenant_id = p_tenant) then raise exception 'Not found'; end if;
  return temp_access.show_activity(p_link, p_before, p_changes);
end $$;

-- ================================================================ platform admin panel (two-step sign-in required by require_admin)
create or replace function public.platform_temp_access_overview(p_query text default null, p_status text default 'open')
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_q text := nullif(btrim(coalesce(p_query, '')), '');
begin
  perform sysadmin.require_admin();
  return jsonb_build_object(
    'settings', (select to_jsonb(s) - 'id' - 'updated_by' from temp_access.settings s),
    'areas', (select jsonb_agg(jsonb_build_object('key', a.key, 'name', a.name) order by a.position) from temp_access.areas a),
    'counts', (select jsonb_build_object('active', count(*) filter (where status = 'active' and ends_at > now()), 'pending', count(*) filter (where status = 'pending' and ends_at > now()),
        'opened_7d', count(*) filter (where last_seen_at > now() - interval '7 days'), 'no_pin', count(*) filter (where status = 'active' and ends_at > now() and pin_hash is null)) from temp_access.links),
    'links', coalesce((select jsonb_agg(temp_access.show(x.l) || jsonb_build_object('tenant', x.tid, 'company', x.company) order by x.made desc) from
      (select l, l.created_at as made, t.id as tid, t.name as company from temp_access.links l join public.tenants t on t.id = l.tenant_id
        where (p_status = 'all' or (l.status in ('active', 'pending') and l.ends_at > now()))
          and (v_q is null or strpos(lower(t.name), lower(v_q)) > 0 or strpos(lower(l.name), lower(v_q)) > 0)
        order by l.created_at desc limit 200) x), '[]'::jsonb));
end $$;

create or replace function public.platform_temp_access_request(p_tenant uuid, p_name text, p_areas text[], p_level text, p_ends timestamptz, p_reason text, p_pin text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin(); r jsonb;
begin
  if length(btrim(coalesce(p_reason, ''))) < 5 then raise exception 'Say why, so the company can decide'; end if;
  if not exists (select 1 from public.tenants where id = p_tenant) then raise exception 'Company not found'; end if;
  r := temp_access.make(p_tenant, p_name, 'staff', p_reason, p_areas, p_level, p_ends, p_pin, true);
  insert into sysadmin.audit (admin_id, action, target_tenant, detail) values (me, 'temp_access_requested', p_tenant, jsonb_build_object('link', r #>> '{link,id}', 'name', p_name, 'reason', left(p_reason, 500)));
  if to_regprocedure('sysadmin.tell_company(uuid,text,text,text)') is not null then
    perform sysadmin.tell_company(p_tenant, 'ErpJoy asks for temporary access',
      format('Reason: %s. It stays off unless you approve it under Security, Temporary access.', left(btrim(p_reason), 300)), 'temp_access:' || (r #>> '{link,id}'));
  end if;
  return r;
end $$;

create or replace function public.platform_temp_access_revoke(p_link uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin(); l temp_access.links;
begin
  select * into l from temp_access.links where id = p_link;
  if l.id is null then raise exception 'Not found'; end if;
  perform temp_access.end_link(p_link, 'revoked', 'Ended by ErpJoy');
  insert into sysadmin.audit (admin_id, action, target_tenant, detail) values (me, 'temp_access_revoked', l.tenant_id, jsonb_build_object('link', l.id, 'name', l.name));
end $$;

create or replace function public.platform_temp_access_activity(p_link uuid, p_before bigint default null, p_changes boolean default false)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  return temp_access.show_activity(p_link, p_before, p_changes);
end $$;

create or replace function public.platform_temp_access_settings(p_enabled boolean, p_allow_edit boolean, p_pin_required boolean,
  p_max_days integer, p_max_links integer, p_free_max_days integer, p_free_max_links integer)
returns void language plpgsql security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin();
begin
  if p_enabled is null or p_allow_edit is null or p_pin_required is null or coalesce(p_max_days, 0) not between 1 and 365 or coalesce(p_free_max_days, 0) not between 1 and 365
     or coalesce(p_max_links, 0) not between 1 and 500 or coalesce(p_free_max_links, -1) not between 0 and 500 then
    raise exception 'Days must be 1 to 365 and links up to 500';
  end if;
  update temp_access.settings set enabled = p_enabled, allow_edit = p_allow_edit, pin_required = p_pin_required, max_days = p_max_days, max_links = p_max_links,
    free_max_days = p_free_max_days, free_max_links = p_free_max_links, updated_by = me, updated_at = now() where id;
  insert into sysadmin.audit (admin_id, action, detail) values (me, 'temp_access_settings', jsonb_build_object('enabled', p_enabled, 'allow_edit', p_allow_edit,
    'pin_required', p_pin_required, 'max_days', p_max_days, 'max_links', p_max_links, 'free_max_days', p_free_max_days, 'free_max_links', p_free_max_links));
end $$;

-- ================================================================ who may call what
revoke all on all functions in schema temp_access from public, anon, authenticated, service_role;
grant execute on function temp_access.check_request(), temp_access.guard(text, jsonb) to public;   -- guard only reads the caller's own link
grant execute on function temp_access.file_ok(text, boolean), temp_access.area_ok(text), temp_access.not_guest() to authenticated;
do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname ~ '^(platform_)?temp_access_' loop
    execute format('revoke all on function %s from public, anon, service_role', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
grant execute on function public.temp_access_open(text, text) to anon;

-- ================================================================ timer, and switching the request check on
do $$ begin
  if to_regclass('sysadmin.minute_batch') is not null then
    insert into sysadmin.minute_batch (jobname, command, position, enabled) values ('temp-access-tick', 'select temp_access.tick()', 3, true)
    on conflict (jobname) do update set command = excluded.command, enabled = true;
  else
    perform cron.schedule('temp-access-tick', '* * * * *', 'select temp_access.tick()');
  end if;
  -- never replace somebody else's request check
  if exists (select 1 from pg_roles, unnest(rolconfig) c where rolname = 'authenticator' and c like 'pgrst.db_pre_request=%' and c <> 'pgrst.db_pre_request=temp_access.check_request') then
    raise exception 'Another request check is already set on authenticator. Combine the two before applying 8810.';
  end if;
end $$;
alter role authenticator set pgrst.db_pre_request = 'temp_access.check_request';
notify pgrst, 'reload schema';
notify pgrst, 'reload config';
