-- 1764: Industry DNA - Recall Automation (Phase 5 Extension)
-- Auto-broadcast recalls across supply chain within seconds
-- Focus: Food, Pharma, Automotive, Consumer Products

create table industry_dna.product_recall_registry (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,

  -- Recall metadata
  recall_id text unique not null, -- e.g., 'RECALL-2026-11-001'
  recall_date date not null,
  recall_initiated_by_party text, -- Manufacturer, regulator, retailer
  recall_initiated_at timestamptz default now(),

  -- Product details
  industry_code text not null,
  product_name text,
  product_code text,
  batch_number text,
  manufacturing_date_range text, -- 2026-01-01 to 2026-01-31
  serial_numbers_affected text[], -- Optional: specific serials

  -- Reason for recall
  recall_reason text not null, -- 'contamination', 'defect', 'mislabeling', 'safety_hazard'
  recall_description text,
  health_risk_level text, -- 'low', 'medium', 'high', 'critical'
  injury_reports_count int,
  death_reports_count int,

  -- Regulatory involvement
  regulator_agency text, -- FDA, EFSA, CPSC, etc.
  regulatory_recall_number text,

  -- Scope of recall
  recall_scope text not null, -- 'specific_lot', 'all_production_line', 'nationwide', 'global'
  affected_countries text[],
  estimated_units_affected int,

  -- Status
  recall_status text default 'active', -- 'active', 'suspended', 'completed', 'cancelled'
  recall_completion_date date,

  -- Auto-broadcast config
  auto_broadcast_enabled boolean default true,
  broadcast_to_tiers text[], -- ['tier_1', 'tier_2'] for auto-broadcast
  broadcast_method text, -- 'email', 'sms', 'api', 'manual'

  created_at timestamptz default now()
);
create index on industry_dna.product_recall_registry(batch_number);
create index on industry_dna.product_recall_registry(recall_status);

-- Recall affected shipments: linked products in supply chain
create table industry_dna.recall_affected_shipments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  recall_id text not null references industry_dna.product_recall_registry(recall_id),

  -- Shipment details
  shipment_id text not null,
  po_id text,
  batch_number text,
  serial_numbers text[],

  -- Affected location
  location_country text,
  location_facility text,
  location_warehouse text,

  -- Quantity
  estimated_units int,
  confirmed_units int,

  -- Current status
  product_status text, -- 'in_stock', 'in_transit', 'sold', 'unknown'

  -- Recall action status
  action_status text default 'identified', -- 'identified', 'notified', 'retrieved', 'destroyed', 'failed'
  action_initiated_at timestamptz,
  action_completed_at timestamptz,

  -- Follow-up
  confirmation_received boolean,
  confirmation_method text, -- 'email', 'api', 'manual_acknowledgment'
  confirmation_received_at timestamptz,

  created_at timestamptz default now()
);
create index on industry_dna.recall_affected_shipments(recall_id);
create index on industry_dna.recall_affected_shipments(shipment_id);
create index on industry_dna.recall_affected_shipments(action_status);

-- Recall notifications sent to supply chain
create table industry_dna.recall_notifications (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  recall_id text not null references industry_dna.product_recall_registry(recall_id),

  -- Recipient
  recipient_party_id text,
  recipient_party_name text,
  recipient_email text,
  recipient_phone text,
  recipient_tier int, -- 1=direct supplier, 2=their supplier, etc.

  -- Notification
  notification_sent_at timestamptz default now(),
  notification_method text, -- 'email', 'sms', 'api', 'manual_call'
  notification_content jsonb, -- Actual message/data sent

  -- Acknowledgment
  acknowledged boolean default false,
  acknowledged_at timestamptz,

  -- Response
  action_taken text, -- 'retrieved', 'destroyed', 'in_progress', 'not_applicable'
  action_evidence text, -- Photo/certificate URL

  created_at timestamptz default now()
);
create index on industry_dna.recall_notifications(recall_id, recipient_party_id);
create index on industry_dna.recall_notifications(acknowledged);

-- Recall impact assessment & tracking
create table industry_dna.recall_impact_tracker (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  recall_id text not null references industry_dna.product_recall_registry(recall_id),

  -- Impact metrics
  total_shipments_affected int,
  total_units_affected int,
  total_locations_affected int,

  -- Recovery status
  units_retrieved int,
  units_destroyed int,
  units_pending_action int,
  units_lost int, -- Unable to locate

  -- Timeline
  time_to_identify_minutes int,
  time_to_first_notification_minutes int,
  time_to_full_notification_hours numeric(10,2),
  time_to_completion_days int,

  -- Customer impact
  customer_complaints_received int,
  health_incidents_reported int,
  litigation_cases int,

  -- Financial impact
  recall_cost_usd numeric(15,2),
  brand_damage_estimate_usd numeric(15,2),

  -- Lessons learned
  root_cause_identified text,
  preventive_measures_implemented text,

  created_at timestamptz default now()
);

-- Recall templates by industry
create table industry_dna.recall_response_template (
  id uuid primary key default gen_random_uuid(),
  industry_code text not null,

  -- Template metadata
  template_name text,
  template_description text,

  -- Steps in recall process
  recall_steps jsonb, -- [{step, action, timeline, responsibility}]

  -- Notifications templates
  notification_templates jsonb, -- {tier_1: "...", tier_2: "..."}

  -- Escalation rules
  escalation_triggers text[],
  escalation_actions text[],

  created_at timestamptz default now()
);
create index on industry_dna.recall_response_template(industry_code);

-- Supplier recall readiness assessment
create table industry_dna.supplier_recall_readiness (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  supplier_id text not null,

  -- Assessment
  assessment_date date,
  assessed_by_party text,

  -- Recall capability
  batch_tracking_capability boolean,
  serialization_capability boolean,
  rapid_notification_capability boolean, -- Can notify customers within 24h
  destruction_capability boolean,
  record_retention_compliant boolean,

  -- Process readiness
  recall_process_documented boolean,
  recall_team_trained boolean,
  mock_recall_completed boolean,
  mock_recall_completion_date date,

  -- Response time
  estimated_notification_time_hours int,
  estimated_retrieval_time_days int,

  -- Overall readiness
  readiness_level text, -- 'ready', 'preparing', 'at_risk'
  readiness_score numeric(3,1), -- 0-100

  improvement_recommendations text,

  created_at timestamptz default now()
);
create index on industry_dna.supplier_recall_readiness(supplier_id);

grant select on all tables in schema industry_dna to anon, authenticated;
