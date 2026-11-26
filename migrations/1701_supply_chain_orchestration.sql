-- Phase 2: Multi-Tier Supply Chain Orchestration
-- Migration 1701: RFQ requests, proposals, routes

CREATE TABLE IF NOT EXISTS public.supply_chain_rfq_requests (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  buyer_id BIGINT NOT NULL REFERENCES public.companies(id),
  product_category TEXT NOT NULL,
  quantity INT NOT NULL,
  deadline DATE,
  max_price NUMERIC(15,2),
  min_quality_score INT,
  min_esg_score INT,
  country TEXT,
  status TEXT DEFAULT 'open',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_proposals (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  rfq_id BIGINT NOT NULL REFERENCES public.supply_chain_rfq_requests(id),
  supplier_id BIGINT NOT NULL REFERENCES public.companies(id),
  tier_level INT,
  unit_price NUMERIC(15,2),
  lead_time_days INT,
  quality_score INT,
  esg_score INT,
  total_cost NUMERIC(15,2),
  proposal_score NUMERIC(5,2),
  status TEXT DEFAULT 'pending',
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_routes (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  rfq_id BIGINT NOT NULL REFERENCES public.supply_chain_rfq_requests(id),
  tier1_supplier_id BIGINT REFERENCES public.companies(id),
  tier2_supplier_id BIGINT REFERENCES public.companies(id),
  tier3_supplier_id BIGINT REFERENCES public.companies(id),
  total_cost NUMERIC(15,2),
  total_lead_time INT,
  avg_quality INT,
  avg_esg INT,
  route_score NUMERIC(5,2),
  selected BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_rfq_buyer ON public.supply_chain_rfq_requests(p_tenant, buyer_id);
CREATE INDEX IF NOT EXISTS idx_proposals_rfq ON public.supply_chain_proposals(rfq_id);
CREATE INDEX IF NOT EXISTS idx_routes_rfq ON public.supply_chain_routes(rfq_id);
