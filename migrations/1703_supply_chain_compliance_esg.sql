-- Phase 6 & 7: Global Compliance & ESG Transparency
-- Migration 1703: Compliance rules, ESG passports

CREATE TABLE IF NOT EXISTS public.supply_chain_compliance_rules (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  buyer_country TEXT,
  supplier_country TEXT,
  industry_id BIGINT REFERENCES public.industries(id),
  rule_type TEXT,
  rule_name TEXT NOT NULL,
  rule_requirement TEXT,
  applies BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(p_tenant, buyer_country, supplier_country, industry_id, rule_type)
);

CREATE TABLE IF NOT EXISTS public.supply_chain_esg_scores (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  supplier_id BIGINT NOT NULL REFERENCES public.companies(id),
  route_id BIGINT REFERENCES public.supply_chain_routes(id),
  labor_score INT CHECK (labor_score >= 0 AND labor_score <= 100),
  environmental_score INT CHECK (environmental_score >= 0 AND environmental_score <= 100),
  governance_score INT CHECK (governance_score >= 0 AND governance_score <= 100),
  total_esg_score INT,
  verified_at TIMESTAMP,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_passports (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  route_id BIGINT NOT NULL REFERENCES public.supply_chain_routes(id),
  product_name TEXT,
  raw_material_source TEXT,
  tier1_supplier_id BIGINT REFERENCES public.companies(id),
  tier2_supplier_id BIGINT REFERENCES public.companies(id),
  tier3_supplier_id BIGINT REFERENCES public.companies(id),
  total_esg_score INT,
  carbon_footprint NUMERIC(10,2),
  compliance_verified BOOLEAN DEFAULT FALSE,
  transparency_level TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_audit_trail (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  route_id BIGINT REFERENCES public.supply_chain_routes(id),
  audit_type TEXT,
  verification_date DATE,
  verified_by TEXT,
  findings TEXT,
  compliance_status TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_compliance_country_pair ON public.supply_chain_compliance_rules(buyer_country, supplier_country);
CREATE INDEX IF NOT EXISTS idx_esg_supplier ON public.supply_chain_esg_scores(p_tenant, supplier_id);
CREATE INDEX IF NOT EXISTS idx_passport_route ON public.supply_chain_passports(route_id);
