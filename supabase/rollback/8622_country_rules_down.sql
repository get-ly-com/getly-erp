-- Undo 8620: restore the 3390 versions of ipsso_block, gate, deny_message, require_network.
select cron.unschedule('country-events-purge') where exists (select 1 from cron.job where jobname = 'country-events-purge');

create or replace function access.ipsso_block(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_allow text[]; v_mode text; v_role text; v_ip inet;
begin
  if integrations.sso_blocks(p_tenant) then return 'sso'; end if;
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

create or replace function access.gate(p_tenant uuid, p_key text)
returns text language plpgsql stable security definer set search_path to '' as $$
DECLARE d jsonb; r jsonb; v_extra boolean := false;
BEGIN
  IF p_key IS NULL THEN RETURN 'base'; END IF;
  IF access.lifecycle_block(p_tenant, p_key) IS NOT NULL THEN RETURN 'deny'; END IF;
  IF NOT core.feature_allowed(p_tenant, split_part(p_key, '.', 1)) THEN RETURN 'deny'; END IF;
  IF access.ipsso_block(p_tenant) IS NOT NULL THEN RETURN 'deny'; END IF;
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
  v_life text := access.lifecycle_block(p_tenant, p_key);
BEGIN
  IF v_life IS NOT NULL THEN RETURN access.lifecycle_message(p_tenant, v_life); END IF;
  IF p_key IS NOT NULL AND NOT core.feature_allowed(p_tenant, v_feature) THEN
    RETURN format('%s is not included in your company''s plan. Contact ErpJoy to add it',
                  coalesce((SELECT f.name FROM sysadmin.econ_features f WHERE f.key = v_feature), v_feature));
  END IF;
  RETURN CASE v_why
    WHEN 'ip' THEN 'Your company only allows sign-ins from approved network addresses. Connect from the office network or ask an owner (Settings, Network access)'
    WHEN 'sso' THEN 'Your company requires single sign-on. Sign out, then use "Continue with SSO" on the sign-in page'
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
  if v_why in ('ip', 'sso') then raise exception '%', access.deny_message(p_tenant, null) using errcode = '42501'; end if;
end $$;

drop function if exists public.access_country_save(uuid, text[], text, text);
drop function if exists public.access_country_rules(uuid);
drop function if exists access.country_events_purge();
drop function if exists access.country_block(uuid, boolean);
drop function if exists access.is_finance_key(text);
drop function if exists access.country_note(uuid, text, text);
drop function if exists access.request_country();
drop table if exists access.country_events;
alter table access.policy drop constraint if exists policy_country_mode_chk, drop constraint if exists policy_country_scope_chk,
  drop column if exists country_allow, drop column if exists country_mode, drop column if exists country_scope, drop column if exists country_changed_at;
