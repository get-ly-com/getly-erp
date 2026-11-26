-- Migration 1610: Developer API - SaaS Generator Foundation
-- Purpose: Enable instant SaaS creation for any industry/country combination
-- Author: Claude Godmode Builder
-- Date: 2026-11-26

-- SaaS Instances Table
CREATE TABLE IF NOT EXISTS developer_saas_instances (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_email TEXT NOT NULL,
  owner_id UUID,

  -- Identity
  industry_code TEXT NOT NULL,
  industry_name TEXT NOT NULL,
  brand_name TEXT NOT NULL,
  domain TEXT NOT NULL UNIQUE,
  countries TEXT[] NOT NULL,

  -- Status
  status TEXT NOT NULL DEFAULT 'provisioning' CHECK (status IN ('provisioning', 'active', 'suspended', 'failed', 'archived')),

  -- API & Integration
  api_key TEXT UNIQUE,
  api_key_hash TEXT UNIQUE,
  webhook_secret TEXT,
  webhook_url TEXT,

  -- Deployment
  vercel_project_id TEXT,
  vercel_deployment_url TEXT,
  railway_project_id TEXT,
  railway_service_id TEXT,
  railway_deployment_url TEXT,

  -- Payments
  stripe_account_id TEXT,
  stripe_connect_active BOOLEAN DEFAULT FALSE,
  revenue_share_percentage INT DEFAULT 15,

  -- Metadata
  template TEXT DEFAULT 'standard' CHECK (template IN ('minimal', 'standard', 'premium', 'enterprise')),
  ai_agent_enabled BOOLEAN DEFAULT TRUE,
  automation_level TEXT DEFAULT 'standard' CHECK (automation_level IN ('basic', 'standard', 'advanced')),

  settings JSONB DEFAULT '{}',
  metadata JSONB DEFAULT '{}',

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  ready_at TIMESTAMP WITH TIME ZONE,
  suspended_at TIMESTAMP WITH TIME ZONE,
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  CONSTRAINT valid_owner CHECK (owner_email IS NOT NULL OR owner_id IS NOT NULL)
);

CREATE INDEX idx_developer_saas_owner_email ON developer_saas_instances(owner_email);
CREATE INDEX idx_developer_saas_status ON developer_saas_instances(status);
CREATE INDEX idx_developer_saas_industry ON developer_saas_instances(industry_code);
CREATE INDEX idx_developer_saas_created ON developer_saas_instances(created_at DESC);
CREATE INDEX idx_developer_saas_api_key ON developer_saas_instances(api_key_hash);

-- API Keys for SaaS Developers
CREATE TABLE IF NOT EXISTS developer_api_keys (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  saas_instance_id UUID NOT NULL REFERENCES developer_saas_instances(id) ON DELETE CASCADE,

  -- Key Management
  key_hash TEXT NOT NULL UNIQUE,
  key_prefix TEXT NOT NULL, -- e.g., "sk_live_" for display
  key_name TEXT NOT NULL,

  -- Permissions & Rate Limiting
  permissions TEXT[] DEFAULT ARRAY['read:metrics', 'write:webhooks', 'read:benchmarks'],
  rate_limit INT DEFAULT 1000,
  rate_limit_window INT DEFAULT 3600, -- seconds

  -- Tracking
  last_used TIMESTAMP WITH TIME ZONE,
  last_ip_address INET,
  request_count BIGINT DEFAULT 0,

  -- Lifecycle
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  expires_at TIMESTAMP WITH TIME ZONE,
  revoked_at TIMESTAMP WITH TIME ZONE,

  CONSTRAINT not_revoked_or_expired CHECK (revoked_at IS NULL AND (expires_at IS NULL OR expires_at > NOW()))
);

CREATE INDEX idx_developer_api_keys_saas ON developer_api_keys(saas_instance_id);
CREATE INDEX idx_developer_api_keys_hash ON developer_api_keys(key_hash);
CREATE INDEX idx_developer_api_keys_last_used ON developer_api_keys(last_used DESC);

-- Revenue Share Tracking
CREATE TABLE IF NOT EXISTS developer_revenue_share (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  saas_instance_id UUID NOT NULL REFERENCES developer_saas_instances(id) ON DELETE CASCADE,

  -- Period
  billing_month TEXT NOT NULL, -- YYYY-MM
  billing_period_start TIMESTAMP WITH TIME ZONE NOT NULL,
  billing_period_end TIMESTAMP WITH TIME ZONE NOT NULL,

  -- Calculations
  gross_revenue DECIMAL(15, 2) NOT NULL DEFAULT 0,
  getly_cut_percentage INT NOT NULL DEFAULT 15,
  getly_cut_amount DECIMAL(15, 2) NOT NULL DEFAULT 0,
  developer_cut_amount DECIMAL(15, 2) NOT NULL DEFAULT 0,
  fees DECIMAL(15, 2) DEFAULT 0,

  -- Payout
  payout_status TEXT DEFAULT 'pending' CHECK (payout_status IN ('pending', 'processing', 'completed', 'failed', 'disputed')),
  payout_method TEXT, -- 'stripe_connect', 'bank_transfer', 'wire'
  payout_date TIMESTAMP WITH TIME ZONE,
  payout_reference TEXT,

  -- Metadata
  currency TEXT DEFAULT 'USD',
  notes TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_developer_revenue_share_saas ON developer_revenue_share(saas_instance_id);
CREATE INDEX idx_developer_revenue_share_month ON developer_revenue_share(billing_month);
CREATE INDEX idx_developer_revenue_share_status ON developer_revenue_share(payout_status);
CREATE UNIQUE INDEX idx_developer_revenue_share_unique ON developer_revenue_share(saas_instance_id, billing_month);

-- SaaS Deployment History
CREATE TABLE IF NOT EXISTS developer_saas_deployments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  saas_instance_id UUID NOT NULL REFERENCES developer_saas_instances(id) ON DELETE CASCADE,

  -- Deployment Info
  deployment_type TEXT NOT NULL CHECK (deployment_type IN ('initial', 'update', 'rollback', 'hotfix')),
  version TEXT NOT NULL,

  -- Services
  vercel_deployment_id TEXT,
  railway_deployment_id TEXT,

  -- Status
  status TEXT NOT NULL DEFAULT 'in_progress' CHECK (status IN ('in_progress', 'completed', 'failed')),
  error_message TEXT,

  -- Logs
  deployment_log TEXT,
  deployment_duration_seconds INT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  completed_at TIMESTAMP WITH TIME ZONE
);

CREATE INDEX idx_developer_saas_deployments_saas ON developer_saas_deployments(saas_instance_id);
CREATE INDEX idx_developer_saas_deployments_status ON developer_saas_deployments(status);
CREATE INDEX idx_developer_saas_deployments_created ON developer_saas_deployments(created_at DESC);

-- Enable RLS
ALTER TABLE developer_saas_instances ENABLE ROW LEVEL SECURITY;
ALTER TABLE developer_api_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE developer_revenue_share ENABLE ROW LEVEL SECURITY;
ALTER TABLE developer_saas_deployments ENABLE ROW LEVEL SECURITY;

-- RLS Policies for SaaS Owner Access
CREATE POLICY "Owners can read their own SaaS instances"
  ON developer_saas_instances
  FOR SELECT
  USING (owner_email = auth.email() OR owner_id = auth.uid());

CREATE POLICY "Owners can update their own SaaS instances"
  ON developer_saas_instances
  FOR UPDATE
  USING (owner_email = auth.email() OR owner_id = auth.uid());

-- Platform admin can read all
CREATE POLICY "Platform admin can read all SaaS instances"
  ON developer_saas_instances
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM core.roles r
      WHERE r.user_id = auth.uid()
      AND r.role_name = 'PLATFORM_ADMIN'
    )
  );

-- Grants
GRANT SELECT, INSERT, UPDATE ON developer_saas_instances TO authenticated;
GRANT SELECT, INSERT ON developer_api_keys TO authenticated;
GRANT SELECT ON developer_revenue_share TO authenticated;
GRANT SELECT ON developer_saas_deployments TO authenticated;

GRANT ALL ON developer_saas_instances TO service_role;
GRANT ALL ON developer_api_keys TO service_role;
GRANT ALL ON developer_revenue_share TO service_role;
GRANT ALL ON developer_saas_deployments TO service_role;

-- Create helper function for revenue share calculation
CREATE OR REPLACE FUNCTION calculate_revenue_share(
  p_gross_revenue DECIMAL,
  p_cut_percentage INT
)
RETURNS TABLE (
  getly_cut DECIMAL,
  developer_cut DECIMAL
) AS $$
BEGIN
  RETURN QUERY SELECT
    ROUND((p_gross_revenue * p_cut_percentage / 100)::NUMERIC, 2),
    ROUND((p_gross_revenue * (100 - p_cut_percentage) / 100)::NUMERIC, 2);
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Create RPC for SaaS creation (async)
CREATE OR REPLACE FUNCTION create_saas_instance(
  p_owner_email TEXT,
  p_industry_code TEXT,
  p_industry_name TEXT,
  p_brand_name TEXT,
  p_domain TEXT,
  p_countries TEXT[],
  p_template TEXT DEFAULT 'standard',
  p_ai_agent_enabled BOOLEAN DEFAULT TRUE
)
RETURNS JSONB AS $$
DECLARE
  v_saas_id UUID;
  v_api_key TEXT;
  v_webhook_secret TEXT;
BEGIN
  -- Generate API key and webhook secret
  v_api_key := 'sk_live_' || encode(gen_random_bytes(24), 'base64');
  v_webhook_secret := encode(gen_random_bytes(32), 'base64');

  -- Create SaaS instance
  INSERT INTO developer_saas_instances (
    owner_email, industry_code, industry_name, brand_name,
    domain, countries, api_key, api_key_hash,
    webhook_secret, template, ai_agent_enabled
  ) VALUES (
    p_owner_email, p_industry_code, p_industry_name, p_brand_name,
    p_domain, p_countries,
    v_api_key, crypt(v_api_key, gen_salt('bf')),
    v_webhook_secret, p_template, p_ai_agent_enabled
  )
  RETURNING id INTO v_saas_id;

  -- Notify provisioning service via pg_net
  PERFORM net.http_post(
    url := current_setting('app.provisioning_webhook_url', true) || '/provision',
    body := jsonb_build_object(
      'saas_id', v_saas_id,
      'owner_email', p_owner_email,
      'industry_code', p_industry_code,
      'brand_name', p_brand_name,
      'domain', p_domain,
      'countries', p_countries
    )::text,
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer ' || current_setting('app.provisioning_service_key', true)
    )
  );

  RETURN jsonb_build_object(
    'saas_id', v_saas_id,
    'status', 'provisioning',
    'api_key', v_api_key,
    'webhook_secret', v_webhook_secret
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant execution
GRANT EXECUTE ON FUNCTION calculate_revenue_share TO authenticated;
GRANT EXECUTE ON FUNCTION create_saas_instance TO authenticated;

COMMENT ON TABLE developer_saas_instances IS 'Stores all SaaS instances created via Developer API';
COMMENT ON TABLE developer_api_keys IS 'API keys for SaaS developers to call Getly APIs';
COMMENT ON TABLE developer_revenue_share IS 'Monthly revenue sharing calculations and payouts';
COMMENT ON TABLE developer_saas_deployments IS 'Deployment history for each SaaS instance';
