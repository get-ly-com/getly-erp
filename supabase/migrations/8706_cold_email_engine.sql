-- ============================================================================
-- MIGRATION 8706: COLD EMAIL ENGINE (24/7 AUTONOMOUS)
-- ============================================================================
-- Discovery → Segmentation → Hypothesis → Personalization → Send → Track → Learn
-- ============================================================================

-- ============================================================================
-- TABLE 1: CITY-LEVEL SEGMENTATION
-- ============================================================================

CREATE TABLE IF NOT EXISTS cold_email.cities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  country_code text NOT NULL,
  city_name text NOT NULL,
  region text,
  population integer,
  avg_business_size text, -- micro, small, medium
  primary_industries text[], -- array of industries dominant in city
  language_primary text,
  language_secondary text,
  timezone text,
  business_hours_start integer, -- 7, 8, 9
  business_hours_end integer,
  currency text,
  payment_method_primary text, -- upi, stripe, mobile_money, etc
  tier integer, -- 1=high demand, 2=medium, 3=low, 4=test
  priority_score numeric(5,2),
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  UNIQUE(country_code, city_name)
);

-- Pre-populate top cities
INSERT INTO cold_email.cities (country_code, city_name, region, population, avg_business_size, primary_industries, language_primary, timezone, business_hours_start, business_hours_end, currency, payment_method_primary, tier, priority_score) VALUES
  -- INDIA: Tier 1
  ('IN', 'Mumbai', 'Maharashtra', 20900000, 'small', '{"manufacturing","trading","services"}', 'English', 'Asia/Kolkata', 7, 18, 'INR', 'upi', 1, 95),
  ('IN', 'Delhi', 'Delhi', 16753235, 'small', '{"services","retail","tech"}', 'English', 'Asia/Kolkata', 7, 18, 'INR', 'upi', 1, 94),
  ('IN', 'Bangalore', 'Karnataka', 8449000, 'medium', '{"tech","saas","it"}', 'English', 'Asia/Kolkata', 7, 18, 'INR', 'upi', 1, 92),
  ('IN', 'Pune', 'Maharashtra', 6410000, 'small', '{"manufacturing","tech","services"}', 'English', 'Asia/Kolkata', 7, 18, 'INR', 'upi', 1, 90),
  ('IN', 'Chennai', 'Tamil Nadu', 7088000, 'medium', '{"manufacturing","auto","services"}', 'English', 'Asia/Kolkata', 7, 18, 'INR', 'upi', 1, 88),

  -- NIGERIA: Tier 1
  ('NG', 'Lagos', 'Lagos', 15000000, 'small', '{"retail","services","trading"}', 'English', 'Africa/Lagos', 8, 18, 'NGN', 'mtn_momo', 1, 96),
  ('NG', 'Ibadan', 'Oyo', 3565000, 'micro', '{"trading","retail","agriculture"}', 'English', 'Africa/Lagos', 8, 18, 'NGN', 'mtn_momo', 1, 85),
  ('NG', 'Kano', 'Kano', 3657000, 'micro', '{"trading","manufacturing"}', 'English', 'Africa/Lagos', 8, 18, 'NGN', 'mtn_momo', 1, 84),

  -- PHILIPPINES: Tier 1
  ('PH', 'Manila', 'Metro Manila', 13484000, 'small', '{"bpo","services","retail"}', 'English', 'Asia/Manila', 8, 18, 'PHP', 'gcash', 1, 94),
  ('PH', 'Cebu', 'Cebu', 1534000, 'small', '{"bpo","services","manufacturing"}', 'English', 'Asia/Manila', 8, 18, 'PHP', 'gcash', 1, 88),

  -- VIETNAM: Tier 1
  ('VN', 'Ho Chi Minh', 'Ho Chi Minh', 9000000, 'small', '{"manufacturing","trading","services"}', 'English', 'Asia/Ho_Chi_Minh', 8, 18, 'VND', 'momo', 1, 92),
  ('VN', 'Hanoi', 'Hanoi', 8000000, 'small', '{"manufacturing","tech","services"}', 'English', 'Asia/Ho_Chi_Minh', 8, 18, 'VND', 'momo', 1, 91),

  -- INDONESIA: Tier 1
  ('ID', 'Jakarta', 'Jakarta', 10770000, 'small', '{"services","tech","retail"}', 'English', 'Asia/Jakarta', 8, 18, 'IDR', 'bca_transfer', 1, 93),

  -- USA: Tier 3
  ('US', 'New York', 'NY', 8335000, 'medium', '{"fintech","saas","services"}', 'English', 'America/New_York', 9, 18, 'USD', 'stripe_card', 3, 85),
  ('US', 'San Francisco', 'CA', 884363, 'medium', '{"saas","tech","startup"}', 'English', 'America/Los_Angeles', 9, 18, 'USD', 'stripe_card', 3, 88),
  ('US', 'Austin', 'TX', 1000000, 'small', '{"saas","tech","startup"}', 'English', 'America/Chicago', 9, 18, 'USD', 'stripe_card', 3, 84);

CREATE INDEX cities_country_idx ON cold_email.cities(country_code);
CREATE INDEX cities_tier_idx ON cold_email.cities(tier);

-- ============================================================================
-- TABLE 2: HYPOTHESIS TESTING ENGINE
-- ============================================================================

CREATE TABLE IF NOT EXISTS cold_email.hypotheses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  hypothesis_key text NOT NULL UNIQUE,
  country_code text NOT NULL,
  city_name text,
  age_segment text, -- newborn, growth, established, veteran
  size_segment text, -- micro, small, medium, large
  industry text,

  -- Email personalization hypothesis
  subject_theme text, -- "urgency", "curiosity", "pain", "social_proof", "steve_jobs"
  email_tone text, -- "casual", "professional", "motivational"
  cta_type text, -- "free_trial", "demo", "consultation", "book_call"
  personalization_level text, -- "generic", "basic", "medium", "deep"

  -- The hypothesis statement
  hypothesis_statement text, -- "If we send personalized manufacturing emails to Mumbai micro businesses with 'Steve Jobs' tone, we'll get 25%+ reply rate"

  -- Metrics targets
  target_open_rate numeric(5,2), -- 15%, 20%, etc
  target_click_rate numeric(5,2),
  target_reply_rate numeric(5,2),
  target_conversion_rate numeric(5,2),

  -- Status
  status text DEFAULT 'active', -- active, paused, concluded, lost

  -- Results
  actual_open_rate numeric(5,2),
  actual_click_rate numeric(5,2),
  actual_reply_rate numeric(5,2),
  actual_conversion_rate numeric(5,2),
  emails_sent integer DEFAULT 0,

  -- Verdict
  hypothesis_verified boolean,
  confidence_score numeric(5,2), -- 0-100
  winning boolean DEFAULT false,

  created_at timestamptz DEFAULT now(),
  ended_at timestamptz,
  CONSTRAINT valid_metrics CHECK (target_open_rate > 0 AND target_reply_rate > 0)
);

CREATE INDEX hypotheses_status_idx ON cold_email.hypotheses(status);
CREATE INDEX hypotheses_winning_idx ON cold_email.hypotheses(winning);
CREATE INDEX hypotheses_country_city_idx ON cold_email.hypotheses(country_code, city_name);

-- ============================================================================
-- TABLE 3: PERSONALIZATION TEMPLATES (STEVE JOBS STYLE)
-- ============================================================================

CREATE TABLE IF NOT EXISTS cold_email.personalization_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  template_key text NOT NULL UNIQUE,

  -- Who it targets
  country_code text,
  city_name text,
  age_segment text,
  size_segment text,
  industry text,

  -- The story
  subject_line text,
  opening text, -- Hook (Steve Jobs: "What if you didn't have to use 7 tools?")
  pain_statement text, -- Their real problem
  solution_statement text, -- How we solve it
  social_proof text, -- What others did
  cta_line text, -- Call to action
  closing text, -- Signature

  -- Personalization tokens
  personalization_tokens text[], -- {{founder_name}}, {{city}}, {{industry}}, {{competitor}}

  -- Language
  language text,

  -- AI-generated variants (we generate 5 variations per template)
  variant_1 text,
  variant_2 text,
  variant_3 text,

  -- Performance
  total_sent integer DEFAULT 0,
  total_opened integer DEFAULT 0,
  total_clicked integer DEFAULT 0,
  total_replied integer DEFAULT 0,
  total_converted integer DEFAULT 0,

  open_rate numeric(5,2),
  click_rate numeric(5,2),
  reply_rate numeric(5,2),
  conversion_rate numeric(5,2),

  created_at timestamptz DEFAULT now(),
  CONSTRAINT has_content CHECK (length(subject_line) > 10)
);

CREATE INDEX templates_industry_idx ON cold_email.personalization_templates(industry);
CREATE INDEX templates_city_idx ON cold_email.personalization_templates(city_name);

-- ============================================================================
-- TABLE 4: REAL-TIME EMAIL TRACKING
-- ============================================================================

CREATE TABLE IF NOT EXISTS cold_email.email_tracking (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  prospect_id uuid,
  hypothesis_id uuid REFERENCES cold_email.hypotheses(id),
  template_id uuid REFERENCES cold_email.personalization_templates(id),

  country_code text NOT NULL,
  city_name text,
  prospect_email text,
  prospect_name text,
  company_name text,

  -- Email details
  email_number integer, -- 1st, 2nd, 3rd email in sequence
  sent_at timestamptz,
  sent_hour integer,

  -- Tracking
  opened_at timestamptz,
  open_count integer DEFAULT 0,
  clicked_at timestamptz,
  click_count integer DEFAULT 0,
  replied_at timestamptz,
  bounced boolean DEFAULT false,
  marked_spam boolean DEFAULT false,

  -- Reply analysis
  reply_text text,
  ai_sentiment text, -- positive, neutral, negative, objection, ooo
  ai_intent text, -- interested, needs_demo, price_question, objection, spam
  reply_quality_score numeric(5,2), -- 0-100

  -- Conversion
  converted_to_customer boolean DEFAULT false,
  converted_to_lead boolean DEFAULT false,
  converted_at timestamptz,

  -- Status
  status text, -- sent, opened, clicked, replied, converted, bounced, spam

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX email_tracking_hypothesis_idx ON cold_email.email_tracking(hypothesis_id);
CREATE INDEX email_tracking_city_idx ON cold_email.email_tracking(city_name);
CREATE INDEX email_tracking_status_idx ON cold_email.email_tracking(status);
CREATE INDEX email_tracking_created_idx ON cold_email.email_tracking(created_at);

-- ============================================================================
-- TABLE 5: BUDGET ALLOCATION (REAL-TIME)
-- ============================================================================

CREATE TABLE IF NOT EXISTS cold_email.budget_allocation (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  country_code text NOT NULL,
  city_name text,
  age_segment text,
  size_segment text,

  daily_budget numeric(10,2),
  total_budget_spent numeric(10,2) DEFAULT 0,

  -- Auto-allocation based on ROI
  roi_score numeric(5,2), -- 0-1000
  demand_signal text, -- hot, warm, cold, frozen

  -- Auto-actions
  status text DEFAULT 'active', -- active, paused, escalated, terminated
  escalation_reason text, -- "high_roi", "low_reply_rate", "bounce_spike"

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX budget_country_city_idx ON cold_email.budget_allocation(country_code, city_name);
CREATE INDEX budget_status_idx ON cold_email.budget_allocation(status);

-- ============================================================================
-- TABLE 6: AI LEARNING LOG (What worked, what didn't)
-- ============================================================================

CREATE TABLE IF NOT EXISTS cold_email.learning_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  learned_at timestamptz DEFAULT now(),

  insight_type text, -- "pattern_found", "hypothesis_confirmed", "failure_analyzed"
  insight_text text, -- "Manufacturing SMBs in Mumbai respond 3x better to 'pain' subject lines than 'urgency' lines"

  evidence_count integer, -- How many emails support this insight
  confidence_percent numeric(5,2), -- 0-100

  recommendation text, -- "Scale 'pain-themed' emails to other manufacturing cities"

  applied boolean DEFAULT false,
  applied_at timestamptz
);

-- ============================================================================
-- RPC FUNCTION 1: ANALYZE EMAIL REPLY WITH AI
-- ============================================================================

CREATE OR REPLACE FUNCTION cold_email.analyze_reply(
  p_reply_text text,
  p_prospect_name text,
  p_company_name text
)
RETURNS JSONB
LANGUAGE plpgsql
AS $$
DECLARE
  v_sentiment text;
  v_intent text;
  v_quality numeric(5,2);
BEGIN
  -- Simple rule-based analysis (can be replaced with Claude API call)

  -- Sentiment analysis
  IF p_reply_text ILIKE '%yes%' OR p_reply_text ILIKE '%interested%' OR p_reply_text ILIKE '%let%s%talk%' THEN
    v_sentiment := 'positive';
  ELSIF p_reply_text ILIKE '%too expensive%' OR p_reply_text ILIKE '%already use%' THEN
    v_sentiment := 'negative';
  ELSIF p_reply_text ILIKE '%not interested%' OR p_reply_text ILIKE '%stop%' THEN
    v_sentiment := 'negative';
  ELSE
    v_sentiment := 'neutral';
  END IF;

  -- Intent analysis
  IF p_reply_text ILIKE '%demo%' OR p_reply_text ILIKE '%call%' OR p_reply_text ILIKE '%schedule%' THEN
    v_intent := 'interested';
  ELSIF p_reply_text ILIKE '%cost%' OR p_reply_text ILIKE '%price%' OR p_reply_text ILIKE '%how much%' THEN
    v_intent := 'price_question';
  ELSIF p_reply_text ILIKE '%already%' OR p_reply_text ILIKE '%using%' THEN
    v_intent := 'objection';
  ELSIF p_reply_text ILIKE '%out of office%' OR p_reply_text ILIKE '%vacation%' THEN
    v_intent := 'ooo';
  ELSE
    v_intent := 'neutral';
  END IF;

  -- Quality score (0-100)
  v_quality := LEAST(100, LENGTH(p_reply_text) / 10 + 10);

  RETURN jsonb_build_object(
    'sentiment', v_sentiment,
    'intent', v_intent,
    'quality_score', v_quality
  );
END;
$$;

-- ============================================================================
-- RPC FUNCTION 2: GET WINNING HYPOTHESES (For auto-scaling)
-- ============================================================================

CREATE OR REPLACE FUNCTION cold_email.get_winning_hypotheses()
RETURNS TABLE(
  hypothesis_id uuid,
  hypothesis_key text,
  country_code text,
  city_name text,
  reply_rate numeric,
  conversion_rate numeric,
  confidence numeric,
  recommendation text
)
LANGUAGE plpgsql
AS $$
BEGIN
  RETURN QUERY
  SELECT
    h.id,
    h.hypothesis_key,
    h.country_code,
    h.city_name,
    h.actual_reply_rate,
    h.actual_conversion_rate,
    h.confidence_score,
    CASE
      WHEN h.actual_reply_rate > h.target_reply_rate * 1.2 THEN 'SCALE 10x - exceeding targets'
      WHEN h.actual_reply_rate > h.target_reply_rate THEN 'SCALE 3x - meeting targets'
      WHEN h.actual_reply_rate < h.target_reply_rate * 0.5 THEN 'PAUSE - underperforming'
      ELSE 'MONITOR - close to target'
    END as recommendation
  FROM cold_email.hypotheses h
  WHERE h.status = 'active'
  AND h.actual_reply_rate IS NOT NULL
  ORDER BY h.actual_reply_rate DESC;
END;
$$;

-- ============================================================================
-- RPC FUNCTION 3: AUTO-UPDATE BUDGET (Called every 6 hours)
-- ============================================================================

CREATE OR REPLACE FUNCTION cold_email.auto_update_budget()
RETURNS TABLE(action text, city_name text, change_percent numeric)
LANGUAGE plpgsql
AS $$
DECLARE
  v_city record;
  v_reply_rate numeric;
  v_new_budget numeric;
  v_change_percent numeric;
BEGIN
  FOR v_city IN
    SELECT DISTINCT city_name, country_code, daily_budget
    FROM cold_email.budget_allocation
    WHERE status = 'active'
  LOOP
    -- Calculate reply rate for this city (last 7 days)
    SELECT
      COUNT(CASE WHEN status IN ('replied', 'converted') THEN 1 END)::numeric /
      NULLIF(COUNT(*), 0) * 100 INTO v_reply_rate
    FROM cold_email.email_tracking
    WHERE city_name = v_city.city_name
    AND created_at > NOW() - INTERVAL '7 days';

    v_reply_rate := COALESCE(v_reply_rate, 0);

    -- Auto-scale logic
    IF v_reply_rate > 20 THEN
      -- Hot: scale 10x
      v_new_budget := v_city.daily_budget * 10;
      v_change_percent := 900;
      RETURN QUERY SELECT 'ESCALATE'::text, v_city.city_name, v_change_percent;
    ELSIF v_reply_rate > 10 THEN
      -- Warm: scale 3x
      v_new_budget := v_city.daily_budget * 3;
      v_change_percent := 200;
      RETURN QUERY SELECT 'SCALE'::text, v_city.city_name, v_change_percent;
    ELSIF v_reply_rate < 2 THEN
      -- Frozen: pause
      v_new_budget := 0;
      v_change_percent := -100;
      RETURN QUERY SELECT 'PAUSE'::text, v_city.city_name, v_change_percent;
    ELSE
      -- Neutral: keep same
      v_new_budget := v_city.daily_budget;
      v_change_percent := 0;
      RETURN QUERY SELECT 'MAINTAIN'::text, v_city.city_name, v_change_percent;
    END IF;

    -- Update budget
    UPDATE cold_email.budget_allocation
    SET daily_budget = v_new_budget,
        updated_at = NOW(),
        demand_signal = CASE
          WHEN v_reply_rate > 20 THEN 'hot'
          WHEN v_reply_rate > 10 THEN 'warm'
          WHEN v_reply_rate < 2 THEN 'frozen'
          ELSE 'cold'
        END
    WHERE city_name = v_city.city_name;
  END LOOP;
END;
$$;

-- ============================================================================
-- TRIGGERS: Auto-update email status
-- ============================================================================

CREATE OR REPLACE FUNCTION cold_email.update_email_status()
RETURNS TRIGGER AS $$
BEGIN
  IF NEW.opened_at IS NOT NULL AND NEW.replied_at IS NOT NULL THEN
    NEW.status := 'replied';
  ELSIF NEW.converted_to_customer THEN
    NEW.status := 'converted';
  ELSIF NEW.opened_at IS NOT NULL THEN
    NEW.status := 'opened';
  ELSIF NEW.clicked_at IS NOT NULL THEN
    NEW.status := 'clicked';
  ELSIF NEW.bounced THEN
    NEW.status := 'bounced';
  ELSIF NEW.marked_spam THEN
    NEW.status := 'spam';
  END IF;
  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER email_tracking_status_trigger
BEFORE UPDATE ON cold_email.email_tracking
FOR EACH ROW
EXECUTE FUNCTION cold_email.update_email_status();

SELECT 'Migration 8706: Cold Email Engine deployed successfully' as status;
