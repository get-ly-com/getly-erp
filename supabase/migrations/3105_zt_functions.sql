-- 3105: Zero-trust security, part 6 of 7: the functions.
--
-- Screens call grc.zt_* (grc is already exposed to the API) through lib/db rpc('grc', ...), which adds p_tenant.
-- Every grc.zt_* function checks the caller's role in that tenant with security.require_role, and takes the user
-- from auth.uid(), never from an argument (the old build trusted p_tenant_id / p_user_id from the browser, which
-- read them from user_metadata that users can edit).
--   members:            zt_evaluate, zt_check_permission (self), zt_can_self_approve, zt_permissions (own rows)
--   owner/admin:        zt_policies, zt_save_policy, zt_permissions (all), zt_check_permission (others),
--                       zt_secrets, zt_add_secret, zt_rotate_secret, zt_resolve_activity
--   owner/admin/compliance_officer: zt_request_log, zt_fraud_overview, zt_anomalies
--   owner:              zt_install_defaults
-- security.record_fraud_event and security.detect_behavior_anomaly are server side only (service_role): they
-- write risk for a named user, so a browser must not be able to call them.
--
-- Fixes from review: real condition matching; the caller's real role overrides any user.role the client sends;
-- check_permission uses FOUND (a record "IS NOT NULL" was false whenever expires_at was null); risk points come
-- from the rule, the 24-hour score ages out, and rule actions set MFA / flags; a new user's first volume no longer
-- becomes their baseline; rotation really replaces the Vault value and updates the dates.
--
-- Additive only. Undo: supabase/rollback/3100_3106_zero_trust_down.sql

-- ---------------------------------------------------------------- policies

create or replace function grc.zt_policies(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  return coalesce((
    select jsonb_agg(to_jsonb(p) order by p.priority, p.id)
    from security.abac_policy p
    where p.tenant_id = p_tenant
  ), '[]'::jsonb);
end;
$function$;

create or replace function grc.zt_save_policy(
  p_tenant uuid,
  p_name text,
  p_conditions jsonb,
  p_action text,
  p_priority int default 50,
  p_description text default null,
  p_active boolean default true,
  p_id bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_row security.abac_policy;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  if coalesce(trim(p_name), '') = '' then raise exception 'Give the policy a name'; end if;
  if p_action not in ('allow', 'deny', 'alert') then raise exception 'Action must be allow, deny or alert'; end if;
  perform security.abac_check_conditions(p_conditions);

  if p_id is null then
    insert into security.abac_policy (tenant_id, policy_name, description, conditions, action, priority, is_active, created_by)
    values (p_tenant, trim(p_name), p_description, p_conditions, p_action, coalesce(p_priority, 50), coalesce(p_active, true), auth.uid())
    returning * into v_row;
  else
    update security.abac_policy p
    set policy_name = trim(p_name), description = p_description, conditions = p_conditions, action = p_action,
        priority = coalesce(p_priority, p.priority), is_active = coalesce(p_active, p.is_active), updated_at = now()
    where p.id = p_id and p.tenant_id = p_tenant
    returning * into v_row;
    if not found then raise exception 'Policy not found'; end if;
  end if;
  return to_jsonb(v_row);
end;
$function$;

-- Decide one access request for the caller and log it.
-- Policies run in priority order. Alert matches are recorded and evaluation goes on; the first allow or deny match
-- stops. Result: deny if a deny matched, else alert if any alert matched, else allow.
-- user.id, user.role, action, resource.type and time.hour / time.dow (UTC) are set here and override the client.
create or replace function grc.zt_evaluate(
  p_tenant uuid,
  p_resource_type text,
  p_action text,
  p_resource_id bigint default null,
  p_attributes jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_role text;
  v_attrs jsonb;
  v_part jsonb;
  v_pol record;
  v_decision text := 'allow';
  v_reason text;
  v_evaluated jsonb := '[]'::jsonb;
begin
  v_role := security.require_role(p_tenant);
  if coalesce(trim(p_resource_type), '') = '' or coalesce(trim(p_action), '') = '' then
    raise exception 'Resource type and action are required';
  end if;

  v_attrs := case when jsonb_typeof(p_attributes) = 'object' then p_attributes else '{}'::jsonb end;
  v_part := case when jsonb_typeof(v_attrs -> 'user') = 'object' then v_attrs -> 'user' else '{}'::jsonb end;
  v_attrs := jsonb_set(v_attrs, '{user}', v_part || jsonb_build_object('id', auth.uid(), 'role', v_role));
  v_part := case when jsonb_typeof(v_attrs -> 'resource') = 'object' then v_attrs -> 'resource' else '{}'::jsonb end;
  v_attrs := jsonb_set(v_attrs, '{resource}', v_part || jsonb_build_object('type', p_resource_type, 'id', p_resource_id));
  v_part := case when jsonb_typeof(v_attrs -> 'time') = 'object' then v_attrs -> 'time' else '{}'::jsonb end;
  v_attrs := jsonb_set(v_attrs, '{time}', v_part || jsonb_build_object(
    'hour', extract(hour from now() at time zone 'UTC')::int,
    'dow', extract(isodow from now() at time zone 'UTC')::int));
  v_attrs := v_attrs || jsonb_build_object('action', p_action);

  for v_pol in
    select p.id, p.policy_name, p.conditions, p.action
    from security.abac_policy p
    where p.tenant_id = p_tenant and p.is_active
    order by p.priority, p.id
  loop
    if security.abac_match(v_pol.conditions, v_attrs) then
      v_evaluated := v_evaluated || jsonb_build_array(jsonb_build_object(
        'policy_id', v_pol.id, 'policy_name', v_pol.policy_name, 'action', v_pol.action));
      if v_pol.action = 'alert' then
        v_decision := 'alert';
      elsif v_pol.action = 'deny' then
        v_decision := 'deny';
        v_reason := 'Denied by policy "' || v_pol.policy_name || '"';
        exit;
      else
        exit;  -- allow: stop here, keeping any alert already matched
      end if;
    end if;
  end loop;

  insert into security.abac_request_log (
    tenant_id, user_id, resource_type, resource_id, action,
    request_attributes, evaluated_policies, final_decision, denial_reason, ip_address
  ) values (
    p_tenant, auth.uid(), p_resource_type, p_resource_id, p_action,
    v_attrs, v_evaluated, v_decision, v_reason, security.request_ip()
  );

  return jsonb_build_object('decision', v_decision, 'denial_reason', v_reason, 'evaluated_policies', v_evaluated);
end;
$function$;

create or replace function grc.zt_request_log(p_tenant uuid, p_limit int default 500)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
begin
  perform security.require_role(p_tenant, array['owner', 'admin', 'compliance_officer']);
  return coalesce((
    select jsonb_agg(to_jsonb(l) order by l.created_at desc)
    from (
      select r.* from security.abac_request_log r
      where r.tenant_id = p_tenant
      order by r.created_at desc
      limit least(greatest(coalesce(p_limit, 500), 1), 2000)
    ) l
  ), '[]'::jsonb);
end;
$function$;

-- ---------------------------------------------------------------- permission levels

-- Owners and admins see every grant; other members see only their own. Approval chains are visible to all members.
create or replace function grc.zt_permissions(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_role text;
begin
  v_role := security.require_role(p_tenant);
  return jsonb_build_object(
    'permissions', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.resource_type, p.id)
      from security.permission_level p
      where p.tenant_id = p_tenant and (v_role in ('owner', 'admin') or p.user_id = auth.uid())
    ), '[]'::jsonb),
    'chains', coalesce((
      select jsonb_agg(to_jsonb(c) order by c.resource_type, c.level)
      from security.approval_chain c
      where c.tenant_id = p_tenant
    ), '[]'::jsonb)
  );
end;
$function$;

-- Does p_user (default: the caller) hold p_level on p_resource_type? A grant for the exact record wins over a
-- blanket grant (resource_id null). Checking someone else needs owner or admin.
create or replace function grc.zt_check_permission(
  p_tenant uuid,
  p_resource_type text,
  p_level text,
  p_user uuid default null,
  p_resource_id bigint default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_user uuid := coalesce(p_user, auth.uid());
  v_has boolean := false;
  v_expires timestamptz;
begin
  if v_user = auth.uid() then
    perform security.require_role(p_tenant);
  else
    perform security.require_role(p_tenant, array['owner', 'admin']);
  end if;
  if p_level not in ('read', 'prepare', 'execute', 'approve') then
    raise exception 'Level must be read, prepare, execute or approve';
  end if;

  select case p_level
           when 'read' then p.read_permission
           when 'prepare' then p.prepare_permission
           when 'execute' then p.execute_permission
           when 'approve' then p.approve_permission
         end,
         p.expires_at
    into v_has, v_expires
  from security.permission_level p
  where p.tenant_id = p_tenant
    and p.user_id = v_user
    and p.resource_type = p_resource_type
    and p.is_active
    and (p.expires_at is null or p.expires_at > now())
    and (p.resource_id is null or p.resource_id = p_resource_id)
  order by (p.resource_id is null)  -- exact record first
  limit 1;

  if not found then
    v_has := false;
    v_expires := null;
  end if;

  return jsonb_build_object('has_permission', coalesce(v_has, false), 'permission_level', p_level, 'expires_at', v_expires);
end;
$function$;

-- Self-approval is never allowed for payments, payroll, tax filings and contracts; for other types only when every
-- active execute-level chain for that type allows it.
create or replace function grc.zt_can_self_approve(p_tenant uuid, p_resource_type text)
returns boolean
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_allowed boolean;
begin
  perform security.require_role(p_tenant);
  if p_resource_type in ('payment', 'payroll', 'tax_filing', 'contract') then
    return false;
  end if;
  select bool_and(c.can_self_approve) into v_allowed
  from security.approval_chain c
  where c.tenant_id = p_tenant and c.resource_type = p_resource_type and c.level = 'execute' and c.is_active;
  return coalesce(v_allowed, false);
end;
$function$;

-- ---------------------------------------------------------------- fraud

-- Server side only. Risk points and action come from the tenant's rule for the pattern (25 points, log, when there
-- is no active rule). The user's score is the sum over the last 24 hours. Rule action mfa_required, or a 24-hour
-- score over 80, requires MFA for 24 hours; action block, or a score over 90, flags the user for review.
create or replace function security.record_fraud_event(
  p_tenant uuid,
  p_user uuid,
  p_pattern_type text,
  p_evidence jsonb default '{}'::jsonb
)
returns bigint
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_rule security.fraud_detection_rule;
  v_points int := 25;
  v_action text := 'logged';
  v_id bigint;
  v_total int;
  v_count int;
begin
  if not exists (select 1 from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = p_user) then
    raise exception 'User is not a member of this company';
  end if;

  select * into v_rule
  from security.fraud_detection_rule r
  where r.tenant_id = p_tenant and r.pattern_type = p_pattern_type and r.is_active;
  if found then
    v_points := v_rule.risk_score_points;
    v_action := case v_rule.action
                  when 'log' then 'logged'
                  when 'alert' then 'alerted'
                  when 'mfa_required' then 'mfa_required'
                  when 'block' then 'blocked'
                end;
  end if;

  insert into security.suspicious_activity (tenant_id, user_id, rule_id, pattern_type, risk_score, evidence, action_taken)
  values (p_tenant, p_user, v_rule.id, p_pattern_type, v_points, coalesce(p_evidence, '{}'::jsonb), v_action)
  returning id into v_id;

  select least(coalesce(sum(s.risk_score), 0), 100)::int, count(*)::int into v_total, v_count
  from security.suspicious_activity s
  where s.tenant_id = p_tenant and s.user_id = p_user and s.created_at > now() - interval '24 hours';

  insert into security.user_fraud_risk as u (
    tenant_id, user_id, total_risk_score, incident_count, last_incident_at, mfa_required_until, is_flagged, flagged_reason
  ) values (
    p_tenant, p_user, v_total, v_count, now(),
    case when v_action in ('mfa_required', 'blocked') or v_total > 80 then now() + interval '24 hours' end,
    v_action = 'blocked' or v_total > 90,
    case when v_action = 'blocked' then 'Blocked by rule ' || p_pattern_type
         when v_total > 90 then 'Risk score over 90 in 24 hours' end
  )
  on conflict (tenant_id, user_id) do update set
    total_risk_score = excluded.total_risk_score,
    incident_count = excluded.incident_count,
    last_incident_at = excluded.last_incident_at,
    mfa_required_until = greatest(u.mfa_required_until, excluded.mfa_required_until),
    is_flagged = u.is_flagged or excluded.is_flagged,
    flagged_reason = coalesce(excluded.flagged_reason, u.flagged_reason),
    updated_at = now();

  return v_id;
end;
$function$;

create or replace function grc.zt_fraud_overview(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
begin
  perform security.require_role(p_tenant, array['owner', 'admin', 'compliance_officer']);
  return jsonb_build_object(
    'activities', coalesce((
      select jsonb_agg(to_jsonb(a) order by a.created_at desc)
      from (
        select s.* from security.suspicious_activity s
        where s.tenant_id = p_tenant
        order by s.created_at desc
        limit 50
      ) a
    ), '[]'::jsonb),
    -- live 24-hour score, so incidents age out even when no new event arrives
    'risk_users', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.total_risk_score desc)
      from (
        select u.user_id,
               least(coalesce(sum(s.risk_score), 0), 100)::int as total_risk_score,
               count(s.id)::int as incident_count,
               u.last_incident_at,
               u.mfa_required_until,
               u.is_flagged,
               u.flagged_reason
        from security.user_fraud_risk u
        left join security.suspicious_activity s
          on s.tenant_id = u.tenant_id and s.user_id = u.user_id and s.created_at > now() - interval '24 hours'
        where u.tenant_id = p_tenant
        group by u.user_id, u.last_incident_at, u.mfa_required_until, u.is_flagged, u.flagged_reason
      ) x
    ), '[]'::jsonb)
  );
end;
$function$;

-- Owner/admin marks an incident confirmed or disputed. Nobody resolves their own incident.
create or replace function grc.zt_resolve_activity(p_tenant uuid, p_id bigint, p_response text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_row security.suspicious_activity;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  if p_response not in ('confirmed', 'disputed') then raise exception 'Response must be confirmed or disputed'; end if;
  select * into v_row from security.suspicious_activity s where s.id = p_id and s.tenant_id = p_tenant for update;
  if not found then raise exception 'Incident not found'; end if;
  if v_row.user_id = auth.uid() then
    raise exception 'Someone else must review your own incident' using errcode = '42501';
  end if;
  update security.suspicious_activity s
  set user_response = p_response, resolved_by = auth.uid(), resolved_at = now(), updated_at = now()
  where s.id = p_id
  returning * into v_row;
  return to_jsonb(v_row);
end;
$function$;

-- ---------------------------------------------------------------- behaviour anomalies

-- Server side only. While a baseline has fewer than 5 normal samples it is learning: a count over the tenant's
-- bulk_export (export_data) or mass_data_access (other actions) threshold, default 5,000, is an anomaly. After that,
-- a count over typical x multiplier is. Access outside typical hours (when set, UTC) is an anomaly too.
-- Only normal samples are folded into the baseline, so a spike never becomes the new normal.
create or replace function security.detect_behavior_anomaly(
  p_tenant uuid,
  p_user uuid,
  p_action_type text,
  p_actual_count int,
  p_actual_data_size_mb numeric default 0
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_base security.user_behavior_baseline;
  v_ceiling int;
  v_hour int := extract(hour from now() at time zone 'UTC')::int;
  v_outside boolean := false;
  v_deviation int;
  v_score int := 0;
  v_reasons text[] := '{}';
  v_n int;
begin
  if not exists (select 1 from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = p_user) then
    raise exception 'User is not a member of this company';
  end if;
  if p_actual_count is null or p_actual_count < 0 then raise exception 'Count must be zero or more'; end if;

  insert into security.user_behavior_baseline (tenant_id, user_id, action_type)
  values (p_tenant, p_user, p_action_type)
  on conflict (tenant_id, user_id, action_type) do nothing;

  select * into v_base
  from security.user_behavior_baseline b
  where b.tenant_id = p_tenant and b.user_id = p_user and b.action_type = p_action_type
  for update;

  select r.threshold_value into v_ceiling
  from security.fraud_detection_rule r
  where r.tenant_id = p_tenant and r.is_active and r.threshold_value is not null
    and r.pattern_type = case when p_action_type = 'export_data' then 'bulk_export' else 'mass_data_access' end;
  v_ceiling := coalesce(v_ceiling, 5000);

  v_deviation := round(((p_actual_count - v_base.typical_daily_count)::numeric / greatest(v_base.typical_daily_count, 1)) * 100);

  if v_base.samples < 5 or v_base.typical_daily_count = 0 then
    if p_actual_count > v_ceiling then
      v_score := 60;
      v_reasons := v_reasons || ('volume_over_threshold: ' || p_actual_count || ' > ' || v_ceiling);
    end if;
  elsif p_actual_count > v_base.typical_daily_count * v_base.anomaly_threshold_multiplier then
    v_score := 60;
    v_reasons := v_reasons || ('volume_spike: ' || v_deviation || '%');
  end if;

  if v_base.typical_hour_start is not null and v_base.typical_hour_end is not null
     and (v_hour < v_base.typical_hour_start or v_hour >= v_base.typical_hour_end) then
    v_outside := true;
    v_score := least(v_score + 40, 100);
    v_reasons := v_reasons || 'off_hours_access'::text;
  end if;

  if v_score > 0 then
    insert into security.user_behavior_anomaly (
      tenant_id, user_id, action_type, baseline_typical_count, actual_count, deviation_percent,
      expected_time_range, actual_time, is_outside_hours,
      expected_data_size_mb, actual_data_size_mb, anomaly_score, anomaly_reason, action_taken
    ) values (
      p_tenant, p_user, p_action_type, v_base.typical_daily_count, p_actual_count, v_deviation,
      case when v_base.typical_hour_start is not null then v_base.typical_hour_start || ':00-' || v_base.typical_hour_end || ':00 UTC' end,
      now(), v_outside,
      v_base.typical_daily_data_mb, p_actual_data_size_mb, v_score, array_to_string(v_reasons, '; '),
      case when v_score >= 60 then 'alerted' else 'logged' end
    );
  else
    -- running mean over at most the last 30 normal samples
    v_n := least(v_base.samples, 29);
    update security.user_behavior_baseline b
    set typical_daily_count = round((b.typical_daily_count * v_n + p_actual_count)::numeric / (v_n + 1)),
        typical_daily_data_mb = round((b.typical_daily_data_mb * v_n + coalesce(p_actual_data_size_mb, 0)) / (v_n + 1), 2),
        samples = b.samples + 1,
        last_updated_at = now()
    where b.id = v_base.id;
  end if;

  return jsonb_build_object(
    'is_anomaly', v_score > 0,
    'deviation_percent', v_deviation,
    'anomaly_score', v_score,
    'reason', array_to_string(v_reasons, '; '),
    'learning', v_base.samples < 5
  );
end;
$function$;

create or replace function grc.zt_anomalies(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
begin
  perform security.require_role(p_tenant, array['owner', 'admin', 'compliance_officer']);
  return jsonb_build_object(
    'anomalies', coalesce((
      select jsonb_agg(to_jsonb(a) order by a.created_at desc)
      from (
        select x.* from security.user_behavior_anomaly x
        where x.tenant_id = p_tenant
        order by x.created_at desc
        limit 100
      ) a
    ), '[]'::jsonb),
    'baselines', coalesce((
      select jsonb_agg(to_jsonb(b) order by b.user_id, b.action_type)
      from security.user_behavior_baseline b
      where b.tenant_id = p_tenant
    ), '[]'::jsonb)
  );
end;
$function$;

-- ---------------------------------------------------------------- secrets

-- Metadata and the last 50 access-log rows. Never returns a secret value.
create or replace function grc.zt_secrets(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  return jsonb_build_object(
    'secrets', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', s.id, 'service_name', s.service_name, 'secret_type', s.secret_type, 'key_prefix', s.key_prefix,
        'environment', s.environment, 'rotation_schedule_days', s.rotation_schedule_days,
        'last_rotated_at', s.last_rotated_at, 'next_rotation_at', s.next_rotation_at, 'is_active', s.is_active,
        'days_until_rotation', floor(extract(epoch from (s.next_rotation_at - now())) / 86400)::int
      ) order by s.next_rotation_at)
      from security.secrets_vault s
      where s.tenant_id = p_tenant
    ), '[]'::jsonb),
    'access_log', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', l.id, 'service_name', s.service_name, 'environment', s.environment, 'action', l.action,
        'reason', l.reason, 'user_id', l.user_id, 'success', l.success, 'created_at', l.created_at
      ) order by l.created_at desc)
      from (
        select x.* from security.secret_access_log x
        where x.tenant_id = p_tenant
        order by x.created_at desc
        limit 50
      ) l
      join security.secrets_vault s on s.id = l.secret_id
    ), '[]'::jsonb)
  );
end;
$function$;

-- Short display prefix: the provider prefix up to the last _ or . in the first 8 characters (sk_live_, SG.),
-- else the first 3 characters. Never more than 8 characters of the value.
create or replace function security.secret_display_prefix(p_value text)
returns text
language sql
immutable
set search_path to ''
as $function$
  select coalesce(substring(left(p_value, 8) from '^(.*[_.])'), left(p_value, 3));
$function$;

create or replace function grc.zt_add_secret(
  p_tenant uuid,
  p_service_name text,
  p_secret_type text,
  p_environment text,
  p_value text,
  p_rotation_days int default 90
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_hash text;
  v_vault uuid;
  v_id bigint;
  v_service text := lower(trim(p_service_name));
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  if coalesce(length(p_value), 0) < 8 then raise exception 'That secret looks too short'; end if;
  v_hash := encode(extensions.digest(p_value, 'sha256'), 'hex');
  if exists (select 1 from security.secrets_vault s where s.tenant_id = p_tenant and s.secret_hash = v_hash) then
    raise exception 'This value is already stored for another service; give each service its own key';
  end if;

  v_vault := vault.create_secret(
    p_value,
    'zt:' || p_tenant || ':' || v_service || ':' || p_secret_type || ':' || p_environment || ':' || gen_random_uuid(),
    'Zero-trust secrets register'
  );

  insert into security.secrets_vault (
    tenant_id, service_name, secret_type, vault_secret_id, secret_hash, key_prefix, environment,
    rotation_schedule_days, last_rotated_at, next_rotation_at, created_by
  ) values (
    p_tenant, v_service, p_secret_type, v_vault, v_hash, security.secret_display_prefix(p_value), p_environment,
    coalesce(p_rotation_days, 90), now(), now() + make_interval(days => coalesce(p_rotation_days, 90)), auth.uid()
  )
  returning id into v_id;

  insert into security.secret_access_log (tenant_id, secret_id, user_id, action, reason, ip_address)
  values (p_tenant, v_id, auth.uid(), 'create', null, security.request_ip());

  return jsonb_build_object('id', v_id);
end;
$function$;

-- Replaces the stored value in Vault, moves the dates on and records history. Revoking the old key at the
-- provider is still the owner's job; this cannot reach the provider.
create or replace function grc.zt_rotate_secret(
  p_tenant uuid,
  p_secret_id bigint,
  p_new_value text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_row security.secrets_vault;
  v_hash text;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  if p_reason not in ('scheduled', 'compromise_suspected', 'employee_departure', 'manual') then
    raise exception 'Pick a rotation reason';
  end if;
  if coalesce(length(p_new_value), 0) < 8 then raise exception 'That secret looks too short'; end if;

  select * into v_row from security.secrets_vault s where s.id = p_secret_id and s.tenant_id = p_tenant for update;
  if not found then raise exception 'Secret not found'; end if;

  v_hash := encode(extensions.digest(p_new_value, 'sha256'), 'hex');
  if v_hash = v_row.secret_hash then raise exception 'The new value is the same as the current one'; end if;
  if exists (select 1 from security.secrets_vault s where s.tenant_id = p_tenant and s.secret_hash = v_hash) then
    raise exception 'This value is already stored for another service';
  end if;

  perform vault.update_secret(v_row.vault_secret_id, p_new_value);

  update security.secrets_vault s
  set previous_key_hash = s.secret_hash,
      secret_hash = v_hash,
      key_prefix = security.secret_display_prefix(p_new_value),
      last_rotated_at = now(),
      next_rotation_at = now() + make_interval(days => s.rotation_schedule_days),
      updated_at = now()
  where s.id = v_row.id;

  insert into security.secret_rotation_history (tenant_id, secret_id, old_secret_hash, new_secret_hash, rotated_by, rotation_reason)
  values (p_tenant, v_row.id, v_row.secret_hash, v_hash, auth.uid(), p_reason);

  insert into security.secret_access_log (tenant_id, secret_id, user_id, action, reason, ip_address)
  values (p_tenant, v_row.id, auth.uid(), 'rotate', p_reason, security.request_ip());

  return jsonb_build_object('id', v_row.id, 'next_rotation_at', now() + make_interval(days => v_row.rotation_schedule_days));
end;
$function$;

-- ---------------------------------------------------------------- defaults

-- Owner installs the starter rules for their company. Safe to run again (existing rows are kept).
-- The after-hours policy is installed switched off: hours are UTC, so the owner should adjust it first.
create or replace function grc.zt_install_defaults(p_tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_policies int;
  v_chains int;
  v_rules int;
begin
  perform security.require_role(p_tenant, array['owner']);

  insert into security.abac_policy (tenant_id, policy_name, description, conditions, action, priority, is_active, created_by)
  values
    (p_tenant, 'deny_after_hours_high_sensitivity',
     'Accountants cannot open high-sensitivity records outside 06:00-18:00 UTC (adjust the hours, then switch on)',
     '{"user.role": "accountant", "resource.sensitivity": "high", "time.hour": {"outside": [6, 18]}}', 'deny', 10, false, auth.uid()),
    (p_tenant, 'deny_viewer_customer_pii',
     'Viewers cannot read customer records that contain personal data',
     '{"user.role": "viewer", "resource.data_type": "customer", "resource.contains_pii": true}', 'deny', 15, true, auth.uid()),
    (p_tenant, 'alert_bulk_export',
     'Alert when an export is over 5,000 rows',
     '{"action": "export", "resource.row_count": {"gt": 5000}}', 'alert', 20, true, auth.uid())
  on conflict (tenant_id, policy_name) do nothing;
  get diagnostics v_policies = row_count;

  insert into security.approval_chain (tenant_id, resource_type, level, required_role, min_approval_count, can_self_approve, time_limit_hours)
  values
    (p_tenant, 'payment', 'execute', 'owner', 1, false, 4),
    (p_tenant, 'payroll', 'execute', 'owner', 1, false, 24),
    (p_tenant, 'contract', 'execute', 'owner', 1, false, 48)
  on conflict (tenant_id, resource_type, level, required_role) do nothing;
  get diagnostics v_chains = row_count;

  insert into security.fraud_detection_rule (tenant_id, rule_name, pattern_type, threshold_value, threshold_time_window_seconds, risk_score_points, action)
  values
    (p_tenant, 'Login from new geographic location', 'login_new_location', 1, 86400, 30, 'log'),
    (p_tenant, 'Bulk export high volume', 'bulk_export', 5000, 60, 50, 'alert'),
    (p_tenant, 'Failed login attempts', 'failed_login_attempts', 5, 600, 40, 'mfa_required'),
    (p_tenant, 'Permission escalation attempt', 'permission_escalation', 1, 3600, 60, 'alert')
  on conflict (tenant_id, pattern_type) do nothing;
  get diagnostics v_rules = row_count;

  return jsonb_build_object('policies_added', v_policies, 'chains_added', v_chains, 'rules_added', v_rules);
end;
$function$;

-- ---------------------------------------------------------------- grants

revoke all on function grc.zt_policies(uuid) from public, anon;
revoke all on function grc.zt_save_policy(uuid, text, jsonb, text, int, text, boolean, bigint) from public, anon;
revoke all on function grc.zt_evaluate(uuid, text, text, bigint, jsonb) from public, anon;
revoke all on function grc.zt_request_log(uuid, int) from public, anon;
revoke all on function grc.zt_permissions(uuid) from public, anon;
revoke all on function grc.zt_check_permission(uuid, text, text, uuid, bigint) from public, anon;
revoke all on function grc.zt_can_self_approve(uuid, text) from public, anon;
revoke all on function grc.zt_fraud_overview(uuid) from public, anon;
revoke all on function grc.zt_resolve_activity(uuid, bigint, text) from public, anon;
revoke all on function grc.zt_anomalies(uuid) from public, anon;
revoke all on function grc.zt_secrets(uuid) from public, anon;
revoke all on function grc.zt_add_secret(uuid, text, text, text, text, int) from public, anon;
revoke all on function grc.zt_rotate_secret(uuid, bigint, text, text) from public, anon;
revoke all on function grc.zt_install_defaults(uuid) from public, anon;

grant execute on function grc.zt_policies(uuid) to authenticated;
grant execute on function grc.zt_save_policy(uuid, text, jsonb, text, int, text, boolean, bigint) to authenticated;
grant execute on function grc.zt_evaluate(uuid, text, text, bigint, jsonb) to authenticated;
grant execute on function grc.zt_request_log(uuid, int) to authenticated;
grant execute on function grc.zt_permissions(uuid) to authenticated;
grant execute on function grc.zt_check_permission(uuid, text, text, uuid, bigint) to authenticated;
grant execute on function grc.zt_can_self_approve(uuid, text) to authenticated;
grant execute on function grc.zt_fraud_overview(uuid) to authenticated;
grant execute on function grc.zt_resolve_activity(uuid, bigint, text) to authenticated;
grant execute on function grc.zt_anomalies(uuid) to authenticated;
grant execute on function grc.zt_secrets(uuid) to authenticated;
grant execute on function grc.zt_add_secret(uuid, text, text, text, text, int) to authenticated;
grant execute on function grc.zt_rotate_secret(uuid, bigint, text, text) to authenticated;
grant execute on function grc.zt_install_defaults(uuid) to authenticated;

-- server side only
revoke all on function security.record_fraud_event(uuid, uuid, text, jsonb) from public, anon, authenticated;
revoke all on function security.detect_behavior_anomaly(uuid, uuid, text, int, numeric) from public, anon, authenticated;
revoke all on function security.secret_display_prefix(text) from public, anon, authenticated;
grant usage on schema security to service_role;
grant execute on function security.record_fraud_event(uuid, uuid, text, jsonb) to service_role;
grant execute on function security.detect_behavior_anomaly(uuid, uuid, text, int, numeric) to service_role;

notify pgrst, 'reload schema';
