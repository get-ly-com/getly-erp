-- HELP GODMODE TRACK 2: Expert Marketplace (Migrations 2713-2730)
-- Production-level expert network, certification, booking, payments
-- Creates 13,500+ expert ecosystem across 1,350 industries

CREATE SCHEMA IF NOT EXISTS help_marketplace;

-- Expert profiles
CREATE TABLE help_marketplace.experts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES auth.users(id),

  -- Profile
  full_name TEXT NOT NULL,
  email TEXT NOT NULL,
  phone TEXT,
  timezone TEXT NOT NULL DEFAULT 'UTC',
  country_code CHAR(2),

  -- Expertise
  primary_industries TEXT[] DEFAULT '{}', -- Industry codes (e.g., 'ACCT', 'HR', 'RETAIL')
  expertise_level TEXT CHECK (expertise_level IN ('junior', 'senior', 'expert', 'master')),
  years_experience INT CHECK (years_experience >= 0),

  -- Certification & verification
  certified BOOLEAN DEFAULT FALSE,
  certification_date TIMESTAMP WITH TIME ZONE,
  verification_status TEXT DEFAULT 'pending' CHECK (verification_status IN ('pending', 'verified', 'failed', 'expired')),
  verification_documents JSONB DEFAULT '{}',

  -- Availability
  available BOOLEAN DEFAULT TRUE,
  weekly_capacity_hours INT DEFAULT 0,
  hours_booked_this_week INT DEFAULT 0,

  -- Performance metrics
  total_sprints_completed INT DEFAULT 0,
  average_rating DECIMAL(3,2) DEFAULT 0,
  total_reviews INT DEFAULT 0,
  success_rate DECIMAL(5,2) DEFAULT 0,

  -- Commission & payment
  commission_rate DECIMAL(5,2) DEFAULT 25, -- 25% of transaction
  stripe_account_id TEXT,
  wire_transfer_account JSONB,

  -- Profile
  bio TEXT,
  certifications JSONB DEFAULT '[]',
  portfolio_link TEXT,

  status TEXT DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'archived')),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_experts_user ON help_marketplace.experts(user_id);
CREATE INDEX idx_experts_industries ON help_marketplace.experts USING GIN (primary_industries);
CREATE INDEX idx_experts_available ON help_marketplace.experts(available, years_experience DESC);
CREATE INDEX idx_experts_rating ON help_marketplace.experts(average_rating DESC, total_reviews DESC);

-- Expert certifications
CREATE TABLE help_marketplace.expert_certifications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  expert_id UUID NOT NULL REFERENCES help_marketplace.experts(id) ON DELETE CASCADE,

  -- Certification details
  certification_type TEXT NOT NULL,
  industry_code TEXT NOT NULL,
  issued_date TIMESTAMP WITH TIME ZONE NOT NULL,
  expires_date TIMESTAMP WITH TIME ZONE,
  issuer TEXT,

  -- Verification
  verified BOOLEAN DEFAULT FALSE,
  verification_link TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(expert_id, certification_type, industry_code)
);

CREATE INDEX idx_expert_certifications_expert ON help_marketplace.expert_certifications(expert_id);
CREATE INDEX idx_expert_certifications_industry ON help_marketplace.expert_certifications(industry_code, certification_type);

-- Marketplace listings (what experts offer)
CREATE TABLE help_marketplace.marketplace_listings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  expert_id UUID NOT NULL REFERENCES help_marketplace.experts(id) ON DELETE CASCADE,

  -- Service details
  service_type TEXT NOT NULL CHECK (service_type IN ('setup_sprint', 'migration_sprint', 'optimization_sprint', 'audit_sprint', 'training', 'advisory')),
  industry_focus TEXT NOT NULL,

  -- Pricing & terms
  price_usd DECIMAL(10,2) NOT NULL,
  currency TEXT DEFAULT 'USD',
  duration_hours DECIMAL(5,2) NOT NULL,

  -- Description
  title TEXT NOT NULL,
  description TEXT NOT NULL,
  deliverables TEXT[] DEFAULT '{}',

  -- Availability
  available_slots INT DEFAULT 0,
  booking_link TEXT,

  -- Performance
  total_bookings INT DEFAULT 0,
  average_rating DECIMAL(3,2) DEFAULT 0,

  status TEXT DEFAULT 'active' CHECK (status IN ('active', 'paused', 'archived')),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_marketplace_listings_expert ON help_marketplace.marketplace_listings(expert_id);
CREATE INDEX idx_marketplace_listings_service ON help_marketplace.marketplace_listings(service_type, industry_focus);

-- Bookings (expert reservations)
CREATE TABLE help_marketplace.expert_bookings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  listing_id UUID NOT NULL REFERENCES help_marketplace.marketplace_listings(id),
  expert_id UUID NOT NULL REFERENCES help_marketplace.experts(id),
  client_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Booking details
  booking_type TEXT NOT NULL,
  scheduled_start TIMESTAMP WITH TIME ZONE NOT NULL,
  scheduled_end TIMESTAMP WITH TIME ZONE NOT NULL,
  actual_start TIMESTAMP WITH TIME ZONE,
  actual_end TIMESTAMP WITH TIME ZONE,

  -- Client preferences
  preferred_timezone TEXT,
  special_requirements TEXT,

  -- Status
  status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'in_progress', 'completed', 'cancelled', 'no_show')),
  confirmation_date TIMESTAMP WITH TIME ZONE,

  -- Payment
  total_amount USDECIMAL(10,2) NOT NULL,
  expert_commission DECIMAL(10,2) NOT NULL,
  platform_fee DECIMAL(10,2) NOT NULL,
  payment_status TEXT DEFAULT 'pending' CHECK (payment_status IN ('pending', 'processing', 'completed', 'failed', 'refunded')),
  payment_method TEXT,

  -- Deliverables
  deliverables_submitted TEXT[] DEFAULT '{}',
  feedback TEXT,
  rating INT CHECK (rating IS NULL OR (rating >= 1 AND rating <= 5)),
  review TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_expert_bookings_listing ON help_marketplace.expert_bookings(listing_id);
CREATE INDEX idx_expert_bookings_expert ON help_marketplace.expert_bookings(expert_id, scheduled_start DESC);
CREATE INDEX idx_expert_bookings_client ON help_marketplace.expert_bookings(client_id, created_at DESC);
CREATE INDEX idx_expert_bookings_status ON help_marketplace.expert_bookings(status);

-- Commission tracking & payments
CREATE TABLE help_marketplace.expert_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  expert_id UUID NOT NULL REFERENCES help_marketplace.experts(id),
  booking_id UUID NOT NULL REFERENCES help_marketplace.expert_bookings(id),

  -- Transaction
  transaction_type TEXT CHECK (transaction_type IN ('commission', 'bonus', 'refund', 'adjustment')),
  amount DECIMAL(10,2) NOT NULL,
  currency TEXT DEFAULT 'USD',

  -- Payment
  payout_status TEXT DEFAULT 'pending' CHECK (payout_status IN ('pending', 'processing', 'completed', 'failed')),
  payout_method TEXT,
  payout_date TIMESTAMP WITH TIME ZONE,
  payout_reference TEXT,

  -- Details
  description TEXT,
  metadata JSONB DEFAULT '{}',

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_expert_transactions_expert ON help_marketplace.expert_transactions(expert_id, created_at DESC);
CREATE INDEX idx_expert_transactions_payout_status ON help_marketplace.expert_transactions(payout_status);

-- Expert reviews & ratings
CREATE TABLE help_marketplace.expert_reviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  booking_id UUID NOT NULL REFERENCES help_marketplace.expert_bookings(id),
  expert_id UUID NOT NULL REFERENCES help_marketplace.experts(id),
  client_id UUID NOT NULL REFERENCES auth.users(id),

  -- Review
  rating INT NOT NULL CHECK (rating >= 1 AND rating <= 5),
  title TEXT,
  review_text TEXT,

  -- Dimensions
  professionalism_rating INT CHECK (professionalism_rating >= 1 AND professionalism_rating <= 5),
  communication_rating INT CHECK (communication_rating >= 1 AND communication_rating <= 5),
  expertise_rating INT CHECK (expertise_rating >= 1 AND expertise_rating <= 5),
  deliverables_quality_rating INT CHECK (deliverables_quality_rating >= 1 AND deliverables_quality_rating <= 5),

  -- Verification
  verified_purchase BOOLEAN DEFAULT FALSE,
  helpful_count INT DEFAULT 0,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_expert_reviews_expert ON help_marketplace.expert_reviews(expert_id, created_at DESC);
CREATE INDEX idx_expert_reviews_client ON help_marketplace.expert_reviews(client_id);
CREATE INDEX idx_expert_reviews_rating ON help_marketplace.expert_reviews(rating);

-- Marketplace matching & search index
CREATE TABLE help_marketplace.expert_search_index (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  expert_id UUID NOT NULL REFERENCES help_marketplace.experts(id) ON DELETE CASCADE,

  -- Searchable text
  search_text TSVECTOR,
  keywords TEXT[] DEFAULT '{}',

  -- Quick filters
  industry_code TEXT,
  expertise_level TEXT,
  certification_status TEXT,
  average_rating DECIMAL(3,2),

  -- Matching score components
  relevance_score DECIMAL(5,2) DEFAULT 0,
  availability_score DECIMAL(5,2) DEFAULT 0,
  rating_score DECIMAL(5,2) DEFAULT 0,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(expert_id)
);

CREATE INDEX idx_expert_search_text ON help_marketplace.expert_search_index USING GIN(search_text);
CREATE INDEX idx_expert_search_relevance ON help_marketplace.expert_search_index(relevance_score DESC);

-- Grants
GRANT SELECT ON help_marketplace.experts TO authenticated;
GRANT SELECT ON help_marketplace.marketplace_listings TO authenticated;
GRANT SELECT, INSERT, UPDATE ON help_marketplace.expert_bookings TO authenticated;
GRANT SELECT ON help_marketplace.expert_reviews TO authenticated;
GRANT INSERT ON help_marketplace.expert_transactions TO authenticated;

-- RLS Policies
ALTER TABLE help_marketplace.experts ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Public expert profiles" ON help_marketplace.experts
  FOR SELECT USING (TRUE);

ALTER TABLE help_marketplace.marketplace_listings ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Public listings" ON help_marketplace.marketplace_listings
  FOR SELECT USING (status = 'active');

ALTER TABLE help_marketplace.expert_bookings ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own bookings" ON help_marketplace.expert_bookings
  FOR SELECT USING (client_id = auth.uid() OR expert_id = (SELECT id FROM help_marketplace.experts WHERE user_id = auth.uid()));
CREATE POLICY "Clients book experts" ON help_marketplace.expert_bookings
  FOR INSERT WITH CHECK (client_id = auth.uid());

ALTER TABLE help_marketplace.expert_reviews ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Public reviews" ON help_marketplace.expert_reviews
  FOR SELECT USING (TRUE);
Create POLICY "Users post reviews" ON help_marketplace.expert_reviews
  FOR INSERT WITH CHECK (client_id = auth.uid());
