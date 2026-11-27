-- Revenue Intelligence Phase 4: Commission Payouts + Revenue Recognition
-- Migration 1703: Commission tracking and revenue recognition
-- Applied: 2026-11-27

-- Commission structure definitions
CREATE TABLE IF NOT EXISTS revenue_intelligence.commission_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_name TEXT NOT NULL,
  plan_type TEXT CHECK (plan_type IN ('flat_percent', 'tiered', 'accelerated', 'custom')) DEFAULT 'flat_percent',
  base_commission_percent NUMERIC(5, 2),
  acceleration_threshold NUMERIC(14, 2),
  accelerated_percent NUMERIC(5, 2),
  clawback_on_churn BOOLEAN DEFAULT FALSE,
  clawback_percent NUMERIC(5, 2),
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, plan_name)
);

-- Commission calculations
CREATE TABLE IF NOT EXISTS revenue_intelligence.commissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sales_rep_id UUID NOT NULL,
  sales_rep_name TEXT NOT NULL,
  deal_id TEXT NOT NULL,
  deal_value NUMERIC(14, 2) NOT NULL,
  commission_plan_id UUID REFERENCES revenue_intelligence.commission_plans(id),
  commission_rate NUMERIC(5, 2) NOT NULL,
  commission_amount NUMERIC(12, 2) GENERATED ALWAYS AS (deal_value * commission_rate / 100) STORED,
  accelerator_applied BOOLEAN DEFAULT FALSE,
  accelerator_amount NUMERIC(12, 2) DEFAULT 0,
  total_commission NUMERIC(12, 2) GENERATED ALWAYS AS (commission_amount + COALESCE(accelerator_amount, 0)) STORED,
  status TEXT CHECK (status IN ('draft', 'pending', 'approved', 'paid', 'clawed_back')) DEFAULT 'draft',
  payment_date DATE,
  deal_close_date DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Revenue recognition tracking
CREATE TABLE IF NOT EXISTS revenue_intelligence.revenue_recognition (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  deal_id TEXT NOT NULL,
  contract_value NUMERIC(14, 2) NOT NULL,
  recognition_start_date DATE NOT NULL,
  recognition_end_date DATE,
  recognition_method TEXT CHECK (recognition_method IN ('upfront', 'straight_line', 'milestone', 'usage')) DEFAULT 'upfront',
  monthly_recognition_amount NUMERIC(14, 2),
  total_recognized NUMERIC(14, 2) DEFAULT 0,
  percentage_complete NUMERIC(5, 2),
  revenue_period TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Commission payouts
CREATE TABLE IF NOT EXISTS revenue_intelligence.commission_payouts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  payout_period TEXT NOT NULL,
  total_commission NUMERIC(14, 2) NOT NULL,
  total_accelerators NUMERIC(14, 2) DEFAULT 0,
  total_clawbacks NUMERIC(14, 2) DEFAULT 0,
  net_payout NUMERIC(14, 2) GENERATED ALWAYS AS (total_commission + COALESCE(total_accelerators, 0) - COALESCE(total_clawbacks, 0)) STORED,
  rep_count INT,
  status TEXT CHECK (status IN ('draft', 'approved', 'processing', 'paid')) DEFAULT 'draft',
  payment_method TEXT,
  payment_date DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, payout_period)
);

-- RLS Policies
ALTER TABLE revenue_intelligence.commission_plans ENABLE ROW LEVEL SECURITY;
CREATE POLICY commission_plans_view ON revenue_intelligence.commission_plans FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

ALTER TABLE revenue_intelligence.commissions ENABLE ROW LEVEL SECURITY;
CREATE POLICY commissions_view ON revenue_intelligence.commissions FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));
CREATE POLICY commissions_update ON revenue_intelligence.commissions FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

ALTER TABLE revenue_intelligence.revenue_recognition ENABLE ROW LEVEL SECURITY;
CREATE POLICY revenue_rec_view ON revenue_intelligence.revenue_recognition FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));

ALTER TABLE revenue_intelligence.commission_payouts ENABLE ROW LEVEL SECURITY;
CREATE POLICY payouts_view ON revenue_intelligence.commission_payouts FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));
CREATE POLICY payouts_update ON revenue_intelligence.commission_payouts FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- Indexes
CREATE INDEX idx_commissions_rep ON revenue_intelligence.commissions(sales_rep_id);
CREATE INDEX idx_commissions_deal ON revenue_intelligence.commissions(deal_id);
CREATE INDEX idx_commissions_status ON revenue_intelligence.commissions(status);
CREATE INDEX idx_revenue_rec_deal ON revenue_intelligence.revenue_recognition(deal_id);
CREATE INDEX idx_payouts_period ON revenue_intelligence.commission_payouts(payout_period);

-- Grants
GRANT SELECT, INSERT, UPDATE ON revenue_intelligence.commission_plans TO authenticated;
GRANT SELECT, INSERT, UPDATE ON revenue_intelligence.commissions TO authenticated;
GRANT SELECT, INSERT, UPDATE ON revenue_intelligence.revenue_recognition TO authenticated;
GRANT SELECT, INSERT, UPDATE ON revenue_intelligence.commission_payouts TO authenticated;
