-- Renumbered from 8620 (clashed with 8620_cron_minute_batch). Already applied LIVE as 8620 on 2026-12-18; safe to re-run.
-- 8620: country sign-in rules ("only from UAE, UK"), whole company or finance only.
--
-- Built on the 3390 network-address rules (access.ipsso_block): same audit-then-enforce
-- modes, owner never blocked, an emergency (break-glass) session never lifts it.
-- Country comes from Cloudflare's cf-ipcountry header on the request, or from
-- x-erpjoy-client-country when a trusted server forwards it (same key as request_ip).
-- Safety: enforce mode can only be switched on while the owner's own country is
-- readable and in the list, which proves the header reaches the database.

alter table access.policy
  add column if not exists country_allow text[] not null default '{}',
  add column if not exists country_mode text not null default 'audit',
  add column if not exists country_scope text not null default 'all',
  add column if not exists country_changed_at timestamptz;

do $$ begin
  alter table access.policy add constraint policy_country_mode_chk check (country_mode in ('audit', 'enforce'));
  alter table access.policy add constraint policy_country_scope_chk check (country_scope in ('all', 'finance'));
exception when duplicate_object then null; end $$;

create table if not exists access.country_events (
  tenant_id uuid not null,
  day date not null default current_date,
  user_id uuid not null,
  country text not null,
  outcome text not null check (outcome in ('blocked', 'would_block')),
  hits integer not null default 1,
  first_at timestamptz not null default now(),
  last_at timestamptz not null default now(),
  primary key (tenant_id, day, user_id, country, outcome)
);
alter table access.country_events enable row level security;
revoke all on access.country_events from anon, authenticated, public;

-- Two-letter country of the caller, or null when unknown.
create or replace function access.request_country()
returns text language plpgsql stable security definer set search_path to '' as $$
declare h json; v text; k text;
begin
  begin h := nullif(current_setting('request.headers', true), '')::json; exception when others then return null; end;
  if h is null then return null; end if;
  k := h ->> 'x-erpjoy-forward-key';
  if k is not null and length(k) >= 32 and exists (
      select 1 from sysadmin.server_keys s where s.name = 'ipsso' and s.retired_at is null and s.key_sha256 = extensions.digest(k, 'sha256')) then
    v := h ->> 'x-erpjoy-client-country';
  else
    v := h ->> 'cf-ipcountry';
  end if;
  v := upper(btrim(coalesce(v, '')));
  if v !~ '^[A-Z0-9]{2}$' or v = 'XX' then return null; end if;   -- XX = Cloudflare could not tell
  return v;
end $$;

create or replace function access.country_note(p_tenant uuid, p_country text, p_mode text)
returns void language plpgsql security definer set search_path to '' as $$
begin
  if (select auth.uid()) is null or current_setting('transaction_read_only', true) = 'on' then return; end if;
  insert into access.country_events (tenant_id, user_id, country, outcome)
    values (p_tenant, (select auth.uid()), coalesce(p_country, '??'), case when p_mode = 'enforce' then 'blocked' else 'would_block' end)
  on conflict (tenant_id, day, user_id, country, outcome) do update set hits = access.country_events.hits + 1, last_at = now()
    where access.country_events.last_at < now() - interval '1 minute';
exception when others then null;
end $$;

create or replace function access.is_finance_key(p_key text)
returns boolean language sql immutable set search_path to '' as $$
  select split_part(coalesce(p_key, ''), '.', 1) in
    ('accounting', 'banking', 'treasury', 'finance', 'planning', 'revenue', 'subscriptions', 'billing', 'einvoice', 'payroll');
$$;

-- 'country' when the caller must be refused, else null. p_finance: the request is for a finance area.
create or replace function access.country_block(p_tenant uuid, p_finance boolean)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_allow text[]; v_mode text; v_scope text; v_role text; v_c text;
begin
  select country_allow, country_mode, country_scope into v_allow, v_mode, v_scope from access.policy where tenant_id = p_tenant;
  if not found or coalesce(cardinality(v_allow), 0) = 0 then return null; end if;
  if v_scope = 'finance' and not p_finance then return null; end if;
  v_role := access.base_role(p_tenant, (select auth.uid()));
  if v_role is null or v_role = 'owner' then return null; end if;
  v_c := access.request_country();
  if v_c is not null and not (v_c = any (v_allow)) then
    perform access.country_note(p_tenant, v_c, v_mode);
    if v_mode = 'enforce' then return 'country'; end if;
  elsif v_c is null and coalesce(current_setting('request.headers', true), '') not in ('', '{}') then
    perform access.country_note(p_tenant, null, v_mode);
    if v_mode = 'enforce' then return 'country'; end if;   -- an API request whose country cannot be read: refused
  end if;
  return null;
end $$;

-- Whole-company country rule joins the network-address/SSO check (3390).
create or replace function access.ipsso_block(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_allow text[]; v_mode text; v_role text; v_ip inet; v_c text;
begin
  if integrations.sso_blocks(p_tenant) then return 'sso'; end if;
  v_c := access.country_block(p_tenant, false);   -- 8620: only fires for scope 'all'
  if v_c is not null then return v_c; end if;
  select ip_allow, ip_mode into v_allow, v_mode from access.policy where tenant_id = p_tenant;
  if not found or coalesce(cardinality(v_allow), 0) = 0 then return null; end if;
  v_role := access.base_role(p_tenant, (select auth.uid()));
  if v_role is null or v_role = 'owner' then return null; end if;
  v_ip := access.request_ip();
  if v_ip is not null and not access.ip_in_list(v_ip, v_allow) then
    perform access.ip_note(p_tenant, v_ip, v_mode);
    if v_mode = 'enforce' then return 'ip'; end if;
  elsif v_ip is null and v_mode = 'enforce' and coalesce(current_setting('request.headers', true), '') not in ('', '{}') then
    return 'ip';
  end if;
  return null;
end;
$$;

-- Finance-only country rule checked where the permission key is known.
create or replace function access.gate(p_tenant uuid, p_key text)
returns text language plpgsql stable security definer set search_path to '' as $$
DECLARE d jsonb; r jsonb; v_extra boolean := false;
BEGIN
  IF p_key IS NULL THEN RETURN 'base'; END IF;
  IF access.lifecycle_block(p_tenant, p_key) IS NOT NULL THEN RETURN 'deny'; END IF;   -- 3370 company lifecycle (kept at integration)
  IF NOT core.feature_allowed(p_tenant, split_part(p_key, '.', 1)) THEN RETURN 'deny'; END IF;
  -- 3390 ipsso: a manager's own break-glass (below) never lifts an IP or SSO-only block
  IF access.ipsso_block(p_tenant) IS NOT NULL THEN RETURN 'deny'; END IF;
  -- 3390 ipsso end
  -- 8620 country rule for finance areas
  IF access.is_finance_key(p_key) AND access.country_block(p_tenant, true) IS NOT NULL THEN RETURN 'deny'; END IF;
  IF access.policy_block(p_tenant) IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM access.break_glass WHERE tenant_id = p_tenant AND user_id = (SELECT auth.uid()) AND closed_at IS NULL AND ends_at > now()) THEN
    RETURN 'deny';
  END IF;
  IF NOT access.has_layer(p_tenant, (SELECT auth.uid())) THEN RETURN 'base'; END IF;
  d := access.decide(p_tenant, (SELECT auth.uid()), p_key);
  IF d ->> 'why' = 'No rule gives this permission' THEN RETURN 'base'; END IF;
  IF NOT (d ->> 'allowed')::boolean THEN RETURN 'deny'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(d -> 'rules') LOOP
    IF r ->> 'effect' = 'allow' AND r ->> 'source' NOT LIKE 'base role:%' THEN v_extra := true; END IF;
  END LOOP;
  RETURN CASE WHEN v_extra THEN 'allow' ELSE 'base' END;
END;
$$;

create or replace function access.deny_message(p_tenant uuid, p_key text)
returns text language plpgsql stable security definer set search_path to '' as $$
DECLARE v_why text := access.policy_block(p_tenant); v_feature text := core.feature_of(split_part(p_key, '.', 1));
  v_life text := access.lifecycle_block(p_tenant, p_key);   -- 3370 company lifecycle (kept at integration)
BEGIN
  IF v_life IS NOT NULL THEN RETURN access.lifecycle_message(p_tenant, v_life); END IF;   -- 3370 company lifecycle (kept at integration)
  IF p_key IS NOT NULL AND NOT core.feature_allowed(p_tenant, v_feature) THEN
    RETURN format('%s is not included in your company''s plan. Contact ErpJoy to add it',
                  coalesce((SELECT f.name FROM sysadmin.econ_features f WHERE f.key = v_feature), v_feature));
  END IF;
  IF v_why IS NULL AND access.is_finance_key(p_key) THEN v_why := access.country_block(p_tenant, true); END IF;   -- 8620
  RETURN CASE v_why
    -- 3390 ipsso
    WHEN 'ip' THEN 'Your company only allows sign-ins from approved network addresses. Connect from the office network or ask an owner (Settings, Network access)'
    WHEN 'sso' THEN 'Your company requires single sign-on. Sign out, then use "Continue with SSO" on the sign-in page'
    -- 3390 ipsso end
    WHEN 'country' THEN 'Your company only allows this from approved countries. Ask an owner if you are travelling (Access, Country rules)'   -- 8620
    WHEN 'hours' THEN 'Your company only allows work during set hours (see Access)'
    WHEN 'mfa' THEN 'Two-step sign-in is required: set it up or verify your code on the Security page'
    ELSE format('Your access does not include %s (see Access)', p_key)
  END;
END;
$$;

create or replace function access.require_network(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
declare v_why text := access.policy_block(p_tenant);
begin
  if v_why in ('ip', 'sso', 'country') then raise exception '%', access.deny_message(p_tenant, null) using errcode = '42501'; end if;
end $$;

-- Screen: read rules, your own country, and the last 7 days of would-block / blocked.
create or replace function public.access_country_rules(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare pol access.policy;
begin
  perform access.require_manager(p_tenant);
  select * into pol from access.policy where tenant_id = p_tenant;
  return jsonb_build_object(
    'countries', to_jsonb(coalesce(pol.country_allow, '{}')),
    'mode', coalesce(pol.country_mode, 'audit'),
    'scope', coalesce(pol.country_scope, 'all'),
    'my_country', access.request_country(),
    'events', coalesce((select jsonb_agg(jsonb_build_object('day', e.day, 'email', u.email, 'country', e.country,
                        'outcome', e.outcome, 'hits', e.hits) order by e.last_at desc)
                 from (select * from access.country_events where tenant_id = p_tenant and day > current_date - 7
                       order by last_at desc limit 100) e
                 left join auth.users u on u.id = e.user_id), '[]'::jsonb));
end $$;

create or replace function public.access_country_save(p_tenant uuid, p_countries text[], p_mode text, p_scope text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_role text := access.base_role(p_tenant, auth.uid()); v_new text[]; v_mode text := coalesce(p_mode, 'audit');
  v_scope text := coalesce(p_scope, 'all'); v_me text := access.request_country(); v_bad text;
begin
  if v_role is null then raise exception 'Not found'; end if;
  if v_role <> 'owner' then raise exception 'Only an owner can change country rules'; end if;
  if v_mode not in ('audit', 'enforce') then raise exception 'Mode must be audit or enforce'; end if;
  if v_scope not in ('all', 'finance') then raise exception 'Scope must be all or finance'; end if;
  select coalesce(array_agg(distinct upper(btrim(x)) order by upper(btrim(x))), '{}') into v_new
    from unnest(coalesce(p_countries, '{}')) x where btrim(x) <> '';
  select x into v_bad from unnest(v_new) x where x !~ '^[A-Z]{2}$' limit 1;
  if v_bad is not null then raise exception 'Use two-letter country codes such as AE, GB, PK (got %)', v_bad; end if;
  if cardinality(v_new) > 250 then raise exception 'Too many countries'; end if;
  if cardinality(v_new) = 0 then v_mode := 'audit'; end if;
  if v_mode = 'enforce' then
    if v_me is null then
      raise exception 'We cannot read your country on this connection yet, so enforce mode stays off. Keep audit mode and check the log';
    end if;
    if not (v_me = any (v_new)) then
      raise exception 'Your current country % is not in the list. Add it first so the team is not locked out', v_me;
    end if;
  end if;
  insert into access.policy (tenant_id) values (p_tenant) on conflict do nothing;
  update access.policy set country_allow = v_new, country_mode = v_mode, country_scope = v_scope,
    country_changed_at = now(), updated_by = auth.uid(), updated_at = now()
   where tenant_id = p_tenant;
  perform access.log(p_tenant, 'country_rules_saved', null, null,
    jsonb_build_object('countries', to_jsonb(v_new), 'mode', v_mode, 'scope', v_scope));
  return jsonb_build_object('countries', to_jsonb(v_new), 'mode', v_mode, 'scope', v_scope);
end $$;

revoke all on function access.request_country(), access.country_note(uuid, text, text), access.country_block(uuid, boolean),
  public.access_country_rules(uuid), public.access_country_save(uuid, text[], text, text) from public, anon;
grant execute on function public.access_country_rules(uuid), public.access_country_save(uuid, text[], text, text) to authenticated;

-- Keep the purge job tidy: drop country events after 90 days with the address events.
create or replace function access.country_events_purge()
returns void language sql security definer set search_path to '' as $$
  delete from access.country_events where day < current_date - 90;
$$;
revoke all on function access.country_events_purge() from public, anon, authenticated;
select cron.schedule('country-events-purge', '23 3 * * *', 'select access.country_events_purge()')
 where not exists (select 1 from cron.job where jobname = 'country-events-purge');
