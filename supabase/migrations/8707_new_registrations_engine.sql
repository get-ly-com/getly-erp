-- ============================================================================
-- MIGRATION 8707: NEW COMPANY REGISTRATION ENGINE (PHASE 1)
-- ============================================================================
-- Real-time detection of newly registered companies
-- Personalized cold email within 24 hours of registration
-- Global: 8,000+ new companies/day → 300+ customers/day
-- ============================================================================

-- ============================================================================
-- TABLE 1: NEW REGISTRATIONS DETECTED
-- ============================================================================

CREATE TABLE IF NOT EXISTS cold_email.new_registrations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Company information
  company_name text NOT NULL,
  founder_name text,
  founder_email text NOT NULL,
  company_email text,
  website text,
  phone text,

  -- Location & classification
  country text NOT NULL,
  country_code text NOT NULL,
  city text,
  region text,

  industry text,
  company_size text DEFAULT 'newborn', -- newborn, growth, established

  -- Registration details
  registration_date date NOT NULL,
  registration_source text NOT NULL, -- 'secretary_of_state', 'domain', 'business_license', 'linkedin'
  registration_id text, -- External ID from source (e.g., SOS filing number)

  -- Data quality
  data_confidence numeric(3,2), -- 0.5 to 1.0 (how confident we are in this data)
  verified boolean DEFAULT false, -- Email verified?

  -- Email campaign tracking
  email_sent_at timestamptz,
  email_status text DEFAULT 'pending', -- pending, sent, opened, clicked, replied, bounced, spam
  email_id text UNIQUE,
  email_subject text,

  -- Engagement metrics
  opened_count int DEFAULT 0,
  clicked_count int DEFAULT 0,
  reply_count int DEFAULT 0,
  first_opened_at timestamptz,
  first_clicked_at timestamptz,
  first_replied_at timestamptz,

  -- Reply analysis
  reply_text text,
  ai_sentiment text, -- positive, neutral, negative, objection, ooo
  ai_intent text, -- interested, needs_demo, price_question, objection, spam, ooo
  objection_type text, -- pricing, timing, competitor, need_time, already_using

  -- Follow-up sequences
  followup_1_sent_at timestamptz,
  followup_1_status text,
  followup_2_sent_at timestamptz,
  followup_2_status text,
  followup_3_sent_at timestamptz,
  followup_3_status text,

  -- Conversion tracking
  converted_to_trial boolean DEFAULT false,
  converted_to_paid boolean DEFAULT false,
  trial_started_at timestamptz,
  paid_at timestamptz,
  mrr numeric(10,2),

  -- Attribution
  utm_source text DEFAULT 'new_registration',
  utm_campaign text,

  -- Status & lifecycle
  status text DEFAULT 'new', -- new, in_progress, converted, lost, bounced
  lost_reason text, -- bounced, spam, unsubscribe, no_reply_x3, competitor_chosen

  -- Timestamps
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),

  CONSTRAINT valid_email CHECK (founder_email ~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Z|a-z]{2,}$'),
  CONSTRAINT valid_confidence CHECK (data_confidence >= 0.5 AND data_confidence <= 1.0)
);

CREATE INDEX idx_new_reg_country ON cold_email.new_registrations(country_code);
CREATE INDEX idx_new_reg_email_status ON cold_email.new_registrations(email_status);
CREATE INDEX idx_new_reg_converted ON cold_email.new_registrations(converted_to_trial, converted_to_paid);
CREATE INDEX idx_new_reg_reg_date ON cold_email.new_registrations(registration_date);
CREATE INDEX idx_new_reg_industry ON cold_email.new_registrations(industry);
CREATE INDEX idx_new_reg_created ON cold_email.new_registrations(created_at);
CREATE INDEX idx_new_reg_status ON cold_email.new_registrations(status);
CREATE INDEX idx_new_reg_founder_email ON cold_email.new_registrations(founder_email);

-- ============================================================================
-- TABLE 2: NEW REGISTRATION EMAIL TEMPLATES
-- ============================================================================

CREATE TABLE IF NOT EXISTS cold_email.registration_email_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Template classification
  template_key text NOT NULL UNIQUE,
  country_code text,
  industry text NOT NULL,
  company_size text, -- newborn, growth
  follow_up_sequence int DEFAULT 1, -- 1=initial, 2=follow_up_1, 3=follow_up_2, 4=follow_up_3

  -- Email content (with {{tokens}})
  subject_line text NOT NULL,
  preview_text text,
  opening_hook text NOT NULL,
  pain_statement text NOT NULL,
  solution_statement text NOT NULL,
  social_proof text,
  cta_line text NOT NULL,
  closing text,

  -- Personalization tokens available
  personalization_tokens text[] DEFAULT ARRAY['{{company_name}}', '{{founder_name}}', '{{industry}}', '{{country}}', '{{city}}']::text[],

  -- Language & variants
  language text DEFAULT 'en',
  variant_count int DEFAULT 1,

  -- Performance metrics
  total_sent int DEFAULT 0,
  total_opened int DEFAULT 0,
  total_clicked int DEFAULT 0,
  total_replied int DEFAULT 0,
  total_converted int DEFAULT 0,

  open_rate numeric(5,2),
  click_rate numeric(5,2),
  reply_rate numeric(5,2),
  conversion_rate numeric(5,2),

  -- Status
  status text DEFAULT 'active', -- active, archived, testing

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),

  CONSTRAINT has_subject CHECK (length(subject_line) > 5 AND length(subject_line) < 100),
  CONSTRAINT has_hook CHECK (length(opening_hook) > 10)
);

CREATE INDEX idx_template_country ON cold_email.registration_email_templates(country_code);
CREATE INDEX idx_template_industry ON cold_email.registration_email_templates(industry);
CREATE INDEX idx_template_sequence ON cold_email.registration_email_templates(follow_up_sequence);

-- Pre-populate templates for major industries

INSERT INTO cold_email.registration_email_templates (
  template_key, country_code, industry, company_size, follow_up_sequence,
  subject_line, opening_hook, pain_statement, solution_statement, cta_line, closing
) VALUES
  -- Manufacturing (Tier 1 Global)
  ('mfg_newborn_initial_en', NULL, 'manufacturing', 'newborn', 1,
   'Welcome {{founder_name}} – 3 things new manufacturers need immediately',
   'You just registered {{company_name}} in {{city}}. Congratulations.',
   'Most new manufacturers struggle with: invoicing, inventory, and cash flow visibility in their first 90 days.',
   'ErpJoy is built for manufacturers like you. Used by 500+ manufacturers across {{country}}, India, Vietnam, and Nigeria.',
   'Start a free trial → app.erpjoy.com/register?utm_source=registration',
   'Best,\nThe ErpJoy Team'),

  ('mfg_newborn_followup1_en', NULL, 'manufacturing', 'newborn', 2,
   '{{founder_name}} – We noticed you registered {{company_name}} 2 days ago',
   'Quick question: Are you still setting up {{company_name}}, or already running production?',
   'Your first month is critical. Without the right tools, you can lose 20-30% of potential profit to poor visibility.',
   'We built ErpJoy specifically for this phase. 10-minute setup. Free for the first 3 months.',
   'Let''s get you set up → calendly.com/erpjoy/15min',
   'Still here to help,\nThe ErpJoy Team'),

  -- Trading/Retail (Tier 1 Global)
  ('trading_newborn_initial_en', NULL, 'trading', 'newborn', 1,
   'Hey {{founder_name}}, your new trading business is ready for growth',
   'Saw you just registered {{company_name}} in {{city}}. Perfect timing.',
   'New traders fail not because they don''t find customers, but because they can''t manage orders, payments, and suppliers at the same time.',
   'ErpJoy helps traders in {{country}}, India, Nigeria, and 48+ countries manage everything from one dashboard.',
   'Join 1,000+ traders → app.erpjoy.com/register?utm_source=registration',
   'Let''s grow together,\nThe ErpJoy Team'),

  -- Services (Tier 1 Global)
  ('services_newborn_initial_en', NULL, 'services', 'newborn', 1,
   'Welcome {{founder_name}} – Your service business deserves better tools',
   'Congratulations on registering {{company_name}}.',
   'Most new service businesses waste 15-20 hours/week on admin: invoicing, scheduling, project tracking, and compliance.',
   'ErpJoy is the all-in-one platform for service businesses. No more juggling 5+ tools.',
   'Get 30 days free → app.erpjoy.com/register?utm_source=registration',
   'Here to support you,\nThe ErpJoy Team'),

  -- Follow-up 2: Urgency/Social Proof
  ('universal_followup2_urgency_en', NULL, 'universal', 'newborn', 3,
   'Last 24 hours: Free access to 50+ automation templates {{founder_name}}',
   'Your 3-month free period expires in 24 hours {{founder_name}}.',
   'Most teams using ErpJoy in their first month report: 15 hours saved/week, 25% faster invoicing, real-time cash flow visibility.',
   'Claim your free access now. No credit card needed.',
   'Activate free access → app.erpjoy.com/register?utm_source=registration_urgent',
   'Don''t miss out,\nThe ErpJoy Team'),

  -- Follow-up 3: Final attempt
  ('universal_followup3_final_en', NULL, 'universal', 'newborn', 4,
   '{{founder_name}}, are you still setting up {{company_name}}?',
   'One final message {{founder_name}}.',
   'If you''re busy right now, that''s exactly why you need ErpJoy – to save time on admin.',
   'We''ll unsubscribe you if you''re not interested. But if there''s any way we can help, reply here.',
   'Reply to this email or schedule a 15-min call → calendly.com/erpjoy/15min',
   'All the best,\nThe ErpJoy Team');

-- ============================================================================
-- TABLE 3: NEW REGISTRATION SOURCES CONFIGURATION
-- ============================================================================

CREATE TABLE IF NOT EXISTS cold_email.registration_sources (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  source_name text NOT NULL UNIQUE, -- secretary_of_state, domain, business_license, linkedin
  country_codes text[] NOT NULL, -- ['IN', 'NG', 'PH', 'VN', 'ID', 'US', etc]

  -- Connection details
  api_endpoint text,
  api_key_vault_name text, -- reference to Supabase vault

  -- Polling configuration
  poll_interval_minutes int DEFAULT 15,
  batch_size int DEFAULT 500,

  -- Data mapping
  field_mapping jsonb, -- Maps source fields to our fields

  -- Filtering rules
  filter_rules jsonb, -- Rules to filter viable prospects

  -- Performance
  success_rate numeric(5,2),
  avg_response_time_ms int,
  last_polled_at timestamptz,
  total_records_fetched bigint DEFAULT 0,

  status text DEFAULT 'active', -- active, testing, paused, error
  error_message text,

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Pre-populate known sources
INSERT INTO cold_email.registration_sources (
  source_name, country_codes, api_endpoint, poll_interval_minutes,
  batch_size, status, field_mapping, filter_rules
) VALUES
  ('secretary_of_state', '{"IN","NG","PH","VN","ID","US","GB","DE","FR","CA","AU","SG","MY","TH","BD","PK","ZA","KE","NG","KN"}'::text[],
   'https://api.secretaryofstate.{state}.gov/filings', 15, 1000, 'active',
   '{"company_name": "legal_name", "founder_name": "principal_name", "founder_email": "contact_email", "country": "jurisdiction"}'::jsonb,
   '{"exclude_types": ["DBA", "amendments"], "min_confidence": 0.7}'::jsonb),

  ('domain_registration', '{"IN","NG","PH","VN","ID","US","GB","DE","FR","CA","AU","SG","MY","TH"}'::text[],
   'https://api.domaintools.com/whois', 15, 500, 'active',
   '{"company_name": "domain_name", "founder_email": "registrant_email", "website": "domain"}'::jsonb,
   '{"exclude_tlds": [".tk", ".ml", ".ga"], "min_confidence": 0.8, "exclude_privacy": true}'::jsonb),

  ('business_license', '{"IN","NG","PH","VN","ID","US","GB","DE","AU","SG","MY","TH","KN"}'::text[],
   'https://data.{city}.gov/resource/business_licenses.json', 15, 500, 'active',
   '{"company_name": "business_name", "founder_email": "owner_email", "city": "location", "industry": "industry_code"}'::jsonb,
   '{"exclude_inactive": true, "min_confidence": 0.75}'::jsonb);

CREATE INDEX idx_sources_status ON cold_email.registration_sources(status);

-- ============================================================================
-- TABLE 4: DAILY VOLUME TRACKING
-- ============================================================================

CREATE TABLE IF NOT EXISTS cold_email.registration_daily_stats (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  stat_date date NOT NULL UNIQUE,

  -- Detection
  total_new_registrations_detected int DEFAULT 0,
  registrations_by_source jsonb, -- {"secretary_of_state": 5000, "domain": 2000, ...}
  registrations_by_country jsonb, -- {"IN": 2500, "NG": 1200, ...}

  -- Email stats
  emails_sent int DEFAULT 0,
  emails_opened int DEFAULT 0,
  emails_clicked int DEFAULT 0,
  emails_replied int DEFAULT 0,
  emails_bounced int DEFAULT 0,
  emails_spam int DEFAULT 0,

  -- Conversion
  converted_to_trial int DEFAULT 0,
  converted_to_paid int DEFAULT 0,

  -- Metrics
  open_rate numeric(5,2),
  click_rate numeric(5,2),
  reply_rate numeric(5,2),
  conversion_rate numeric(5,2),

  -- Revenue
  mrr_generated numeric(12,2) DEFAULT 0,

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_daily_stats_date ON cold_email.registration_daily_stats(stat_date);

-- ============================================================================
-- RPC FUNCTION 1: STORE NEW REGISTRATION
-- ============================================================================

CREATE OR REPLACE FUNCTION cold_email.store_new_registration(
  p_company_name text,
  p_founder_name text,
  p_founder_email text,
  p_country text,
  p_country_code text,
  p_city text,
  p_industry text,
  p_registration_date date,
  p_registration_source text,
  p_website text DEFAULT NULL,
  p_data_confidence numeric DEFAULT 0.85
)
RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_registration_id uuid;
BEGIN
  INSERT INTO cold_email.new_registrations (
    company_name, founder_name, founder_email, company_email,
    country, country_code, city, industry,
    registration_date, registration_source,
    website, data_confidence, status
  ) VALUES (
    p_company_name, p_founder_name, p_founder_email, p_founder_email,
    p_country, p_country_code, p_city, p_industry,
    p_registration_date, p_registration_source,
    p_website, p_data_confidence, 'new'
  )
  RETURNING id INTO v_registration_id;

  RETURN v_registration_id;
END;
$$;

-- ============================================================================
-- RPC FUNCTION 2: UPDATE REGISTRATION STATUS ON EMAIL EVENTS
-- ============================================================================

CREATE OR REPLACE FUNCTION cold_email.on_registration_email_event(
  p_registration_id uuid,
  p_event_type text, -- opened, clicked, replied, bounced
  p_reply_text text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_new_status text;
BEGIN
  CASE p_event_type
    WHEN 'opened' THEN
      UPDATE cold_email.new_registrations
      SET opened_count = opened_count + 1,
          first_opened_at = COALESCE(first_opened_at, NOW()),
          email_status = 'opened',
          updated_at = NOW()
      WHERE id = p_registration_id;

    WHEN 'clicked' THEN
      UPDATE cold_email.new_registrations
      SET clicked_count = clicked_count + 1,
          first_clicked_at = COALESCE(first_clicked_at, NOW()),
          email_status = 'clicked',
          updated_at = NOW()
      WHERE id = p_registration_id;

    WHEN 'replied' THEN
      UPDATE cold_email.new_registrations
      SET reply_count = reply_count + 1,
          first_replied_at = COALESCE(first_replied_at, NOW()),
          reply_text = p_reply_text,
          email_status = 'replied',
          status = 'in_progress',
          updated_at = NOW()
      WHERE id = p_registration_id;

    WHEN 'bounced' THEN
      UPDATE cold_email.new_registrations
      SET email_status = 'bounced',
          status = 'lost',
          lost_reason = 'bounced',
          updated_at = NOW()
      WHERE id = p_registration_id;
  END CASE;
END;
$$;

-- ============================================================================
-- TRIGGER: Auto-update status based on engagement
-- ============================================================================

CREATE OR REPLACE FUNCTION cold_email.update_registration_status()
RETURNS TRIGGER AS $$
BEGIN
  -- Auto-update lifecycle status based on engagement
  IF NEW.converted_to_trial THEN
    NEW.status := 'converted';
  ELSIF NEW.reply_count > 0 AND NEW.followup_1_sent_at IS NOT NULL THEN
    NEW.status := 'in_progress';
  ELSIF NEW.opened_count > 0 AND NEW.email_sent_at IS NOT NULL THEN
    NEW.status := 'in_progress';
  ELSIF NEW.email_status = 'bounced' THEN
    NEW.status := 'lost';
  END IF;

  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER registration_status_trigger
BEFORE UPDATE ON cold_email.new_registrations
FOR EACH ROW
EXECUTE FUNCTION cold_email.update_registration_status();

-- ============================================================================
-- VIEW: REAL-TIME DASHBOARD METRICS
-- ============================================================================

CREATE OR REPLACE VIEW cold_email.v_registration_metrics AS
SELECT
  COUNT(*) as total_registrations,
  COUNT(CASE WHEN email_sent_at IS NOT NULL THEN 1 END) as emails_sent,
  COUNT(CASE WHEN email_status = 'opened' THEN 1 END) as emails_opened,
  COUNT(CASE WHEN email_status IN ('replied', 'converted') THEN 1 END) as emails_replied,
  COUNT(CASE WHEN converted_to_trial THEN 1 END) as converted_to_trial,
  COUNT(CASE WHEN converted_to_paid THEN 1 END) as converted_to_paid,

  ROUND(100.0 * COUNT(CASE WHEN email_status = 'opened' THEN 1 END) /
    NULLIF(COUNT(CASE WHEN email_sent_at IS NOT NULL THEN 1 END), 0), 2) as open_rate,

  ROUND(100.0 * COUNT(CASE WHEN email_status IN ('replied', 'converted') THEN 1 END) /
    NULLIF(COUNT(CASE WHEN email_sent_at IS NOT NULL THEN 1 END), 0), 2) as reply_rate,

  ROUND(100.0 * COUNT(CASE WHEN converted_to_trial THEN 1 END) /
    NULLIF(COUNT(CASE WHEN email_status IN ('replied', 'converted') THEN 1 END), 0), 2) as trial_conversion_rate,

  COALESCE(SUM(mrr), 0) as mrr_generated
FROM cold_email.new_registrations;

-- ============================================================================
-- VIEW: BY COUNTRY METRICS
-- ============================================================================

CREATE OR REPLACE VIEW cold_email.v_registration_by_country AS
SELECT
  country_code,
  country,
  COUNT(*) as total_registrations,
  COUNT(CASE WHEN email_sent_at IS NOT NULL THEN 1 END) as emails_sent,
  COUNT(CASE WHEN converted_to_trial THEN 1 END) as conversions,
  COALESCE(SUM(mrr), 0) as mrr_generated,
  ROUND(100.0 * COUNT(CASE WHEN email_status = 'opened' THEN 1 END) /
    NULLIF(COUNT(CASE WHEN email_sent_at IS NOT NULL THEN 1 END), 0), 2) as open_rate
FROM cold_email.new_registrations
GROUP BY country_code, country
ORDER BY conversions DESC;

-- ============================================================================
-- VIEW: BY INDUSTRY METRICS
-- ============================================================================

CREATE OR REPLACE VIEW cold_email.v_registration_by_industry AS
SELECT
  industry,
  COUNT(*) as total_registrations,
  COUNT(CASE WHEN email_sent_at IS NOT NULL THEN 1 END) as emails_sent,
  COUNT(CASE WHEN converted_to_trial THEN 1 END) as conversions,
  COALESCE(SUM(mrr), 0) as mrr_generated,
  ROUND(100.0 * COUNT(CASE WHEN email_status IN ('replied', 'converted') THEN 1 END) /
    NULLIF(COUNT(CASE WHEN email_sent_at IS NOT NULL THEN 1 END), 0), 2) as reply_rate
FROM cold_email.new_registrations
GROUP BY industry
ORDER BY conversions DESC;

SELECT 'Migration 8707: New Registration Engine deployed successfully' as status;
