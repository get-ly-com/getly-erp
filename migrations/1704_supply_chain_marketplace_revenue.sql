-- Phase 8 & 10: Supply Chain Exchange & Revenue Flywheel
-- Migration 1704: Marketplace, revenue tracking

CREATE TABLE IF NOT EXISTS public.supply_chain_excess_inventory (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  supplier_id BIGINT NOT NULL REFERENCES public.companies(id),
  product_name TEXT NOT NULL,
  quantity INT NOT NULL,
  quality_grade TEXT,
  asking_price NUMERIC(15,2),
  posted_date DATE,
  status TEXT DEFAULT 'available',
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_demand_listings (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  buyer_id BIGINT NOT NULL REFERENCES public.companies(id),
  product_name TEXT NOT NULL,
  quantity_needed INT NOT NULL,
  min_quality TEXT,
  max_price NUMERIC(15,2),
  posted_date DATE,
  status TEXT DEFAULT 'open',
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_exchange_transactions (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  excess_listing_id BIGINT NOT NULL REFERENCES public.supply_chain_excess_inventory(id),
  demand_listing_id BIGINT NOT NULL REFERENCES public.supply_chain_demand_listings(id),
  matched_quantity INT,
  matched_price NUMERIC(15,2),
  getly_fee_rate NUMERIC(5,2) DEFAULT 2.5,
  getly_fee_amount NUMERIC(15,2),
  transaction_status TEXT DEFAULT 'completed',
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_revenue_events (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  buyer_id BIGINT REFERENCES public.companies(id),
  revenue_type TEXT,
  related_id BIGINT,
  amount NUMERIC(15,2),
  currency TEXT DEFAULT 'USD',
  event_date TIMESTAMP NOT NULL DEFAULT NOW(),
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_flywheel_metrics (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  buyer_id BIGINT NOT NULL REFERENCES public.companies(id),
  period_month INT,
  period_year INT,
  procurement_fees NUMERIC(15,2) DEFAULT 0,
  financing_fees NUMERIC(15,2) DEFAULT 0,
  marketplace_fees NUMERIC(15,2) DEFAULT 0,
  total_revenue NUMERIC(15,2),
  supply_chain_volume NUMERIC(15,2),
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(p_tenant, buyer_id, period_month, period_year)
);

CREATE INDEX IF NOT EXISTS idx_excess_inventory_product ON public.supply_chain_excess_inventory(p_tenant, product_name);
CREATE INDEX IF NOT EXISTS idx_demand_buyer ON public.supply_chain_demand_listings(p_tenant, buyer_id);
CREATE INDEX IF NOT EXISTS idx_exchange_status ON public.supply_chain_exchange_transactions(transaction_status);
CREATE INDEX IF NOT EXISTS idx_revenue_type ON public.supply_chain_revenue_events(revenue_type);
