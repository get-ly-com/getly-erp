-- 5000: Supplier Network & Negotiation Infrastructure
-- Core supplier relationships, capabilities, and negotiation tracking

CREATE TABLE core_automation.supplier_contacts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  contact_name text NOT NULL,
  contact_role text, -- e.g., 'Sales Manager', 'Account Executive'
  email text NOT NULL,
  phone text,
  preferred_contact_method text DEFAULT 'email', -- email, phone, api

  is_primary_contact boolean DEFAULT false,
  is_negotiator boolean DEFAULT false, -- Can approve/negotiate terms

  language_preference text DEFAULT 'en',
  timezone text,

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),

  UNIQUE (supplier_id, email)
);

CREATE INDEX idx_supplier_contacts_supplier ON core_automation.supplier_contacts(supplier_id);
CREATE INDEX idx_supplier_contacts_primary ON core_automation.supplier_contacts(supplier_id) WHERE is_primary_contact;

-- Supplier capabilities matrix
CREATE TABLE core_automation.supplier_capabilities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  -- Product capabilities
  product_category text NOT NULL, -- e.g., 'electronics', 'apparel'
  min_order_qty integer DEFAULT 1,
  max_order_qty integer,

  -- Service capabilities
  supports_blind_drop boolean DEFAULT false, -- Ship directly to customer
  supports_kitting boolean DEFAULT false, -- Assemble components
  supports_labeling boolean DEFAULT false, -- Custom labeling
  supports_returns boolean DEFAULT false, -- Accept returns

  -- API capabilities
  api_has_inventory boolean DEFAULT false,
  api_has_pricing boolean DEFAULT false,
  api_has_order_tracking boolean DEFAULT false,
  api_supports_webhooks boolean DEFAULT false,

  -- Lead time capabilities
  standard_lead_days integer DEFAULT 7,
  expedited_lead_days integer,
  expedite_cost_pct numeric(5, 2), -- e.g., 15.5%

  -- Quality metrics
  defect_rate_pct numeric(5, 2) DEFAULT 0,
  on_time_delivery_pct numeric(5, 2) DEFAULT 95,

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),

  UNIQUE (supplier_id, product_category)
);

CREATE INDEX idx_supplier_capabilities_category ON core_automation.supplier_capabilities(supplier_id, product_category);

-- Negotiation records for autonomous agent interactions
CREATE TABLE core_automation.supplier_negotiations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  negotiation_type text NOT NULL, -- 'quote_request', 'bulk_discount', 'payment_terms', 'delivery_schedule'
  status text DEFAULT 'initiated', -- initiated, proposal_sent, response_received, accepted, rejected, expired

  -- Request details
  requested_by_service text NOT NULL, -- Which AI agent/service initiated
  request_data jsonb, -- The business case/parameters

  -- Response tracking
  supplier_response jsonb, -- The supplier's reply
  response_received_at timestamptz,
  response_confidence_score numeric(3, 2), -- 0-1, how confident we are in the response

  -- Negotiation outcome
  outcome text, -- 'accepted', 'rejected', 'compromise', 'escalated'
  final_terms jsonb, -- Agreed upon terms

  -- Timeline
  created_at timestamptz DEFAULT now(),
  expires_at timestamptz DEFAULT now() + interval '7 days',
  completed_at timestamptz,

  CONSTRAINT valid_confidence CHECK (response_confidence_score >= 0 AND response_confidence_score <= 1)
);

CREATE INDEX idx_negotiations_tenant ON core_automation.supplier_negotiations(tenant_id, status);
CREATE INDEX idx_negotiations_supplier ON core_automation.supplier_negotiations(supplier_id, status);
CREATE INDEX idx_negotiations_active ON core_automation.supplier_negotiations(tenant_id)
  WHERE status IN ('initiated', 'proposal_sent', 'response_received') AND expires_at > now();

-- Agreement templates for different negotiation types
CREATE TABLE core_automation.supplier_agreement_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  agreement_type text NOT NULL, -- 'msa', 'pricing', 'sla', 'nda'
  template_name text NOT NULL,

  content text NOT NULL, -- Markdown or HTML template with {{variables}}
  variables_schema jsonb, -- {"variable_name": "type/description"}

  min_order_value numeric(18, 2),
  max_order_value numeric(18, 2),

  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_agreement_templates_tenant ON core_automation.supplier_agreement_templates(tenant_id, is_active);

-- SLA (Service Level Agreement) tracking
CREATE TABLE core_automation.supplier_slas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  sla_name text NOT NULL,
  sla_type text NOT NULL, -- 'delivery', 'quality', 'response', 'availability'

  -- Metrics
  target_value numeric(10, 2) NOT NULL, -- e.g., 95 for 95%
  measurement_unit text NOT NULL, -- 'percent', 'hours', 'days'

  -- Penalty structure
  penalty_threshold numeric(10, 2), -- When penalty kicks in
  penalty_amount numeric(18, 2),
  penalty_frequency text, -- 'per_occurrence', 'daily', 'monthly'

  -- Reward structure
  bonus_threshold numeric(10, 2),
  bonus_amount numeric(18, 2),

  effective_from timestamptz DEFAULT now(),
  effective_to timestamptz,

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_supplier_slas_supplier ON core_automation.supplier_slas(supplier_id);
CREATE INDEX idx_supplier_slas_active ON core_automation.supplier_slas(supplier_id)
  WHERE effective_to IS NULL OR effective_to > now();

-- SLA compliance tracking
CREATE TABLE core_automation.supplier_sla_compliance (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  sla_id uuid NOT NULL REFERENCES core_automation.supplier_slas(id) ON DELETE CASCADE,

  measurement_period text NOT NULL, -- 'daily', 'weekly', 'monthly'
  period_start timestamptz NOT NULL,
  period_end timestamptz NOT NULL,

  actual_value numeric(10, 2) NOT NULL,
  target_value numeric(10, 2) NOT NULL,
  compliance_pct numeric(5, 2), -- 0-100

  penalty_applied boolean DEFAULT false,
  bonus_applied boolean DEFAULT false,

  notes text,
  created_at timestamptz DEFAULT now(),

  CONSTRAINT valid_compliance CHECK (compliance_pct >= 0 AND compliance_pct <= 100)
);

CREATE INDEX idx_sla_compliance_period ON core_automation.supplier_sla_compliance(sla_id, period_start);
