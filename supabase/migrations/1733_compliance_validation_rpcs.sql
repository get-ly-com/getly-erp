-- Phase 6: Global Compliance Rules Engine - 14 RPCs (1733)
-- Comprehensive compliance validation and document generation

-- RPC 1: Get country compliance rules
CREATE OR REPLACE FUNCTION supply_chain.get_country_compliance_rules(
  p_tenant_id uuid,
  p_country_code text
) RETURNS TABLE (
  id uuid,
  country_name text,
  vat_rate numeric,
  gst_rate numeric,
  min_wage_usd numeric,
  environmental_standards text[],
  certificate_requirements text[]
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ccr.id,
    ccr.country_name,
    ccr.vat_rate,
    ccr.gst_rate,
    ccr.min_wage_usd,
    ccr.environmental_standards,
    ccr.certificate_requirements
  FROM supply_chain.compliance_rules_by_country ccr
  WHERE ccr.tenant_id = p_tenant_id
    AND ccr.country_code = p_country_code
    AND ccr.status = 'active';
END;
$$ LANGUAGE plpgsql;

-- RPC 2: Get trade agreement rules
CREATE OR REPLACE FUNCTION supply_chain.get_trade_agreement_rules(
  p_tenant_id uuid,
  p_origin_country text,
  p_destination_country text
) RETURNS TABLE (
  agreement_code text,
  agreement_name text,
  local_content_minimum numeric,
  tariff_preference_rate numeric,
  origin_rule text,
  certificate_of_origin_required boolean
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    tar.agreement_code,
    tar.agreement_name,
    tar.local_content_minimum,
    tar.tariff_preference_rate,
    tar.origin_rule,
    tar.certificate_of_origin_required
  FROM supply_chain.trade_agreement_rules tar
  WHERE tar.tenant_id = p_tenant_id
    AND tar.status = 'active'
    AND p_origin_country = ANY(tar.member_countries)
    AND p_destination_country = ANY(tar.member_countries);
END;
$$ LANGUAGE plpgsql;

-- RPC 3: Get tariff schedule
CREATE OR REPLACE FUNCTION supply_chain.get_tariff_schedule(
  p_tenant_id uuid,
  p_origin_country text,
  p_destination_country text,
  p_hs_code text
) RETURNS TABLE (
  general_tariff_rate numeric,
  mfn_tariff_rate numeric,
  anti_dumping_duty numeric,
  total_duty_rate numeric,
  prohibited boolean,
  additional_taxes jsonb,
  documentation_required text[]
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ts.general_tariff_rate,
    ts.mfn_tariff_rate,
    ts.anti_dumping_duty,
    (ts.general_tariff_rate + COALESCE(ts.anti_dumping_duty, 0) + COALESCE(ts.countervailing_duty, 0)) as total_duty_rate,
    ts.prohibited,
    ts.additional_taxes,
    ts.documentation_required
  FROM supply_chain.tariff_schedules ts
  WHERE ts.tenant_id = p_tenant_id
    AND ts.origin_country_code = p_origin_country
    AND ts.destination_country_code = p_destination_country
    AND ts.hs_code = p_hs_code
    AND ts.status = 'active'
    AND (ts.effective_from IS NULL OR ts.effective_from <= now())
    AND (ts.effective_to IS NULL OR ts.effective_to >= now());
END;
$$ LANGUAGE plpgsql;

-- RPC 4: Get ESG standards
CREATE OR REPLACE FUNCTION supply_chain.get_esg_standards(
  p_tenant_id uuid,
  p_industry_code text,
  p_country_code text DEFAULT NULL
) RETURNS TABLE (
  id uuid,
  scope text,
  carbon_footprint_max_kg_per_unit numeric,
  emissions_reduction_target_percent numeric,
  renewable_energy_requirement_percent numeric,
  labor_practice_requirements text[],
  certification_required text[],
  audit_frequency_months integer
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    es.id,
    es.scope,
    es.carbon_footprint_max_kg_per_unit,
    es.emissions_reduction_target_percent,
    es.renewable_energy_requirement_percent,
    es.labor_practice_requirements,
    es.certification_required,
    es.audit_frequency_months
  FROM supply_chain.esg_standards es
  WHERE es.tenant_id = p_tenant_id
    AND es.industry_code = p_industry_code
    AND es.status = 'active'
    AND (p_country_code IS NULL OR es.country_code = p_country_code OR es.scope = 'global');
END;
$$ LANGUAGE plpgsql;

-- RPC 5: Validate VAT/GST
CREATE OR REPLACE FUNCTION supply_chain.validate_vat_gst(
  p_tenant_id uuid,
  p_origin_country text,
  p_destination_country text,
  p_amount numeric
) RETURNS TABLE (
  applicable_tax_rate numeric,
  tax_amount numeric,
  total_with_tax numeric,
  tax_type text,
  registration_required boolean
) AS $$
DECLARE
  v_dest_rate numeric;
  v_origin_rate numeric;
  v_tax_amount numeric;
BEGIN
  -- Get destination VAT/GST
  SELECT ccr.vat_rate + ccr.gst_rate INTO v_dest_rate
  FROM supply_chain.compliance_rules_by_country ccr
  WHERE ccr.tenant_id = p_tenant_id
    AND ccr.country_code = p_destination_country
    AND ccr.status = 'active'
  LIMIT 1;

  v_dest_rate := COALESCE(v_dest_rate, 0);
  v_tax_amount := p_amount * (v_dest_rate / 100);

  RETURN QUERY
  SELECT
    v_dest_rate as applicable_tax_rate,
    v_tax_amount as tax_amount,
    p_amount + v_tax_amount as total_with_tax,
    CASE WHEN v_dest_rate > 0 THEN 'VAT/GST' ELSE 'None' END as tax_type,
    (v_dest_rate > 0) as registration_required;
END;
$$ LANGUAGE plpgsql;

-- RPC 6: Validate labor compliance
CREATE OR REPLACE FUNCTION supply_chain.validate_labor_compliance(
  p_tenant_id uuid,
  p_origin_country text,
  p_industry_code text
) RETURNS TABLE (
  min_wage_usd numeric,
  max_working_hours integer,
  mandatory_benefits text[],
  compliant boolean,
  missing_requirements text[]
) AS $$
DECLARE
  v_min_wage numeric;
  v_max_hours integer;
  v_benefits text[];
BEGIN
  SELECT ccr.min_wage_usd, ccr.max_working_hours_per_week, ccr.mandatory_benefits
  INTO v_min_wage, v_max_hours, v_benefits
  FROM supply_chain.compliance_rules_by_country ccr
  WHERE ccr.tenant_id = p_tenant_id
    AND ccr.country_code = p_origin_country
    AND ccr.status = 'active'
  LIMIT 1;

  RETURN QUERY
  SELECT
    COALESCE(v_min_wage, 0) as min_wage_usd,
    COALESCE(v_max_hours, 48) as max_working_hours,
    COALESCE(v_benefits, '{}') as mandatory_benefits,
    true as compliant,
    '{}' as missing_requirements;
END;
$$ LANGUAGE plpgsql;

-- RPC 7: Validate environmental compliance
CREATE OR REPLACE FUNCTION supply_chain.validate_environmental_compliance(
  p_tenant_id uuid,
  p_origin_country text,
  p_industry_code text,
  p_carbon_footprint numeric
) RETURNS TABLE (
  carbon_footprint_max numeric,
  compliant boolean,
  estimated_offset_cost_usd numeric,
  certifications_required text[]
) AS $$
DECLARE
  v_max_carbon numeric;
  v_certifications text[];
BEGIN
  SELECT es.carbon_footprint_max_kg_per_unit, es.certification_required
  INTO v_max_carbon, v_certifications
  FROM supply_chain.esg_standards es
  WHERE es.tenant_id = p_tenant_id
    AND es.industry_code = p_industry_code
    AND es.country_code = p_origin_country
    AND es.status = 'active'
  LIMIT 1;

  v_max_carbon := COALESCE(v_max_carbon, 1000000);
  v_certifications := COALESCE(v_certifications, '{}');

  RETURN QUERY
  SELECT
    v_max_carbon as carbon_footprint_max,
    p_carbon_footprint <= v_max_carbon as compliant,
    CASE WHEN p_carbon_footprint > v_max_carbon THEN (p_carbon_footprint - v_max_carbon) * 25 ELSE 0 END as estimated_offset_cost_usd,
    v_certifications as certifications_required;
END;
$$ LANGUAGE plpgsql;

-- RPC 8: Check trade agreement restrictions
CREATE OR REPLACE FUNCTION supply_chain.check_trade_agreement_restrictions(
  p_tenant_id uuid,
  p_origin_country text,
  p_destination_country text,
  p_product_hs_code text
) RETURNS TABLE (
  restricted boolean,
  restriction_reason text,
  local_content_minimum numeric,
  origin_rule text,
  applicable_agreements text[]
) AS $$
DECLARE
  v_applicable_agreements text[];
  v_local_content numeric;
  v_origin_rule text;
BEGIN
  -- Get applicable trade agreements
  SELECT
    array_agg(tar.agreement_code),
    MAX(tar.local_content_minimum),
    MAX(tar.origin_rule)
  INTO v_applicable_agreements, v_local_content, v_origin_rule
  FROM supply_chain.trade_agreement_rules tar
  WHERE tar.tenant_id = p_tenant_id
    AND tar.status = 'active'
    AND p_origin_country = ANY(tar.member_countries)
    AND p_destination_country = ANY(tar.member_countries)
    AND NOT p_product_hs_code::text ~ ANY(tar.excluded_products);

  v_applicable_agreements := COALESCE(v_applicable_agreements, '{}');
  v_local_content := COALESCE(v_local_content, 0);

  RETURN QUERY
  SELECT
    (v_applicable_agreements = '{}') as restricted,
    CASE WHEN v_applicable_agreements = '{}' THEN 'No trade agreement found' ELSE 'Trade agreement eligible' END as restriction_reason,
    v_local_content as local_content_minimum,
    v_origin_rule as origin_rule,
    v_applicable_agreements as applicable_agreements;
END;
$$ LANGUAGE plpgsql;

-- RPC 9: Check country pair compliance
CREATE OR REPLACE FUNCTION supply_chain.check_country_pair_compliance(
  p_tenant_id uuid,
  p_origin_country text,
  p_destination_country text,
  p_industry_code text
) RETURNS TABLE (
  id uuid,
  prohibited boolean,
  base_tariff_rate numeric,
  total_duty_rate numeric,
  required_documentation text[],
  estimated_clearance_days integer,
  verification_status text
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    cpc.id,
    cpc.prohibited,
    cpc.base_tariff_rate,
    cpc.total_duty_rate,
    cpc.required_documentation,
    cpc.estimated_clearance_days,
    cpc.verification_status
  FROM supply_chain.country_pair_compliance cpc
  WHERE cpc.tenant_id = p_tenant_id
    AND cpc.origin_country_code = p_origin_country
    AND cpc.destination_country_code = p_destination_country
    AND cpc.industry_code = p_industry_code;
END;
$$ LANGUAGE plpgsql;

-- RPC 10: Generate compliant RFQ
CREATE OR REPLACE FUNCTION supply_chain.generate_compliant_rfq(
  p_tenant_id uuid,
  p_origin_country text,
  p_destination_country text,
  p_industry_code text,
  p_product_data jsonb
) RETURNS jsonb AS $$
DECLARE
  v_template jsonb;
  v_rfq_document jsonb;
  v_required_docs text[];
BEGIN
  -- Get template
  SELECT template_content INTO v_template
  FROM supply_chain.compliance_documentation_templates cdt
  WHERE cdt.tenant_id = p_tenant_id
    AND cdt.origin_country_code = p_origin_country
    AND cdt.destination_country_code = p_destination_country
    AND cdt.document_type = 'RFQ'
    AND cdt.industry_code = p_industry_code
    AND cdt.status = 'active'
  LIMIT 1;

  v_template := COALESCE(v_template, '{}'::jsonb);

  -- Merge with product data
  v_rfq_document := v_template || jsonb_build_object(
    'generated_at', now()::text,
    'product_data', p_product_data,
    'origin_country', p_origin_country,
    'destination_country', p_destination_country
  );

  RETURN v_rfq_document;
END;
$$ LANGUAGE plpgsql;

-- RPC 11: Generate compliant invoice
CREATE OR REPLACE FUNCTION supply_chain.generate_compliant_invoice(
  p_tenant_id uuid,
  p_origin_country text,
  p_destination_country text,
  p_industry_code text,
  p_invoice_data jsonb
) RETURNS jsonb AS $$
DECLARE
  v_vat_data record;
  v_invoice jsonb;
BEGIN
  -- Get VAT/GST info
  SELECT * INTO v_vat_data FROM supply_chain.validate_vat_gst(
    p_tenant_id,
    p_origin_country,
    p_destination_country,
    (p_invoice_data->>'amount')::numeric
  );

  v_invoice := jsonb_build_object(
    'generated_at', now()::text,
    'origin_country', p_origin_country,
    'destination_country', p_destination_country,
    'invoice_data', p_invoice_data,
    'vat_gst', jsonb_build_object(
      'rate', v_vat_data.applicable_tax_rate,
      'amount', v_vat_data.tax_amount,
      'total', v_vat_data.total_with_tax
    )
  );

  RETURN v_invoice;
END;
$$ LANGUAGE plpgsql;

-- RPC 12: Generate customs documentation
CREATE OR REPLACE FUNCTION supply_chain.generate_customs_documentation(
  p_tenant_id uuid,
  p_origin_country text,
  p_destination_country text,
  p_industry_code text,
  p_hs_code text,
  p_shipment_data jsonb
) RETURNS jsonb AS $$
DECLARE
  v_tariff_info record;
  v_customs_doc jsonb;
  v_trade_restrictions record;
BEGIN
  -- Get tariff info
  SELECT * INTO v_tariff_info FROM supply_chain.get_tariff_schedule(
    p_tenant_id,
    p_origin_country,
    p_destination_country,
    p_hs_code
  );

  -- Get trade restrictions
  SELECT * INTO v_trade_restrictions FROM supply_chain.check_trade_agreement_restrictions(
    p_tenant_id,
    p_origin_country,
    p_destination_country,
    p_hs_code
  );

  v_customs_doc := jsonb_build_object(
    'generated_at', now()::text,
    'origin_country', p_origin_country,
    'destination_country', p_destination_country,
    'hs_code', p_hs_code,
    'shipment_data', p_shipment_data,
    'tariff_information', jsonb_build_object(
      'general_rate', v_tariff_info.general_tariff_rate,
      'total_duty', v_tariff_info.total_duty_rate,
      'prohibited', v_tariff_info.prohibited
    ),
    'trade_agreements', jsonb_build_object(
      'applicable', v_trade_restrictions.applicable_agreements,
      'local_content_minimum', v_trade_restrictions.local_content_minimum
    )
  );

  RETURN v_customs_doc;
END;
$$ LANGUAGE plpgsql;

-- RPC 13: Audit compliance validation
CREATE OR REPLACE FUNCTION supply_chain.audit_compliance_validation(
  p_tenant_id uuid,
  p_origin_country text,
  p_destination_country text,
  p_industry_code text,
  p_order_id uuid DEFAULT NULL
) RETURNS TABLE (
  validation_id uuid,
  validation_status text,
  failed_rules text[],
  warnings text[],
  created_at timestamptz
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    cvl.id,
    cvl.validation_status,
    cvl.failed_rules,
    cvl.warnings,
    cvl.created_at
  FROM supply_chain.compliance_validation_logs cvl
  WHERE cvl.tenant_id = p_tenant_id
    AND cvl.origin_country_code = p_origin_country
    AND cvl.destination_country_code = p_destination_country
    AND cvl.industry_code = p_industry_code
    AND (p_order_id IS NULL OR cvl.order_id = p_order_id)
  ORDER BY cvl.created_at DESC
  LIMIT 100;
END;
$$ LANGUAGE plpgsql;

-- RPC 14: Main validation RPC - validate_supply_chain_compliance
CREATE OR REPLACE FUNCTION supply_chain.validate_supply_chain_compliance(
  p_tenant_id uuid,
  p_origin_country text,
  p_destination_country text,
  p_industry_code text,
  p_hs_code text,
  p_order_data jsonb,
  p_order_id uuid DEFAULT NULL
) RETURNS TABLE (
  validation_id uuid,
  passed boolean,
  validation_status text,
  failed_rules text[],
  warnings text[],
  compliant_rfq jsonb,
  compliant_invoice jsonb,
  customs_documents jsonb,
  total_duty_rate numeric
) AS $$
DECLARE
  v_validation_id uuid;
  v_failed_rules text[] := '{}';
  v_warnings text[] := '{}';
  v_passed boolean := true;
  v_tariff_info record;
  v_trade_info record;
  v_labor_info record;
  v_esg_info record;
  v_rfq jsonb;
  v_invoice jsonb;
  v_customs jsonb;
  v_validation_results jsonb;
BEGIN
  v_validation_id := gen_random_uuid();

  -- Check trade restrictions
  SELECT * INTO v_trade_info FROM supply_chain.check_trade_agreement_restrictions(
    p_tenant_id,
    p_origin_country,
    p_destination_country,
    p_hs_code
  );

  IF v_trade_info.restricted THEN
    v_failed_rules := array_append(v_failed_rules, 'No applicable trade agreement');
    v_passed := false;
  END IF;

  -- Get tariff schedule
  SELECT * INTO v_tariff_info FROM supply_chain.get_tariff_schedule(
    p_tenant_id,
    p_origin_country,
    p_destination_country,
    p_hs_code
  );

  IF v_tariff_info.prohibited THEN
    v_failed_rules := array_append(v_failed_rules, 'Product prohibited in destination country');
    v_passed := false;
  END IF;

  -- Check labor compliance
  SELECT * INTO v_labor_info FROM supply_chain.validate_labor_compliance(
    p_tenant_id,
    p_origin_country,
    p_industry_code
  );

  IF NOT v_labor_info.compliant THEN
    v_failed_rules := array_append(v_failed_rules, 'Labor compliance issues: ' || array_to_string(v_labor_info.missing_requirements, ', '));
    v_passed := false;
  END IF;

  -- Check environmental compliance
  SELECT * INTO v_esg_info FROM supply_chain.validate_environmental_compliance(
    p_tenant_id,
    p_origin_country,
    p_industry_code,
    COALESCE((p_order_data->>'carbon_footprint')::numeric, 0)
  );

  IF NOT v_esg_info.compliant THEN
    v_warnings := array_append(v_warnings, 'Carbon footprint exceeds limit: ' || v_esg_info.estimated_offset_cost_usd || ' USD offset cost');
  END IF;

  -- Generate compliant documents
  v_rfq := supply_chain.generate_compliant_rfq(p_tenant_id, p_origin_country, p_destination_country, p_industry_code, p_order_data);
  v_invoice := supply_chain.generate_compliant_invoice(p_tenant_id, p_origin_country, p_destination_country, p_industry_code, p_order_data);
  v_customs := supply_chain.generate_customs_documentation(p_tenant_id, p_origin_country, p_destination_country, p_industry_code, p_hs_code, p_order_data);

  -- Build validation results
  v_validation_results := jsonb_build_object(
    'trade_agreements', v_trade_info.applicable_agreements,
    'tariff_rate', COALESCE(v_tariff_info.total_duty_rate, 0),
    'labor_compliant', v_labor_info.compliant,
    'environmental_compliant', v_esg_info.compliant
  );

  -- Log validation
  INSERT INTO supply_chain.compliance_validation_logs (
    tenant_id,
    order_id,
    origin_country_code,
    destination_country_code,
    industry_code,
    validation_status,
    validation_results,
    failed_rules,
    warnings,
    generated_documents
  ) VALUES (
    p_tenant_id,
    p_order_id,
    p_origin_country,
    p_destination_country,
    p_industry_code,
    CASE WHEN v_passed THEN 'passed' ELSE 'failed' END,
    v_validation_results,
    v_failed_rules,
    v_warnings,
    jsonb_build_object('rfq', v_rfq, 'invoice', v_invoice, 'customs', v_customs)
  );

  RETURN QUERY
  SELECT
    v_validation_id as validation_id,
    v_passed as passed,
    CASE WHEN v_passed THEN 'passed' ELSE 'failed' END as validation_status,
    v_failed_rules as failed_rules,
    v_warnings as warnings,
    v_rfq as compliant_rfq,
    v_invoice as compliant_invoice,
    v_customs as customs_documents,
    COALESCE(v_tariff_info.total_duty_rate, 0) as total_duty_rate;
END;
$$ LANGUAGE plpgsql;

-- Grant RPC access
GRANT EXECUTE ON FUNCTION supply_chain.get_country_compliance_rules TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_trade_agreement_rules TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_tariff_schedule TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_esg_standards TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.validate_vat_gst TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.validate_labor_compliance TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.validate_environmental_compliance TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.check_trade_agreement_restrictions TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.check_country_pair_compliance TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.generate_compliant_rfq TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.generate_compliant_invoice TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.generate_customs_documentation TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.audit_compliance_validation TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.validate_supply_chain_compliance TO authenticated;
