-- 8650: Login rules (context-aware access). A company owner or admin decides WHO may sign in FROM WHERE and WHEN:
--   * only from some countries        (countries, two-letter codes like AE, GB)
--   * only from some network addresses (ip_ranges, CIDR like 203.0.113.0/24 or a single address)
--   * only in office hours             (hours_from..hours_to on chosen days, in the rule's own time zone)
-- Each rule can apply to everyone or only to some roles, and says what happens when a sign-in breaks it:
--   block  the person is signed straight back out and told why
--   alert  the sign-in goes ahead and an alert lands on Security > Threat watch
--
-- Safety (a company must never be able to lock itself out):
--   * No rules = everything allowed. Rules start empty; nothing is seeded.
--   * The owner is never blocked. A rule that would block an owner only raises an alert (break-glass).
--   * When the country or address of a sign-in is not known, a rule that needs it only alerts, never blocks.
--   * A person in several companies is only signed out when EVERY company they belong to blocks them, so one
--     company's rules can not keep a person out of another company. (Gap: inside the app, a blocked company is
--     not yet hidden for that person; see the report.)
--   * The web app fails OPEN: if this check errors or times out, the sign-in goes ahead and the error is logged
--     (frontend/pages/api/security/login-event.ts).
--
-- Reuses: security.require_role (3100), security.login_events and security.threat_alerts (8600),
-- sysadmin.server_key_check with the 'guard' server key (3212, 8600).
-- New: security.login_rules, security.login_rules_evaluate (the decision), grc.login_rules_* for the page and
-- grc.login_rules_srv_enforce for the server.
--
-- PREVIEW ONLY. NOT APPLIED to the live database.
-- Additive only, except the threat_alerts rule list gains 'login_rule'. Undo: supabase/rollback/8650_login_rules_down.sql

create schema if not exists grc;

-- ---------------------------------------------------------------------------------------------------- table

create table if not exists security.login_rules (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 120),
  enabled boolean not null default true,
  roles text[] check (roles is null or cardinality(roles) between 1 and 30),      -- null = everyone
  countries text[] check (countries is null or cardinality(countries) between 1 and 250),
  ip_ranges cidr[] check (ip_ranges is null or cardinality(ip_ranges) between 1 and 100),
  hours_from smallint check (hours_from between 0 and 23),
  hours_to smallint check (hours_to between 1 and 24),
  days smallint[] check (days is null or (cardinality(days) between 1 and 7 and days <@ array[1,2,3,4,5,6,7]::smallint[])),
  time_zone text not null default 'UTC' check (length(time_zone) <= 64),
  action text not null default 'alert' check (action in ('block', 'alert')),
  created_by uuid,
  updated_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((hours_from is null) = (hours_to is null)),
  check (hours_from is null or hours_from <> hours_to),
  check (countries is not null or ip_ranges is not null or hours_from is not null)
);
create index if not exists login_rules_tenant on security.login_rules (tenant_id) where enabled;

alter table security.login_rules enable row level security;
revoke all on security.login_rules from public, anon, authenticated;
-- Owners, admins and compliance officers of the company may read its rules; all writes go through the functions.
drop policy if exists login_rules_managers_read on security.login_rules;
create policy login_rules_managers_read on security.login_rules for select to authenticated
  using (tenant_id in (select tm.tenant_id from public.tenant_members tm
                        where tm.user_id = (select auth.uid()) and tm.role in ('owner', 'admin', 'compliance_officer')));
grant select on security.login_rules to authenticated;

-- Threat watch alerts gain one more kind.
alter table security.threat_alerts drop constraint if exists threat_alerts_rule_check;
alter table security.threat_alerts add constraint threat_alerts_rule_check
  check (rule in ('new_country', 'odd_hours', 'impossible_travel', 'failed_logins',
                  'bulk_export', 'mass_delete', 'role_grant', 'login_rule'));

-- ---------------------------------------------------------------------------------------------------- decision

-- One company, one sign-in -> { decision: allow | alert | block, reasons: [...], rules: [...] }.
-- Pure (reads rules only, writes nothing), so the page's "test a sign-in" box uses the very same logic.
create or replace function security.login_rules_evaluate(
  p_tenant uuid, p_role text, p_country text, p_ip inet, p_at timestamptz default now()
)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  r record;
  v_country text := nullif(upper(btrim(coalesce(p_country, ''))), '');
  v_at timestamptz := coalesce(p_at, now());
  v_local timestamp;
  v_minute int;
  v_dow int;
  v_broken text[];
  v_unknown boolean;
  v_action text;
  v_decision text := 'allow';
  v_reasons jsonb := '[]'::jsonb;
  v_rules jsonb := '[]'::jsonb;
begin
  if v_country is not null and v_country !~ '^[A-Z]{2}$' then v_country := null; end if;

  for r in
    select * from security.login_rules
     where tenant_id = p_tenant and enabled
       and (roles is null or coalesce(p_role, '') = any (roles))
     order by id
  loop
    v_broken := array[]::text[];
    v_unknown := false;

    if r.countries is not null then
      if v_country is null then
        v_unknown := true;
        v_broken := v_broken || ('the country could not be told, and this rule only allows ' || array_to_string(r.countries, ', '));
      elsif not (v_country = any (r.countries)) then
        v_broken := v_broken || ('signed in from ' || v_country || ', but this rule only allows ' || array_to_string(r.countries, ', '));
      end if;
    end if;

    if r.ip_ranges is not null then
      if p_ip is null then
        v_unknown := true;
        v_broken := v_broken || 'the network address could not be told, and this rule only allows set addresses'::text;
      elsif not exists (select 1 from unnest(r.ip_ranges) c where p_ip <<= c) then
        v_broken := v_broken || ('the address ' || host(p_ip) || ' is not one of the allowed addresses ('
                                 || array_to_string(r.ip_ranges::text[], ', ') || ')');
      end if;
    end if;

    if r.hours_from is not null then
      v_local := v_at at time zone r.time_zone;
      v_minute := extract(hour from v_local)::int * 60 + extract(minute from v_local)::int;
      v_dow := extract(isodow from v_local)::int;
      if (r.days is not null and not (v_dow::smallint = any (r.days)))
         or (r.hours_from < r.hours_to and not (v_minute >= r.hours_from * 60 and v_minute < r.hours_to * 60))
         or (r.hours_from > r.hours_to and not (v_minute >= r.hours_from * 60 or v_minute < r.hours_to * 60)) then
        v_broken := v_broken || ('it was ' || to_char(v_local, 'Dy HH24:MI') || ' in ' || r.time_zone
                                 || ', outside the allowed hours ' || lpad(r.hours_from::text, 2, '0') || ':00-'
                                 || lpad(r.hours_to::text, 2, '0') || ':00'
                                 || case when r.days is null then '' else ' on the allowed days' end);
      end if;
    end if;

    continue when cardinality(v_broken) = 0;

    v_action := r.action;
    -- Never lock out on missing information, and never lock out the owner (break-glass): both only alert.
    if v_action = 'block' and v_unknown then v_action := 'alert'; end if;
    if v_action = 'block' and p_role = 'owner' then v_action := 'alert'; end if;

    if v_action = 'block' then v_decision := 'block';
    elsif v_decision = 'allow' then v_decision := 'alert'; end if;

    v_rules := v_rules || jsonb_build_object('id', r.id, 'name', r.name, 'action', v_action, 'rule_action', r.action);
    v_reasons := v_reasons || to_jsonb('"' || r.name || '": ' || array_to_string(v_broken, '; ')
                 || case when r.action = 'block' and v_action = 'alert' and p_role = 'owner'
                           then ' (owners are never blocked, so this is only an alert)'
                         when r.action = 'block' and v_action = 'alert'
                           then ' (not enough information to block, so this is only an alert)'
                         else '' end);
  end loop;

  return jsonb_build_object('decision', v_decision, 'reasons', v_reasons, 'rules', v_rules);
end;
$function$;

-- ---------------------------------------------------------------------------------------------------- page

create or replace function grc.login_rules_list(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_role text;
begin
  v_role := security.require_role(p_tenant, array['owner', 'admin', 'compliance_officer']);
  return jsonb_build_object(
    'can_edit', v_role in ('owner', 'admin'),
    'rules', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', r.id, 'name', r.name, 'enabled', r.enabled, 'roles', r.roles, 'countries', r.countries,
               'ip_ranges', r.ip_ranges::text[], 'hours_from', r.hours_from, 'hours_to', r.hours_to, 'days', r.days,
               'time_zone', r.time_zone, 'action', r.action, 'updated_at', r.updated_at) order by r.id)
        from security.login_rules r where r.tenant_id = p_tenant), '[]'::jsonb),
    'roles', coalesce((select jsonb_agg(distinct tm.role) from public.tenant_members tm where tm.tenant_id = p_tenant), '[]'::jsonb),
    'recent', coalesce((
      select jsonb_agg(to_jsonb(a) order by a.happened_at desc)
        from (select x.id, x.severity, x.email, x.what, x.why, x.happened_at
                from security.threat_alerts x
               where x.tenant_id = p_tenant and x.rule = 'login_rule'
               order by x.happened_at desc limit 20) a), '[]'::jsonb)
  );
end;
$function$;

-- Add (p_id null) or change a rule. p_rule: { name, enabled, roles[], countries[], ip_ranges[], hours_from,
-- hours_to, days[], time_zone, action }. Empty lists mean "not used".
create or replace function grc.login_rules_save(p_tenant uuid, p_id bigint, p_rule jsonb)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_name text := btrim(coalesce(p_rule->>'name', ''));
  v_enabled boolean := coalesce((p_rule->>'enabled')::boolean, true);
  v_action text := coalesce(nullif(p_rule->>'action', ''), 'alert');
  v_tz text := coalesce(nullif(btrim(p_rule->>'time_zone'), ''), 'UTC');
  v_roles text[];
  v_countries text[];
  v_ranges cidr[];
  v_days smallint[];
  v_from smallint;
  v_to smallint;
  v_id bigint;
  v_item text;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  if jsonb_typeof(p_rule) is distinct from 'object' then raise exception 'Send the rule'; end if;
  if v_name = '' or length(v_name) > 120 then raise exception 'Give the rule a name (up to 120 letters)'; end if;
  if v_action not in ('block', 'alert') then raise exception 'What happens must be block or alert'; end if;
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = v_tz) then
    raise exception 'Unknown time zone: %', v_tz;
  end if;

  select nullif(array_agg(distinct lower(btrim(x)) order by lower(btrim(x))), '{}')
    into v_roles from jsonb_array_elements_text(coalesce(p_rule->'roles', '[]'::jsonb)) x where btrim(x) <> '';

  for v_item in select upper(btrim(x)) from jsonb_array_elements_text(coalesce(p_rule->'countries', '[]'::jsonb)) x where btrim(x) <> '' loop
    if v_item !~ '^[A-Z]{2}$' then raise exception 'Countries are two-letter codes like AE or GB, not "%"', v_item; end if;
    v_countries := array_append(v_countries, v_item);
  end loop;
  select array_agg(distinct c order by c) into v_countries from unnest(v_countries) c;

  for v_item in select btrim(x) from jsonb_array_elements_text(coalesce(p_rule->'ip_ranges', '[]'::jsonb)) x where btrim(x) <> '' loop
    begin
      v_ranges := array_append(v_ranges, v_item::inet::cidr);
    exception when others then
      begin
        v_ranges := array_append(v_ranges, v_item::cidr);
      exception when others then
        raise exception 'Not a network address or range: "%" (try 203.0.113.7 or 203.0.113.0/24)', v_item;
      end;
    end;
  end loop;

  if nullif(p_rule->>'hours_from', '') is not null or nullif(p_rule->>'hours_to', '') is not null then
    begin
      v_from := (p_rule->>'hours_from')::smallint;
      v_to := (p_rule->>'hours_to')::smallint;
    exception when others then raise exception 'Hours must be whole hours';
    end;
    if v_from is null or v_to is null or v_from not between 0 and 23 or v_to not between 1 and 24 or v_from = v_to then
      raise exception 'Office hours need a start (0-23) and a different end (1-24)';
    end if;
    select nullif(array_agg(distinct d::smallint order by d::smallint), '{}') into v_days
      from jsonb_array_elements_text(coalesce(p_rule->'days', '[]'::jsonb)) d;
    if v_days is not null and not (v_days <@ array[1,2,3,4,5,6,7]::smallint[]) then
      raise exception 'Days are 1 (Monday) to 7 (Sunday)';
    end if;
  end if;

  if v_countries is null and v_ranges is null and v_from is null then
    raise exception 'Choose at least one of: countries, network addresses, office hours';
  end if;

  if p_id is null then
    insert into security.login_rules (tenant_id, name, enabled, roles, countries, ip_ranges, hours_from, hours_to, days,
                                      time_zone, action, created_by, updated_by)
    values (p_tenant, v_name, v_enabled, v_roles, v_countries, v_ranges, v_from, v_to, v_days, v_tz, v_action,
            auth.uid(), auth.uid())
    returning id into v_id;
  else
    update security.login_rules
       set name = v_name, enabled = v_enabled, roles = v_roles, countries = v_countries, ip_ranges = v_ranges,
           hours_from = v_from, hours_to = v_to, days = v_days, time_zone = v_tz, action = v_action,
           updated_by = auth.uid(), updated_at = now()
     where tenant_id = p_tenant and id = p_id
    returning id into v_id;
    if v_id is null then raise exception 'Not found'; end if;
  end if;
  return jsonb_build_object('id', v_id);
end;
$function$;

create or replace function grc.login_rules_delete(p_tenant uuid, p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  delete from security.login_rules where tenant_id = p_tenant and id = p_id;
  if not found then raise exception 'Not found'; end if;
  return jsonb_build_object('deleted', p_id);
end;
$function$;

-- "What would happen if someone with this role signed in from here, at this time?" Writes nothing.
create or replace function grc.login_rules_test(
  p_tenant uuid, p_role text, p_country text default null, p_ip text default null, p_at timestamptz default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_ip inet;
begin
  perform security.require_role(p_tenant, array['owner', 'admin', 'compliance_officer']);
  if nullif(btrim(coalesce(p_ip, '')), '') is not null then
    begin
      v_ip := btrim(p_ip)::inet;
    exception when others then
      raise exception 'Not a network address: "%"', p_ip;
    end;
  end if;
  return security.login_rules_evaluate(p_tenant, nullif(btrim(coalesce(p_role, '')), ''), p_country, v_ip, coalesce(p_at, now()));
end;
$function$;

-- ---------------------------------------------------------------------------------------------------- enforcement

-- Server only ('guard' key). Called right after a successful sign-in with the address and country from the
-- server's own request headers. Checks every company the person belongs to with their role there, records
-- alerts and blocks, and answers block only when every one of those companies blocks.
create or replace function grc.login_rules_srv_enforce(
  p_key text, p_user uuid, p_ip text default null, p_country text default null, p_user_agent text default null,
  p_session uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  m record;
  v_ip inet;
  v_country text := nullif(upper(btrim(coalesce(p_country, ''))), '');
  v_email text;
  v_eval jsonb;
  v_companies int := 0;
  v_blocked int := 0;
  v_reasons jsonb := '[]'::jsonb;
  v_hits jsonb := '[]'::jsonb;
  v_hit jsonb;
  v_out boolean;
begin
  if sysadmin.server_key_check(p_key) is null then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_user is null then raise exception 'Say who signed in'; end if;
  begin
    v_ip := nullif(btrim(coalesce(p_ip, '')), '')::inet;
  exception when others then
    v_ip := null;
  end;
  if v_country is not null and v_country !~ '^[A-Z]{2}$' then v_country := null; end if;
  select u.email::text into v_email from auth.users u where u.id = p_user;

  -- First decide for every company, then record: whether the person is really signed out depends on all of them.
  for m in select tm.tenant_id, tm.role from public.tenant_members tm where tm.user_id = p_user loop
    v_companies := v_companies + 1;
    v_eval := security.login_rules_evaluate(m.tenant_id, m.role, v_country, v_ip, now());
    continue when v_eval->>'decision' = 'allow';
    if v_eval->>'decision' = 'block' then v_blocked := v_blocked + 1; end if;
    v_reasons := v_reasons || (v_eval->'reasons');
    v_hits := v_hits || jsonb_build_object('tenant', m.tenant_id, 'role', m.role, 'eval', v_eval);
  end loop;
  v_out := v_companies > 0 and v_blocked = v_companies;

  for v_hit in select x from jsonb_array_elements(v_hits) x loop
    v_eval := v_hit->'eval';
    insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
    values ((v_hit->>'tenant')::uuid, 'login_rule',
            case when v_eval->>'decision' = 'block' then 'high' else 'medium' end,
            p_user, v_email,
            case when v_eval->>'decision' = 'block' and v_out then 'Sign-in stopped by a login rule'
                 when v_eval->>'decision' = 'block' then 'Login rule would block, but another company let them in'
                 else 'Sign-in broke a login rule' end,
            'Signed in' || coalesce(' from ' || v_country, '') || coalesce(' at address ' || host(v_ip), '')
              || ' on ' || to_char(now() at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC as ' || (v_hit->>'role')
              || case when v_out then '. They were signed straight back out.'
                      when v_eval->>'decision' = 'block' then '. They also belong to another company that allows this sign-in, so it went ahead.'
                      else '. The sign-in went ahead.' end,
            (select string_agg(x, ' ') from jsonb_array_elements_text(v_eval->'reasons') x),
            jsonb_build_array(jsonb_build_object('source', 'security.login_rules', 'rules', v_eval->'rules',
              'country', v_country, 'ip', host(v_ip), 'device', left(coalesce(p_user_agent, ''), 120), 'at', now())),
            'login_rule:' || gen_random_uuid()::text, now());
  end loop;

  if v_out then
    insert into security.login_events (user_id, email, success, ip, country, user_agent, reason)
    values (p_user, v_email, false, v_ip, v_country, nullif(left(coalesce(p_user_agent, ''), 300), ''),
            'Blocked by a login rule');
    -- End the new session on the server too (its refresh token dies with it), so skipping the page's own
    -- sign-out does not keep the person in past the life of the current access token (about an hour).
    if p_session is not null then
      delete from auth.sessions where id = p_session and user_id = p_user;
    end if;
    return jsonb_build_object('decision', 'block', 'reasons', v_reasons);
  end if;
  return jsonb_build_object('decision', case when jsonb_array_length(v_reasons) > 0 then 'alert' else 'allow' end,
                            'reasons', v_reasons);
end;
$function$;

-- ---------------------------------------------------------------------------------------------------- grants

revoke all on function security.login_rules_evaluate(uuid, text, text, inet, timestamptz),
  grc.login_rules_list(uuid), grc.login_rules_save(uuid, bigint, jsonb), grc.login_rules_delete(uuid, bigint),
  grc.login_rules_test(uuid, text, text, text, timestamptz),
  grc.login_rules_srv_enforce(text, uuid, text, text, text, uuid)
  from public, anon, authenticated;
grant execute on function grc.login_rules_list(uuid), grc.login_rules_save(uuid, bigint, jsonb),
  grc.login_rules_delete(uuid, bigint), grc.login_rules_test(uuid, text, text, text, timestamptz) to authenticated;
-- Key-checked inside (like grc.threat_login_record), so the server route can call it with the public key.
grant execute on function grc.login_rules_srv_enforce(text, uuid, text, text, text, uuid) to anon, authenticated, service_role;

-- Let the 'guard' server key open the enforcer (server keys only open functions under their scopes, 3212/8454).
do $$
begin
  if to_regclass('sysadmin.server_keys') is not null then
    update sysadmin.server_keys
       set scopes = scopes || array['grc.login_rules_srv_']
     where name = 'guard' and not ('grc.login_rules_srv_' = any (scopes));
  end if;
end $$;

notify pgrst, 'reload schema';
