-- Mailchimp-style Email Marketing Platform
-- Full audience, campaign, automation, and reporting system

-- Audiences (Mailing Lists)
CREATE TABLE marketing.audiences (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT,
  default_from_name TEXT,
  default_from_email TEXT NOT NULL,
  reply_to_email TEXT,
  permission_reminder TEXT,
  stats JSONB DEFAULT '{
    "subscribed": 0,
    "unsubscribed": 0,
    "cleaned": 0,
    "pending": 0
  }'::jsonb,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, name)
);

-- Audience Segments
CREATE TABLE marketing.segments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  audience_id UUID NOT NULL REFERENCES marketing.audiences(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT,
  conditions JSONB NOT NULL,
  member_count INT DEFAULT 0,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE(audience_id, name)
);

-- Email Subscribers/Contacts
CREATE TABLE marketing.subscribers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  audience_id UUID NOT NULL REFERENCES marketing.audiences(id) ON DELETE CASCADE,
  email TEXT NOT NULL,
  status TEXT CHECK (status IN ('subscribed', 'unsubscribed', 'cleaned', 'pending')) DEFAULT 'pending',
  merge_fields JSONB DEFAULT '{"FNAME": "", "LNAME": "", "COMPANY": "", "PHONE": ""}'::jsonb,
  tags TEXT[] DEFAULT '{}',
  subscribed_at TIMESTAMP,
  unsubscribed_at TIMESTAMP,
  cleaned_at TIMESTAMP,
  metadata JSONB DEFAULT '{}'::jsonb,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(audience_id, email),
  FOREIGN KEY (audience_id) REFERENCES marketing.audiences(id)
);

-- Email Templates (Reusable)
CREATE TABLE marketing.email_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  category TEXT DEFAULT 'general',
  subject TEXT NOT NULL,
  preview_text TEXT,
  html_content TEXT NOT NULL,
  variables TEXT[] DEFAULT '{}',
  thumbnail_url TEXT,
  is_favorite BOOLEAN DEFAULT false,
  tags TEXT[] DEFAULT '{}',
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, name)
);

-- Automation Workflows
CREATE TABLE marketing.automation_workflows (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  audience_id UUID NOT NULL REFERENCES marketing.audiences(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT,
  trigger_type TEXT CHECK (trigger_type IN ('subscribe', 'date', 'tag', 'segment')),
  trigger_config JSONB,
  status TEXT CHECK (status IN ('draft', 'active', 'paused')) DEFAULT 'draft',
  workflow_steps JSONB NOT NULL,
  subscriber_count INT DEFAULT 0,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, audience_id, name)
);

-- A/B Tests
CREATE TABLE marketing.ab_tests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id UUID NOT NULL,
  variant_a_id TEXT NOT NULL,
  variant_b_id TEXT NOT NULL,
  test_field TEXT CHECK (test_field IN ('subject', 'preview', 'content', 'cta')) DEFAULT 'subject',
  split_percent INT DEFAULT 50,
  winning_variant TEXT,
  status TEXT CHECK (status IN ('draft', 'running', 'completed')) DEFAULT 'draft',
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Campaign Analytics & Tracking
CREATE TABLE marketing.campaign_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id UUID NOT NULL REFERENCES marketing.cold_email_campaigns(id) ON DELETE CASCADE,
  sent INT DEFAULT 0,
  opened INT DEFAULT 0,
  clicked INT DEFAULT 0,
  replied INT DEFAULT 0,
  bounced INT DEFAULT 0,
  complained INT DEFAULT 0,
  unsubscribed INT DEFAULT 0,
  open_rate NUMERIC(5,2) DEFAULT 0,
  click_rate NUMERIC(5,2) DEFAULT 0,
  bounce_rate NUMERIC(5,2) DEFAULT 0,
  reply_rate NUMERIC(5,2) DEFAULT 0,
  revenue_generated NUMERIC(12,2) DEFAULT 0,
  conversions INT DEFAULT 0,
  updated_at TIMESTAMP DEFAULT now()
);

-- Email Events (Opens, Clicks, Bounces)
CREATE TABLE marketing.email_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id UUID NOT NULL REFERENCES marketing.cold_email_campaigns(id) ON DELETE CASCADE,
  subscriber_id UUID NOT NULL REFERENCES marketing.subscribers(id) ON DELETE CASCADE,
  event_type TEXT CHECK (event_type IN ('sent', 'opened', 'clicked', 'replied', 'bounced', 'complained', 'unsubscribed')),
  timestamp TIMESTAMP DEFAULT now(),
  link_url TEXT,
  device_info JSONB,
  ip_address INET,
  user_agent TEXT
);

-- Send Logs
CREATE TABLE marketing.send_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id UUID NOT NULL REFERENCES marketing.cold_email_campaigns(id) ON DELETE CASCADE,
  subscriber_email TEXT NOT NULL,
  sent_at TIMESTAMP DEFAULT now(),
  status TEXT CHECK (status IN ('sent', 'failed', 'bounced')) DEFAULT 'sent',
  error_message TEXT,
  external_id TEXT
);

-- Create indices
CREATE INDEX idx_subscribers_audience ON marketing.subscribers(audience_id);
CREATE INDEX idx_subscribers_status ON marketing.subscribers(status);
CREATE INDEX idx_subscribers_email ON marketing.subscribers(email);
CREATE INDEX idx_email_events_campaign ON marketing.email_events(campaign_id);
CREATE INDEX idx_email_events_type ON marketing.email_events(event_type);
CREATE INDEX idx_automation_audience ON marketing.automation_workflows(audience_id);
CREATE INDEX idx_send_logs_campaign ON marketing.send_logs(campaign_id);

-- RPC: Get audience dashboard stats
CREATE OR REPLACE FUNCTION marketing.get_audience_stats(p_audience_id UUID)
RETURNS JSONB AS $$
BEGIN
  RETURN jsonb_build_object(
    'subscribed', (SELECT COUNT(*) FROM marketing.subscribers WHERE audience_id = p_audience_id AND status = 'subscribed'),
    'unsubscribed', (SELECT COUNT(*) FROM marketing.subscribers WHERE audience_id = p_audience_id AND status = 'unsubscribed'),
    'cleaned', (SELECT COUNT(*) FROM marketing.subscribers WHERE audience_id = p_audience_id AND status = 'cleaned'),
    'pending', (SELECT COUNT(*) FROM marketing.subscribers WHERE audience_id = p_audience_id AND status = 'pending'),
    'total', (SELECT COUNT(*) FROM marketing.subscribers WHERE audience_id = p_audience_id)
  );
END;
$$ LANGUAGE plpgsql;

-- RPC: Get campaign performance
CREATE OR REPLACE FUNCTION marketing.get_campaign_performance(p_campaign_id UUID)
RETURNS JSONB AS $$
DECLARE
  v_sent INT;
  v_opened INT;
  v_clicked INT;
BEGIN
  SELECT sent, opened, clicked INTO v_sent, v_opened, v_clicked
  FROM marketing.campaign_metrics
  WHERE campaign_id = p_campaign_id;

  RETURN jsonb_build_object(
    'sent', COALESCE(v_sent, 0),
    'opened', COALESCE(v_opened, 0),
    'clicked', COALESCE(v_clicked, 0),
    'open_rate', CASE WHEN COALESCE(v_sent, 0) > 0 THEN ROUND((COALESCE(v_opened, 0)::NUMERIC / v_sent * 100), 2) ELSE 0 END,
    'click_rate', CASE WHEN COALESCE(v_sent, 0) > 0 THEN ROUND((COALESCE(v_clicked, 0)::NUMERIC / v_sent * 100), 2) ELSE 0 END
  );
END;
$$ LANGUAGE plpgsql;
