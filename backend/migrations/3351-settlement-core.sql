-- Layer 8: Cross-Border Settlement Network - Core Settlement Infrastructure

CREATE SCHEMA IF NOT EXISTS settlement;

-- Settlement Transactions
CREATE TABLE settlement.settlement_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  from_company_id UUID NOT NULL,
  to_company_id UUID NOT NULL,
  amount_original NUMERIC(18,8) NOT NULL,
  source_currency TEXT NOT NULL,
  target_currency TEXT NOT NULL,
  stablecoin_used TEXT CHECK (stablecoin_used IN ('USDC', 'EUROC', 'GBPOC', 'local')),
  fx_rate_used NUMERIC(10,8) NOT NULL,
  amount_converted NUMERIC(18,8) NOT NULL,
  settlement_fee NUMERIC(18,8) NOT NULL DEFAULT 0.001,
  settlement_status TEXT NOT NULL CHECK (settlement_status IN ('pending', 'cleared', 'failed', 'reversed')) DEFAULT 'pending',
  cleared_at TIMESTAMP,
  settlement_hash TEXT UNIQUE NOT NULL,
  metadata JSONB DEFAULT '{}'::jsonb,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Real-Time FX Rates
CREATE TABLE settlement.realtime_fx_rates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  currency_pair TEXT NOT NULL,
  rate NUMERIC(10,8) NOT NULL,
  rate_source TEXT NOT NULL CHECK (rate_source IN ('blockchain', 'api', 'composite')),
  confidence NUMERIC(3,2) NOT NULL CHECK (confidence >= 0 AND confidence <= 1),
  timestamp TIMESTAMP NOT NULL DEFAULT now(),
  rate_provider TEXT,
  rate_volatility NUMERIC(5,4) DEFAULT 0.0,
  created_at TIMESTAMP DEFAULT now()
);

-- Counterparty Verification
CREATE TABLE settlement.counterparty_verification (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL UNIQUE,
  country_id UUID,
  kyc_status TEXT NOT NULL CHECK (kyc_status IN ('pending', 'verified', 'failed', 'expired')) DEFAULT 'pending',
  credit_score NUMERIC(4,0) CHECK (credit_score >= 0 AND credit_score <= 999),
  settlement_limit_daily NUMERIC(18,8) NOT NULL DEFAULT 1000000.0,
  settlement_limit_monthly NUMERIC(18,8) NOT NULL DEFAULT 10000000.0,
  verification_blockchain_hash TEXT UNIQUE,
  verification_expired_at TIMESTAMP,
  kyc_data JSONB DEFAULT '{}'::jsonb,
  verification_timestamp TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Payment Channels
CREATE TABLE settlement.payment_channels (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL,
  channel_type TEXT NOT NULL CHECK (channel_type IN ('stablecoin_wallet', 'swift_account', 'local_bank', 'crypto_bridge')),
  channel_identifier TEXT NOT NULL,
  is_active BOOLEAN DEFAULT true,
  verification_status TEXT DEFAULT 'unverified',
  last_used_at TIMESTAMP,
  channel_metadata JSONB DEFAULT '{}'::jsonb,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(company_id, channel_identifier)
);

-- Settlement Reconciliation
CREATE TABLE settlement.settlement_reconciliation (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  settlement_transaction_id UUID NOT NULL REFERENCES settlement.settlement_transactions(id) ON DELETE CASCADE,
  reconciliation_status TEXT NOT NULL CHECK (reconciliation_status IN ('matched', 'pending', 'unmatched')) DEFAULT 'pending',
  reconciliation_timestamp TIMESTAMP,
  discrepancies_found JSONB DEFAULT '{}'::jsonb,
  matched_transaction_hash TEXT,
  verified_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- FX Conversion Log
CREATE TABLE settlement.fx_conversion_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  source_currency TEXT NOT NULL,
  target_currency TEXT NOT NULL,
  conversion_amount NUMERIC(18,8) NOT NULL,
  converted_amount NUMERIC(18,8) NOT NULL,
  fx_rate_used NUMERIC(10,8) NOT NULL,
  conversion_timestamp TIMESTAMP NOT NULL DEFAULT now(),
  rate_source TEXT,
  created_at TIMESTAMP DEFAULT now()
);

-- Counterparty Risk Metrics
CREATE TABLE settlement.counterparty_risk_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL UNIQUE,
  risk_score NUMERIC(4,0) CHECK (risk_score >= 0 AND risk_score <= 1000),
  previous_failed_settlements INTEGER DEFAULT 0,
  default_history BOOLEAN DEFAULT false,
  settlement_reputation_score NUMERIC(5,2) CHECK (settlement_reputation_score >= 0 AND settlement_reputation_score <= 100),
  total_settled_volume NUMERIC(18,8) DEFAULT 0.0,
  failed_settlement_percentage NUMERIC(5,2) DEFAULT 0.0,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Create indexes for performance
CREATE INDEX idx_settlement_from_company ON settlement.settlement_transactions(from_company_id);
CREATE INDEX idx_settlement_to_company ON settlement.settlement_transactions(to_company_id);
CREATE INDEX idx_settlement_status ON settlement.settlement_transactions(settlement_status);
CREATE INDEX idx_settlement_created_at ON settlement.settlement_transactions(created_at DESC);
CREATE INDEX idx_settlement_cleared_at ON settlement.settlement_transactions(cleared_at DESC);
CREATE INDEX idx_settlement_hash ON settlement.settlement_transactions(settlement_hash);
CREATE INDEX idx_settlement_currencies ON settlement.settlement_transactions(source_currency, target_currency);

CREATE INDEX idx_fx_rates_currency_pair ON settlement.realtime_fx_rates(currency_pair);
CREATE INDEX idx_fx_rates_timestamp ON settlement.realtime_fx_rates(timestamp DESC);
CREATE INDEX idx_fx_rates_provider ON settlement.realtime_fx_rates(rate_provider);

CREATE INDEX idx_counterparty_kyc_status ON settlement.counterparty_verification(kyc_status);
CREATE INDEX idx_counterparty_country ON settlement.counterparty_verification(country_id);
CREATE INDEX idx_counterparty_verification_expired ON settlement.counterparty_verification(verification_expired_at);

CREATE INDEX idx_payment_channel_company ON settlement.payment_channels(company_id);
CREATE INDEX idx_payment_channel_type ON settlement.payment_channels(channel_type);
CREATE INDEX idx_payment_channel_active ON settlement.payment_channels(is_active);

CREATE INDEX idx_settlement_recon_status ON settlement.settlement_reconciliation(reconciliation_status);
CREATE INDEX idx_settlement_recon_timestamp ON settlement.settlement_reconciliation(reconciliation_timestamp DESC);

CREATE INDEX idx_fx_conversion_currencies ON settlement.fx_conversion_log(source_currency, target_currency);
CREATE INDEX idx_fx_conversion_timestamp ON settlement.fx_conversion_log(conversion_timestamp DESC);

CREATE INDEX idx_counterparty_risk_score ON settlement.counterparty_risk_metrics(risk_score);
CREATE INDEX idx_counterparty_risk_reputation ON settlement.counterparty_risk_metrics(settlement_reputation_score);

-- Enable RLS
ALTER TABLE settlement.settlement_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE settlement.realtime_fx_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE settlement.counterparty_verification ENABLE ROW LEVEL SECURITY;
ALTER TABLE settlement.payment_channels ENABLE ROW LEVEL SECURITY;
ALTER TABLE settlement.settlement_reconciliation ENABLE ROW LEVEL SECURITY;
ALTER TABLE settlement.fx_conversion_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE settlement.counterparty_risk_metrics ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY settlement_read_policy ON settlement.settlement_transactions
  FOR SELECT USING (
    from_company_id = current_setting('app.current_company_id', true)::uuid OR
    to_company_id = current_setting('app.current_company_id', true)::uuid
  );

CREATE POLICY settlement_write_policy ON settlement.settlement_transactions
  FOR INSERT, UPDATE USING (from_company_id = current_setting('app.current_company_id', true)::uuid);

CREATE POLICY fx_rates_read_policy ON settlement.realtime_fx_rates
  FOR SELECT USING (true);

CREATE POLICY counterparty_read_policy ON settlement.counterparty_verification
  FOR SELECT USING (
    company_id = current_setting('app.current_company_id', true)::uuid OR
    current_setting('app.user_role') = 'admin'
  );

CREATE POLICY payment_channel_policy ON settlement.payment_channels
  USING (company_id = current_setting('app.current_company_id', true)::uuid);

CREATE POLICY settlement_recon_policy ON settlement.settlement_reconciliation
  USING (true);

CREATE POLICY fx_conversion_read_policy ON settlement.fx_conversion_log
  FOR SELECT USING (true);

CREATE POLICY counterparty_risk_read_policy ON settlement.counterparty_risk_metrics
  FOR SELECT USING (
    company_id = current_setting('app.current_company_id', true)::uuid OR
    current_setting('app.user_role') = 'admin'
  );
