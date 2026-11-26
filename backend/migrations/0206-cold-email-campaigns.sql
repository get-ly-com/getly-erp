-- Phase 27C: Cold Email Campaigns for All 1,339 Trades
-- Multi-step sequences, trade-specific templates, delivery tracking, A/B testing
-- Templates generated from: scripts/cold-email-templates.py

CREATE SCHEMA IF NOT EXISTS marketing;

-- ============================================================================
-- 1. COLD EMAIL CAMPAIGNS TABLE
-- ============================================================================
CREATE TABLE IF NOT EXISTS marketing.cold_email_campaigns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name VARCHAR(255) NOT NULL,
  description TEXT,
  industry_code VARCHAR(50),
  trade_code VARCHAR(100),
  status VARCHAR(20) DEFAULT 'draft', -- draft, active, paused, completed
  total_recipients INT DEFAULT 0,
  sent_count INT DEFAULT 0,
  opened_count INT DEFAULT 0,
  clicked_count INT DEFAULT 0,
  replied_count INT DEFAULT 0,
  unsubscribed_count INT DEFAULT 0,
  bounced_count INT DEFAULT 0,
  created_by UUID REFERENCES public.auth.users(id),
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  UNIQUE(tenant_id, trade_code, name)
);

CREATE INDEX IF NOT EXISTS idx_cold_email_campaigns_tenant ON marketing.cold_email_campaigns(tenant_id);
CREATE INDEX IF NOT EXISTS idx_cold_email_campaigns_status ON marketing.cold_email_campaigns(status);
CREATE INDEX IF NOT EXISTS idx_cold_email_campaigns_trade ON marketing.cold_email_campaigns(trade_code);

-- ============================================================================
-- 2. COLD EMAIL SEQUENCES (templates per trade)
-- ============================================================================
CREATE TABLE IF NOT EXISTS marketing.cold_email_sequences (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id UUID NOT NULL REFERENCES marketing.cold_email_campaigns(id) ON DELETE CASCADE,
  sequence_name VARCHAR(100) NOT NULL,
  sequence_type VARCHAR(50), -- 'standard', 'aggressive', 'gentle', 'value-first'
  total_steps INT DEFAULT 5,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  UNIQUE(campaign_id, sequence_name)
);

CREATE INDEX IF NOT EXISTS idx_cold_email_sequences_campaign ON marketing.cold_email_sequences(campaign_id);

-- ============================================================================
-- 3. COLD EMAIL STEPS (individual emails in sequence)
-- ============================================================================
CREATE TABLE IF NOT EXISTS marketing.cold_email_steps (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sequence_id UUID NOT NULL REFERENCES marketing.cold_email_sequences(id) ON DELETE CASCADE,
  step_number INT NOT NULL,
  delay_days INT DEFAULT 0, -- days after previous email (0 = same day)
  subject_line VARCHAR(100) NOT NULL,
  preview_text VARCHAR(150),
  body TEXT NOT NULL,
  cta_text VARCHAR(100),
  cta_url VARCHAR(500),
  personalization_tokens TEXT[], -- ['first_name', 'company', 'pain_point']
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  UNIQUE(sequence_id, step_number)
);

CREATE INDEX IF NOT EXISTS idx_cold_email_steps_sequence ON marketing.cold_email_steps(sequence_id);

-- ============================================================================
-- 4. COLD EMAIL TEMPLATES (pre-built trade templates)
-- ============================================================================
CREATE TABLE IF NOT EXISTS marketing.cold_email_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  trade_code VARCHAR(100) NOT NULL,
  trade_name VARCHAR(255) NOT NULL,
  industry_code VARCHAR(50),
  sequence_type VARCHAR(50), -- 'standard', 'aggressive', 'gentle', 'value-first'
  step_number INT NOT NULL,
  delay_days INT DEFAULT 0,
  subject_line VARCHAR(100) NOT NULL,
  preview_text VARCHAR(150),
  body TEXT NOT NULL,
  cta_text VARCHAR(100),
  cta_url VARCHAR(500),
  personalization_tokens TEXT[] DEFAULT ARRAY[]::TEXT[],
  pain_points TEXT[], -- e.g., ['time_savings', 'cost_reduction', 'compliance']
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  UNIQUE(trade_code, sequence_type, step_number)
);

CREATE INDEX IF NOT EXISTS idx_cold_email_templates_trade ON marketing.cold_email_templates(trade_code);
CREATE INDEX IF NOT EXISTS idx_cold_email_templates_industry ON marketing.cold_email_templates(industry_code);

-- ============================================================================
-- 5. COLD EMAIL RECIPIENTS
-- ============================================================================
CREATE TABLE IF NOT EXISTS marketing.cold_email_recipients (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id UUID NOT NULL REFERENCES marketing.cold_email_campaigns(id) ON DELETE CASCADE,
  email_address VARCHAR(255) NOT NULL,
  first_name VARCHAR(100),
  last_name VARCHAR(100),
  company_name VARCHAR(255),
  title VARCHAR(100),
  industry VARCHAR(100),
  status VARCHAR(20) DEFAULT 'pending', -- pending, sent, opened, clicked, replied, unsubscribed, bounced
  opted_in_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  UNIQUE(campaign_id, email_address)
);

CREATE INDEX IF NOT EXISTS idx_cold_email_recipients_campaign ON marketing.cold_email_recipients(campaign_id);
CREATE INDEX IF NOT EXISTS idx_cold_email_recipients_status ON marketing.cold_email_recipients(status);

-- ============================================================================
-- 6. COLD EMAIL DELIVERY LOG (track each send)
-- ============================================================================
CREATE TABLE IF NOT EXISTS marketing.cold_email_delivery_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  recipient_id UUID NOT NULL REFERENCES marketing.cold_email_recipients(id) ON DELETE CASCADE,
  step_id UUID NOT NULL REFERENCES marketing.cold_email_steps(id) ON DELETE CASCADE,
  sent_at TIMESTAMP,
  opened_at TIMESTAMP,
  clicked_at TIMESTAMP,
  clicked_url VARCHAR(500),
  bounced BOOLEAN DEFAULT false,
  bounce_reason VARCHAR(255),
  unsubscribed_at TIMESTAMP,
  replied BOOLEAN DEFAULT false,
  replied_at TIMESTAMP,
  reply_message TEXT,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX IF NOT EXISTS idx_cold_email_delivery_log_recipient ON marketing.cold_email_delivery_log(recipient_id);
CREATE INDEX IF NOT EXISTS idx_cold_email_delivery_log_step ON marketing.cold_email_delivery_log(step_id);
CREATE INDEX IF NOT EXISTS idx_cold_email_delivery_log_sent ON marketing.cold_email_delivery_log(sent_at);
CREATE INDEX IF NOT EXISTS idx_cold_email_delivery_log_opened ON marketing.cold_email_delivery_log(opened_at);

-- ============================================================================
-- 7. ANALYTICS RPC - Cold Email Performance by Trade
-- ============================================================================
CREATE OR REPLACE FUNCTION marketing.get_cold_email_performance_by_trade(p_tenant UUID)
RETURNS TABLE (
  trade_code VARCHAR,
  trade_name VARCHAR,
  campaigns_active INT,
  total_sent INT,
  total_opened INT,
  open_rate NUMERIC,
  total_clicked INT,
  click_rate NUMERIC,
  total_replied INT,
  reply_rate NUMERIC,
  unsubscribe_rate NUMERIC,
  bounce_rate NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    t.trade_code,
    t.trade_name,
    COUNT(DISTINCT CASE WHEN c.status = 'active' THEN c.id END)::INT as campaigns_active,
    COUNT(DISTINCT CASE WHEN dl.sent_at IS NOT NULL THEN dl.id END)::INT as total_sent,
    COUNT(DISTINCT CASE WHEN dl.opened_at IS NOT NULL THEN dl.id END)::INT as total_opened,
    (COUNT(DISTINCT CASE WHEN dl.opened_at IS NOT NULL THEN dl.id END)::NUMERIC /
     NULLIF(COUNT(DISTINCT CASE WHEN dl.sent_at IS NOT NULL THEN dl.id END)::NUMERIC, 0) * 100)::NUMERIC as open_rate,
    COUNT(DISTINCT CASE WHEN dl.clicked_at IS NOT NULL THEN dl.id END)::INT as total_clicked,
    (COUNT(DISTINCT CASE WHEN dl.clicked_at IS NOT NULL THEN dl.id END)::NUMERIC /
     NULLIF(COUNT(DISTINCT CASE WHEN dl.sent_at IS NOT NULL THEN dl.id END)::NUMERIC, 0) * 100)::NUMERIC as click_rate,
    COUNT(DISTINCT CASE WHEN dl.replied THEN dl.id END)::INT as total_replied,
    (COUNT(DISTINCT CASE WHEN dl.replied THEN dl.id END)::NUMERIC /
     NULLIF(COUNT(DISTINCT CASE WHEN dl.sent_at IS NOT NULL THEN dl.id END)::NUMERIC, 0) * 100)::NUMERIC as reply_rate,
    (COUNT(DISTINCT CASE WHEN dl.unsubscribed_at IS NOT NULL THEN dl.id END)::NUMERIC /
     NULLIF(COUNT(DISTINCT CASE WHEN dl.sent_at IS NOT NULL THEN dl.id END)::NUMERIC, 0) * 100)::NUMERIC as unsubscribe_rate,
    (COUNT(DISTINCT CASE WHEN dl.bounced THEN dl.id END)::NUMERIC /
     NULLIF(COUNT(DISTINCT CASE WHEN dl.sent_at IS NOT NULL THEN dl.id END)::NUMERIC, 0) * 100)::NUMERIC as bounce_rate
  FROM marketing.cold_email_campaigns c
  LEFT JOIN marketing.cold_email_sequences seq ON c.id = seq.campaign_id
  LEFT JOIN marketing.cold_email_steps s ON seq.id = s.sequence_id
  LEFT JOIN marketing.cold_email_delivery_log dl ON s.id = dl.step_id
  CROSS JOIN (SELECT DISTINCT trade_code, trade_name FROM marketing.cold_email_templates) t
  WHERE c.tenant_id = p_tenant AND c.trade_code = t.trade_code
  GROUP BY t.trade_code, t.trade_name
  ORDER BY total_sent DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = marketing, public;

-- ============================================================================
-- 8. RPC - Get Trade-Specific Templates
-- ============================================================================
CREATE OR REPLACE FUNCTION marketing.get_cold_email_templates_for_trade(p_trade_code VARCHAR, p_sequence_type VARCHAR DEFAULT 'standard')
RETURNS TABLE (
  step_number INT,
  delay_days INT,
  subject_line VARCHAR,
  preview_text VARCHAR,
  body TEXT,
  cta_text VARCHAR,
  cta_url VARCHAR,
  personalization_tokens TEXT[]
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    t.step_number,
    t.delay_days,
    t.subject_line,
    t.preview_text,
    t.body,
    t.cta_text,
    t.cta_url,
    t.personalization_tokens
  FROM marketing.cold_email_templates t
  WHERE t.trade_code = p_trade_code AND t.sequence_type = p_sequence_type
  ORDER BY t.step_number;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = marketing, public;

GRANT EXECUTE ON FUNCTION marketing.get_cold_email_performance_by_trade TO authenticated;
GRANT EXECUTE ON FUNCTION marketing.get_cold_email_templates_for_trade TO authenticated;
