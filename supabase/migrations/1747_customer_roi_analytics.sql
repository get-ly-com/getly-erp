-- Phase 10: Supply Chain Revenue Flywheel - Customer ROI Analytics
-- Annual ROI tracking and projections per customer

CREATE TABLE supply_chain.customer_roi_analytics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  buyer_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,

  -- ROI calculation year
  fiscal_year integer NOT NULL,
  fiscal_period_start date NOT NULL,
  fiscal_period_end date NOT NULL,

  -- Total supply chain value
  total_procurement_value numeric DEFAULT 0,
  total_transactions integer DEFAULT 0,

  -- Revenue components
  procurement_fees_earned numeric DEFAULT 0,
  financing_fees_earned numeric DEFAULT 0,
  marketplace_fees_earned numeric DEFAULT 0,
  tariff_savings_share numeric DEFAULT 0,
  logistics_savings_share numeric DEFAULT 0,
  total_revenue_earned numeric DEFAULT 0,

  -- Cost components
  platform_operational_cost numeric DEFAULT 0,
  network_support_cost numeric DEFAULT 0,
  technology_cost numeric DEFAULT 0,
  total_cost numeric DEFAULT 0,

  -- ROI metrics
  gross_profit numeric GENERATED ALWAYS AS (total_revenue_earned - total_cost) STORED,
  roi_percentage numeric,
  roi_annual_growth_pct numeric,

  -- Benchmarking
  industry_average_roi_pct numeric,
  roi_vs_benchmark_pct numeric,
  roi_rank_in_cohort integer,

  -- Opportunity metrics
  revenue_at_risk numeric DEFAULT 0,
  revenue_opportunity numeric DEFAULT 0,
  projected_next_period_revenue numeric DEFAULT 0,

  -- Customer metrics
  engagement_score numeric CHECK (engagement_score >= 0 AND engagement_score <= 100),
  retention_risk_level text CHECK (retention_risk_level IN ('low', 'medium', 'high')),
  upsell_potential text CHECK (upsell_potential IN ('none', 'low', 'medium', 'high')),

  -- Status
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'in_review', 'finalized')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,

  UNIQUE(tenant_id, buyer_id, fiscal_year)
);

CREATE INDEX idx_roi_tenant ON supply_chain.customer_roi_analytics(tenant_id);
CREATE INDEX idx_roi_buyer ON supply_chain.customer_roi_analytics(buyer_id);
CREATE INDEX idx_roi_fiscal_year ON supply_chain.customer_roi_analytics(fiscal_year);
CREATE INDEX idx_roi_roi_pct ON supply_chain.customer_roi_analytics(roi_percentage DESC);

CREATE OR REPLACE FUNCTION supply_chain.update_roi_analytics_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER roi_analytics_update_timestamp
BEFORE UPDATE ON supply_chain.customer_roi_analytics
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_roi_analytics_timestamp();

-- Enable RLS
ALTER TABLE supply_chain.customer_roi_analytics ENABLE ROW LEVEL SECURITY;

CREATE POLICY roi_analytics_tenant_isolation
  ON supply_chain.customer_roi_analytics
  USING (tenant_id = auth.uid()::uuid)
  WITH CHECK (tenant_id = auth.uid()::uuid);
