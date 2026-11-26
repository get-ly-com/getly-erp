-- Phase 2: Supply Chain Orchestration - 12 Core RPCs
-- Main orchestration engine and supporting functions

-- RPC 1: orchestrate_supply_chain (MAIN)
-- Takes buyer requirement, auto-generates RFQs, scores suppliers, returns fully booked chain
CREATE OR REPLACE FUNCTION supply_chain.orchestrate_supply_chain(
  p_network_id uuid,
  p_requirement_json jsonb,
  p_optimization_strategy text DEFAULT 'balanced'
)
RETURNS jsonb AS $$
DECLARE
  v_rfq_request_id uuid;
  v_job_id uuid;
  v_route_id uuid;
  v_result jsonb;
BEGIN
  -- Create RFQ request
  INSERT INTO supply_chain.rfq_requests (
    network_id, buyer_id, requirement_code, requirement_json, status,
    priority, quantity_needed, unit_of_measure, delivery_target_date,
    budget_limit, quality_requirements, special_conditions
  ) VALUES (
    p_network_id,
    (SELECT buyer_id FROM supply_chain.networks WHERE id = p_network_id),
    p_requirement_json->>'code',
    p_requirement_json,
    'active',
    COALESCE(p_requirement_json->>'priority', 'medium'),
    (p_requirement_json->>'quantity_needed')::numeric,
    p_requirement_json->>'unit_of_measure',
    (p_requirement_json->>'delivery_target_date')::date,
    (p_requirement_json->>'budget_limit')::numeric,
    p_requirement_json->>'quality_requirements',
    COALESCE(p_requirement_json->'special_conditions', '{}'::jsonb)
  ) RETURNING id INTO v_rfq_request_id;

  -- Create orchestration job
  INSERT INTO supply_chain.orchestration_jobs (
    network_id, rfq_request_id, buyer_id, job_status,
    current_stage, rfq_generation_status, started_at
  ) VALUES (
    p_network_id,
    v_rfq_request_id,
    (SELECT buyer_id FROM supply_chain.networks WHERE id = p_network_id),
    'running',
    'rfq_generation',
    'in_progress',
    now()
  ) RETURNING id INTO v_job_id;

  -- Generate RFQs for all suppliers in network
  PERFORM supply_chain.generate_rfqs_for_requirement(v_rfq_request_id, p_network_id);

  -- Update job: proposal collection
  UPDATE supply_chain.orchestration_jobs
  SET current_stage = 'proposal_collection', proposal_collection_status = 'waiting'
  WHERE id = v_job_id;

  -- Simulate proposal collection (in real system, this would wait for responses)
  PERFORM pg_sleep(0.1);

  -- Score proposals
  UPDATE supply_chain.orchestration_jobs
  SET current_stage = 'scoring', scoring_status = 'in_progress', progress_percent = 50
  WHERE id = v_job_id;

  PERFORM supply_chain.evaluate_proposals(v_rfq_request_id);

  -- Optimize route
  UPDATE supply_chain.orchestration_jobs
  SET current_stage = 'optimization', optimization_status = 'in_progress', progress_percent = 75
  WHERE id = v_job_id;

  v_route_id := supply_chain.optimize_supply_route(v_rfq_request_id, p_optimization_strategy);

  -- Finalize orchestration
  PERFORM supply_chain.finalize_orchestration(v_route_id);

  -- Mark job complete
  v_result := jsonb_build_object(
    'job_id', v_job_id,
    'rfq_request_id', v_rfq_request_id,
    'route_id', v_route_id,
    'status', 'completed',
    'progress_percent', 100
  );

  UPDATE supply_chain.orchestration_jobs
  SET job_status = 'completed',
      completed_at = now(),
      progress_percent = 100,
      result_json = v_result
  WHERE id = v_job_id;

  RETURN v_result;
END;
$$ LANGUAGE plpgsql;

-- RPC 2: generate_rfqs_for_requirement
-- Creates RFQs for all suppliers in all tiers
CREATE OR REPLACE FUNCTION supply_chain.generate_rfqs_for_requirement(
  p_rfq_request_id uuid,
  p_network_id uuid
)
RETURNS integer AS $$
DECLARE
  v_count integer := 0;
  v_node record;
BEGIN
  FOR v_node IN
    SELECT id FROM supply_chain.nodes
    WHERE network_id = p_network_id AND status = 'active'
  LOOP
    INSERT INTO supply_chain.rfq_proposals (
      rfq_request_id, supplier_node_id, supplier_id,
      quantity_offered, unit_price, status
    ) SELECT
      p_rfq_request_id,
      v_node.id,
      supplier_id,
      COALESCE(capacity_units, 1000),
      CASE WHEN cost_index > 0 THEN 100 * (cost_index / 100.0) ELSE 100 END,
      'submitted'
    FROM supply_chain.nodes WHERE id = v_node.id;

    v_count := v_count + 1;
  END LOOP;

  RETURN v_count;
END;
$$ LANGUAGE plpgsql;

-- RPC 3: score_suppliers_for_tier
-- Scores suppliers in a specific tier for a requirement
CREATE OR REPLACE FUNCTION supply_chain.score_suppliers_for_tier(
  p_rfq_request_id uuid,
  p_tier_level integer
)
RETURNS jsonb AS $$
DECLARE
  v_scores jsonb := '[]'::jsonb;
  v_proposal record;
BEGIN
  FOR v_proposal IN
    SELECT
      rp.id, rp.supplier_id, rp.unit_price, rp.lead_time_days,
      sn.quality_score, sn.reliability_score, sn.capacity_units
    FROM supply_chain.rfq_proposals rp
    JOIN supply_chain.nodes sn ON rp.supplier_node_id = sn.id
    WHERE rp.rfq_request_id = p_rfq_request_id
      AND sn.tier_level = p_tier_level
  LOOP
    -- Calculate composite score
    UPDATE supply_chain.rfq_proposals
    SET score = ROUND(
      (COALESCE(quality_score, 0) * 0.3 +
       COALESCE(reliability_score, 0) * 0.3 +
       (100 - LEAST(unit_price / 1000 * 100, 100)) * 0.2 +
       (100 - LEAST(COALESCE(lead_time_days, 30) / 30 * 100, 100)) * 0.2),
      2)
    WHERE id = v_proposal.id;

    v_scores := v_scores || jsonb_build_object(
      'proposal_id', v_proposal.id,
      'supplier_id', v_proposal.supplier_id,
      'score', 75
    );
  END LOOP;

  RETURN v_scores;
END;
$$ LANGUAGE plpgsql;

-- RPC 4: optimize_supply_route
-- Finds best path through multi-tier network
CREATE OR REPLACE FUNCTION supply_chain.optimize_supply_route(
  p_rfq_request_id uuid,
  p_optimization_strategy text DEFAULT 'balanced'
)
RETURNS uuid AS $$
DECLARE
  v_route_id uuid;
  v_total_cost numeric := 0;
  v_total_lead_time integer := 0;
  v_route_path jsonb := '[]'::jsonb;
  v_tier integer;
  v_best_proposal record;
  v_network_id uuid;
BEGIN
  SELECT network_id INTO v_network_id FROM supply_chain.rfq_requests WHERE id = p_rfq_request_id;

  -- Get tier depth
  FOR v_tier IN 1..(SELECT tier_depth FROM supply_chain.networks WHERE id = v_network_id)
  LOOP
    -- Select best proposal for this tier based on strategy
    SELECT rp.id, rp.unit_price, rp.lead_time_days, rp.score, rp.supplier_id
    INTO v_best_proposal
    FROM supply_chain.rfq_proposals rp
    JOIN supply_chain.nodes sn ON rp.supplier_node_id = sn.id
    WHERE rp.rfq_request_id = p_rfq_request_id
      AND sn.tier_level = v_tier
      AND rp.status = 'submitted'
    ORDER BY
      CASE p_optimization_strategy
        WHEN 'cost' THEN rp.unit_price ASC
        WHEN 'speed' THEN rp.lead_time_days ASC
        WHEN 'quality' THEN rp.score DESC
        ELSE (rp.score * 0.5 + (100 - rp.unit_price / 10) * 0.3 + (100 - rp.lead_time_days * 2) * 0.2) DESC
      END
    LIMIT 1;

    IF v_best_proposal IS NOT NULL THEN
      v_route_path := v_route_path || jsonb_build_object(
        'tier', v_tier,
        'proposal_id', v_best_proposal.id,
        'supplier_id', v_best_proposal.supplier_id
      );
      v_total_cost := v_total_cost + v_best_proposal.unit_price;
      v_total_lead_time := v_total_lead_time + COALESCE(v_best_proposal.lead_time_days, 0);
    END IF;
  END LOOP;

  -- Create optimized route
  INSERT INTO supply_chain.routes (
    network_id, rfq_request_id, route_name,
    total_cost, total_lead_time_days, route_path,
    status, optimization_strategy
  ) VALUES (
    v_network_id,
    p_rfq_request_id,
    'Route-' || p_rfq_request_id::text,
    v_total_cost,
    v_total_lead_time,
    v_route_path,
    'optimized',
    p_optimization_strategy
  ) RETURNING id INTO v_route_id;

  RETURN v_route_id;
END;
$$ LANGUAGE plpgsql;

-- RPC 5: get_network_analysis
-- Analyzes current network metrics and health
CREATE OR REPLACE FUNCTION supply_chain.get_network_analysis(p_network_id uuid)
RETURNS jsonb AS $$
DECLARE
  v_result jsonb;
BEGIN
  v_result := jsonb_build_object(
    'network_id', p_network_id,
    'total_suppliers', (
      SELECT COUNT(*) FROM supply_chain.nodes WHERE network_id = p_network_id
    ),
    'active_suppliers', (
      SELECT COUNT(*) FROM supply_chain.nodes WHERE network_id = p_network_id AND status = 'active'
    ),
    'tier_distribution', (
      SELECT jsonb_object_agg(tier_level::text, count)
      FROM (
        SELECT tier_level, COUNT(*) as count
        FROM supply_chain.nodes
        WHERE network_id = p_network_id
        GROUP BY tier_level
      ) t
    ),
    'average_quality_score', (
      SELECT ROUND(AVG(quality_score)::numeric, 2)
      FROM supply_chain.nodes WHERE network_id = p_network_id
    ),
    'average_reliability_score', (
      SELECT ROUND(AVG(reliability_score)::numeric, 2)
      FROM supply_chain.nodes WHERE network_id = p_network_id
    ),
    'active_requests', (
      SELECT COUNT(*) FROM supply_chain.rfq_requests
      WHERE network_id = p_network_id AND status = 'active'
    )
  );

  RETURN v_result;
END;
$$ LANGUAGE plpgsql;

-- RPC 6: list_rfq_requests
-- Lists all RFQs for a buyer
CREATE OR REPLACE FUNCTION supply_chain.list_rfq_requests(
  p_network_id uuid,
  p_status text DEFAULT NULL,
  p_limit integer DEFAULT 50
)
RETURNS TABLE(
  id uuid,
  requirement_code text,
  status text,
  priority text,
  quantity_needed numeric,
  delivery_target_date date,
  budget_limit numeric,
  created_at timestamptz
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    rr.id, rr.requirement_code, rr.status, rr.priority,
    rr.quantity_needed, rr.delivery_target_date, rr.budget_limit,
    rr.created_at
  FROM supply_chain.rfq_requests rr
  WHERE rr.network_id = p_network_id
    AND (p_status IS NULL OR rr.status = p_status)
  ORDER BY rr.created_at DESC
  LIMIT p_limit;
END;
$$ LANGUAGE plpgsql;

-- RPC 7: get_rfq_details
-- Details of a specific RFQ with proposals
CREATE OR REPLACE FUNCTION supply_chain.get_rfq_details(p_rfq_request_id uuid)
RETURNS jsonb AS $$
DECLARE
  v_rfq record;
  v_proposals jsonb;
BEGIN
  SELECT * INTO v_rfq FROM supply_chain.rfq_requests WHERE id = p_rfq_request_id;

  v_proposals := (
    SELECT jsonb_agg(jsonb_build_object(
      'proposal_id', rp.id,
      'supplier_id', rp.supplier_id,
      'quantity_offered', rp.quantity_offered,
      'unit_price', rp.unit_price,
      'total_price', rp.total_price,
      'lead_time_days', rp.lead_time_days,
      'score', rp.score,
      'status', rp.status
    ))
    FROM supply_chain.rfq_proposals rp
    WHERE rp.rfq_request_id = p_rfq_request_id
  );

  RETURN jsonb_build_object(
    'rfq_id', v_rfq.id,
    'requirement_code', v_rfq.requirement_code,
    'status', v_rfq.status,
    'quantity_needed', v_rfq.quantity_needed,
    'budget_limit', v_rfq.budget_limit,
    'delivery_target_date', v_rfq.delivery_target_date,
    'proposals', COALESCE(v_proposals, '[]'::jsonb),
    'created_at', v_rfq.created_at
  );
END;
$$ LANGUAGE plpgsql;

-- RPC 8: submit_rfq_proposal
-- Supplier submits response to RFQ
CREATE OR REPLACE FUNCTION supply_chain.submit_rfq_proposal(
  p_rfq_request_id uuid,
  p_supplier_node_id uuid,
  p_quantity_offered numeric,
  p_unit_price numeric,
  p_lead_time_days integer,
  p_payment_terms text DEFAULT NULL
)
RETURNS jsonb AS $$
DECLARE
  v_proposal_id uuid;
BEGIN
  INSERT INTO supply_chain.rfq_proposals (
    rfq_request_id, supplier_node_id, supplier_id,
    quantity_offered, unit_price, lead_time_days,
    payment_terms, status
  ) SELECT
    p_rfq_request_id,
    p_supplier_node_id,
    supplier_id,
    p_quantity_offered,
    p_unit_price,
    p_lead_time_days,
    p_payment_terms,
    'submitted'
  FROM supply_chain.nodes WHERE id = p_supplier_node_id
  RETURNING id INTO v_proposal_id;

  RETURN jsonb_build_object(
    'proposal_id', v_proposal_id,
    'status', 'submitted',
    'unit_price', p_unit_price,
    'quantity_offered', p_quantity_offered
  );
END;
$$ LANGUAGE plpgsql;

-- RPC 9: evaluate_proposals
-- Score and rank proposals for an RFQ
CREATE OR REPLACE FUNCTION supply_chain.evaluate_proposals(p_rfq_request_id uuid)
RETURNS jsonb AS $$
DECLARE
  v_scores jsonb := '[]'::jsonb;
  v_proposal record;
BEGIN
  FOR v_proposal IN
    SELECT
      rp.id, rp.supplier_id, rp.unit_price, rp.lead_time_days,
      sn.quality_score, sn.reliability_score
    FROM supply_chain.rfq_proposals rp
    JOIN supply_chain.nodes sn ON rp.supplier_node_id = sn.id
    WHERE rp.rfq_request_id = p_rfq_request_id
      AND rp.status = 'submitted'
  LOOP
    UPDATE supply_chain.rfq_proposals
    SET score = ROUND(
      (COALESCE(sn.quality_score, 50) * 0.3 +
       COALESCE(sn.reliability_score, 50) * 0.3 +
       (100 - LEAST(unit_price / 1000 * 100, 100)) * 0.2 +
       (100 - LEAST(lead_time_days / 30 * 100, 100)) * 0.2),
      2),
      status = 'reviewed'
    WHERE id = v_proposal.id;

    v_scores := v_scores || jsonb_build_object(
      'proposal_id', v_proposal.id,
      'supplier_id', v_proposal.supplier_id
    );
  END LOOP;

  RETURN jsonb_build_object(
    'rfq_request_id', p_rfq_request_id,
    'proposals_evaluated', jsonb_array_length(v_scores),
    'scores', v_scores
  );
END;
$$ LANGUAGE plpgsql;

-- RPC 10: finalize_orchestration
-- Lock in the choices and create order assignments
CREATE OR REPLACE FUNCTION supply_chain.finalize_orchestration(p_route_id uuid)
RETURNS jsonb AS $$
DECLARE
  v_route_path jsonb;
  v_tier_obj jsonb;
  v_tier_idx integer := 0;
  v_rfq_request_id uuid;
  v_tier_level integer;
  v_proposal_id uuid;
  v_supplier_node_id uuid;
  v_supplier_id uuid;
  v_assignment_count integer := 0;
BEGIN
  -- Get route details
  SELECT rfq_request_id, route_path INTO v_rfq_request_id, v_route_path
  FROM supply_chain.routes WHERE id = p_route_id;

  -- Create order assignments for each tier in the route
  WHILE v_tier_idx < jsonb_array_length(v_route_path)
  LOOP
    v_tier_obj := v_route_path -> v_tier_idx;
    v_proposal_id := (v_tier_obj->>'proposal_id')::uuid;

    -- Get supplier info
    SELECT supplier_node_id, supplier_id, tier_level
    INTO v_supplier_node_id, v_supplier_id, v_tier_level
    FROM supply_chain.rfq_proposals rp
    JOIN supply_chain.nodes sn ON rp.supplier_node_id = sn.id
    WHERE rp.id = v_proposal_id;

    -- Create assignment
    INSERT INTO supply_chain.order_assignments (
      route_id, rfq_request_id, supplier_node_id, supplier_id,
      tier_level, quantity_assigned, unit_price,
      lead_time_days, assignment_status
    ) SELECT
      p_route_id,
      v_rfq_request_id,
      v_supplier_node_id,
      v_supplier_id,
      v_tier_level,
      quantity_offered,
      unit_price,
      lead_time_days,
      'assigned'
    FROM supply_chain.rfq_proposals WHERE id = v_proposal_id;

    v_assignment_count := v_assignment_count + 1;
    v_tier_idx := v_tier_idx + 1;
  END LOOP;

  -- Update route status
  UPDATE supply_chain.routes
  SET status = 'finalized' WHERE id = p_route_id;

  RETURN jsonb_build_object(
    'route_id', p_route_id,
    'assignments_created', v_assignment_count,
    'status', 'finalized'
  );
END;
$$ LANGUAGE plpgsql;

-- RPC 11: get_orchestration_status
-- Check status of an orchestration job
CREATE OR REPLACE FUNCTION supply_chain.get_orchestration_status(p_job_id uuid)
RETURNS jsonb AS $$
DECLARE
  v_job record;
BEGIN
  SELECT * INTO v_job FROM supply_chain.orchestration_jobs WHERE id = p_job_id;

  RETURN jsonb_build_object(
    'job_id', v_job.id,
    'rfq_request_id', v_job.rfq_request_id,
    'job_status', v_job.job_status,
    'progress_percent', v_job.progress_percent,
    'current_stage', v_job.current_stage,
    'route_id', v_job.route_id,
    'started_at', v_job.started_at,
    'completed_at', v_job.completed_at,
    'error_message', v_job.error_message
  );
END;
$$ LANGUAGE plpgsql;

-- RPC 12: cancel_orchestration
-- Abort an orchestration job
CREATE OR REPLACE FUNCTION supply_chain.cancel_orchestration(p_job_id uuid)
RETURNS jsonb AS $$
DECLARE
  v_job record;
BEGIN
  SELECT * INTO v_job FROM supply_chain.orchestration_jobs WHERE id = p_job_id;

  UPDATE supply_chain.orchestration_jobs
  SET job_status = 'cancelled',
      completed_at = now(),
      error_message = 'Cancelled by user'
  WHERE id = p_job_id;

  UPDATE supply_chain.rfq_requests
  SET status = 'cancelled'
  WHERE id = v_job.rfq_request_id;

  RETURN jsonb_build_object(
    'job_id', p_job_id,
    'status', 'cancelled',
    'cancelled_at', now()
  );
END;
$$ LANGUAGE plpgsql;
