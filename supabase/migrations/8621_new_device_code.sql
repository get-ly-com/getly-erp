-- 8621: "Ask for a second code on a new device".
--
-- The browser keeps a random id (frontend/lib/supabase.ts) and sends it as x-erpjoy-device
-- on every call; only its sha256 is stored. A device becomes known for a person once a call
-- from it arrives with a verified second code (aal2). With the rule on, anyone but the owner
-- calling from an unknown device must verify a code first ('new_device' block).
-- Modes: off | audit (only records devices, blocks no one) | enforce.
-- Server paths (payment webhooks, SCIM, timers) already run as aal2 (4650), so never blocked.

alter table access.policy add column if not exists new_device_mode text not null default 'off';
do $$ begin
  alter table access.policy add constraint policy_new_device_mode_chk check (new_device_mode in ('off', 'audit', 'enforce'));
exception when duplicate_object then null; end $$;

create table if not exists identity.known_devices (
  user_id uuid not null,
  device_hash bytea not null,
  user_agent text,
  first_seen timestamptz not null default now(),
  last_seen timestamptz not null default now(),
  verified_at timestamptz,
  primary key (user_id, device_hash)
);
alter table identity.known_devices enable row level security;
revoke all on identity.known_devices from anon, authenticated, public;

-- sha256 of the caller's device id, or null when none was sent.
create or replace function identity.request_device()
returns bytea language plpgsql stable security definer set search_path to '' as $$
declare h json; v text;
begin
  begin h := nullif(current_setting('request.headers', true), '')::json; exception when others then return null; end;
  v := lower(btrim(coalesce(h ->> 'x-erpjoy-device', '')));
  if v !~ '^[a-f0-9]{32}$' then return null; end if;
  return extensions.digest(v, 'sha256');
end $$;

-- Remember the device; mark it verified when this call carries a second code.
create or replace function identity.device_note(p_hash bytea)
returns void language plpgsql security definer set search_path to '' as $$
declare v_aal2 boolean := coalesce((select auth.jwt()) ->> 'aal', 'aal1') = 'aal2'; v_ua text;
begin
  if p_hash is null or (select auth.uid()) is null or current_setting('transaction_read_only', true) = 'on' then return; end if;
  begin v_ua := left(nullif(current_setting('request.headers', true), '')::json ->> 'user-agent', 300); exception when others then v_ua := null; end;
  insert into identity.known_devices (user_id, device_hash, user_agent, verified_at)
    values ((select auth.uid()), p_hash, v_ua, case when v_aal2 then now() end)
  on conflict (user_id, device_hash) do update
    set last_seen = now(),
        verified_at = coalesce(identity.known_devices.verified_at, excluded.verified_at)
    where identity.known_devices.last_seen < now() - interval '5 minutes'
       or (identity.known_devices.verified_at is null and excluded.verified_at is not null);
exception when others then null;
end $$;

-- 'new_device' when the caller must verify a code first, else null.
create or replace function access.device_block(p_tenant uuid, p_role text)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_mode text; v_hash bytea; v_known boolean;
begin
  select new_device_mode into v_mode from access.policy where tenant_id = p_tenant;
  if coalesce(v_mode, 'off') = 'off' or (select auth.uid()) is null then return null; end if;
  v_hash := identity.request_device();
  perform identity.device_note(v_hash);
  if p_role = 'owner' then return null; end if;                                    -- owner never locked out
  if coalesce((select auth.jwt()) ->> 'aal', 'aal1') = 'aal2' then return null; end if;   -- code already given
  if coalesce(current_setting('request.headers', true), '') in ('', '{}') then return null; end if;   -- not an API call
  select exists (select 1 from identity.known_devices d where d.user_id = (select auth.uid())
                 and d.device_hash = v_hash and d.verified_at is not null) into v_known;
  if v_hash is not null and v_known then return null; end if;
  if v_mode = 'enforce' then return 'new_device'; end if;
  return null;
end $$;

create or replace function access.policy_block(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
DECLARE
  pol access.policy; v_role text; v_ip text; v_hdr text; v_hit boolean; v_entry text; v_hour int; v_tier_needs boolean;
  v_ipsso text;  -- 3390 ipsso
  v_dev text;    -- 8621 new device
BEGIN
  -- 3390 ipsso
  v_ipsso := access.ipsso_block(p_tenant);
  IF v_ipsso IS NOT NULL THEN RETURN v_ipsso; END IF;
  -- 3390 ipsso end
  SELECT * INTO pol FROM access.policy WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN NULL; END IF;
  v_role := access.base_role(p_tenant, (SELECT auth.uid()));
  IF v_role IS NULL THEN RETURN NULL; END IF;
  IF v_role <> 'owner' THEN
    IF pol.work_hours_from IS NOT NULL AND pol.work_hours_to IS NOT NULL THEN
      BEGIN v_hour := extract(hour FROM now() AT TIME ZONE pol.timezone)::int; EXCEPTION WHEN others THEN v_hour := NULL; END;
      IF v_hour IS NOT NULL AND pol.work_hours_to > pol.work_hours_from
         AND v_hour NOT BETWEEN pol.work_hours_from AND pol.work_hours_to - 1 THEN
        RETURN 'hours';
      END IF;
    END IF;
  END IF;
  -- 8621 new device
  v_dev := access.device_block(p_tenant, v_role);
  IF v_dev IS NOT NULL THEN RETURN v_dev; END IF;
  -- 8621 end
  IF pol.mfa_enforced THEN
    v_tier_needs := pol.mfa_everyone
      OR (v_role = 'owner' AND 'super_admin' = ANY (pol.mfa_tiers))
      OR (v_role = 'admin' AND 'admin' = ANY (pol.mfa_tiers))
      OR EXISTS (SELECT 1 FROM access.member_roles mr JOIN access.roles r ON r.id = mr.role_id
                 WHERE mr.tenant_id = p_tenant AND mr.user_id = (SELECT auth.uid())
                   AND (mr.valid_until IS NULL OR mr.valid_until > now())
                   AND (r.mfa_required OR r.tier = ANY (pol.mfa_tiers)));
    IF v_tier_needs AND coalesce((SELECT auth.jwt()) ->> 'aal', 'aal1') <> 'aal2' THEN
      RETURN 'mfa';
    END IF;
  END IF;
  RETURN NULL;
END;
$$;

create or replace function access.deny_message(p_tenant uuid, p_key text)
returns text language plpgsql stable security definer set search_path to '' as $$
DECLARE v_why text := access.policy_block(p_tenant); v_feature text := core.feature_of(split_part(p_key, '.', 1));
  v_life text := access.lifecycle_block(p_tenant, p_key);
BEGIN
  IF v_life IS NOT NULL THEN RETURN access.lifecycle_message(p_tenant, v_life); END IF;
  IF p_key IS NOT NULL AND NOT core.feature_allowed(p_tenant, v_feature) THEN
    RETURN format('%s is not included in your company''s plan. Contact ErpJoy to add it',
                  coalesce((SELECT f.name FROM sysadmin.econ_features f WHERE f.key = v_feature), v_feature));
  END IF;
  IF v_why IS NULL AND access.is_finance_key(p_key) THEN v_why := access.country_block(p_tenant, true); END IF;
  RETURN CASE v_why
    WHEN 'ip' THEN 'Your company only allows sign-ins from approved network addresses. Connect from the office network or ask an owner (Settings, Network access)'
    WHEN 'sso' THEN 'Your company requires single sign-on. Sign out, then use "Continue with SSO" on the sign-in page'
    WHEN 'country' THEN 'Your company only allows this from approved countries. Ask an owner if you are travelling (Access, Country rules)'
    WHEN 'new_device' THEN 'This is a new device. Your company asks for a second code first: enter it at /mfa, or set up two-step sign-in on the Security page'
    WHEN 'hours' THEN 'Your company only allows work during set hours (see Access)'
    WHEN 'mfa' THEN 'Two-step sign-in is required: set it up or verify your code on the Security page'
    ELSE format('Your access does not include %s (see Access)', p_key)
  END;
END;
$$;

-- Screen: the rule's mode and devices seen in the last 7 days for this company's people.
create or replace function public.access_device_rule(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform access.require_manager(p_tenant);
  return jsonb_build_object(
    'mode', coalesce((select new_device_mode from access.policy where tenant_id = p_tenant), 'off'),
    'devices', coalesce((select jsonb_agg(jsonb_build_object('email', u.email, 'browser', d.user_agent, 'first_seen', d.first_seen,
                          'last_seen', d.last_seen, 'verified', d.verified_at is not null) order by d.last_seen desc)
                  from (select d.* from identity.known_devices d
                          join public.tenant_members tm on tm.user_id = d.user_id and tm.tenant_id = p_tenant
                         where d.last_seen > now() - interval '7 days' order by d.last_seen desc limit 100) d
                  left join auth.users u on u.id = d.user_id), '[]'::jsonb));
end $$;

create or replace function public.access_device_rule_save(p_tenant uuid, p_mode text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_role text := access.base_role(p_tenant, auth.uid());
begin
  if v_role is null then raise exception 'Not found'; end if;
  if v_role <> 'owner' then raise exception 'Only an owner can change the new-device rule'; end if;
  if p_mode not in ('off', 'audit', 'enforce') then raise exception 'Mode must be off, audit or enforce'; end if;
  insert into access.policy (tenant_id) values (p_tenant) on conflict do nothing;
  update access.policy set new_device_mode = p_mode, updated_by = auth.uid(), updated_at = now() where tenant_id = p_tenant;
  perform access.log(p_tenant, 'new_device_rule_saved', null, null, jsonb_build_object('mode', p_mode));
  return jsonb_build_object('mode', p_mode);
end $$;

revoke all on function identity.request_device(), identity.device_note(bytea), access.device_block(uuid, text),
  public.access_device_rule(uuid), public.access_device_rule_save(uuid, text) from public, anon;
grant execute on function public.access_device_rule(uuid), public.access_device_rule_save(uuid, text) to authenticated;

-- Forget devices unused for a year.
create or replace function identity.known_devices_purge()
returns void language sql security definer set search_path to '' as $$
  delete from identity.known_devices where last_seen < now() - interval '365 days';
$$;
revoke all on function identity.known_devices_purge() from public, anon, authenticated;
select cron.schedule('known-devices-purge', '29 3 * * *', 'select identity.known_devices_purge()')
 where not exists (select 1 from cron.job where jobname = 'known-devices-purge');
