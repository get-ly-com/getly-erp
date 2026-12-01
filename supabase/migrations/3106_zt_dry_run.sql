-- 3106: Zero-trust security, part 7 of 7: dry run.
-- Runs the real functions as a real company owner inside a block that is always rolled back, so it leaves nothing
-- behind (no rows, no Vault secrets, no session settings). The migration fails if any check fails.
-- Replaces old 1667, which used made-up user ids (an FK violation) and printed results without checking them.
-- Skipped when no company has an owner yet.

do $$
declare
  v_tenant uuid;
  v_owner uuid;
  v_other_tenant uuid;
  v_fail text := '';
  v_res jsonb;
  v_bool boolean;
  v_secret bigint;
  v_old_hash text;
  v_new_hash text;
  v_vault uuid;
  v_plain text;
begin
  select tm.tenant_id, tm.user_id into v_tenant, v_owner
  from public.tenant_members tm
  where tm.role = 'owner'
  order by tm.created_at nulls last
  limit 1;
  if v_tenant is null then
    raise notice '3106: no company owner found, dry run skipped';
    return;
  end if;
  select t.id into v_other_tenant
  from public.tenants t
  where not exists (select 1 from public.tenant_members tm where tm.tenant_id = t.id and tm.user_id = v_owner)
  limit 1;
  v_other_tenant := coalesce(v_other_tenant, gen_random_uuid());

  begin
    perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);

    -- defaults install, and twice is harmless
    v_res := grc.zt_install_defaults(v_tenant);
    v_res := grc.zt_install_defaults(v_tenant);
    if jsonb_array_length(grc.zt_policies(v_tenant)) < 3 then v_fail := v_fail || ' defaults: policies missing;'; end if;

    -- the client cannot pretend to be a viewer to dodge (or trigger) role rules: the owner is evaluated as owner
    v_res := grc.zt_evaluate(v_tenant, 'customer', 'read', null,
      '{"user": {"role": "viewer"}, "resource": {"data_type": "customer", "contains_pii": true}}');
    if v_res ->> 'decision' <> 'allow' then v_fail := v_fail || ' evaluate: client role was trusted;'; end if;

    -- conditions are really matched
    perform grc.zt_save_policy(v_tenant, 'zt_dry_run_owner_high', '{"user.role": "owner", "resource.sensitivity": "high"}', 'deny', 1);
    v_res := grc.zt_evaluate(v_tenant, 'invoice', 'read', 123, '{"resource": {"sensitivity": "high"}}');
    if v_res ->> 'decision' <> 'deny' then v_fail := v_fail || ' evaluate: matching deny did not deny;'; end if;
    v_res := grc.zt_evaluate(v_tenant, 'invoice', 'read', 123, '{"resource": {"sensitivity": "low"}}');
    if v_res ->> 'decision' <> 'allow' then v_fail := v_fail || ' evaluate: non-matching deny still denied;'; end if;
    v_res := grc.zt_evaluate(v_tenant, 'invoice', 'export', null, '{"resource": {"row_count": 9000}}');
    if v_res ->> 'decision' <> 'alert' then v_fail := v_fail || ' evaluate: bulk export did not alert;'; end if;
    if (select count(*) from security.abac_request_log l where l.tenant_id = v_tenant and l.user_id = v_owner) < 4 then
      v_fail := v_fail || ' evaluate: decisions not logged for the caller;';
    end if;

    -- bad conditions are refused
    begin
      perform grc.zt_save_policy(v_tenant, 'zt_dry_run_bad', '{"user.role": {"like": "x"}}', 'deny');
      v_fail := v_fail || ' save_policy: unknown operator accepted;';
    exception when others then null;
    end;
    begin
      perform grc.zt_save_policy(v_tenant, 'zt_dry_run_empty', '{}', 'deny');
      v_fail := v_fail || ' save_policy: empty conditions accepted;';
    exception when others then null;
    end;

    -- a grant with no expiry date counts
    insert into security.permission_level (tenant_id, user_id, resource_type, approve_permission, granted_by)
    values (v_tenant, v_owner, 'zt_dry_run_type', true, v_owner);
    v_res := grc.zt_check_permission(v_tenant, 'zt_dry_run_type', 'approve');
    if not (v_res ->> 'has_permission')::boolean then v_fail := v_fail || ' check_permission: non-expiring grant ignored;'; end if;
    v_res := grc.zt_check_permission(v_tenant, 'zt_dry_run_type', 'execute');
    if (v_res ->> 'has_permission')::boolean then v_fail := v_fail || ' check_permission: wrong level granted;'; end if;

    -- self-approval hard guard
    if grc.zt_can_self_approve(v_tenant, 'payment') then v_fail := v_fail || ' self-approve: payment allowed;'; end if;

    -- another company's data is refused
    begin
      v_res := grc.zt_secrets(v_other_tenant);
      v_fail := v_fail || ' secrets: other company readable;';
    exception when insufficient_privilege then null;
    end;
    begin
      v_res := grc.zt_evaluate(v_other_tenant, 'invoice', 'read');
      v_fail := v_fail || ' evaluate: other company accepted;';
    exception when insufficient_privilege then null;
    end;

    -- secrets: stored in Vault, rotation replaces the value and moves the dates
    v_res := grc.zt_add_secret(v_tenant, 'zt-dry-run', 'api_key', 'test', 'sk_test_dryrun_value_one_123456');
    v_secret := (v_res ->> 'id')::bigint;
    select s.secret_hash, s.vault_secret_id into v_old_hash, v_vault from security.secrets_vault s where s.id = v_secret;
    update security.secrets_vault s set last_rotated_at = now() - interval '100 days', next_rotation_at = now() - interval '10 days' where s.id = v_secret;
    perform grc.zt_rotate_secret(v_tenant, v_secret, 'sk_test_dryrun_value_two_654321', 'scheduled');
    select s.secret_hash into v_new_hash from security.secrets_vault s
    where s.id = v_secret and s.next_rotation_at > now() + interval '80 days' and s.previous_key_hash = v_old_hash;
    if v_new_hash is null or v_new_hash = v_old_hash then v_fail := v_fail || ' rotate: register not updated;'; end if;
    select d.decrypted_secret into v_plain from vault.decrypted_secrets d where d.id = v_vault;
    if v_plain is distinct from 'sk_test_dryrun_value_two_654321' then v_fail := v_fail || ' rotate: Vault value not replaced;'; end if;
    if not exists (select 1 from security.secret_rotation_history h where h.secret_id = v_secret) then
      v_fail := v_fail || ' rotate: no history row;';
    end if;
    if (grc.zt_secrets(v_tenant) -> 'secrets') ::text like '%dryrun_value%' then
      v_fail := v_fail || ' secrets: value returned to the screen;';
    end if;

    -- fraud: points and action come from the rule; MFA is required
    perform security.record_fraud_event(v_tenant, v_owner, 'failed_login_attempts', '{"attempts": 6}');
    select (u.mfa_required_until > now()) into v_bool from security.user_fraud_risk u where u.tenant_id = v_tenant and u.user_id = v_owner;
    if not coalesce(v_bool, false) then v_fail := v_fail || ' fraud: mfa_required rule did not require MFA;'; end if;
    if not exists (select 1 from security.suspicious_activity s where s.tenant_id = v_tenant and s.user_id = v_owner
                   and s.risk_score = 40 and s.action_taken = 'mfa_required') then
      v_fail := v_fail || ' fraud: rule points/action not used;';
    end if;

    -- anomaly: a first-day bulk export is caught and does not become the baseline
    v_res := security.detect_behavior_anomaly(v_tenant, v_owner, 'export_data', 50000, 40);
    if not (v_res ->> 'is_anomaly')::boolean then v_fail := v_fail || ' anomaly: first bulk export not flagged;'; end if;
    if exists (select 1 from security.user_behavior_baseline b where b.tenant_id = v_tenant and b.user_id = v_owner
               and b.action_type = 'export_data' and b.typical_daily_count >= 50000) then
      v_fail := v_fail || ' anomaly: spike became the baseline;';
    end if;
    v_res := security.detect_behavior_anomaly(v_tenant, v_owner, 'export_data', 100, 1);
    if (v_res ->> 'is_anomaly')::boolean then v_fail := v_fail || ' anomaly: normal export flagged;'; end if;

    raise exception using errcode = 'ZTDRY', message = 'dry run finished';
  exception
    when sqlstate 'ZTDRY' then null;
    when others then v_fail := v_fail || ' unexpected error: ' || sqlerrm || ';';
  end;

  if v_fail <> '' then
    raise exception '3106 zero-trust dry run failed:%', v_fail;
  end if;
  raise notice '3106 zero-trust dry run passed (everything it wrote was rolled back)';
end;
$$;
