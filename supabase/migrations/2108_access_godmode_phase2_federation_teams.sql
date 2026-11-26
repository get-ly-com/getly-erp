-- ACCESS GODMODE PHASE 2: FEDERATION + TEAM FORMATION (7 tables)
-- Migrations 2108-2114

-- Migration 2108: Access tokens (OAuth-style B2B delegation)
CREATE TABLE IF NOT EXISTS core.access_tokens (
  id BIGSERIAL PRIMARY KEY,
  token_id UUID DEFAULT gen_random_uuid() UNIQUE NOT NULL,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Token metadata
  created_by UUID NOT NULL,
  created_at TIMESTAMP DEFAULT NOW(),
  expires_at TIMESTAMP NOT NULL,
  revoked_at TIMESTAMP,
  is_revoked BOOLEAN DEFAULT FALSE,

  -- Delegation target
  partner_tenant_id UUID, -- NULL = internal token
  partner_name TEXT,
  delegation_reason TEXT,

  -- Usage tracking
  usage_count INT DEFAULT 0,
  last_used_at TIMESTAMP,
  ip_whitelist TEXT[],

  metadata JSONB DEFAULT '{}',
  CONSTRAINT token_not_expired CHECK (expires_at > NOW())
);
CREATE INDEX idx_tokens_tenant ON core.access_tokens(tenant_id);
CREATE INDEX idx_tokens_active ON core.access_tokens(token_id, is_revoked) WHERE NOT is_revoked;

-- Migration 2109: Access token scopes (fine-grained permissions)
CREATE TABLE IF NOT EXISTS core.access_token_scopes (
  id BIGSERIAL PRIMARY KEY,
  token_id BIGINT NOT NULL REFERENCES core.access_tokens(id) ON DELETE CASCADE,

  -- Scope definition
  resource_type TEXT NOT NULL, -- 'module', 'report', 'table'
  resource_id TEXT NOT NULL,
  access_level TEXT NOT NULL, -- 'read', 'write', 'admin'

  -- Limitations
  row_level_filter JSONB, -- e.g., {"country_code": ["US", "DE"]}
  column_restrictions TEXT[], -- Which columns visible
  api_rate_limit INT, -- Requests per minute

  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (token_id, resource_type, resource_id)
);
CREATE INDEX idx_scopes_token ON core.access_token_scopes(token_id);

-- Migration 2110: Team success profiles (top 10% compositions)
CREATE TABLE IF NOT EXISTS core.team_success_profiles (
  id BIGSERIAL PRIMARY KEY,

  -- Identity
  industry_code TEXT NOT NULL,
  country_code TEXT NOT NULL,
  outcome_type TEXT NOT NULL, -- 'revenue', 'customer_success', 'product', 'delivery'

  -- Team composition
  team_size INT NOT NULL,
  roles_required TEXT[] DEFAULT '{}', -- ['Sales Manager', 'BDR', 'CSM']
  skills_required TEXT[] DEFAULT '{}', -- ['negotiation', 'technical', 'industry_expertise']
  experience_distribution JSONB DEFAULT '{}', -- {"junior": 0.3, "mid": 0.5, "senior": 0.2}

  -- Performance metrics
  avg_revenue_per_team DECIMAL(15,2),
  success_rate_pct DECIMAL(5,2),
  time_to_productivity_days INT,

  -- Access requirements
  typical_access_stack TEXT[] DEFAULT '{}',

  -- Implementation data
  companies_with_this_profile INT,
  avg_time_in_role_months INT,

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (industry_code, country_code, outcome_type)
);
CREATE INDEX idx_profiles_industry ON core.team_success_profiles(industry_code, country_code);

-- Migration 2111: Team formation recommendations
CREATE TABLE IF NOT EXISTS core.team_formation_recommendations (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Request context
  request_id TEXT UNIQUE NOT NULL,
  request_date DATE DEFAULT CURRENT_DATE,
  project_brief TEXT,
  project_type TEXT, -- 'sales_expansion', 'product_launch', 'market_entry'

  -- Recommendation
  recommended_profile_id BIGINT REFERENCES core.team_success_profiles(id),
  team_size_recommended INT,
  roles_to_hire TEXT[] DEFAULT '{}',
  estimated_budget DECIMAL(15,2),

  -- Success forecast
  predicted_success_rate DECIMAL(5,2),
  predicted_revenue DECIMAL(15,2),
  time_to_revenue_days INT,

  -- Follow-up
  accepted BOOLEAN DEFAULT FALSE,
  executed_date TIMESTAMP,
  actual_vs_predicted_outcome JSONB DEFAULT '{}',

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_recommendations_tenant ON core.team_formation_recommendations(tenant_id);
CREATE INDEX idx_recommendations_outcome ON core.team_formation_recommendations(accepted);

-- Migration 2112: Interop partnerships (B2B networks)
CREATE TABLE IF NOT EXISTS core.interop_partnerships (
  id BIGSERIAL PRIMARY KEY,

  -- Partnership identity
  partnership_id TEXT UNIQUE NOT NULL,
  your_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  partner_tenant_id UUID NOT NULL,
  partner_name TEXT NOT NULL,
  partnership_type TEXT NOT NULL, -- 'supplier', 'customer', 'integrator', 'reseller'

  -- Agreement
  started_at TIMESTAMP DEFAULT NOW(),
  ended_at TIMESTAMP,
  is_active BOOLEAN DEFAULT TRUE,

  -- Access federation
  access_tokens_created INT DEFAULT 0,
  access_edges_active INT DEFAULT 0, -- How many access relationships
  shared_data_categories TEXT[] DEFAULT '{}', -- ['orders', 'inventory', 'finance']

  -- Performance
  integration_success_rate DECIMAL(5,2),
  revenue_from_partnership DECIMAL(15,2),

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_partnerships_tenant ON core.interop_partnerships(your_tenant_id, is_active);
CREATE INDEX idx_partnerships_partner ON core.interop_partnerships(partner_tenant_id);

-- Migration 2113: Federation audit trail
CREATE TABLE IF NOT EXISTS core.federation_audit_trail (
  id BIGSERIAL PRIMARY KEY,

  -- Access event
  token_id BIGINT REFERENCES core.access_tokens(id),
  partnership_id TEXT,

  -- What happened
  action_type TEXT NOT NULL, -- 'access_granted', 'data_read', 'data_write', 'token_used'
  resource_accessed TEXT,

  -- Context
  user_id UUID,
  ip_address INET,
  timestamp TIMESTAMP DEFAULT NOW(),

  -- Data accessed
  rows_read INT DEFAULT 0,
  rows_written INT DEFAULT 0,
  data_categories_accessed TEXT[] DEFAULT '{}',

  -- Compliance
  compliant BOOLEAN DEFAULT TRUE,
  violation_flags TEXT[],

  metadata JSONB DEFAULT '{}',
  UNIQUE (token_id, partnership_id, action_type, timestamp)
);
CREATE INDEX idx_audit_partnership ON core.federation_audit_trail(partnership_id, timestamp DESC);
CREATE INDEX idx_audit_token ON core.federation_audit_trail(token_id, timestamp DESC);

-- Migration 2114: Team outcome correlation
CREATE TABLE IF NOT EXISTS core.team_outcome_correlation (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Team identity
  team_id TEXT NOT NULL,
  team_profile_id BIGINT REFERENCES core.team_success_profiles(id),

  -- Composition
  team_size INT,
  roles_actual TEXT[] DEFAULT '{}',
  skills_actual TEXT[] DEFAULT '{}',

  -- Outcomes
  revenue_generated DECIMAL(15,2),
  success_metric_value DECIMAL(15,2),
  time_to_success_days INT,

  -- Comparison to profile
  vs_profile_expected_revenue DECIMAL(15,2),
  performance_vs_predicted DECIMAL(5,2), -- percentage

  -- Efficiency
  cost_per_success DECIMAL(15,2),
  roi DECIMAL(5,2),

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (tenant_id, team_id)
);
CREATE INDEX idx_outcome_correlation_tenant ON core.team_outcome_correlation(tenant_id);

-- Enable RLS on Phase 2 tables
ALTER TABLE core.access_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.access_token_scopes ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.team_success_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.team_formation_recommendations ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.interop_partnerships ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.federation_audit_trail ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.team_outcome_correlation ENABLE ROW LEVEL SECURITY;

-- RLS Policies for Phase 2
CREATE POLICY phase2_tokens_rls ON core.access_tokens FOR ALL USING (
  tenant_id = auth.uid()::UUID OR EXISTS (
    SELECT 1 FROM core.user_roles WHERE user_id = auth.uid() AND role IN ('admin', 'integration_manager')
  )
);

GRANT SELECT, INSERT, UPDATE ON core.access_tokens TO authenticated;
GRANT SELECT, INSERT ON core.access_token_scopes TO authenticated;
GRANT SELECT ON core.team_success_profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE ON core.team_formation_recommendations TO authenticated;
GRANT SELECT, INSERT ON core.interop_partnerships TO authenticated;
GRANT SELECT ON core.federation_audit_trail TO authenticated;
GRANT SELECT, INSERT ON core.team_outcome_correlation TO authenticated;
