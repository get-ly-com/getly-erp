-- Phase 27B: Supplier Management & Payment Terms
-- AP aging by supplier, early payment discount opportunities, payment terms management

-- ============================================================================
-- 1. PAYMENT TERMS TABLE
-- ============================================================================
CREATE TABLE IF NOT EXISTS payment_terms (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
  term_code VARCHAR(50) NOT NULL,
  description TEXT NOT NULL,
  net_days INT NOT NULL,
  discount_percent DECIMAL(5,2),
  discount_days INT,
  is_active BOOLEAN DEFAULT true,
  notes TEXT,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  UNIQUE(company_id, term_code),
  INDEX payment_terms_company_id (company_id),
  INDEX payment_terms_is_active (is_active)
);

-- ============================================================================
-- 2. SUPPLIER DISCOUNT SCHEDULES
-- ============================================================================
CREATE TABLE IF NOT EXISTS supplier_discount_schedules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
  supplier_id UUID NOT NULL REFERENCES suppliers(id) ON DELETE CASCADE,
  payment_term_id UUID REFERENCES payment_terms(id) ON DELETE SET NULL,
  discount_tier INT NOT NULL, -- 1, 2, 3, etc.
  discount_percent DECIMAL(5,2) NOT NULL,
  payment_days INT NOT NULL,
  min_amount DECIMAL(15,2),
  max_amount DECIMAL(15,2),
  is_active BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  INDEX supplier_discount_schedules_company_id (company_id),
  INDEX supplier_discount_schedules_supplier_id (supplier_id),
  INDEX supplier_discount_schedules_payment_term_id (payment_term_id)
);

-- ============================================================================
-- 3. AP AGING BY SUPPLIER RPC FUNCTION
-- ============================================================================
CREATE OR REPLACE FUNCTION accounting.get_ap_aging_by_supplier(p_tenant UUID)
RETURNS TABLE (
  vendor_id UUID,
  vendor_name VARCHAR,
  current DECIMAL,
  days_30 DECIMAL,
  days_60 DECIMAL,
  days_90 DECIMAL,
  days_over_90 DECIMAL,
  total_owed DECIMAL,
  overdue_amount DECIMAL,
  invoice_count BIGINT
) AS $$
BEGIN
  RETURN QUERY
  WITH bill_aging AS (
    SELECT
      b.vendor_id,
      v.vendor_name,
      b.id as bill_id,
      GREATEST(0, b.amount - COALESCE(b.amount_paid, 0)) as balance,
      CASE
        WHEN b.status = 'paid' THEN 0
        WHEN b.due_date > CURRENT_DATE THEN 0 -- Not yet due
        ELSE 1
      END as is_overdue,
      CASE
        WHEN b.due_date > CURRENT_DATE THEN 'current'
        WHEN CURRENT_DATE - b.due_date <= 30 THEN 'days_30'
        WHEN CURRENT_DATE - b.due_date <= 60 THEN 'days_60'
        WHEN CURRENT_DATE - b.due_date <= 90 THEN 'days_90'
        ELSE 'days_over_90'
      END as age_bucket
    FROM bills b
    LEFT JOIN vendors v ON b.vendor_id = v.id
    WHERE b.company_id = p_tenant
      AND (b.status = 'open' OR b.status = 'partial')
      AND b.amount > 0
  )
  SELECT
    ba.vendor_id,
    ba.vendor_name,
    COALESCE(SUM(CASE WHEN ba.age_bucket = 'current' THEN ba.balance ELSE 0 END), 0)::DECIMAL,
    COALESCE(SUM(CASE WHEN ba.age_bucket = 'days_30' THEN ba.balance ELSE 0 END), 0)::DECIMAL,
    COALESCE(SUM(CASE WHEN ba.age_bucket = 'days_60' THEN ba.balance ELSE 0 END), 0)::DECIMAL,
    COALESCE(SUM(CASE WHEN ba.age_bucket = 'days_90' THEN ba.balance ELSE 0 END), 0)::DECIMAL,
    COALESCE(SUM(CASE WHEN ba.age_bucket = 'days_over_90' THEN ba.balance ELSE 0 END), 0)::DECIMAL,
    COALESCE(SUM(ba.balance), 0)::DECIMAL,
    COALESCE(SUM(CASE WHEN ba.is_overdue = 1 THEN ba.balance ELSE 0 END), 0)::DECIMAL,
    COUNT(DISTINCT ba.bill_id)
  FROM bill_aging ba
  WHERE ba.vendor_id IS NOT NULL
  GROUP BY ba.vendor_id, ba.vendor_name
  ORDER BY SUM(ba.balance) DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- 4. EARLY PAYMENT OPPORTUNITIES RPC FUNCTION
-- ============================================================================
CREATE OR REPLACE FUNCTION accounting.get_early_pay_opportunities(p_tenant UUID)
RETURNS TABLE (
  bill_id UUID,
  bill_number VARCHAR,
  vendor_name VARCHAR,
  amount DECIMAL,
  due_date DATE,
  discount_percent DECIMAL,
  discount_days INT,
  discount_amount DECIMAL,
  days_until_due INT,
  can_take_discount BOOLEAN,
  annual_rate DECIMAL,
  currency VARCHAR
) AS $$
BEGIN
  RETURN QUERY
  WITH discountable_bills AS (
    SELECT
      b.id,
      b.bill_number,
      v.vendor_name,
      b.amount,
      b.due_date,
      COALESCE(pt.discount_percent, 0) as discount_pct,
      COALESCE(pt.discount_days, 0) as disc_days,
      (b.amount * COALESCE(pt.discount_percent, 0) / 100) as disc_amt,
      EXTRACT(DAY FROM b.due_date - CURRENT_DATE)::INT as days_to_due,
      CASE
        WHEN COALESCE(pt.discount_days, 0) > 0 AND EXTRACT(DAY FROM b.due_date - CURRENT_DATE)::INT > COALESCE(pt.discount_days, 0) THEN true
        ELSE false
      END as can_take,
      CASE
        WHEN COALESCE(pt.discount_days, 0) = 0 THEN 0
        ELSE ((COALESCE(pt.discount_percent, 0) / COALESCE(pt.discount_days, 1)) * (365.0 / (EXTRACT(DAY FROM b.due_date - CURRENT_DATE)::INT - COALESCE(pt.discount_days, 0))))
      END as annual_pct,
      b.currency
    FROM bills b
    LEFT JOIN vendors v ON b.vendor_id = v.id
    LEFT JOIN payment_terms pt ON b.vendor_id IS NOT NULL
    WHERE b.company_id = p_tenant
      AND (b.status = 'open' OR b.status = 'partial')
      AND GREATEST(0, b.amount - COALESCE(b.amount_paid, 0)) > 0
      AND COALESCE(pt.discount_percent, 0) > 0
  )
  SELECT
    db.id,
    db.bill_number,
    db.vendor_name,
    db.amount::DECIMAL,
    db.due_date,
    db.discount_pct,
    db.disc_days,
    db.disc_amt::DECIMAL,
    db.days_to_due,
    db.can_take,
    db.annual_pct::DECIMAL,
    db.currency
  FROM discountable_bills db
  WHERE db.discount_pct > 0
  ORDER BY db.annual_pct DESC NULLS LAST, db.disc_amt DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- 5. ENHANCED SUPPLIER SCORECARD RPC FUNCTION (IN PROCURE SCHEMA)
-- ============================================================================
CREATE OR REPLACE FUNCTION procure.supplier_scorecard(p_tenant UUID)
RETURNS TABLE (
  vendor_id UUID,
  name VARCHAR,
  score DECIMAL,
  on_time_pct DECIMAL,
  quality_score DECIMAL,
  price_variance_pct DECIMAL,
  lead_days INT,
  observed_lead_days DECIMAL,
  deliveries BIGINT,
  orders BIGINT,
  spend DECIMAL,
  rejected BIGINT,
  received BIGINT,
  quotes BIGINT,
  quotes_won BIGINT,
  risk_level VARCHAR,
  last_delivery DATE,
  notes VARCHAR
) AS $$
BEGIN
  RETURN QUERY
  WITH supplier_metrics AS (
    SELECT
      v.id as vendor_id,
      v.supplier_name as name,
      v.rating,
      v.reliability_score,
      v.lead_time_days,
      v.notes,
      -- On-time delivery %
      COALESCE(ROUND(
        100.0 * SUM(CASE WHEN po.delivery_date <= po.required_date THEN 1 ELSE 0 END)::NUMERIC
        / NULLIF(COUNT(DISTINCT po.id), 0), 1
      ), 0) as on_time_pct,
      -- Lead time statistics
      COALESCE(ROUND(AVG(EXTRACT(DAY FROM po.delivery_date - po.order_date))::NUMERIC, 1), 0) as avg_lead_time,
      COUNT(DISTINCT po.id) as total_orders,
      -- Quality metrics (from receiving)
      COALESCE(ROUND(
        100.0 * SUM(CASE WHEN poi.received_quantity >= poi.quantity THEN 1 ELSE 0 END)::NUMERIC
        / NULLIF(COUNT(DISTINCT poi.id), 0), 1
      ), 0) as quality_pct,
      SUM(CASE WHEN poi.received_quantity < poi.quantity THEN poi.quantity - poi.received_quantity ELSE 0 END)::BIGINT as rejected_units,
      SUM(poi.received_quantity)::BIGINT as total_received,
      -- Spend
      COALESCE(SUM(po.total_amount), 0)::DECIMAL as total_spend,
      -- Price variance
      COALESCE(ROUND(
        ((SUM(COALESCE(b.amount, 0)) - SUM(po.total_amount)) / NULLIF(SUM(po.total_amount), 0)) * 100, 2
      ), 0) as price_var,
      MAX(po.delivery_date) as last_delivery,
      COUNT(DISTINCT CASE WHEN po.status = 'confirmed' THEN po.id END) as delivery_count
    FROM suppliers v
    LEFT JOIN purchase_orders po ON v.id = po.supplier_id AND po.company_id = p_tenant
    LEFT JOIN purchase_order_items poi ON po.id = poi.purchase_order_id
    LEFT JOIN bills b ON po.id = b.purchase_order_id
    WHERE v.company_id = p_tenant AND v.is_active = true
    GROUP BY v.id, v.supplier_name, v.rating, v.reliability_score, v.lead_time_days, v.notes
  )
  SELECT
    sm.vendor_id,
    sm.name,
    -- Composite score: 50% on-time + 30% quality + 20% price (inverted)
    COALESCE(ROUND(
      (sm.on_time_pct * 0.5 + (100 - COALESCE(sm.quality_pct, 100)) * 0.3 +
       (CASE WHEN sm.price_var > 0 THEN GREATEST(0, 100 - sm.price_var) ELSE 100 END) * 0.2),
      1
    ), 0) as score,
    sm.on_time_pct::DECIMAL,
    (100 - COALESCE(sm.quality_pct, 100))::DECIMAL,
    sm.price_var::DECIMAL,
    sm.lead_days::INT,
    sm.avg_lead_time::DECIMAL,
    sm.delivery_count,
    sm.total_orders,
    sm.total_spend,
    sm.rejected_units,
    sm.total_received,
    0::BIGINT as quotes,
    0::BIGINT as quotes_won,
    CASE
      WHEN COALESCE(sm.on_time_pct, 0) < 85 OR sm.rating < 70 THEN 'red'
      WHEN COALESCE(sm.on_time_pct, 0) < 90 OR sm.rating < 80 THEN 'yellow'
      ELSE 'green'
    END as risk_level,
    sm.last_delivery,
    sm.notes
  FROM supplier_metrics sm
  ORDER BY score DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- 6. GRANT PERMISSIONS
-- ============================================================================
GRANT EXECUTE ON FUNCTION accounting.get_ap_aging_by_supplier TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.get_early_pay_opportunities TO authenticated;
GRANT EXECUTE ON FUNCTION procure.supplier_scorecard TO authenticated;
