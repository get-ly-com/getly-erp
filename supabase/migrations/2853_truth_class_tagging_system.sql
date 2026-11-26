-- Phase 3: Data Platform & Analytics - Sub-task 3
-- Migration 2853: Truth-Class Tagging System

CREATE SCHEMA IF NOT EXISTS provenance;
CREATE TYPE truth_class AS ENUM ('VERIFIED','TRUSTED_SOURCE','AI_ESTIMATE','DERIVED','SYSTEM_DEFAULT','USER_IMPORT','THIRD_PARTY','PROVISIONAL','ARCHIVED','UNKNOWN');

CREATE TABLE provenance.entity_field_provenance (
  id BIGSERIAL PRIMARY KEY,
  entity_type VARCHAR(50) NOT NULL,
  entity_id UUID NOT NULL,
  entity_number VARCHAR(50),
  tenant_id UUID NOT NULL,
  company_id UUID NOT NULL,
  field_name VARCHAR(100) NOT NULL,
  field_type VARCHAR(50),
  field_value TEXT,
  truth_class truth_class NOT NULL DEFAULT 'UNKNOWN'::truth_class,
  confidence_score NUMERIC(5,2),
  source VARCHAR(100) NOT NULL,
  source_detail JSONB,
  source_timestamp TIMESTAMP WITH TIME ZONE,
  transformed_by VARCHAR(100),
  transformation_description TEXT,
  created_by UUID,
  modified_by UUID,
  modified_at TIMESTAMP WITH TIME ZONE,
  verified_by UUID,
  verified_at TIMESTAMP WITH TIME ZONE,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  INDEX idx_entity (entity_type, entity_id),
  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_truth_class (truth_class),
  INDEX idx_field_name (field_name)
);

CREATE TABLE provenance.provenance_audit_events (
  id BIGSERIAL PRIMARY KEY,
  entity_field_provenance_id BIGINT NOT NULL REFERENCES provenance.entity_field_provenance(id) ON DELETE CASCADE,
  event_type VARCHAR(50),
  previous_truth_class truth_class,
  new_truth_class truth_class,
  previous_confidence NUMERIC(5,2),
  new_confidence NUMERIC(5,2),
  modified_by UUID NOT NULL,
  event_description TEXT,
  reason_for_change TEXT,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  INDEX idx_event_type (event_type)
);

CREATE TABLE provenance.truth_class_disputes (
  id BIGSERIAL PRIMARY KEY,
  entity_field_provenance_id BIGINT NOT NULL REFERENCES provenance.entity_field_provenance(id) ON DELETE CASCADE,
  dispute_reason TEXT NOT NULL,
  disputed_by UUID NOT NULL,
  dispute_evidence TEXT,
  dispute_evidence_docs TEXT[],
  status VARCHAR(20) DEFAULT 'open',
  reviewed_by UUID,
  resolution TEXT,
  resolved_at TIMESTAMP WITH TIME ZONE,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  INDEX idx_entity_provenance (entity_field_provenance_id),
  INDEX idx_status (status)
);

CREATE OR REPLACE FUNCTION provenance.upsert_field_provenance(p_entity_type VARCHAR, p_entity_id UUID, p_entity_number VARCHAR, p_tenant_id UUID, p_company_id UUID, p_field_name VARCHAR, p_field_type VARCHAR, p_field_value TEXT, p_truth_class truth_class, p_confidence_score NUMERIC DEFAULT NULL, p_source VARCHAR, p_source_detail JSONB DEFAULT NULL, p_created_by UUID DEFAULT NULL) RETURNS TABLE(success BOOLEAN, provenance_id BIGINT, message TEXT) AS $$ DECLARE v_provenance_id BIGINT; v_exists BOOLEAN; BEGIN SELECT EXISTS(SELECT 1 FROM provenance.entity_field_provenance WHERE entity_type = p_entity_type AND entity_id = p_entity_id AND field_name = p_field_name) INTO v_exists; IF v_exists THEN UPDATE provenance.entity_field_provenance SET field_value = p_field_value, truth_class = p_truth_class, confidence_score = p_confidence_score, source = p_source, source_detail = p_source_detail, modified_by = COALESCE(p_created_by, auth.uid()), modified_at = NOW(), updated_at = NOW() WHERE entity_type = p_entity_type AND entity_id = p_entity_id AND field_name = p_field_name RETURNING id INTO v_provenance_id; ELSE INSERT INTO provenance.entity_field_provenance (entity_type, entity_id, entity_number, tenant_id, company_id, field_name, field_type, field_value, truth_class, confidence_score, source, source_detail, created_by) VALUES (p_entity_type, p_entity_id, p_entity_number, p_tenant_id, p_company_id, p_field_name, p_field_type, p_field_value, p_truth_class, p_confidence_score, p_source, p_source_detail, COALESCE(p_created_by, auth.uid())) RETURNING id INTO v_provenance_id; END IF; RETURN QUERY SELECT true::BOOLEAN, v_provenance_id, 'Field provenance recorded'; EXCEPTION WHEN OTHERS THEN RETURN QUERY SELECT false::BOOLEAN, NULL::BIGINT, SQLERRM; END; $$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION provenance.get_field_provenance(p_entity_type VARCHAR, p_entity_id UUID, p_field_name VARCHAR) RETURNS TABLE(entity_type VARCHAR, entity_id UUID, field_name VARCHAR, field_value TEXT, truth_class VARCHAR, confidence_score NUMERIC, source VARCHAR, source_detail JSONB, created_at TIMESTAMP WITH TIME ZONE, modified_at TIMESTAMP WITH TIME ZONE, verified_at TIMESTAMP WITH TIME ZONE) AS $$ BEGIN RETURN QUERY SELECT efp.entity_type::VARCHAR, efp.entity_id, efp.field_name::VARCHAR, efp.field_value, efp.truth_class::TEXT::VARCHAR, efp.confidence_score, efp.source::VARCHAR, efp.source_detail, efp.created_at, efp.modified_at, efp.verified_at FROM provenance.entity_field_provenance efp WHERE efp.entity_type = p_entity_type AND efp.entity_id = p_entity_id AND efp.field_name = p_field_name; END; $$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION provenance.verify_field_value(p_entity_field_provenance_id BIGINT, p_verified_by UUID) RETURNS TABLE(success BOOLEAN, message TEXT) AS $$ BEGIN UPDATE provenance.entity_field_provenance SET verified_by = p_verified_by, verified_at = NOW(), truth_class = 'VERIFIED'::truth_class, confidence_score = 100, updated_at = NOW() WHERE id = p_entity_field_provenance_id; RETURN QUERY SELECT true::BOOLEAN, 'Field value verified'; EXCEPTION WHEN OTHERS THEN RETURN QUERY SELECT false::BOOLEAN, SQLERRM; END; $$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION provenance.challenge_field_value(p_entity_field_provenance_id BIGINT, p_dispute_reason TEXT, p_disputed_by UUID, p_evidence_docs TEXT[] DEFAULT NULL) RETURNS TABLE(success BOOLEAN, dispute_id BIGINT, message TEXT) AS $$ DECLARE v_dispute_id BIGINT; BEGIN INSERT INTO provenance.truth_class_disputes (entity_field_provenance_id, dispute_reason, disputed_by, dispute_evidence_docs) VALUES (p_entity_field_provenance_id, p_dispute_reason, p_disputed_by, p_evidence_docs) RETURNING id INTO v_dispute_id; UPDATE provenance.entity_field_provenance SET truth_class = 'PROVISIONAL'::truth_class, updated_at = NOW() WHERE id = p_entity_field_provenance_id; RETURN QUERY SELECT true::BOOLEAN, v_dispute_id, 'Field value challenged. Under review.'; EXCEPTION WHEN OTHERS THEN RETURN QUERY SELECT false::BOOLEAN, NULL::BIGINT, SQLERRM; END; $$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT USAGE ON SCHEMA provenance TO public;
GRANT SELECT ON ALL TABLES IN SCHEMA provenance TO public;
GRANT EXECUTE ON FUNCTION provenance.upsert_field_provenance TO authenticated;
GRANT EXECUTE ON FUNCTION provenance.get_field_provenance TO authenticated;
GRANT EXECUTE ON FUNCTION provenance.verify_field_value TO authenticated;
GRANT EXECUTE ON FUNCTION provenance.challenge_field_value TO authenticated;
