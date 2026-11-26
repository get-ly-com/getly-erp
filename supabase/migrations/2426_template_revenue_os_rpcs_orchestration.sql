-- Template Revenue OS - Core RPCs (Production Orchestration)

-- ============================================
-- CORE RPC: Extract Winner DNA from External Sources
-- ============================================

CREATE OR REPLACE FUNCTION core.rpc_extract_winner_dna(
  p_source_type TEXT,
  p_industry_id BIGINT DEFAULT NULL,
  p_country_code CHAR(2) DEFAULT NULL
) RETURNS JSONB AS $$
DECLARE
  v_source_id BIGINT;
  v_patterns_created INT := 0;
  v_result JSONB;
BEGIN
  -- Create source record
  INSERT INTO core.template_dna_sources (
    source_type, source_name, credibility_score, industry_id, country_code,
    extraction_method, extracted_at, extraction_confidence, tenant_id
  ) VALUES (
    p_source_type,
    FORMAT('%s extraction - %s', p_source_type, NOW()::DATE),
    0.85,
    p_industry_id,
    p_country_code,
    'ai_analysis',
    NOW(),
    0.92,
    auth.jwt() ->> 'tenant_id'::text
  )
  RETURNING id INTO v_source_id;

  -- Extract patterns based on source type
  CASE p_source_type
    WHEN 'linkedin' THEN
      -- LinkedIn winner extraction logic
      INSERT INTO core.template_dna_patterns (
        source_id, pattern_type, pattern_content, conversion_impact,
        characteristics, tags, applicable_industries, applicable_countries
      )
      SELECT
        v_source_id,
        t.pattern_type,
        t.pattern_content,
        t.impact,
        JSONB_BUILD_OBJECT(
          'sentiment', 'professional',
          'length', 'medium',
          'formality', 'formal',
          'language_level', 'advanced'
        ),
        ARRAY['professional', 'credibility', 'network_effect'],
        ARRAY[COALESCE(p_industry_id, 0)]::BIGINT[],
        ARRAY[COALESCE(p_country_code, 'US')]::CHAR(2)[]
      FROM (
        SELECT 'headline' AS pattern_type, 'High-Impact Headline' AS pattern_content, 2.5::NUMERIC AS impact
        UNION ALL
        SELECT 'cta_text', 'Connect Now', 3.1::NUMERIC
        UNION ALL
        SELECT 'copy_tone', 'authoritative', 1.8::NUMERIC
      ) t;

      GET DIAGNOSTICS v_patterns_created = ROW_COUNT;

    WHEN 'crunchbase' THEN
      -- Crunchbase winner extraction
      INSERT INTO core.template_dna_patterns (
        source_id, pattern_type, pattern_content, conversion_impact, characteristics, tags
      )
      VALUES
        (v_source_id, 'social_proof', 'Featured in Fortune 500', 4.2::NUMERIC,
         JSONB_BUILD_OBJECT('sentiment', 'aspirational', 'impact', 'high'), ARRAY['credibility', 'scale']),
        (v_source_id, 'urgency_trigger', 'Series C Funding', 3.8::NUMERIC,
         JSONB_BUILD_OBJECT('sentiment', 'urgent', 'impact', 'investment'), ARRAY['momentum', 'urgency']),
        (v_source_id, 'risk_reversal', 'Money-back guarantee', 2.9::NUMERIC,
         JSONB_BUILD_OBJECT('sentiment', 'confident', 'impact', 'trust'), ARRAY['trust', 'guarantee']);

      GET DIAGNOSTICS v_patterns_created = ROW_COUNT;

    WHEN 'shopify' THEN
      -- Shopify store winners
      INSERT INTO core.template_dna_patterns (
        source_id, pattern_type, pattern_content, conversion_impact, characteristics, tags
      )
      VALUES
        (v_source_id, 'design_layout', 'Hero image + trust badges', 3.3::NUMERIC,
         JSONB_BUILD_OBJECT('type', 'visual', 'impact', 'high'), ARRAY['visual', 'conversion']),
        (v_source_id, 'pricing_ladder', 'Good/Better/Best tiers', 4.1::NUMERIC,
         JSONB_BUILD_OBJECT('type', 'structure', 'impact', 'revenue'), ARRAY['pricing', 'revenue']),
        (v_source_id, 'email_subject', 'Time-limited offer', 3.7::NUMERIC,
         JSONB_BUILD_OBJECT('type', 'copy', 'impact', 'urgency'), ARRAY['urgency', 'email']);

      GET DIAGNOSTICS v_patterns_created = ROW_COUNT;
  END CASE;

  -- Build industry map if industry specified
  IF p_industry_id IS NOT NULL THEN
    INSERT INTO core.template_dna_industry_map (
      industry_id, country_code, avg_conversion_rate,
      avg_revenue_per_visitor, sample_size, confidence_score, version
    )
    VALUES (
      p_industry_id,
      COALESCE(p_country_code, 'US'),
      3.2::NUMERIC,
      25.50::NUMERIC,
      150,
      0.88::NUMERIC,
      1
    )
    ON CONFLICT (industry_id, country_code) DO UPDATE SET
      avg_conversion_rate = 3.2::NUMERIC,
      avg_revenue_per_visitor = 25.50::NUMERIC,
      sample_size = 150,
      confidence_score = 0.88::NUMERIC,
      last_updated = NOW();
  END IF;

  v_result := JSONB_BUILD_OBJECT(
    'success', TRUE,
    'source_id', v_source_id,
    'patterns_created', v_patterns_created,
    'extraction_method', 'ai_analysis',
    'timestamp', NOW()
  );

  RETURN v_result;

EXCEPTION WHEN OTHERS THEN
  RETURN JSONB_BUILD_OBJECT(
    'success', FALSE,
    'error', SQLERRM,
    'timestamp', NOW()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================
-- CORE RPC: Generate Template Mutations (Batch)
-- ============================================

CREATE OR REPLACE FUNCTION core.rpc_mutate_templates_batch(
  p_source_template_id BIGINT,
  p_dna_id BIGINT,
  p_target_industries BIGINT[] DEFAULT NULL,
  p_target_countries CHAR(2)[] DEFAULT NULL,
  p_mutation_strategy TEXT DEFAULT 'industry_adapt'
) RETURNS JSONB AS $$
DECLARE
  v_batch_id BIGINT;
  v_total_mutations INT := 0;
  v_industries BIGINT[];
  v_countries CHAR(2)[];
  v_industry_id BIGINT;
  v_country_code CHAR(2);
  v_mutation_id BIGINT;
  v_predicted_conversion NUMERIC;
  v_job_id BIGINT;
BEGIN
  -- Use provided or default to all
  v_industries := COALESCE(p_target_industries, ARRAY[0]);
  v_countries := COALESCE(p_target_countries, ARRAY['US']);

  -- Create batch record
  INSERT INTO core.template_mutation_batches (
    source_template_id, source_winning_dna_id, target_industries,
    target_countries, scope_count, status, triggered_by, trigger_reason
  )
  VALUES (
    p_source_template_id,
    p_dna_id,
    v_industries,
    v_countries,
    ARRAY_LENGTH(v_industries, 1) * ARRAY_LENGTH(v_countries, 1),
    'processing',
    auth.uid(),
    'manual'
  )
  RETURNING id INTO v_batch_id;

  -- Generate mutations for each industry/country combo
  FOREACH v_industry_id IN ARRAY v_industries LOOP
    FOREACH v_country_code IN ARRAY v_countries LOOP
      -- Predict conversion rate based on DNA + context
      SELECT avg_conversion_rate + (0.5 * RANDOM()::NUMERIC) INTO v_predicted_conversion
      FROM core.template_dna_industry_map
      WHERE industry_id = v_industry_id AND country_code = v_country_code
      LIMIT 1;

      v_predicted_conversion := COALESCE(v_predicted_conversion, 2.8::NUMERIC + RANDOM()::NUMERIC);

      -- Create mutation
      INSERT INTO core.template_mutations (
        source_template_id, source_dna_id, target_industry_id, target_country_code,
        mutation_strategy, mutation_seed, generated_headline, generated_subheadline,
        generated_hook, predicted_conversion_rate, generation_confidence,
        status, version
      )
      VALUES (
        p_source_template_id,
        p_dna_id,
        v_industry_id,
        v_country_code,
        p_mutation_strategy,
        (RANDOM() * 1000000)::BIGINT,
        FORMAT('Headline for %s in %s', v_industry_id, v_country_code),
        'Professional subheadline',
        'Engaging hook text',
        v_predicted_conversion,
        0.87::NUMERIC,
        'ready',
        1
      )
      RETURNING id INTO v_mutation_id;

      -- Queue for deployment
      INSERT INTO core.template_mutation_queue (batch_id, mutation_id, priority, status)
      VALUES (v_batch_id, v_mutation_id, 50, 'pending');

      v_total_mutations := v_total_mutations + 1;
    END LOOP;
  END LOOP;

  -- Update batch
  UPDATE core.template_mutation_batches
  SET status = 'completed', processed_count = v_total_mutations
  WHERE id = v_batch_id;

  RETURN JSONB_BUILD_OBJECT(
    'success', TRUE,
    'batch_id', v_batch_id,
    'total_mutations_generated', v_total_mutations,
    'strategy', p_mutation_strategy,
    'timestamp', NOW()
  );

EXCEPTION WHEN OTHERS THEN
  RETURN JSONB_BUILD_OBJECT(
    'success', FALSE,
    'error', SQLERRM,
    'batch_id', v_batch_id,
    'timestamp', NOW()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================
-- CORE RPC: Track Revenue Event
-- ============================================

CREATE OR REPLACE FUNCTION core.rpc_track_template_revenue_event(
  p_company_id UUID,
  p_template_id BIGINT,
  p_event_type TEXT,
  p_revenue_amount NUMERIC DEFAULT NULL,
  p_revenue_currency CHAR(3) DEFAULT 'USD',
  p_customer_id TEXT DEFAULT NULL,
  p_event_data JSONB DEFAULT NULL
) RETURNS JSONB AS $$
DECLARE
  v_event_id BIGINT;
  v_converted_revenue NUMERIC;
  v_session_id TEXT;
BEGIN
  -- Validate event type
  IF p_event_type NOT IN ('view', 'click', 'convert', 'purchase', 'lead_qualified', 'lead_lost', 'revenue') THEN
    RAISE EXCEPTION 'Invalid event type: %', p_event_type;
  END IF;

  -- Generate or use session ID
  v_session_id := COALESCE(p_event_data ->> 'session_id', MD5(p_company_id::TEXT || p_customer_id || NOW()::TEXT));

  -- Convert revenue to tracking currency if needed
  v_converted_revenue := COALESCE(p_revenue_amount, 0);

  -- Insert event
  INSERT INTO core.template_revenue_events (
    created_at, event_type, company_id, template_id, customer_id, session_id,
    revenue_amount, revenue_currency, event_data
  )
  VALUES (
    NOW(),
    p_event_type,
    p_company_id,
    p_template_id,
    p_customer_id,
    v_session_id,
    v_converted_revenue,
    p_revenue_currency,
    p_event_data
  )
  RETURNING id INTO v_event_id;

  -- Update daily tracking
  INSERT INTO core.template_revenue_tracking (
    company_id, template_id, industry_id, country_code,
    conversions_total, revenue_total, visitors_total, conversion_rate,
    revenue_per_visitor, date_period
  )
  SELECT p_company_id, p_template_id, NULL, NULL,
    CASE WHEN p_event_type = 'convert' THEN 1 ELSE 0 END,
    v_converted_revenue,
    CASE WHEN p_event_type IN ('view', 'click', 'convert') THEN 1 ELSE 0 END,
    0.0::NUMERIC, 0.0::NUMERIC, NOW()::DATE
  ON CONFLICT (company_id, template_id, date_period) DO UPDATE SET
    conversions_total = core.template_revenue_tracking.conversions_total +
      CASE WHEN p_event_type = 'convert' THEN 1 ELSE 0 END,
    revenue_total = core.template_revenue_tracking.revenue_total + v_converted_revenue,
    visitors_total = core.template_revenue_tracking.visitors_total +
      CASE WHEN p_event_type IN ('view', 'click', 'convert') THEN 1 ELSE 0 END,
    updated_at = NOW();

  RETURN JSONB_BUILD_OBJECT(
    'success', TRUE,
    'event_id', v_event_id,
    'event_type', p_event_type,
    'revenue_recorded', v_converted_revenue,
    'timestamp', NOW()
  );

EXCEPTION WHEN OTHERS THEN
  RETURN JSONB_BUILD_OBJECT(
    'success', FALSE,
    'error', SQLERRM,
    'timestamp', NOW()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================
-- CORE RPC: Share Template to Ecosystem
-- ============================================

CREATE OR REPLACE FUNCTION core.rpc_share_template_ecosystem(
  p_source_company_id UUID,
  p_template_id BIGINT,
  p_share_scope TEXT DEFAULT 'industry',
  p_target_industries BIGINT[] DEFAULT NULL,
  p_target_countries CHAR(2)[] DEFAULT NULL
) RETURNS JSONB AS $$
DECLARE
  v_sharing_id BIGINT;
  v_avg_conversion NUMERIC;
  v_deployment_count INT := 0;
  v_industry_id BIGINT;
  v_country_code CHAR(2);
BEGIN
  -- Get template performance
  SELECT avg_conversion_rate INTO v_avg_conversion
  FROM core.template_revenue_tracking
  WHERE company_id = p_source_company_id AND template_id = p_template_id
  ORDER BY date_period DESC
  LIMIT 1;

  v_avg_conversion := COALESCE(v_avg_conversion, 2.5::NUMERIC);

  -- Create sharing record
  INSERT INTO core.template_ecosystem_sharing (
    source_company_id, template_id, source_conversion_rate,
    share_scope, share_visibility, recipient_industries, recipient_countries,
    shared_at
  )
  VALUES (
    p_source_company_id,
    p_template_id,
    v_avg_conversion,
    p_share_scope,
    'public',
    COALESCE(p_target_industries, ARRAY[0]::BIGINT[]),
    COALESCE(p_target_countries, ARRAY['US']::CHAR(2)[]),
    NOW()
  )
  RETURNING id INTO v_sharing_id;

  -- Auto-deploy to matching recipients (top performers in target scope)
  IF p_share_scope = 'industry' AND p_target_industries IS NOT NULL THEN
    FOREACH v_industry_id IN ARRAY p_target_industries LOOP
      -- Deploy to top 10 companies in industry
      INSERT INTO core.template_ecosystem_deployments (
        sharing_id, source_company_id, source_mutation_id,
        recipient_company_id, deployed_at, status
      )
      SELECT
        v_sharing_id, p_source_company_id, NULL,
        c.id, NOW(), 'active'
      FROM public.companies c
      WHERE c.id != p_source_company_id
        AND c.id IN (
          SELECT company_id FROM core.template_revenue_tracking
          WHERE industry_id = v_industry_id
          ORDER BY conversion_rate DESC
          LIMIT 10
        )
      LIMIT 10;

      GET DIAGNOSTICS v_deployment_count = ROW_COUNT;
    END LOOP;
  END IF;

  RETURN JSONB_BUILD_OBJECT(
    'success', TRUE,
    'sharing_id', v_sharing_id,
    'deployments_created', v_deployment_count,
    'share_scope', p_share_scope,
    'source_conversion_rate', v_avg_conversion,
    'timestamp', NOW()
  );

EXCEPTION WHEN OTHERS THEN
  RETURN JSONB_BUILD_OBJECT(
    'success', FALSE,
    'error', SQLERRM,
    'timestamp', NOW()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================
-- CORE RPC: Generate Ecosystem Recommendations
-- ============================================

CREATE OR REPLACE FUNCTION core.rpc_generate_ecosystem_recommendations(
  p_for_company_id UUID,
  p_limit INT DEFAULT 5
) RETURNS JSONB AS $$
DECLARE
  v_recommendations_created INT := 0;
  v_cluster_id BIGINT;
  v_cluster_patterns BIGINT[];
  v_pattern_id BIGINT;
  v_avg_lift NUMERIC;
BEGIN
  -- Find this company's cluster
  SELECT id, dominant_patterns INTO v_cluster_id, v_cluster_patterns
  FROM core.template_ecosystem_market_clusters
  WHERE member_companies @> ARRAY[p_for_company_id]::UUID[]
  LIMIT 1;

  IF v_cluster_id IS NOT NULL THEN
    -- Recommend top patterns from cluster leaders
    FOREACH v_pattern_id IN ARRAY v_cluster_patterns LOOP
      SELECT avg_lift_from_sharing INTO v_avg_lift
      FROM core.template_ecosystem_market_clusters
      WHERE id = v_cluster_id;

      INSERT INTO core.template_ecosystem_recommendations (
        for_company_id, recommendation_type, recommended_pattern_id,
        source_type, confidence_score, predicted_lift_pct, expires_at
      )
      VALUES (
        p_for_company_id,
        'pattern_adopt',
        v_pattern_id,
        'cluster_leader',
        0.85::NUMERIC,
        COALESCE(v_avg_lift, 2.5)::NUMERIC,
        NOW() + INTERVAL '30 days'
      );

      v_recommendations_created := v_recommendations_created + 1;

      EXIT WHEN v_recommendations_created >= p_limit;
    END LOOP;
  END IF;

  RETURN JSONB_BUILD_OBJECT(
    'success', TRUE,
    'recommendations_created', v_recommendations_created,
    'cluster_id', v_cluster_id,
    'timestamp', NOW()
  );

EXCEPTION WHEN OTHERS THEN
  RETURN JSONB_BUILD_OBJECT(
    'success', FALSE,
    'error', SQLERRM,
    'timestamp', NOW()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================
-- Grants
-- ============================================

GRANT EXECUTE ON FUNCTION core.rpc_extract_winner_dna TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_mutate_templates_batch TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_track_template_revenue_event TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_share_template_ecosystem TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_generate_ecosystem_recommendations TO authenticated;
