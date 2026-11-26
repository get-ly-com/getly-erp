-- 1760: Industry DNA - Compliance & Audit Trail (Phase 5 Extension)
-- Advanced compliance rules, documentation, audit trails for all 1,350 industries
-- Pharma: FDA/EMA docs, GMP, batch tracking
-- Food: Traceability farm->store, recall automation
-- Electronics: Conflict minerals, RoHS/REACH
-- Fashion: Labor verification, tier tracking
-- Luxury: Authentication, proof-of-provenance

create schema if not exists industry_dna;

-- Compliance rules by industry & country (pre-built for all 1,350 trades)
create table industry_dna.compliance_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  industry_code text not null, -- e.g., 'pharma_manufacturer', 'food_distributor'
  country_code text not null, -- ISO-3166

  -- Rule metadata
  rule_name text not null,
  rule_category text not null, -- 'documentation', 'certification', 'inspection', 'labeling', 'environmental', 'labor'
  rule_description text,

  -- Implementation
  required_documents text[], -- FDA Form 356H, EMA CTD, etc.
  required_certifications text[], -- GMP, GDP, ISO14001, etc.
  inspection_frequency text, -- 'per_shipment', 'quarterly', 'annually'
  inspection_checklist jsonb, -- {items: [checklist items], pass_criteria: {...}}

  -- Pharma-specific
  pharma_gmp_section text, -- Section 211, annex 15, etc.
  pharma_cold_chain_required boolean,
  pharma_batch_tracking_required boolean,
  pharma_serialization_required boolean,

  -- Food-specific
  food_traceability_requirement text, -- 'farm_to_table', 'distribution_only'
  food_recall_capability boolean default true,
  food_temperature_range text, -- '-18 to -20 C', '2 to 8 C'

  -- Electronics-specific
  electronics_conflict_minerals_check boolean,
  electronics_rohs_compliance boolean,
  electronics_reach_compliance boolean,
  electronics_counterfeiting_check boolean,

  -- Fashion-specific
  fashion_labor_audit_required boolean,
  fashion_sa8000_required boolean,
  fashion_fair_trade_required boolean,
  fashion_tier_visibility text, -- 'tier_1_only', 'tier_1_2', 'full_visibility'

  -- Penalty/enforcement
  violation_severity text, -- 'critical', 'major', 'minor'
  enforcement_action text, -- 'halt_shipment', 'warning', 'fine'

  effective_date date not null default current_date,
  expiry_date date,
  is_active boolean default true,

  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
create index on industry_dna.compliance_rules(tenant_id, industry_code, country_code);
create index on industry_dna.compliance_rules(rule_category);

-- Compliance audit trail: every shipment's compliance check
create table industry_dna.compliance_audit_trail (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  shipment_id text not null,
  po_id text not null,

  -- What was checked
  industry_code text not null,
  country_code text not null,
  compliance_rule_id uuid references industry_dna.compliance_rules,

  -- Audit results
  rule_checked_at timestamptz default now(),
  passed boolean,
  findings jsonb, -- {check: 'FDA docs', result: 'missing Form 356H', severity: 'critical'}
  evidence_attachments text[], -- URLs to uploaded documents

  -- Follow-up
  corrective_action_required boolean,
  corrective_action_description text,
  corrective_action_deadline date,
  corrective_action_completed_at timestamptz,

  -- Override (god-mode)
  override_by_user_id uuid references auth.users,
  override_reason text,
  override_at timestamptz,

  created_at timestamptz default now()
);
create index on industry_dna.compliance_audit_trail(tenant_id, shipment_id);
create index on industry_dna.compliance_audit_trail(passed, corrective_action_required);

-- Generate compliance docs: auto-create FDA, EMA, customs forms
create table industry_dna.compliance_document_templates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  industry_code text not null,
  country_code text not null,

  -- Document metadata
  document_type text not null, -- 'FDA_356H', 'EMA_CTD', 'CUSTOMS_CI', 'ROHS_CERT'
  document_name text,
  form_number text,
  form_version text,

  -- Template
  template_body jsonb, -- {sections: [{name, fields: [{field_name, type, required, validation}]}]}
  sample_values jsonb, -- Pre-filled examples

  generation_instructions text,

  created_at timestamptz default now()
);
create index on industry_dna.compliance_document_templates(tenant_id, industry_code, country_code);

grant select on all tables in schema industry_dna to anon, authenticated;
grant select on industry_dna.compliance_rules to anon, authenticated;
