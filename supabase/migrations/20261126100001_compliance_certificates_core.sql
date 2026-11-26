-- Phase 4: Compliance Certificate System - Core Tables
-- Migration 1826: Create compliance certificates infrastructure
-- Cryptographically signed compliance certificates for banks/insurers
-- Applied: 2026-11-26

CREATE SCHEMA IF NOT EXISTS compliance_insurance;
GRANT USAGE ON SCHEMA compliance_insurance TO authenticated;

-- Core compliance certificates table
CREATE TABLE IF NOT EXISTS compliance_insurance.compliance_certificates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  country TEXT NOT NULL,
  issued_date TIMESTAMP NOT NULL DEFAULT NOW(),
  expiry_date TIMESTAMP NOT NULL,
  compliance_score INT NOT NULL CHECK (compliance_score >= 0 AND compliance_score <= 100),
  verification_hash TEXT NOT NULL UNIQUE,
  cryptographic_signature TEXT NOT NULL,
  signature_algorithm TEXT DEFAULT 'RSA-2048',
  jwt_token TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'expired', 'revoked', 'pending_renewal')),
  audit_trail JSONB DEFAULT '[]'::jsonb,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  FOREIGN KEY (tenant_id, company_id) REFERENCES public.company_members(tenant_id, company_id) ON DELETE CASCADE
);

CREATE INDEX idx_compliance_certs_tenant ON compliance_insurance.compliance_certificates(tenant_id);
CREATE INDEX idx_compliance_certs_company ON compliance_insurance.compliance_certificates(company_id);
CREATE INDEX idx_compliance_certs_country ON compliance_insurance.compliance_certificates(country);
CREATE INDEX idx_compliance_certs_expiry ON compliance_insurance.compliance_certificates(expiry_date);
CREATE INDEX idx_compliance_certs_status ON compliance_insurance.compliance_certificates(status);
CREATE INDEX idx_compliance_certs_verification_hash ON compliance_insurance.compliance_certificates(verification_hash);

-- Compliance score history for trend analysis
CREATE TABLE IF NOT EXISTS compliance_insurance.compliance_score_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  score INT NOT NULL CHECK (score >= 0 AND score <= 100),
  audit_date DATE NOT NULL,
  factors_json JSONB NOT NULL,
  score_components JSONB DEFAULT '{}', -- {regulatory_compliance: 25, audit_history: 30, financial_stability: 20, operational_risk: 15, market_behavior: 10}
  timestamp TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_score_history_tenant ON compliance_insurance.compliance_score_history(tenant_id);
CREATE INDEX idx_score_history_company ON compliance_insurance.compliance_score_history(company_id);
CREATE INDEX idx_score_history_date ON compliance_insurance.compliance_score_history(audit_date);

-- Certificate verification audit trail
CREATE TABLE IF NOT EXISTS compliance_insurance.certificate_verification_audit (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  certificate_id UUID NOT NULL REFERENCES compliance_insurance.compliance_certificates(id) ON DELETE CASCADE,
  verifier_id TEXT NOT NULL, -- Bank/Insurance ID
  verification_code TEXT NOT NULL,
  verification_timestamp TIMESTAMP NOT NULL DEFAULT NOW(),
  verification_result TEXT NOT NULL CHECK (verification_result IN ('verified', 'invalid', 'expired', 'revoked', 'forgery_attempt')),
  compliance_proof JSONB NOT NULL,
  verifier_ip_address TEXT,
  verifier_user_agent TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_verification_audit_cert ON compliance_insurance.certificate_verification_audit(certificate_id);
CREATE INDEX idx_verification_audit_verifier ON compliance_insurance.certificate_verification_audit(verifier_id);
CREATE INDEX idx_verification_audit_timestamp ON compliance_insurance.certificate_verification_audit(verification_timestamp);
CREATE INDEX idx_verification_audit_result ON compliance_insurance.certificate_verification_audit(verification_result);

-- Grant table permissions
GRANT SELECT ON compliance_insurance.compliance_certificates TO authenticated;
GRANT SELECT ON compliance_insurance.compliance_score_history TO authenticated;
GRANT SELECT ON compliance_insurance.certificate_verification_audit TO authenticated;
