-- 8780: the free plan is CRM for good plus 2 modules of the company's choice free for 15 days.
--   * sysadmin.plan_limits.free_modules / trial_picks say what a plan gives
--   * sysadmin.trial_modules holds each module on trial with its own end date (picked, or given by ErpJoy)
--   * public.request_modules: asking for any other module puts a lead and a call/message task on the sales desk's CRM
--   * public.create_tenant: one free company per person, and one company per company email domain
-- Apply together with the screens of the same change. Rollback: supabase/rollback/8780_crm_free_two_trials_down.sql

alter table sysadmin.plan_limits
  add column if not exists free_modules text[] not null default '{}',
  add column if not exists trial_picks integer not null default 0;
update sysadmin.plan_limits set free_modules = '{crm}', trial_picks = 2, max_modules = 1 where plan = 'free';

create table if not exists sysadmin.trial_modules (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  module_key text not null,
  source text not null check (source in ('pick', 'erpjoy')),
  ends_at timestamptz not null,
  added_by uuid,
  added_at timestamptz not null default now(),
  primary key (tenant_id, module_key)
);
create table if not exists sysadmin.module_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  module_key text not null,
  channel text not null check (channel in ('call', 'sms', 'whatsapp', 'email')),
  phone text,
  status text not null default 'open' check (status in ('open', 'given')),
  lead_id uuid,
  requested_by uuid,
  requested_at timestamptz not null default now(),
  decided_by uuid,
  decided_at timestamptz
);
create unique index if not exists module_requests_one_open on sysadmin.module_requests (tenant_id, module_key) where status = 'open';
create index if not exists module_requests_recent on sysadmin.module_requests (tenant_id, requested_at desc);
-- Mail providers that many unrelated companies share, beyond the well-known ones. Add a row to let their users sign up.
create table if not exists sysadmin.shared_mail_domains (domain text primary key check (domain = lower(domain)));
insert into sysadmin.shared_mail_domains (domain)
select unnest(array['rediffmail.com','comcast.net','verizon.net','att.net','sbcglobal.net','bellsouth.net','cox.net','charter.net','earthlink.net',
  'sky.com','virginmedia.com','talktalk.net','ntlworld.com','orange.fr','wanadoo.fr','free.fr','sfr.fr','laposte.net','web.de','t-online.de','freenet.de',
  'libero.it','virgilio.it','tin.it','alice.it','telefonica.net','terra.com.br','uol.com.br','bol.com.br','shaw.ca','rogers.com','sympatico.ca','telus.net',
  'bigpond.com','optusnet.com.au','xtra.co.nz','naver.com','daum.net','hanmail.net','sina.com','sohu.com','foxmail.com','mail.ru','bk.ru','list.ru','inbox.ru',
  'rambler.ru','emirates.net.ae','eim.ae','etisalat.ae','fastmail.com','tutanota.com','tuta.com','hey.com','duck.com','pm.me','privaterelay.appleid.com'])
on conflict do nothing;

alter table sysadmin.trial_modules enable row level security;
alter table sysadmin.module_requests enable row level security;
alter table sysadmin.shared_mail_domains enable row level security;
revoke all on sysadmin.trial_modules, sysadmin.module_requests, sysadmin.shared_mail_domains from public, anon, authenticated;

-- Free companies from before this change keep what they have on for at least 15 more days
insert into sysadmin.trial_modules (tenant_id, module_key, source, ends_at)
select distinct p.tenant_id, core.module_alias(m.module_key), 'erpjoy',
       greatest(now() + interval '15 days', (select t.ends_at from sysadmin.tenant_trials t where t.tenant_id = p.tenant_id))
from sysadmin.tenant_plans p join accounting.tenant_modules m on m.tenant_id = p.tenant_id and m.enabled
where p.plan = 'free' and core.module_alias(m.module_key) <> all (core.base_modules()) and core.module_alias(m.module_key) <> 'crm'
on conflict do nothing;

-- The business modules a company may use now; null means no limit (paid)
create or replace function sysadmin.modules_allowed(p_tenant uuid)
returns text[] language sql stable security definer set search_path = '' as $$
  select case when l.max_modules is null then null else
    array(select unnest(l.free_modules)
          union
          select t.module_key from sysadmin.trial_modules t where t.tenant_id = p_tenant and t.ends_at > now()) end
  from sysadmin.plan_limits l where l.plan = sysadmin.tenant_plan(p_tenant);
$$;

create or replace function sysadmin.plan_limit(p_tenant uuid, p_metric text)
returns integer language sql stable security definer set search_path = '' as $$
  select case p_metric
    when 'users' then l.max_users
    when 'trades' then l.max_trades
    when 'modules' then case when l.max_modules is null then null else cardinality(sysadmin.modules_allowed(p_tenant)) end
    when 'countries' then l.max_countries
  end
  from sysadmin.plan_limits l
  where l.plan = sysadmin.tenant_plan(p_tenant);
$$;

-- How many of the free picks are left: all before the trial starts, the unused ones while it runs, none after
create or replace function sysadmin.trial_picks_left(p_tenant uuid)
returns integer language sql stable security definer set search_path = '' as $$
  select case when l.max_modules is null then 0
    when exists (select 1 from sysadmin.tenant_trials t where t.tenant_id = p_tenant and t.ends_at <= now()) then 0
    else greatest(0, l.trial_picks - (select count(*)::int from sysadmin.trial_modules m where m.tenant_id = p_tenant and m.source = 'pick')) end
  from sysadmin.plan_limits l where l.plan = sysadmin.tenant_plan(p_tenant);
$$;

create or replace function sysadmin.module_names(p_keys text[])
returns text language sql stable security definer set search_path = '' as $$
  select string_agg(coalesce(mm.name, k), ', ' order by n)
  from unnest(p_keys) with ordinality u(k, n) left join core.module_manifest mm on mm.id = k;
$$;

create or replace function core.my_modules(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $function$
declare
  v_all text[]; v_mods text[]; v_mode text; v_source text; v_pack text; v_off text[]; v_on text[]; v_picked text[];
  v_allowed text[]; v_plan_locked text[] := '{}'; v_trial sysadmin.tenant_trials%rowtype; v_trial_mods jsonb; v_ends timestamptz;
begin
  perform accounting.require_member(p_tenant);
  select array_agg(id order by id) into v_all from core.module_manifest;
  select code into v_pack from core.tenant_industry where tenant_id = p_tenant;
  select coalesce(array_agg(distinct core.module_alias(m)), '{}') into v_picked
  from accounting.company_profiles p, unnest(coalesce(p.modules, '{}')) m where p.tenant_id = p_tenant;
  v_allowed := sysadmin.modules_allowed(p_tenant);
  select * into v_trial from sysadmin.tenant_trials where tenant_id = p_tenant;
  select jsonb_agg(jsonb_build_object('key', module_key, 'ends_at', ends_at, 'active', ends_at > now(),
           'days_left', greatest(0, ceil(extract(epoch from (ends_at - now())) / 86400))::int) order by added_at, module_key), max(ends_at)
    into v_trial_mods, v_ends
  from sysadmin.trial_modules where tenant_id = p_tenant;
  v_ends := coalesce(v_ends, v_trial.ends_at);

  if exists (select 1 from accounting.tenant_modules where tenant_id = p_tenant) then
    select coalesce(array_agg(distinct core.module_alias(module_key)) filter (where not enabled), '{}'),
           coalesce(array_agg(distinct core.module_alias(module_key)) filter (where enabled), '{}')
      into v_off, v_on
    from accounting.tenant_modules where tenant_id = p_tenant;
    v_mode := 'tailored'; v_source := 'company';
  elsif v_pack is not null then
    v_off := '{}'; v_on := core.pack_modules(v_pack);
    v_mode := 'tailored'; v_source := 'industry:' || v_pack;
  elsif v_allowed is not null then
    -- a capped plan never falls back to "everything on"
    v_off := '{}'; v_on := '{}';
    v_mode := 'tailored'; v_source := 'plan';
  else
    v_mode := 'all'; v_source := 'none';
  end if;

  if v_mode = 'all' then
    v_mods := v_all;
  else
    -- a module switched off loses even if the Setup Assistant picked it; locked ones are always on
    v_on := array(select x from unnest(v_on) x where not (x = any (v_off)));
    select coalesce(array_agg(distinct m order by m), '{}') into v_mods
    from (
      select unnest(v_on) m
      union select b from unnest(core.base_modules()) b where not (b = any (v_off))
      union select x from unnest(v_picked) x where not (x = any (v_off))
      union select unnest(core.locked_modules())
      -- the free modules are always on for a free company, whatever the switches say
      union select f from sysadmin.plan_limits l, unnest(l.free_modules) f
             where v_allowed is not null and l.plan = sysadmin.tenant_plan(p_tenant)
    ) s
    where s.m = any (v_all);

    -- Not on the plan and not on trial: locked, without touching its switch or data
    if v_allowed is not null then
      v_plan_locked := array(select m from unnest(v_mods) m
        where m <> all (core.base_modules()) and m <> all (core.locked_modules()) and m <> all (v_allowed) order by m);
      v_mods := array(select m from unnest(v_mods) m where m <> all (v_plan_locked) order by m);
    end if;
  end if;

  return jsonb_build_object('mode', v_mode, 'source', v_source, 'modules', to_jsonb(v_mods),
    'hidden', to_jsonb(coalesce((select array_agg(a order by a) from unnest(v_all) a where not (a = any (v_mods))), '{}')),
    'pack', v_pack,
    'recommended', case when v_pack is null then null else to_jsonb(core.pack_modules(v_pack)) end,
    'locked', to_jsonb(core.locked_modules()),
    'plan', sysadmin.tenant_plan(p_tenant),
    'modules_limit', cardinality(v_allowed),
    'allowed', to_jsonb(v_allowed),
    'plan_free', to_jsonb(core.base_modules()),
    'free_modules', (select to_jsonb(l.free_modules) from sysadmin.plan_limits l where l.plan = sysadmin.tenant_plan(p_tenant)),
    'plan_locked', to_jsonb(v_plan_locked),
    'trial_picks_left', sysadmin.trial_picks_left(p_tenant),
    'trial_modules', coalesce(v_trial_mods, '[]'::jsonb),
    'requested', case when v_allowed is null then '[]'::jsonb else coalesce((select jsonb_agg(r.module_key order by r.requested_at)
       from sysadmin.module_requests r where r.tenant_id = p_tenant and r.status = 'open'), '[]'::jsonb) end,
    'contact', (select jsonb_build_object('channel', r.channel, 'phone', r.phone) from sysadmin.module_requests r
       where r.tenant_id = p_tenant and r.requested_by = auth.uid() order by r.requested_at desc limit 1),
    'trial', case when v_ends is null then null else jsonb_build_object(
      'started_at', v_trial.started_at, 'ends_at', v_ends, 'active', v_ends > now(),
      'days_left', greatest(0, ceil(extract(epoch from (v_ends - now())) / 86400))::int) end);
end;
$function$;

create or replace function core.set_modules(p_tenant uuid, p_on text[])
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare v_on text[]; v_bad text; v_allowed text[]; v_over text[];
begin
  perform accounting.require_manager(p_tenant);
  select x into v_bad from unnest(coalesce(p_on, '{}')) x
  where not exists (select 1 from core.module_manifest mm where mm.id = core.module_alias(x)) limit 1;
  if v_bad is not null then raise exception 'There is no module called %', v_bad; end if;

  v_allowed := sysadmin.modules_allowed(p_tenant);
  if v_allowed is not null then
    v_over := array(select distinct core.module_alias(x) from unnest(coalesce(p_on, '{}')) x
      where core.module_alias(x) <> all (core.base_modules()) and core.module_alias(x) <> all (v_allowed));
    if cardinality(v_over) > 0 then
      raise exception 'Your free plan doesn''t include %. Ask us for a trial or upgrade to use it.', sysadmin.module_names(v_over);
    end if;
  end if;

  select array_agg(distinct m) into v_on
  from (select core.module_alias(x) m from unnest(coalesce(p_on, '{}')) x union select unnest(core.locked_modules())) s;

  insert into accounting.tenant_modules (tenant_id, module_key, enabled, source)
  select p_tenant, mm.id, mm.id = any (v_on), 'admin' from core.module_manifest mm
   -- a module locked by the plan keeps its switch, so an upgrade brings it back as it was
   where v_allowed is null or mm.id = any (core.base_modules()) or mm.id = any (v_allowed)
  on conflict (tenant_id, module_key) do update
    set enabled = excluded.enabled,
        source = case when accounting.tenant_modules.enabled is distinct from excluded.enabled then 'admin' else accounting.tenant_modules.source end,
        updated_at = case when accounting.tenant_modules.enabled is distinct from excluded.enabled then now() else accounting.tenant_modules.updated_at end;

  update accounting.tenant_modules t
     set enabled = core.module_alias(t.module_key) = any (v_on), source = 'admin', updated_at = now()
   where t.tenant_id = p_tenant
     and not exists (select 1 from core.module_manifest mm where mm.id = t.module_key)
     and exists (select 1 from core.module_manifest mm where mm.id = core.module_alias(t.module_key))
     and (v_allowed is null or core.module_alias(t.module_key) = any (core.base_modules()) or core.module_alias(t.module_key) = any (v_allowed))
     and t.enabled is distinct from (core.module_alias(t.module_key) = any (v_on));

  return core.my_modules(p_tenant);
end;
$function$;

-- A trade pack switches on only what the plan allows; the rest is reported as skipped
create or replace function accounting.install_industry_pack(p_tenant uuid, p_code text)
returns jsonb language plpgsql security definer set search_path = '' as $function$
DECLARE
  ip accounting.industry_packs;
  v_mod INTEGER := 0; v_acc INTEGER; v_items INTEGER;
  v_res JSONB; v_allowed TEXT[]; v_skipped INTEGER := 0; m TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO ip FROM accounting.industry_packs WHERE code = lower(coalesce(p_code, ''));
  IF ip.code IS NULL THEN RAISE EXCEPTION 'That industry was not found'; END IF;
  v_allowed := sysadmin.modules_allowed(p_tenant);

  FOR m IN SELECT DISTINCT x FROM jsonb_array_elements_text(coalesce(ip.pack->'modules', '[]')) x LOOP
    IF v_allowed IS NOT NULL AND core.module_alias(m) <> ALL (core.base_modules()) AND core.module_alias(m) <> ALL (v_allowed) THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;
    INSERT INTO accounting.tenant_modules (tenant_id, module_key, enabled, source) VALUES (p_tenant, m, true, 'industry:' || ip.code)
    ON CONFLICT (tenant_id, module_key) DO NOTHING;
    IF FOUND THEN v_mod := v_mod + 1; END IF;
  END LOOP;

  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a->>'code', a->>'name', a->>'type', false, false
  FROM jsonb_array_elements(coalesce(ip.pack->'accounts', '[]')) a
  WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts x WHERE x.tenant_id = p_tenant AND lower(x.name) = lower(a->>'name'))
  ON CONFLICT (tenant_id, code) DO NOTHING;
  GET DIAGNOSTICS v_acc = ROW_COUNT;

  INSERT INTO inventory.items (tenant_id, sku, name, price, unit)
  SELECT p_tenant, i->>'sku', i->>'name', coalesce(nullif(i->>'price', '')::numeric, 0), nullif(i->>'unit', '')
  FROM jsonb_array_elements(coalesce(ip.pack->'items', '[]')) i
  ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_items = ROW_COUNT;

  INSERT INTO core.tenant_industry (tenant_id, code, set_by) VALUES (p_tenant, ip.code, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET code = excluded.code, set_by = excluded.set_by, set_at = now(),
    done = CASE WHEN core.tenant_industry.code = excluded.code THEN core.tenant_industry.done ELSE '{}' END,
    hidden = CASE WHEN core.tenant_industry.code = excluded.code THEN core.tenant_industry.hidden ELSE false END;

  v_res := jsonb_build_object('modules_enabled', v_mod, 'accounts_added', v_acc, 'items_added', v_items, 'industry', ip.name,
    'modules_capped', v_skipped > 0, 'modules_skipped', v_skipped);
  INSERT INTO accounting.tenant_packs (tenant_id, kind, code, version, installed_by, result)
  VALUES (p_tenant, 'industry', ip.code, ip.version, auth.uid(), v_res)
  ON CONFLICT (tenant_id, kind, code) DO UPDATE SET version = excluded.version, installed_at = now(),
    installed_by = excluded.installed_by, result = excluded.result;
  RETURN v_res;
END;
$function$;

-- The trial: up to 2 modules of the company's choice. A pick can't be swapped, and a second one added
-- later ends on the same day as the first.
drop function if exists public.start_trial(uuid);
drop function if exists sysadmin.trial_active(uuid);
create or replace function public.start_trial(p_tenant uuid, p_modules text[])
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare v_new text[]; v_bad text; v_left integer; v_ends timestamptz; v_on text[];
begin
  perform accounting.require_manager(p_tenant);
  if sysadmin.tenant_plan(p_tenant) <> 'free' then raise exception 'Your company is already on a paid plan.'; end if;
  perform pg_advisory_xact_lock(hashtextextended('module_trial:' || p_tenant::text, 0));
  select x into v_bad from unnest(coalesce(p_modules, '{}')) x
   where not exists (select 1 from core.module_manifest mm where mm.id = core.module_alias(x)) limit 1;
  if v_bad is not null then raise exception 'There is no module called %', v_bad; end if;
  v_new := array(select distinct core.module_alias(x) from unnest(coalesce(p_modules, '{}')) x
    where core.module_alias(x) <> all (core.base_modules()) and core.module_alias(x) <> all (sysadmin.modules_allowed(p_tenant)));
  if coalesce(cardinality(p_modules), 0) = 0 then raise exception 'Choose a module to try.'; end if;
  -- all on already: a second click, or a retry after the answer was lost
  if cardinality(v_new) = 0 then return core.my_modules(p_tenant); end if;
  v_left := sysadmin.trial_picks_left(p_tenant);
  if v_left = 0 then raise exception 'You''ve used your free trial. Ask us for a trial of more modules, or upgrade.'; end if;
  if cardinality(v_new) > v_left then raise exception 'You can choose % more module(s) to try.', v_left; end if;

  insert into sysadmin.tenant_trials (tenant_id, ends_at, started_by, kept)
  values (p_tenant, now() + interval '15 days', auth.uid(), '{crm}') on conflict (tenant_id) do nothing;
  select ends_at into v_ends from sysadmin.tenant_trials where tenant_id = p_tenant;
  insert into sysadmin.trial_modules (tenant_id, module_key, source, ends_at, added_by)
  select p_tenant, k, 'pick', v_ends, auth.uid() from unnest(v_new) k
  -- one ErpJoy gave earlier and that has ended: picking it uses a pick
  on conflict (tenant_id, module_key) do update set source = 'pick', ends_at = excluded.ends_at, added_by = excluded.added_by, added_at = now();
  perform sysadmin.log('tenant_trial_started', null, p_tenant, jsonb_build_object('modules', v_new));
  v_on := array(select jsonb_array_elements_text(core.my_modules(p_tenant)->'modules'));
  return core.set_modules(p_tenant, v_on || v_new);
end;
$function$;

-- "I want this module too": one lead per company on the sales desk, with a task to contact them the way they chose
create or replace function public.request_modules(p_tenant uuid, p_modules text[], p_channel text default null, p_phone text default null, p_name text default null)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare
  v_desk uuid := core.sales_desk();
  v_keys text[]; v_bad text; v_channel text; v_phone text; v_email text; v_person text; v_company text;
  v_lead uuid; v_owner uuid; v_all text[]; v_words text; v_note text; v_task uuid; v_last sysadmin.module_requests%rowtype;
begin
  perform accounting.require_manager(p_tenant);
  if sysadmin.tenant_plan(p_tenant) <> 'free' then raise exception 'Your company is already on a paid plan.'; end if;
  perform pg_advisory_xact_lock(hashtextextended('module_request:' || p_tenant::text, 0));
  select x into v_bad from unnest(coalesce(p_modules, '{}')) x
   where not exists (select 1 from core.module_manifest mm where mm.id = core.module_alias(x)) limit 1;
  if v_bad is not null then raise exception 'There is no module called %', v_bad; end if;
  v_keys := array(select distinct core.module_alias(x) from unnest(coalesce(p_modules, '{}')) x
    where core.module_alias(x) <> all (core.base_modules()) and core.module_alias(x) <> all (sysadmin.modules_allowed(p_tenant)));
  if cardinality(v_keys) = 0 then raise exception 'You already have that module.'; end if;

  -- Asked before: use the same way to reach them unless they gave a new one
  select * into v_last from sysadmin.module_requests where tenant_id = p_tenant and requested_by = auth.uid() order by requested_at desc limit 1;
  v_channel := coalesce(nullif(p_channel, ''), v_last.channel);
  if v_channel is null or v_channel not in ('call', 'sms', 'whatsapp', 'email') then raise exception 'Choose how we should contact you.'; end if;
  v_phone := left(nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g'), ''), 20);
  if v_phone is null then v_phone := v_last.phone; end if;
  if v_channel <> 'email' and length(regexp_replace(coalesce(v_phone, ''), '[^0-9]', '', 'g')) < 7 then
    raise exception 'Add your phone number, with the country code, so we can reach you.';
  end if;
  select lower(u.email), coalesce(nullif(left(btrim(coalesce(p_name, '')), 120), ''),
         nullif(btrim(coalesce(u.raw_user_meta_data->>'full_name', u.raw_user_meta_data->>'name', '')), ''), split_part(u.email, '@', 1))
    into v_email, v_person from auth.users u where u.id = auth.uid();
  select name into v_company from public.tenants where id = p_tenant;

  insert into sysadmin.module_requests (tenant_id, module_key, channel, phone, requested_by)
  select p_tenant, k, v_channel, v_phone, auth.uid() from unnest(v_keys) k
  on conflict (tenant_id, module_key) where status = 'open'
  do update set channel = excluded.channel, phone = excluded.phone, requested_by = excluded.requested_by, requested_at = now();
  select array_agg(module_key order by requested_at, module_key) into v_all from sysadmin.module_requests where tenant_id = p_tenant and status = 'open';
  v_words := sysadmin.module_names(v_all);
  v_note := format('Wants a trial of: %s. Contact by %s%s. Free plan, uses: %s.', v_words,
    case v_channel when 'call' then 'phone call' when 'sms' then 'SMS' when 'whatsapp' then 'WhatsApp' else 'email' end,
    case when v_channel = 'email' then ' at ' || v_email else ' on ' || v_phone end,
    sysadmin.module_names(sysadmin.modules_allowed(p_tenant)));

  select m.user_id into v_owner from public.tenant_members m where m.tenant_id = v_desk and m.role in ('owner', 'admin')
   order by (m.role = 'owner') desc, m.created_at limit 1;
  select l.id into v_lead from crm.leads l
   where l.tenant_id = v_desk and l.status in ('new', 'working')
     and l.id in (select r.lead_id from sysadmin.module_requests r where r.tenant_id = p_tenant and r.lead_id is not null)
   order by l.created_at desc limit 1;
  if v_lead is null then
    insert into crm.leads (tenant_id, name, email, phone, company_name, source, campaign, notes, industry)
    values (v_desk, v_person, v_email, v_phone, left(v_company, 200), 'Module request', 'module-trial', v_note,
            (select left(x.name, 100) from core.tenant_classification c join core.industry_taxonomy x on x.code = c.primary_code where c.tenant_id = p_tenant))
    returning id into v_lead;
    -- the CRM falls back to whoever is signed in, which here is the customer: hand it to the desk instead
    update crm.leads l set owner_id = v_owner where l.id = v_lead
      and not exists (select 1 from public.tenant_members m where m.tenant_id = v_desk and m.user_id = l.owner_id);
  else
    update crm.leads l set phone = coalesce(v_phone, l.phone),
        -- the same request clicked twice adds nothing new
        notes = case when right(coalesce(l.notes, ''), length(v_note)) = v_note then l.notes
                     else right(concat_ws(E'\n', nullif(l.notes, ''), to_char(now(), 'YYYY-MM-DD') || ': ' || v_note), 8000) end
     where l.id = v_lead;
  end if;
  update sysadmin.module_requests set lead_id = v_lead where tenant_id = p_tenant and status = 'open' and lead_id is distinct from v_lead;

  select coalesce(l.owner_id, v_owner) into v_owner from crm.leads l where l.id = v_lead;
  v_words := left(case v_channel when 'call' then 'Call ' when 'sms' then 'Text ' when 'whatsapp' then 'WhatsApp ' else 'Email ' end
    || v_company || ': wants to try ' || v_words, 200);
  select a.id into v_task from crm.activities a where a.tenant_id = v_desk and a.lead_id = v_lead and a.done_at is null
    and a.body like 'Wants a trial of:%' order by a.created_at desc limit 1;
  if v_task is null then
    insert into crm.activities (tenant_id, kind, subject, body, due_on, lead_id, owner_id)
    values (v_desk, case v_channel when 'call' then 'call' when 'email' then 'email' else 'task' end, v_words, v_note, current_date, v_lead, v_owner);
  else
    update crm.activities set kind = case v_channel when 'call' then 'call' when 'email' then 'email' else 'task' end,
      subject = v_words, body = v_note, due_on = current_date where id = v_task;
  end if;
  return core.my_modules(p_tenant);
end;
$function$;

-- Platform admin: who asked for what, and giving them a trial
create or replace function public.platform_module_requests()
returns jsonb language plpgsql stable security definer set search_path = '' as $function$
begin
  perform sysadmin.require_admin();
  return coalesce((select jsonb_agg(q.j order by q.last desc) from (
    select max(r.requested_at) as last, jsonb_build_object('tenant_id', r.tenant_id, 'company', t.name,
      'modules', jsonb_agg(jsonb_build_object('key', r.module_key, 'name', coalesce(mm.name, r.module_key)) order by r.requested_at),
      'channel', (array_agg(r.channel order by r.requested_at desc))[1], 'phone', (array_agg(r.phone order by r.requested_at desc))[1],
      'email', (select u.email from auth.users u where u.id = (array_agg(r.requested_by order by r.requested_at desc))[1]),
      'requested_at', max(r.requested_at), 'lead_id', (array_agg(r.lead_id order by r.requested_at desc))[1]) as j
    from sysadmin.module_requests r join public.tenants t on t.id = r.tenant_id left join core.module_manifest mm on mm.id = r.module_key
    where r.status = 'open' and sysadmin.tenant_plan(r.tenant_id) = 'free'
    group by r.tenant_id, t.name) q), '[]'::jsonb);
end;
$function$;

create or replace function public.platform_give_trial(p_tenant uuid, p_modules text[], p_days integer default 15)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare v_keys text[]; v_bad text;
begin
  perform sysadmin.require_admin();
  if p_days is null or p_days not between 1 and 90 then raise exception 'Choose between 1 and 90 days'; end if;
  if sysadmin.tenant_plan(p_tenant) <> 'free' or not exists (select 1 from public.tenants where id = p_tenant) then
    raise exception 'Only a company on the free plan can be given a trial';
  end if;
  select x into v_bad from unnest(coalesce(p_modules, '{}')) x
   where not exists (select 1 from core.module_manifest mm where mm.id = core.module_alias(x)) limit 1;
  if v_bad is not null then raise exception 'There is no module called %', v_bad; end if;
  v_keys := array(select distinct core.module_alias(x) from unnest(coalesce(p_modules, '{}')) x
    where core.module_alias(x) <> all (core.base_modules()));
  if cardinality(v_keys) = 0 then raise exception 'Choose at least one module'; end if;
  insert into sysadmin.trial_modules (tenant_id, module_key, source, ends_at, added_by)
  select p_tenant, k, 'erpjoy', now() + make_interval(days => p_days), auth.uid() from unnest(v_keys) k
  -- a module they picked themselves keeps counting as their pick
  on conflict (tenant_id, module_key) do update set ends_at = greatest(sysadmin.trial_modules.ends_at, excluded.ends_at);
  insert into accounting.tenant_modules (tenant_id, module_key, enabled, source)
  select p_tenant, k, true, 'admin' from unnest(v_keys) k
  on conflict (tenant_id, module_key) do update set enabled = true, source = 'admin', updated_at = now();
  update sysadmin.module_requests set status = 'given', decided_by = auth.uid(), decided_at = now()
   where tenant_id = p_tenant and status = 'open' and module_key = any (v_keys);
  perform sysadmin.log('module_trial_given', null, p_tenant, jsonb_build_object('modules', v_keys, 'days', p_days));
  return public.platform_module_requests();
end;
$function$;

-- One company per company email. Null for a mailbox provider many companies share
create or replace function sysadmin.company_mail_domain(p_email text)
returns text language sql stable security definer set search_path = '' as $$
  select case when d.x = '' or integrations.sso_public_mail(d.x) or discovery.is_personal_mailbox(p_email)
    or d.x ~ '^(yahoo|ymail|rocketmail|hotmail|outlook|live|gmx|yandex|zohomail)\.((com?|net)\.)?[a-z]{2,3}$'
    or exists (select 1 from sysadmin.shared_mail_domains s where s.domain = d.x) then null else d.x end
  from (select lower(split_part(coalesce(p_email, ''), '@', 2)) as x) d;
$$;

-- Why this person can't open another company, or null when they can
create or replace function sysadmin.signup_block(p_user uuid)
returns text language plpgsql stable security definer set search_path = '' as $function$
declare v_email text; v_ok boolean; v_domain text; v_plan text;
begin
  if exists (select 1 from sysadmin.admins where user_id = p_user) then return null; end if;
  -- a paying owner can run a group of companies
  if exists (select 1 from public.tenant_members m join public.tenants t on t.id = m.tenant_id
             where m.user_id = p_user and m.role = 'owner' and t.is_active is not false and sysadmin.tenant_plan(t.id) <> 'free') then
    return null;
  end if;
  select lower(btrim(email)), email_confirmed_at is not null into v_email, v_ok from auth.users where id = p_user;
  if v_email is null or v_email = '' or not v_ok then return 'Confirm your email address first, then create your company.'; end if;
  v_domain := sysadmin.company_mail_domain(v_email);

  if exists (select 1 from public.tenant_members m join public.tenants t on t.id = m.tenant_id join auth.users u on u.id = m.user_id
             where m.role = 'owner' and t.is_active is not false and sysadmin.tenant_plan(t.id) = 'free'
               and not exists (select 1 from sandbox.test_companies s where s.test_tenant_id = t.id)
               and (m.user_id = p_user or marketing.ref_email_key(u.email) = marketing.ref_email_key(v_email))) then
    return 'This email already has a free ErpJoy company. Upgrade it to add more companies.';
  end if;
  if v_domain is null then return null; end if;
  select sysadmin.tenant_plan(t.id) into v_plan
    from public.tenant_members m join public.tenants t on t.id = m.tenant_id join auth.users u on u.id = m.user_id
    cross join lateral (select lower(split_part(u.email, '@', 2)) as x) d
   where m.role = 'owner' and t.is_active is not false and m.user_id <> p_user
     -- acme.com and mail.acme.com are the same company
     and (d.x = v_domain or right(d.x, length(v_domain) + 1) = '.' || v_domain
          or (right(v_domain, length(d.x) + 1) = '.' || d.x and sysadmin.company_mail_domain(u.email) is not null))
     and not exists (select 1 from sandbox.test_companies s where s.test_tenant_id = t.id)
   order by (sysadmin.tenant_plan(t.id) = 'free') limit 1;
  if v_plan is not null then
    return format('Someone with an @%s email already runs your company on ErpJoy. %s Need help? Email support@erpjoy.com.', v_domain,
      case when v_plan = 'free' then 'Their free plan is for one person, so ask them to upgrade and invite you.' else 'Ask them to invite you.' end);
  end if;
  return null;
end;
$function$;

-- The sign-up screen asks this first, so people hear it before filling in five steps
create or replace function public.signup_check()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('ok', b is null, 'message', b)
  from (select case when auth.uid() is null then 'Not signed in' else sysadmin.signup_block(auth.uid()) end as b) x;
$$;

create or replace function public.create_tenant(company_name text)
returns public.tenants language plpgsql security definer set search_path = '' as $function$
declare
  new_tenant public.tenants;
  v_limit integer; v_email text; v_block text;
begin
  if auth.uid() is null then
    raise exception 'Not signed in';
  end if;
  if length(trim(coalesce(company_name, ''))) = 0 then
    raise exception 'Company name is required';
  end if;
  -- One company at a time per person, so two quick clicks can't both slip under the limit
  perform pg_advisory_xact_lock(hashtextextended('create_tenant:' || auth.uid()::text, 0));
  -- and one at a time per company email, so two colleagues can't both get in
  select lower(email) into v_email from auth.users where id = auth.uid();
  perform pg_advisory_xact_lock(hashtextextended('create_tenant:' ||
    coalesce(sysadmin.company_mail_domain(v_email), marketing.ref_email_key(v_email), auth.uid()::text), 0));
  v_block := sysadmin.signup_block(auth.uid());
  if v_block is not null then raise exception '%', v_block; end if;
  v_limit := sysadmin.company_limit(auth.uid());
  if v_limit is not null and (select count(*) from public.tenant_members where user_id = auth.uid() and role = 'owner') >= v_limit then
    raise exception 'You can own up to % companies. Ask ErpJoy support if you need more.', v_limit;
  end if;
  insert into public.tenants (name) values (trim(company_name)) returning * into new_tenant;
  insert into public.tenant_members (tenant_id, user_id, role) values (new_tenant.id, auth.uid(), 'owner');
  insert into sysadmin.tenant_plans (tenant_id, plan) values (new_tenant.id, 'free') on conflict (tenant_id) do nothing;
  return new_tenant;
end;
$function$;

revoke all on function sysadmin.modules_allowed(uuid), sysadmin.trial_picks_left(uuid), sysadmin.module_names(text[]),
  sysadmin.company_mail_domain(text), sysadmin.signup_block(uuid) from public, anon, authenticated;
revoke all on function public.start_trial(uuid, text[]), public.request_modules(uuid, text[], text, text, text), public.signup_check(),
  public.platform_module_requests(), public.platform_give_trial(uuid, text[], integer) from public, anon;
grant execute on function public.start_trial(uuid, text[]), public.request_modules(uuid, text[], text, text, text), public.signup_check(),
  public.platform_module_requests(), public.platform_give_trial(uuid, text[], integer) to authenticated;
notify pgrst, 'reload schema';
