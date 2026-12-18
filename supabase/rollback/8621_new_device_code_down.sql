-- Undo 8621: restore policy_block (3390 form) and deny_message (8620 form).
select cron.unschedule('known-devices-purge') where exists (select 1 from cron.job where jobname = 'known-devices-purge');

CREATE OR REPLACE FUNCTION access.policy_block(p_tenant uuid)
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  pol access.policy; v_role text; v_ip text; v_hdr text; v_hit boolean; v_entry text; v_hour int; v_tier_needs boolean;
  v_ipsso text;
BEGIN
  v_ipsso := access.ipsso_block(p_tenant);
  IF v_ipsso IS NOT NULL THEN RETURN v_ipsso; END IF;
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
$function$;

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
    WHEN 'hours' THEN 'Your company only allows work during set hours (see Access)'
    WHEN 'mfa' THEN 'Two-step sign-in is required: set it up or verify your code on the Security page'
    ELSE format('Your access does not include %s (see Access)', p_key)
  END;
END;
$$;

drop function if exists public.access_device_rule_save(uuid, text);
drop function if exists public.access_device_rule(uuid);
drop function if exists access.device_block(uuid, text);
drop function if exists identity.device_note(bytea);
drop function if exists identity.request_device();
drop function if exists identity.known_devices_purge();
drop table if exists identity.known_devices;
alter table access.policy drop constraint if exists policy_new_device_mode_chk, drop column if exists new_device_mode;
