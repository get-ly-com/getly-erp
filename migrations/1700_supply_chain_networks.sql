-- Phase 1: Supply Chain Network Graph Foundation
-- Migration 1700: Core supply chain network tables

CREATE TABLE IF NOT EXISTS public.supply_chain_networks (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  buyer_id BIGINT NOT NULL REFERENCES public.companies(id),
  network_name TEXT NOT NULL,
  industry_id BIGINT REFERENCES public.industries(id),
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(p_tenant, buyer_id, network_name)
);

CREATE TABLE IF NOT EXISTS public.supply_chain_nodes (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  network_id BIGINT NOT NULL REFERENCES public.supply_chain_networks(id),
  supplier_id BIGINT NOT NULL REFERENCES public.companies(id),
  tier_level INT NOT NULL,
  node_name TEXT,
  supplier_type TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(p_tenant, network_id, supplier_id, tier_level)
);

CREATE TABLE IF NOT EXISTS public.supply_chain_edges (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  network_id BIGINT NOT NULL REFERENCES public.supply_chain_networks(id),
  from_node_id BIGINT NOT NULL REFERENCES public.supply_chain_nodes(id),
  to_node_id BIGINT NOT NULL REFERENCES public.supply_chain_nodes(id),
  relationship_type TEXT,
  lead_time_days INT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_transactions (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  network_id BIGINT NOT NULL REFERENCES public.supply_chain_networks(id),
  buyer_id BIGINT NOT NULL REFERENCES public.companies(id),
  supplier_id BIGINT NOT NULL REFERENCES public.companies(id),
  order_value NUMERIC(15,2),
  quantity INT,
  currency TEXT DEFAULT 'USD',
  status TEXT DEFAULT 'pending',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_mappings (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  industry_id BIGINT NOT NULL REFERENCES public.industries(id),
  network_name TEXT NOT NULL,
  tier_1_supplier_count INT DEFAULT 0,
  tier_2_supplier_count INT DEFAULT 0,
  tier_3_supplier_count INT DEFAULT 0,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(p_tenant, industry_id)
);

CREATE INDEX IF NOT EXISTS idx_scn_tenant_buyer ON public.supply_chain_networks(p_tenant, buyer_id);
CREATE INDEX IF NOT EXISTS idx_scn_nodes_tier ON public.supply_chain_nodes(p_tenant, network_id, tier_level);
CREATE INDEX IF NOT EXISTS idx_scn_transactions_status ON public.supply_chain_transactions(p_tenant, status);
