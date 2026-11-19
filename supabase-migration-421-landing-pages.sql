-- Phase 5: Landing Pages & Lead Capture Module
-- Created 2026-11-14

-- Landing pages
CREATE TABLE engagement.landing_pages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  slug TEXT NOT NULL,
  title TEXT,
  description TEXT,
  status TEXT DEFAULT 'draft' CHECK (status IN ('draft', 'published', 'archived')),
  layout_type TEXT DEFAULT 'hero-form' CHECK (layout_type IN ('hero-form', 'testimonials', 'features', 'cta', 'gallery', 'custom')),
  sections JSONB DEFAULT '[]', -- Array of section objects with drag-drop positions
  form_id UUID,
  thank_you_message TEXT DEFAULT 'Thank you for your interest!',
  thank_you_redirect_url TEXT,
  metadata JSONB DEFAULT '{}',
  campaign_id UUID REFERENCES engagement.campaigns(id) ON DELETE SET NULL,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  created_by UUID REFERENCES auth.users(id),
  UNIQUE(tenant_id, slug)
);

-- Forms for lead capture
CREATE TABLE engagement.forms (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT,
  status TEXT DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  layout TEXT DEFAULT 'vertical' CHECK (layout IN ('vertical', 'horizontal', 'two-column')),
  button_label TEXT DEFAULT 'Submit',
  button_color TEXT DEFAULT '#000000',
  email_notification TEXT, -- Email to send submissions to
  webhook_url TEXT, -- POST webhook for submissions
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  created_by UUID REFERENCES auth.users(id)
);

-- Form fields
CREATE TABLE engagement.form_fields (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  form_id UUID NOT NULL REFERENCES engagement.forms(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  label TEXT NOT NULL,
  field_type TEXT NOT NULL CHECK (field_type IN ('text', 'email', 'phone', 'select', 'checkbox', 'radio', 'textarea')),
  placeholder TEXT,
  required BOOLEAN DEFAULT false,
  validation_rules JSONB DEFAULT '{}', -- { regex, minLength, maxLength, etc }
  options JSONB DEFAULT '[]', -- For select/radio/checkbox
  order_index INT DEFAULT 0,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Form submissions (leads)
CREATE TABLE engagement.form_submissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  form_id UUID NOT NULL REFERENCES engagement.forms(id) ON DELETE CASCADE,
  landing_page_id UUID REFERENCES engagement.landing_pages(id) ON DELETE SET NULL,
  data JSONB NOT NULL, -- Form field values
  email TEXT,
  phone TEXT,
  status TEXT DEFAULT 'new' CHECK (status IN ('new', 'contacted', 'converted', 'spam')),
  utm_params JSONB DEFAULT '{}', -- UTM source, medium, campaign, content, term
  device_info JSONB DEFAULT '{}', -- User agent, device type, OS
  ip_address TEXT,
  referrer TEXT,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Tracking pixel events
CREATE TABLE engagement.tracking_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  landing_page_id UUID REFERENCES engagement.landing_pages(id) ON DELETE SET NULL,
  event_type TEXT NOT NULL CHECK (event_type IN ('pageview', 'form_view', 'form_submit', 'cta_click', 'button_click', 'scroll', 'custom')),
  session_id TEXT NOT NULL,
  user_id UUID, -- If identified
  contact_id UUID REFERENCES engagement.contacts(id),
  event_data JSONB DEFAULT '{}',
  utm_params JSONB DEFAULT '{}',
  device_info JSONB DEFAULT '{}',
  ip_address TEXT,
  referrer TEXT,
  created_at TIMESTAMP DEFAULT now()
);

-- AI copywriting variants
CREATE TABLE engagement.copy_variants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  landing_page_id UUID REFERENCES engagement.landing_pages(id) ON DELETE CASCADE,
  section_id TEXT NOT NULL, -- References section in landing_pages.sections
  variant_type TEXT NOT NULL CHECK (variant_type IN ('headline', 'cta', 'body', 'subheading')),
  content TEXT NOT NULL,
  generated_by TEXT DEFAULT 'claude', -- AI model used
  performance_score NUMERIC(3,2), -- A/B test performance
  variant_index INT DEFAULT 0, -- For A/B testing (0=control, 1+=variants)
  is_active BOOLEAN DEFAULT false,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- RLS Policies for landing pages
ALTER TABLE engagement.landing_pages ENABLE ROW LEVEL SECURITY;

CREATE POLICY landing_pages_tenant_isolation ON engagement.landing_pages
  USING (tenant_id = current_setting('app.current_tenant_id')::uuid);

CREATE POLICY landing_pages_insert ON engagement.landing_pages
  WITH CHECK (tenant_id = current_setting('app.current_tenant_id')::uuid);

-- RLS for forms
ALTER TABLE engagement.forms ENABLE ROW LEVEL SECURITY;

CREATE POLICY forms_tenant_isolation ON engagement.forms
  USING (tenant_id = current_setting('app.current_tenant_id')::uuid);

CREATE POLICY forms_insert ON engagement.forms
  WITH CHECK (tenant_id = current_setting('app.current_tenant_id')::uuid);

-- RLS for form_fields
ALTER TABLE engagement.form_fields ENABLE ROW LEVEL SECURITY;

CREATE POLICY form_fields_view ON engagement.form_fields
  USING (form_id IN (SELECT id FROM engagement.forms WHERE tenant_id = current_setting('app.current_tenant_id')::uuid));

CREATE POLICY form_fields_insert ON engagement.form_fields
  WITH CHECK (form_id IN (SELECT id FROM engagement.forms WHERE tenant_id = current_setting('app.current_tenant_id')::uuid));

-- RLS for form_submissions
ALTER TABLE engagement.form_submissions ENABLE ROW LEVEL SECURITY;

CREATE POLICY form_submissions_tenant_isolation ON engagement.form_submissions
  USING (tenant_id = current_setting('app.current_tenant_id')::uuid);

CREATE POLICY form_submissions_insert ON engagement.form_submissions
  WITH CHECK (tenant_id = current_setting('app.current_tenant_id')::uuid);

-- RLS for tracking_events
ALTER TABLE engagement.tracking_events ENABLE ROW LEVEL SECURITY;

CREATE POLICY tracking_events_tenant_isolation ON engagement.tracking_events
  USING (tenant_id = current_setting('app.current_tenant_id')::uuid);

CREATE POLICY tracking_events_insert ON engagement.tracking_events
  WITH CHECK (tenant_id = current_setting('app.current_tenant_id')::uuid);

-- RLS for copy_variants
ALTER TABLE engagement.copy_variants ENABLE ROW LEVEL SECURITY;

CREATE POLICY copy_variants_tenant_isolation ON engagement.copy_variants
  USING (tenant_id = current_setting('app.current_tenant_id')::uuid);

CREATE POLICY copy_variants_insert ON engagement.copy_variants
  WITH CHECK (tenant_id = current_setting('app.current_tenant_id')::uuid);

-- Indexes for performance
CREATE INDEX idx_landing_pages_tenant ON engagement.landing_pages(tenant_id);
CREATE INDEX idx_landing_pages_slug ON engagement.landing_pages(tenant_id, slug);
CREATE INDEX idx_landing_pages_campaign ON engagement.landing_pages(campaign_id);

CREATE INDEX idx_forms_tenant ON engagement.forms(tenant_id);
CREATE INDEX idx_form_fields_form ON engagement.form_fields(form_id);

CREATE INDEX idx_form_submissions_tenant ON engagement.form_submissions(tenant_id);
CREATE INDEX idx_form_submissions_form ON engagement.form_submissions(form_id);
CREATE INDEX idx_form_submissions_landing_page ON engagement.form_submissions(landing_page_id);
CREATE INDEX idx_form_submissions_created ON engagement.form_submissions(created_at DESC);

CREATE INDEX idx_tracking_events_tenant ON engagement.tracking_events(tenant_id);
CREATE INDEX idx_tracking_events_landing_page ON engagement.tracking_events(landing_page_id);
CREATE INDEX idx_tracking_events_session ON engagement.tracking_events(session_id);
CREATE INDEX idx_tracking_events_created ON engagement.tracking_events(created_at DESC);

CREATE INDEX idx_copy_variants_landing_page ON engagement.copy_variants(landing_page_id);
CREATE INDEX idx_copy_variants_variant_type ON engagement.copy_variants(variant_type);
