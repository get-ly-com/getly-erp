-- Engagement Module Schema (Chirrup WhatsApp Campaigns)
-- Created 2026-11-14

CREATE SCHEMA IF NOT EXISTS engagement;

-- Campaign records
CREATE TABLE engagement.campaigns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  template_id UUID,
  status TEXT DEFAULT 'draft' CHECK (status IN ('draft', 'scheduled', 'sending', 'sent', 'paused')),
  total_contacts INT DEFAULT 0,
  sent_count INT DEFAULT 0,
  failed_count INT DEFAULT 0,
  cost_estimate NUMERIC(10,2),
  billing_currency TEXT DEFAULT 'USD',
  scheduled_at TIMESTAMP,
  sent_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  created_by UUID REFERENCES auth.users(id)
);

-- Contact list with consent tracking
CREATE TABLE engagement.contacts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  phone TEXT NOT NULL, -- E.164 format
  name TEXT,
  email TEXT,
  consent_status TEXT DEFAULT 'unknown' CHECK (consent_status IN ('unknown', 'opted_in', 'opted_out')),
  consent_source TEXT,
  consent_at TIMESTAMP,
  tags TEXT[] DEFAULT '{}',
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, phone)
);

-- Message templates
CREATE TABLE engagement.templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  body TEXT NOT NULL,
  category TEXT DEFAULT 'marketing' CHECK (category IN ('marketing', 'utility')),
  language TEXT DEFAULT 'en_US',
  meta_template_name TEXT, -- For WhatsApp Manager sync
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Sent messages with delivery tracking
CREATE TABLE engagement.messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id UUID REFERENCES engagement.campaigns(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL REFERENCES engagement.contacts(id) ON DELETE CASCADE,
  template_id UUID REFERENCES engagement.templates(id),
  status TEXT DEFAULT 'queued' CHECK (status IN ('queued', 'sent', 'failed', 'delivered', 'read')),
  whatsapp_message_id TEXT,
  error_reason TEXT,
  sent_at TIMESTAMP,
  delivered_at TIMESTAMP,
  read_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Revenue tracking from orders
CREATE TABLE engagement.orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  external_id TEXT NOT NULL,
  contact_id UUID REFERENCES engagement.contacts(id),
  amount_minor BIGINT NOT NULL, -- Currency's smallest unit
  currency TEXT DEFAULT 'USD',
  campaign_id UUID REFERENCES engagement.campaigns(id),
  attributed_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, external_id)
);

-- API keys for webhook/order API
CREATE TABLE engagement.api_keys (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  key_hash TEXT NOT NULL UNIQUE,
  last_used_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  revoked_at TIMESTAMP
);

-- Webhook events for WhatsApp status updates
CREATE TABLE engagement.webhook_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  event_type TEXT NOT NULL,
  message_id TEXT,
  phone TEXT,
  payload JSONB,
  processed_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now()
);

-- Settings per workspace
CREATE TABLE engagement.workspace_settings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL UNIQUE REFERENCES public.tenants(id) ON DELETE CASCADE,
  whatsapp_provider TEXT DEFAULT 'test' CHECK (whatsapp_provider IN ('test', 'meta')),
  whatsapp_phone_number_id TEXT,
  whatsapp_access_token_enc TEXT,
  whatsapp_app_secret_enc TEXT,
  whatsapp_webhook_verify_token TEXT DEFAULT cuid(),
  marketing_rate_e4 INT,
  utility_rate_e4 INT,
  billing_currency TEXT DEFAULT 'USD',
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Indexes for performance
CREATE INDEX engagement_campaigns_tenant_id ON engagement.campaigns(tenant_id);
CREATE INDEX engagement_campaigns_status ON engagement.campaigns(status);
CREATE INDEX engagement_contacts_tenant_id ON engagement.contacts(tenant_id);
CREATE INDEX engagement_contacts_consent ON engagement.contacts(tenant_id, consent_status);
CREATE INDEX engagement_templates_tenant_id ON engagement.templates(tenant_id);
CREATE INDEX engagement_messages_campaign_id ON engagement.messages(campaign_id);
CREATE INDEX engagement_messages_contact_id ON engagement.messages(contact_id);
CREATE INDEX engagement_messages_status ON engagement.messages(status);
CREATE INDEX engagement_orders_tenant_id ON engagement.orders(tenant_id);
CREATE INDEX engagement_orders_campaign_id ON engagement.orders(campaign_id);
CREATE INDEX engagement_webhook_events_tenant_id ON engagement.webhook_events(tenant_id);

-- Enable RLS
ALTER TABLE engagement.campaigns ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.contacts ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.api_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.webhook_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.workspace_settings ENABLE ROW LEVEL SECURITY;

-- RLS Policies - Campaigns
CREATE POLICY "Users can view campaigns in their workspace"
  ON engagement.campaigns FOR SELECT
  USING (EXISTS (
    SELECT 1 FROM public.tenant_members
    WHERE tenant_id = campaigns.tenant_id AND user_id = auth.uid()
  ));

CREATE POLICY "Users can create campaigns in their workspace"
  ON engagement.campaigns FOR INSERT
  WITH CHECK (EXISTS (
    SELECT 1 FROM public.tenant_members
    WHERE tenant_id = engagement.campaigns.tenant_id AND user_id = auth.uid()
  ));

-- RLS Policies - Contacts
CREATE POLICY "Users can view contacts in their workspace"
  ON engagement.contacts FOR SELECT
  USING (EXISTS (
    SELECT 1 FROM public.tenant_members
    WHERE tenant_id = contacts.tenant_id AND user_id = auth.uid()
  ));

CREATE POLICY "Users can manage contacts in their workspace"
  ON engagement.contacts FOR INSERT
  WITH CHECK (EXISTS (
    SELECT 1 FROM public.tenant_members
    WHERE tenant_id = engagement.contacts.tenant_id AND user_id = auth.uid()
  ));

-- RLS Policies - Templates
CREATE POLICY "Users can view templates in their workspace"
  ON engagement.templates FOR SELECT
  USING (EXISTS (
    SELECT 1 FROM public.tenant_members
    WHERE tenant_id = templates.tenant_id AND user_id = auth.uid()
  ));

-- RLS Policies - Messages
CREATE POLICY "Users can view messages in their workspace"
  ON engagement.messages FOR SELECT
  USING (EXISTS (
    SELECT 1 FROM public.tenant_members tm
    JOIN engagement.campaigns c ON c.id = messages.campaign_id
    WHERE c.tenant_id = tm.tenant_id AND tm.user_id = auth.uid()
  ));

-- RLS Policies - Orders
CREATE POLICY "Users can view orders in their workspace"
  ON engagement.orders FOR SELECT
  USING (EXISTS (
    SELECT 1 FROM public.tenant_members
    WHERE tenant_id = orders.tenant_id AND user_id = auth.uid()
  ));

-- RLS Policies - Settings
CREATE POLICY "Workspace members can view workspace settings"
  ON engagement.workspace_settings FOR SELECT
  USING (EXISTS (
    SELECT 1 FROM public.tenant_members
    WHERE tenant_id = workspace_settings.tenant_id AND user_id = auth.uid()
  ));
