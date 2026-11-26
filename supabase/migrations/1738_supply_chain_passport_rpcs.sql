-- Phase 7: ESG Transparency - Supply Chain Passport RPCs
-- 9 core functions for managing supply chain transparency

-- 1. Generate supply chain passport for a product
CREATE OR REPLACE FUNCTION supply_chain.generate_supply_chain_passport(
  p_tenant_id uuid,
  p_product_id uuid,
  p_network_id uuid DEFAULT NULL
)
RETURNS supply_chain.passports AS $$
DECLARE
  v_passport supply_chain.passports;
  v_passport_number text;
BEGIN
  -- Generate unique passport number
  v_passport_number := supply_chain.generate_passport_number();

  -- Insert new passport
  INSERT INTO supply_chain.passports (
    tenant_id, product_id, network_id, passport_number,
    status, transparency_score, esg_score
  ) VALUES (
    p_tenant_id, p_product_id, p_network_id, v_passport_number,
    'active', 0, 0
  )
  RETURNING * INTO v_passport;

  RETURN v_passport;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 2. Get complete product supply chain passport with all ESG data
CREATE OR REPLACE FUNCTION supply_chain.get_product_passport(
  p_product_id uuid
)
RETURNS TABLE (
  passport_id uuid,
  passport_number text,
  product_name text,
  status text,
  esg_score numeric,
  environmental_score numeric,
  social_score numeric,
  governance_score numeric,
  transparency_score numeric,
  carbon_footprint_kg numeric,
  tier_1_suppliers integer,
  tier_2_suppliers integer,
  verified_suppliers integer,
  certifications jsonb,
  last_verified timestamptz,
  audit_trail_count integer
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    p.id,
    p.passport_number,
    sp.name,
    p.status,
    p.esg_score,
    p.environmental_score,
    p.social_score,
    p.governance_score,
    p.transparency_score,
    cf.total_carbon_kg,
    p.tier_1_supplier_count,
    p.tier_2_supplier_count,
    p.verified_supplier_count,
    p.compliance_certifications,
    p.last_verified,
    p.audit_trail_count
  FROM supply_chain.passports p
  LEFT JOIN commerce.shop_products sp ON p.product_id = sp.id
  LEFT JOIN supply_chain.carbon_footprint cf ON p.product_id = cf.product_id
  WHERE p.product_id = p_product_id;
END;
$$ LANGUAGE plpgsql STABLE;

-- 3. Get supplier ESG breakdown with all scores and certifications
CREATE OR REPLACE FUNCTION supply_chain.get_supplier_esg_breakdown(
  p_supplier_id uuid
)
RETURNS TABLE (
  supplier_id uuid,
  supplier_name text,
  esg_score numeric,
  environmental_score numeric,
  social_score numeric,
  governance_score numeric,
  verification_level text,
  certifications jsonb,
  data_completeness_percent numeric,
  carbon_intensity numeric,
  renewable_energy_percent numeric,
  diversity_score numeric,
  last_rating_date timestamptz,
  next_review_date timestamptz
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    s.id,
    c.name,
    es.esg_score,
    es.environmental_score,
    es.social_score,
    es.governance_score,
    es.verification_level,
    jsonb_agg(
      jsonb_build_object(
        'type', ec.certification_type,
        'name', ec.certification_name,
        'status', ec.status,
        'expiry_date', ec.expiry_date
      ) ORDER BY ec.certification_type
    ) FILTER (WHERE ec.id IS NOT NULL),
    es.data_completeness_percent,
    es.carbon_intensity,
    es.renewable_energy_percent,
    es.diversity_inclusion_score,
    es.rating_date,
    es.next_review_date
  FROM supply_chain.esg_scores es
  LEFT JOIN crm.companies c ON es.supplier_id = c.id
  LEFT JOIN crm.companies s ON es.supplier_id = s.id
  LEFT JOIN supply_chain.esg_certifications ec ON es.supplier_id = ec.supplier_id
  WHERE p_supplier_id = es.supplier_id
  AND es.rating_date = (
    SELECT MAX(rating_date) FROM supply_chain.esg_scores
    WHERE supplier_id = p_supplier_id
  )
  GROUP BY s.id, c.name, es.id;
END;
$$ LANGUAGE plpgsql STABLE;

-- 4. Update ESG scores for a supplier
CREATE OR REPLACE FUNCTION supply_chain.update_esg_scores(
  p_tenant_id uuid,
  p_supplier_id uuid,
  p_environmental_score numeric,
  p_social_score numeric,
  p_governance_score numeric,
  p_verification_level text DEFAULT 'self-reported',
  p_calculated_by uuid DEFAULT NULL
)
RETURNS supply_chain.esg_scores AS $$
DECLARE
  v_esg_score supply_chain.esg_scores;
  v_overall_score numeric;
BEGIN
  -- Calculate overall ESG score (average of three components)
  v_overall_score := (p_environmental_score + p_social_score + p_governance_score) / 3;

  -- Insert new ESG score record
  INSERT INTO supply_chain.esg_scores (
    tenant_id, supplier_id,
    environmental_score, social_score, governance_score,
    esg_score, verification_level, calculated_by, rating_date
  ) VALUES (
    p_tenant_id, p_supplier_id,
    p_environmental_score, p_social_score, p_governance_score,
    v_overall_score, p_verification_level, p_calculated_by, now()
  )
  RETURNING * INTO v_esg_score;

  -- Update next review date to 1 year from now
  UPDATE supply_chain.esg_scores
  SET next_review_date = now() + interval '1 year'
  WHERE id = v_esg_score.id;

  RETURN v_esg_score;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 5. Calculate supply chain carbon footprint for a product
CREATE OR REPLACE FUNCTION supply_chain.calculate_supply_chain_carbon_footprint(
  p_tenant_id uuid,
  p_product_id uuid,
  p_calculation_method text DEFAULT 'standard'
)
RETURNS supply_chain.carbon_footprint AS $$
DECLARE
  v_carbon supply_chain.carbon_footprint;
  v_total_carbon numeric := 0;
BEGIN
  -- Upsert carbon footprint record
  INSERT INTO supply_chain.carbon_footprint (
    tenant_id, product_id, calculation_method,
    total_carbon_kg, calculation_date
  ) VALUES (
    p_tenant_id, p_product_id, p_calculation_method,
    0, now()
  )
  ON CONFLICT (tenant_id, product_id) DO UPDATE
  SET calculation_date = now(), calculation_method = p_calculation_method
  RETURNING * INTO v_carbon;

  RETURN v_carbon;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 6. Create ESG audit trail record
CREATE OR REPLACE FUNCTION supply_chain.audit_esg_claim(
  p_tenant_id uuid,
  p_supplier_id uuid,
  p_audit_type text,
  p_claim_category text,
  p_claim_text text,
  p_verification_method text,
  p_auditor_id uuid,
  p_passport_id uuid DEFAULT NULL
)
RETURNS supply_chain.esg_audit_trail AS $$
DECLARE
  v_audit supply_chain.esg_audit_trail;
BEGIN
  INSERT INTO supply_chain.esg_audit_trail (
    tenant_id, supplier_id, passport_id,
    audit_type, claim_category, claim_text,
    verification_method, auditor_id,
    verification_status, audit_start_date, claim_date
  ) VALUES (
    p_tenant_id, p_supplier_id, p_passport_id,
    p_audit_type, p_claim_category, p_claim_text,
    p_verification_method, p_auditor_id,
    'pending', now(), now()
  )
  RETURNING * INTO v_audit;

  RETURN v_audit;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 7. Get supply chain transparency summary for a product
CREATE OR REPLACE FUNCTION supply_chain.get_supply_chain_transparency_summary(
  p_product_id uuid
)
RETURNS TABLE (
  product_id uuid,
  passport_id uuid,
  esg_score numeric,
  transparency_score numeric,
  total_suppliers integer,
  verified_suppliers integer,
  verification_coverage_percent numeric,
  critical_issues_count integer,
  high_risk_suppliers integer,
  certifications_count integer,
  carbon_footprint_tonnes numeric,
  last_updated timestamptz
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    p.product_id,
    p.id,
    p.esg_score,
    p.transparency_score,
    (p.tier_1_supplier_count + p.tier_2_supplier_count),
    p.verified_supplier_count,
    CASE
      WHEN (p.tier_1_supplier_count + p.tier_2_supplier_count) > 0
      THEN (p.verified_supplier_count::numeric / (p.tier_1_supplier_count + p.tier_2_supplier_count) * 100)
      ELSE 0
    END,
    p.audit_trail_count,
    (SELECT COUNT(*) FROM supply_chain.esg_audit_trail
     WHERE passport_id = p.id AND risk_level = 'high'),
    jsonb_array_length(COALESCE(p.compliance_certifications, '[]'::jsonb)),
    cf.total_carbon_tonnes,
    p.updated_at
  FROM supply_chain.passports p
  LEFT JOIN supply_chain.carbon_footprint cf ON p.product_id = cf.product_id
  WHERE p.product_id = p_product_id;
END;
$$ LANGUAGE plpgsql STABLE;

-- 8. Verify ESG certification
CREATE OR REPLACE FUNCTION supply_chain.verify_esg_certification(
  p_tenant_id uuid,
  p_supplier_id uuid,
  p_certification_type text,
  p_verified_by uuid
)
RETURNS TABLE (
  cert_id uuid,
  certification_type text,
  certification_name text,
  status text,
  verification_date timestamptz,
  verification_successful boolean
) AS $$
DECLARE
  v_cert_id uuid;
  v_found boolean;
BEGIN
  -- Check if certification exists
  SELECT id INTO v_cert_id
  FROM supply_chain.esg_certifications
  WHERE tenant_id = p_tenant_id
    AND supplier_id = p_supplier_id
    AND certification_type = p_certification_type
    AND status = 'active'
  LIMIT 1;

  v_found := v_cert_id IS NOT NULL;

  -- Update if found
  IF v_found THEN
    UPDATE supply_chain.esg_certifications
    SET verified_by = p_verified_by,
        updated_at = now()
    WHERE id = v_cert_id;
  END IF;

  -- Return results
  RETURN QUERY
  SELECT
    ec.id,
    ec.certification_type,
    ec.certification_name,
    ec.status,
    ec.updated_at,
    v_found;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 9. List all supply chain passports for a supplier
CREATE OR REPLACE FUNCTION supply_chain.list_supplier_passports(
  p_supplier_id uuid,
  p_limit integer DEFAULT 50
)
RETURNS TABLE (
  passport_id uuid,
  passport_number text,
  product_name text,
  esg_score numeric,
  transparency_score numeric,
  status text,
  created_at timestamptz,
  last_verified timestamptz
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    p.id,
    p.passport_number,
    sp.name,
    p.esg_score,
    p.transparency_score,
    p.status,
    p.created_at,
    p.last_verified
  FROM supply_chain.passports p
  JOIN commerce.shop_products sp ON p.product_id = sp.id
  JOIN supply_chain.nodes n ON n.network_id = p.network_id
  WHERE n.supplier_id = p_supplier_id
  ORDER BY p.created_at DESC
  LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE;
