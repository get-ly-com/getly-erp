-- 1765: Industry DNA - RPC Functions (Phase 5 Extension)
-- All god-mode RPCs for compliance, traceability, sustainability, labor, recall

create or replace function industry_dna.get_supplier_compliance_status(
  p_tenant uuid,
  p_supplier_id text,
  p_industry_code text
) returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'supplier_id', p_supplier_id,
    'industry_code', p_industry_code,
    'compliance_rules_applicable', (
      select count(*) from industry_dna.compliance_rules
      where tenant_id = p_tenant and industry_code = p_industry_code and is_active
    ),
    'audit_trail_count', (
      select count(*) from industry_dna.compliance_audit_trail
      where tenant_id = p_tenant and shipment_id = p_supplier_id
    ),
    'recent_violations', (
      select count(*) from industry_dna.compliance_audit_trail
      where tenant_id = p_tenant and shipment_id = p_supplier_id
        and passed = false and created_at > now() - interval '90 days'
    ),
    'corrective_actions_pending', (
      select count(*) from industry_dna.compliance_audit_trail
      where tenant_id = p_tenant and shipment_id = p_supplier_id
        and corrective_action_required and corrective_action_completed_at is null
    )
  );
$$;

-- Validate supplier meets industry compliance requirements
create or replace function industry_dna.validate_supplier_compliance(
  p_tenant uuid,
  p_supplier_id text,
  p_industry_code text,
  p_country_code text
) returns jsonb
language sql stable security definer set search_path = ''
as $$
  with compliance_check as (
    select
      r.id,
      r.rule_name,
      r.required_certifications,
      count(cat.id) as audit_checks_passed
    from industry_dna.compliance_rules r
    left join industry_dna.compliance_audit_trail cat on (
      cat.compliance_rule_id = r.id and cat.passed = true
      and cat.created_at > now() - interval '1 year'
    )
    where r.tenant_id = p_tenant
      and r.industry_code = p_industry_code
      and r.country_code = p_country_code
      and r.is_active
    group by r.id, r.rule_name, r.required_certifications
  )
  select jsonb_build_object(
    'supplier_id', p_supplier_id,
    'industry_code', p_industry_code,
    'country_code', p_country_code,
    'compliant', (
      select count(*) from compliance_check where audit_checks_passed > 0
    ) = (select count(*) from compliance_check),
    'rules_checked', (select count(*) from compliance_check),
    'rules_passed', (
      select count(*) from compliance_check where audit_checks_passed > 0
    ),
    'rules_failed', (
      select count(*) from compliance_check where audit_checks_passed = 0
    )
  );
$$;

-- Get complete traceability history for shipment
create or replace function industry_dna.get_shipment_traceability(
  p_tenant uuid,
  p_shipment_id text
) returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'shipment_id', p_shipment_id,
    'events', (
      select jsonb_agg(jsonb_build_object(
        'event_type', event_type,
        'timestamp', event_timestamp,
        'location', event_location,
        'party', event_by_party_name,
        'condition', condition_observed,
        'quality_check_passed', quality_check_passed
      ) order by event_timestamp)
      from industry_dna.traceability_events
      where tenant_id = p_tenant and shipment_id = p_shipment_id
    ),
    'blockchain_recorded', (
      select count(*) > 0 from industry_dna.blockchain_ledger
      where tenant_id = p_tenant and shipment_id = p_shipment_id
        and verification_status = 'verified'
    ),
    'origin_verified', (
      select count(*) > 0 from industry_dna.traceability_events
      where tenant_id = p_tenant and shipment_id = p_shipment_id
        and event_type = 'manufacture' and quality_check_passed = true
    )
  );
$$;

-- Calculate sustainability score for shipment
create or replace function industry_dna.calculate_sustainability_score(
  p_tenant uuid,
  p_shipment_id text
) returns jsonb
language sql stable security definer set search_path = ''
as $$
  with metrics as (
    select
      carbon_total_kg,
      labor_working_conditions_score,
      environmental_audit_passed,
      sustainability_score
    from industry_dna.sustainability_metrics
    where tenant_id = p_tenant and shipment_id = p_shipment_id
    order by created_at desc limit 1
  ),
  industry_coefficients as (
    select
      carbon_weight,
      labor_weight,
      environmental_weight,
      certification_weight
    from industry_dna.sustainability_industry_coefficients
    limit 1
  )
  select jsonb_build_object(
    'shipment_id', p_shipment_id,
    'sustainability_score', (select sustainability_score from metrics),
    'carbon_kg_total', (select carbon_total_kg from metrics),
    'labor_score', (select labor_working_conditions_score from metrics),
    'environmental_compliant', (select environmental_audit_passed from metrics),
    'recommendation', case
      when (select sustainability_score from metrics) >= 90 then 'Excellent - Promote supplier'
      when (select sustainability_score from metrics) >= 75 then 'Good - Acceptable'
      when (select sustainability_score from metrics) >= 60 then 'Fair - Improvement needed'
      else 'Poor - Consider alternatives'
    end
  );
$$;

-- Get supplier labor audit status
create or replace function industry_dna.get_supplier_labor_status(
  p_tenant uuid,
  p_supplier_id text
) returns jsonb
language sql stable security definer set search_path = ''
as $$
  with latest_audit as (
    select
      audit_date,
      audit_passed,
      audit_score,
      child_labor_found,
      wage_vs_living_wage_pct,
      working_conditions_safe
    from industry_dna.supplier_labor_audit
    where supplier_id = p_supplier_id
    order by audit_date desc limit 1
  )
  select jsonb_build_object(
    'supplier_id', p_supplier_id,
    'latest_audit_date', (select audit_date from latest_audit),
    'audit_passed', (select audit_passed from latest_audit),
    'audit_score', (select audit_score from latest_audit),
    'child_labor_risk', case
      when (select child_labor_found from latest_audit) then 'HIGH - Violations detected'
      else 'LOW - No violations found'
    end,
    'wage_vs_living_wage', (select wage_vs_living_wage_pct from latest_audit) || '%',
    'working_conditions_safe', (select working_conditions_safe from latest_audit),
    'tier_visibility_compliant', (
      select count(*) > 0 from industry_dna.supplier_tier_mapping
      where supplier_id = p_supplier_id and verification_compliant = true
    )
  );
$$;

-- Check if product recall applies to shipment
create or replace function industry_dna.check_shipment_recall_status(
  p_tenant uuid,
  p_shipment_id text,
  p_batch_number text
) returns jsonb
language sql stable security definer set search_path = ''
as $$
  with active_recalls as (
    select r.recall_id, r.recall_reason, r.health_risk_level
    from industry_dna.product_recall_registry r
    where r.recall_status = 'active'
      and (
        p_batch_number = any(r.manufacturing_date_range::text[])
        or r.recall_scope = 'global'
      )
  ),
  affected_check as (
    select count(*) > 0 as is_affected
    from industry_dna.recall_affected_shipments
    where shipment_id = p_shipment_id and recall_id in (select recall_id from active_recalls)
  )
  select jsonb_build_object(
    'shipment_id', p_shipment_id,
    'batch_number', p_batch_number,
    'active_recalls_count', (select count(*) from active_recalls),
    'affected_by_recall', (select is_affected from affected_check),
    'recalls', (
      select jsonb_agg(jsonb_build_object(
        'recall_id', recall_id,
        'reason', recall_reason,
        'health_risk', health_risk_level
      ))
      from active_recalls
    ),
    'required_action', case
      when (select is_affected from affected_check) then 'IMMEDIATE - Retrieve & destroy'
      else 'No action required'
    end
  );
$$;

-- Auto-broadcast recall to supply chain
create or replace function industry_dna.broadcast_recall(
  p_tenant uuid,
  p_recall_id text,
  p_broadcast_to_tiers text[] default array['1', '2']
) returns jsonb
language sql
as $$
declare
  v_recall record;
  v_notification_count int := 0;
begin
  -- Get recall details
  select * into v_recall from industry_dna.product_recall_registry
  where tenant_id = p_tenant and recall_id = p_recall_id and auto_broadcast_enabled;

  if v_recall is null then
    return jsonb_build_object('error', 'Recall not found or broadcast disabled');
  end if;

  -- Create notifications for affected suppliers
  insert into industry_dna.recall_notifications (
    tenant_id, recall_id, recipient_party_id, recipient_party_name,
    notification_method, notification_sent_at
  )
  select p_tenant, p_recall_id, supplier_id, 'Supplier ' || tier_level,
    'api', now()
  from industry_dna.supplier_tier_mapping
  where tier_level = any(p_broadcast_to_tiers::int[])
  on conflict do nothing;

  get diagnostics v_notification_count = row_count;

  return jsonb_build_object(
    'recall_id', p_recall_id,
    'notifications_sent', v_notification_count,
    'timestamp', now(),
    'status', 'broadcasted'
  );
end;
$$ security definer set search_path = '';

-- Get industry DNA template for trade
create or replace function industry_dna.get_industry_dna_template(
  p_industry_code text
) returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'industry_code', p_industry_code,
    'compliance_rules_count', (
      select count(*) from industry_dna.compliance_rules
      where industry_code = p_industry_code and is_active
    ),
    'traceability_requirements', (
      select to_jsonb(t) from industry_dna.traceability_requirements t
      where industry_code = p_industry_code limit 1
    ),
    'sustainability_coefficients', (
      select to_jsonb(s) from industry_dna.sustainability_industry_coefficients s
      where industry_code = p_industry_code limit 1
    ),
    'labor_requirements', (
      select to_jsonb(l) from industry_dna.industry_labor_requirements l
      where industry_code = p_industry_code limit 1
    ),
    'recall_template', (
      select to_jsonb(r) from industry_dna.recall_response_template r
      where industry_code = p_industry_code limit 1
    )
  );
$$;

grant execute on function industry_dna.get_supplier_compliance_status to authenticated;
grant execute on function industry_dna.validate_supplier_compliance to authenticated;
grant execute on function industry_dna.get_shipment_traceability to authenticated;
grant execute on function industry_dna.calculate_sustainability_score to authenticated;
grant execute on function industry_dna.get_supplier_labor_status to authenticated;
grant execute on function industry_dna.check_shipment_recall_status to authenticated;
grant execute on function industry_dna.broadcast_recall to authenticated;
grant execute on function industry_dna.get_industry_dna_template to authenticated;
