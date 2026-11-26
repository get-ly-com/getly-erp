-- Phase 3: Supply Chain Financing & Working Capital
-- Migration 1702: Invoice financing, payment automation

CREATE TABLE IF NOT EXISTS public.supply_chain_invoices (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  route_id BIGINT REFERENCES public.supply_chain_routes(id),
  buyer_id BIGINT NOT NULL REFERENCES public.companies(id),
  supplier_id BIGINT NOT NULL REFERENCES public.companies(id),
  amount NUMERIC(15,2) NOT NULL,
  tier_level INT,
  invoice_date DATE,
  due_date DATE,
  status TEXT DEFAULT 'pending',
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_financing_pool (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  invoice_id BIGINT NOT NULL REFERENCES public.supply_chain_invoices(id),
  discount_rate NUMERIC(5,2) DEFAULT 1.5,
  discounted_amount NUMERIC(15,2),
  paid_early BOOLEAN DEFAULT FALSE,
  payment_date DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.supply_chain_payment_schedule (
  id BIGSERIAL PRIMARY KEY,
  p_tenant BIGINT NOT NULL REFERENCES public.companies(id),
  parent_invoice_id BIGINT REFERENCES public.supply_chain_invoices(id),
  child_invoice_id BIGINT REFERENCES public.supply_chain_invoices(id),
  cascade_order INT,
  parent_tier INT,
  child_tier INT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_invoices_supplier ON public.supply_chain_invoices(p_tenant, supplier_id);
CREATE INDEX IF NOT EXISTS idx_financing_invoice ON public.supply_chain_financing_pool(invoice_id);
CREATE INDEX IF NOT EXISTS idx_payment_schedule_parent ON public.supply_chain_payment_schedule(parent_invoice_id);
