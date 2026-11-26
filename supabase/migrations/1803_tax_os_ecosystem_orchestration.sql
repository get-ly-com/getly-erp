-- TAX OS - ECOSYSTEM ORCHESTRATION & MULTI-PARTY TAX OPTIMIZATION
-- Pillar 8: Vendor, customer, supply chain, partner tax routing

CREATE TABLE tax_os.ecosystem_tax_routing (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  routing_type TEXT NOT NULL, -- "vendor_routing", "customer_routing", "supply_chain_routing", "partner_routing"

  -- Parties involved
  counterparty_id UUID, -- Vendor, customer, partner
  counterparty_name TEXT,
  counterparty_jurisdiction TEXT,
  counterparty_tax_structure TEXT,

  -- Transaction details
  transaction_type TEXT, -- "purchase", "sale", "service", "licensing", "transfer"
  transaction_amount NUMERIC(15,2),

  -- Standard routing (baseline)
  standard_routing_path TEXT,
  standard_tax_impact_self NUMERIC(15,2),
  standard_tax_impact_counterparty NUMERIC(15,2),
  standard_total_tax NUMERIC(15,2),

  -- Optimized routing (what system recommends)
  optimized_routing_path TEXT,
  optimized_routing_steps TEXT[], -- Step-by-step routing
  optimized_tax_impact_self NUMERIC(15,2),
  optimized_tax_impact_counterparty NUMERIC(15,2),
  optimized_total_tax NUMERIC(15,2),

  -- Ecosystem savings
  total_savings NUMERIC(15,2), -- Both parties combined
  self_savings NUMERIC(15,2),
  counterparty_savings NUMERIC(15,2),

  -- Risk assessment
  compliance_risk NUMERIC(3,2),
  audit_exposure TEXT,

  -- Status
  status TEXT DEFAULT 'proposed', -- "proposed", "agreed", "implemented"
  counterparty_agreed BOOLEAN,

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Supply chain routing optimization (multi-hop)
CREATE TABLE tax_os.supply_chain_routes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Shipment details
  shipment_id UUID,
  origin_jurisdiction TEXT,
  destination_jurisdiction TEXT,
  product_category TEXT,
  product_value NUMERIC(15,2),

  -- Standard route
  standard_route_path TEXT, -- "Origin → Destination"
  standard_customs_duty NUMERIC(15,2),
  standard_vat_impact NUMERIC(15,2),
  standard_total_tax NUMERIC(15,2),

  -- Optimized routes (multiple options)
  route_options JSONB, -- [{
                        --   "path": "Origin → Hub → Destination",
                        --   "customs_duty": 1200,
                        --   "vat": 2500,
                        --   "total_tax": 3700,
                        --   "compliance_risk": 0.05
                        -- }, ...]

  -- Recommended route
  recommended_route_path TEXT,
  recommended_tax_impact NUMERIC(15,2),
  savings_vs_standard NUMERIC(15,2),

  -- Logistics impact
  additional_time_days INTEGER,
  additional_cost NUMERIC(15,2),
  net_savings NUMERIC(15,2), -- After logistics costs

  status TEXT DEFAULT 'proposed',

  created_at TIMESTAMP DEFAULT now()
);

-- Partner optimization (JVs, collaborations)
CREATE TABLE tax_os.partner_tax_optimization (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  partner_id UUID,
  partner_name TEXT,
  partner_jurisdiction TEXT,

  collaboration_type TEXT, -- "joint_venture", "partnership", "agency", "distribution"

  -- Standard structure
  standard_profit_split JSONB, -- {"you": 0.50, "partner": 0.50}
  standard_tax_you NUMERIC(15,2),
  standard_tax_partner NUMERIC(15,2),

  -- Optimized structure
  optimized_structure JSONB, -- {
                             --   "type": "holding + operating",
                             --   "profit_split": {"you": 0.52, "partner": 0.48},
                             --   "entities": ["HoldCo", "OpCo"]
                             -- }

  optimized_tax_you NUMERIC(15,2),
  optimized_tax_partner NUMERIC(15,2),

  -- Mutual benefit
  you_save NUMERIC(15,2),
  partner_saves NUMERIC(15,2),
  total_ecosystem_savings NUMERIC(15,2),

  -- Negotiation
  partner_aware BOOLEAN,
  partner_agreed BOOLEAN,
  agreed_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT now()
);

-- Vendor tax efficiency program
CREATE TABLE tax_os.vendor_tax_program (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Program details
  program_name TEXT,
  program_type TEXT, -- "net_parity_agreement", "cost_plus", "transfer_pricing"

  -- Vendors in program
  vendor_count INTEGER,
  total_vendor_spend NUMERIC(15,2),

  -- Tax impact
  current_tax_efficiency NUMERIC(5,2), -- %
  potential_tax_efficiency NUMERIC(5,2),
  potential_savings NUMERIC(15,2),

  -- Participation
  participating_vendors_count INTEGER,
  participation_rate NUMERIC(5,2),

  -- Results
  actual_savings_realized NUMERIC(15,2),
  average_time_to_realize_months INTEGER,

  created_at TIMESTAMP DEFAULT now()
);

-- ============================================================================
-- INDEXES
-- ============================================================================

CREATE INDEX idx_ecosystem_routing_company ON tax_os.ecosystem_tax_routing(tenant_id, company_id);
CREATE INDEX idx_supply_chain_routes_shipment ON tax_os.supply_chain_routes(tenant_id, company_id);
CREATE INDEX idx_partner_optimization_company ON tax_os.partner_tax_optimization(tenant_id, company_id);
CREATE INDEX idx_vendor_program_company ON tax_os.vendor_tax_program(tenant_id, company_id);

-- Enable RLS
ALTER TABLE tax_os.ecosystem_tax_routing ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.supply_chain_routes ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.partner_tax_optimization ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.vendor_tax_program ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE tax_os.ecosystem_tax_routing IS 'Pillar 8: Multi-party ecosystem tax optimization across vendors, customers, partners';
