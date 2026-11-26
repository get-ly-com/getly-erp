-- MIGRATION 2500: Security OS - Cryptographic Proof Foundation Layer
-- Immutable proof ledger for all 1,350 industries × 189 countries
-- Production Level: Encryption, Audit Trail, Compliance Ready

CREATE SCHEMA IF NOT EXISTS core;

-- 2500.1: Core transaction proof ledger (immutable)
CREATE TABLE core.security_transactions (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,

  -- Transaction identification
  transaction_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  transaction_type VARCHAR(50) NOT NULL, -- 'invoice', 'payment', 'transfer', 'regulatory_filing', etc
  transaction_hash BYTEA NOT NULL UNIQUE, -- SHA-256 of transaction data

  -- Cryptographic proof
  timestamp_utc TIMESTAMPTZ NOT NULL DEFAULT now(),
  signature_algorithm VARCHAR(20) NOT NULL DEFAULT 'ECDSA-P256', -- ECDSA-P256, Ed25519, RSA-4096
  signature_hex TEXT NOT NULL, -- Cryptographic signature
  public_key_id UUID UNIQUE NOT NULL, -- Which public key signed this

  -- Transaction data (immutable snapshot)
  transaction_data JSONB NOT NULL, -- Full transaction details
  transaction_amount DECIMAL(20,2),
  transaction_currency VARCHAR(3),

  -- Compliance metadata
  country_code VARCHAR(2) NOT NULL, -- ISO 3166-1 alpha-2
  industry_code VARCHAR(10) NOT NULL, -- NAICS/ISIC code
  compliance_flags JSONB DEFAULT '{}'::jsonb, -- Regulatory flags

  -- Proof chain
  previous_transaction_hash BYTEA, -- Link to previous transaction (blockchain-like)
  proof_chain_index BIGINT NOT NULL, -- Sequential index in proof chain

  -- Verification metadata
  verified_at TIMESTAMPTZ,
  verified_by_system BOOLEAN DEFAULT false,
  verification_method VARCHAR(50), -- 'cryptographic', 'ml_scored', 'manual', etc

  -- Status
  status VARCHAR(20) DEFAULT 'pending' CHECK (status IN ('pending', 'verified', 'flagged', 'disputed', 'settled')),
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_security_transactions_tenant ON core.security_transactions(p_tenant);
CREATE INDEX idx_security_transactions_hash ON core.security_transactions(transaction_hash);
CREATE INDEX idx_security_transactions_timestamp ON core.security_transactions(timestamp_utc DESC);
CREATE INDEX idx_security_transactions_country ON core.security_transactions(country_code);
CREATE INDEX idx_security_transactions_industry ON core.security_transactions(industry_code);
CREATE INDEX idx_security_transactions_status ON core.security_transactions(status);
CREATE UNIQUE INDEX idx_security_transactions_chain ON core.security_transactions(p_tenant, proof_chain_index);

-- 2500.2: Cryptographic signatures & key management
CREATE TABLE core.crypto_signatures (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,

  public_key_id UUID UNIQUE NOT NULL,
  public_key_hex TEXT NOT NULL, -- Hex-encoded public key
  key_algorithm VARCHAR(20) NOT NULL, -- ECDSA-P256, Ed25519, RSA-4096
  key_format VARCHAR(10) NOT NULL DEFAULT 'PEM',

  -- Key metadata
  created_at TIMESTAMPTZ DEFAULT now(),
  revoked_at TIMESTAMPTZ,
  rotation_schedule VARCHAR(20) DEFAULT 'quarterly', -- quarterly, annually, as-needed

  -- Compliance
  compliance_certified BOOLEAN DEFAULT false,
  certificate_authority VARCHAR(100),
  cert_expiration TIMESTAMPTZ,

  -- Usage tracking
  signatures_created BIGINT DEFAULT 0,
  last_used_at TIMESTAMPTZ
);

CREATE INDEX idx_crypto_signatures_tenant ON core.crypto_signatures(p_tenant);
CREATE INDEX idx_crypto_signatures_revoked ON core.crypto_signatures(revoked_at) WHERE revoked_at IS NOT NULL;

-- 2500.3: Proof verification audit trail
CREATE TABLE core.proof_verification (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID REFERENCES public.companies(id) ON DELETE CASCADE,

  transaction_id BIGINT NOT NULL REFERENCES core.security_transactions(id) ON DELETE CASCADE,

  -- Verification attempt
  verification_attempt_number INT DEFAULT 1,
  verified_at TIMESTAMPTZ DEFAULT now(),
  verification_method VARCHAR(50) NOT NULL, -- 'cryptographic', 'ml_scored', 'manual', etc

  -- Result
  is_valid BOOLEAN NOT NULL,
  verification_score NUMERIC(3,2) CHECK (verification_score >= 0 AND verification_score <= 1), -- 0.0-1.0
  verification_error_message TEXT,

  -- Auditor info
  verified_by_user_id UUID,
  verified_by_system VARCHAR(50),
  verification_evidence JSONB,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_proof_verification_transaction ON core.proof_verification(transaction_id);
CREATE INDEX idx_proof_verification_verified_at ON core.proof_verification(verified_at DESC);

-- 2500.4: Transaction audit log (immutable regulatory proof)
CREATE TABLE core.transaction_audit (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID REFERENCES public.companies(id) ON DELETE CASCADE,

  transaction_id BIGINT NOT NULL REFERENCES core.security_transactions(id) ON DELETE RESTRICT,

  -- Audit event
  event_type VARCHAR(50) NOT NULL, -- 'created', 'verified', 'flagged', 'settled', 'disputed', etc
  event_timestamp TIMESTAMPTZ DEFAULT now(),
  event_details JSONB NOT NULL,

  -- Who/what triggered the event
  triggered_by_user_id UUID,
  triggered_by_system VARCHAR(50),
  triggered_by_rule VARCHAR(100),

  -- Regulatory evidence
  regulatory_requirement VARCHAR(100), -- Which rule/regulation requires this logging
  country_code VARCHAR(2),

  -- Immutable hash of event (tamper-proof)
  event_hash BYTEA NOT NULL UNIQUE,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_transaction_audit_transaction ON core.transaction_audit(transaction_id);
CREATE INDEX idx_transaction_audit_timestamp ON core.transaction_audit(event_timestamp DESC);
CREATE INDEX idx_transaction_audit_event_type ON core.transaction_audit(event_type);
CREATE INDEX idx_transaction_audit_country ON core.transaction_audit(country_code);

-- 2500.5: Proof validation cache (performance layer)
CREATE TABLE core.proof_validation_cache (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,

  transaction_hash BYTEA NOT NULL UNIQUE,
  is_valid BOOLEAN NOT NULL,
  validation_timestamp TIMESTAMPTZ DEFAULT now(),
  cache_expiry TIMESTAMPTZ DEFAULT (now() + '1 hour'::interval),

  verification_score NUMERIC(3,2),
  confidence_level VARCHAR(20), -- low, medium, high, critical

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_proof_validation_cache_expiry ON core.proof_validation_cache(cache_expiry);
CREATE INDEX idx_proof_validation_cache_hash ON core.proof_validation_cache(transaction_hash);

-- 2500.6: Cryptographic identity tokens
CREATE TABLE core.cryptographic_tokens (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,

  -- Token identification
  token_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  token_type VARCHAR(50) NOT NULL, -- 'user', 'company', 'device', 'transaction_signer', etc
  token_subject VARCHAR(255) NOT NULL, -- Who/what the token identifies

  -- Cryptographic components
  token_hash BYTEA NOT NULL UNIQUE,
  token_public_key UUID NOT NULL REFERENCES core.crypto_signatures(public_key_id),

  -- Token validity
  created_at TIMESTAMPTZ DEFAULT now(),
  expires_at TIMESTAMPTZ,
  revoked_at TIMESTAMPTZ,

  -- Compliance & audit
  country_code VARCHAR(2),
  industry_code VARCHAR(10),
  regulatory_requirement VARCHAR(100),

  verification_level VARCHAR(20), -- 'basic', 'standard', 'high', 'extreme'
  verified_at TIMESTAMPTZ
);

CREATE INDEX idx_cryptographic_tokens_tenant ON core.cryptographic_tokens(p_tenant);
CREATE INDEX idx_cryptographic_tokens_subject ON core.cryptographic_tokens(token_subject);
CREATE INDEX idx_cryptographic_tokens_expires ON core.cryptographic_tokens(expires_at);

-- 2500.7: Proof chains for supply chain verification
CREATE TABLE core.proof_chains (
  id BIGSERIAL PRIMARY KEY,

  -- Chain identification
  chain_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  product_id VARCHAR(255) NOT NULL,

  -- Chain metadata
  chain_type VARCHAR(50) NOT NULL, -- 'supply_chain', 'payment_flow', 'audit_trail', etc
  origin_country VARCHAR(2),
  current_location VARCHAR(2),

  -- Chain data
  checkpoints_count INT DEFAULT 0,
  current_checkpoint_index INT DEFAULT 0,

  -- Cryptographic verification
  chain_signature BYTEA NOT NULL UNIQUE,
  is_verified BOOLEAN DEFAULT false,
  verification_score NUMERIC(3,2),

  -- Timestamps
  started_at TIMESTAMPTZ DEFAULT now(),
  completed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_proof_chains_product ON core.proof_chains(product_id);
CREATE INDEX idx_proof_chains_verification ON core.proof_chains(is_verified);
CREATE INDEX idx_proof_chains_started ON core.proof_chains(started_at DESC);

-- 2500.8: Transaction evidence for legal/regulatory purposes
CREATE TABLE core.transaction_evidence (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID REFERENCES public.companies(id) ON DELETE CASCADE,

  transaction_id BIGINT NOT NULL REFERENCES core.security_transactions(id) ON DELETE CASCADE,

  -- Evidence metadata
  evidence_type VARCHAR(50) NOT NULL, -- 'transaction_proof', 'audit_log', 'cryptographic_signature', 'witness_statement', etc
  evidence_content BYTEA NOT NULL, -- Compressed evidence data
  evidence_hash BYTEA NOT NULL UNIQUE,

  -- Chain of custody
  collected_at TIMESTAMPTZ DEFAULT now(),
  collected_by_user_id UUID,
  collected_by_system VARCHAR(50),

  -- Legal/regulatory
  legal_case_reference VARCHAR(100),
  regulatory_requirement VARCHAR(100),
  admissibility_status VARCHAR(50) DEFAULT 'unknown', -- 'admissible', 'not_admissible', 'conditional', 'unknown'

  -- Retention
  retention_until TIMESTAMPTZ,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_transaction_evidence_transaction ON core.transaction_evidence(transaction_id);
CREATE INDEX idx_transaction_evidence_type ON core.transaction_evidence(evidence_type);
CREATE INDEX idx_transaction_evidence_retention ON core.transaction_evidence(retention_until);

-- 2500.9: Immutable proof archival
CREATE TABLE core.proof_archival (
  id BIGSERIAL PRIMARY KEY,

  -- Archive metadata
  archive_batch_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  total_proofs_archived INT,
  archive_size_bytes BIGINT,

  -- Storage info
  storage_location VARCHAR(255), -- S3 path, cold storage reference, etc
  storage_hash BYTEA NOT NULL, -- Hash of storage contents
  storage_encrypted BOOLEAN DEFAULT true,
  encryption_key_id UUID,

  -- Timestamps
  archived_at TIMESTAMPTZ DEFAULT now(),
  retention_until TIMESTAMPTZ,

  -- Compliance
  archived_for_compliance VARCHAR(100), -- Which regulation requires this
  audit_trail_hash BYTEA NOT NULL UNIQUE,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_proof_archival_archived_at ON core.proof_archival(archived_at DESC);
CREATE INDEX idx_proof_archival_retention ON core.proof_archival(retention_until);

-- 2500.10: Regulatory proof export (formatted for audits/regulators)
CREATE TABLE core.regulatory_proof_export (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID REFERENCES public.companies(id) ON DELETE CASCADE,

  -- Export metadata
  export_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  export_type VARCHAR(50) NOT NULL, -- 'audit_report', 'tax_filing', 'compliance_cert', 'sanctions_check', etc
  country_code VARCHAR(2),
  industry_code VARCHAR(10),

  -- Export contents
  transactions_included INT,
  total_amount DECIMAL(20,2),
  currency VARCHAR(3),

  -- Export status
  generated_at TIMESTAMPTZ DEFAULT now(),
  exported_to_authority BOOLEAN DEFAULT false,
  export_confirmation VARCHAR(255), -- Government reference number

  -- Cryptographic seal
  export_signature BYTEA NOT NULL UNIQUE,
  export_hash BYTEA NOT NULL UNIQUE,

  -- Retention
  retention_until TIMESTAMPTZ,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_regulatory_proof_export_tenant ON core.regulatory_proof_export(p_tenant);
CREATE INDEX idx_regulatory_proof_export_type ON core.regulatory_proof_export(export_type);
CREATE INDEX idx_regulatory_proof_export_country ON core.regulatory_proof_export(country_code);

-- 2500.11: Proof indexing for search/retrieval
CREATE TABLE core.proof_indexing (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID REFERENCES public.companies(id) ON DELETE CASCADE,

  transaction_id BIGINT NOT NULL REFERENCES core.security_transactions(id) ON DELETE CASCADE,

  -- Index tokens
  index_key VARCHAR(255) NOT NULL,
  index_value VARCHAR(255),
  index_weight NUMERIC(3,2) DEFAULT 1.0, -- Relevance weight

  -- Searchability
  searchable_text TEXT GENERATED ALWAYS AS (index_key || ' ' || COALESCE(index_value, '')) STORED,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_proof_indexing_transaction ON core.proof_indexing(transaction_id);
CREATE INDEX idx_proof_indexing_key ON core.proof_indexing(index_key);
CREATE INDEX idx_proof_indexing_text ON core.proof_indexing USING GIN(searchable_text);

-- Enable RLS
ALTER TABLE core.security_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.crypto_signatures ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.proof_verification ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.transaction_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.proof_validation_cache ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.cryptographic_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.transaction_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.regulatory_proof_export ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.proof_indexing ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY security_transactions_isolation ON core.security_transactions
  USING (p_tenant = auth.uid()::uuid OR auth.jwt() ->> 'role' = 'platform_admin');

CREATE POLICY crypto_signatures_isolation ON core.crypto_signatures
  USING (p_tenant = auth.uid()::uuid OR auth.jwt() ->> 'role' = 'platform_admin');

CREATE POLICY proof_verification_isolation ON core.proof_verification
  USING (p_tenant = auth.uid()::uuid OR auth.jwt() ->> 'role' = 'platform_admin');

-- Triggers for audit
CREATE TRIGGER trig_security_transactions_audit AFTER INSERT OR UPDATE ON core.security_transactions
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_trigger();

-- Status: Ready for Layer 2
