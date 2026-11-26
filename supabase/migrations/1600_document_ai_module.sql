-- 1600: Unified Document AI module (god-mode)
-- Multi-industry document processing, classification, extraction, and validation
-- Supports invoices, contracts, POs, forms, and any document type via templates

-- Create schema
create schema if not exists documents;

-- Document upload tracking
create table if not exists documents.uploads (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  uploaded_by uuid not null references auth.users(id),
  file_name text not null,
  file_size_kb integer,
  file_hash text unique, -- to prevent duplicates
  storage_path text, -- path to file in Supabase Storage
  mime_type text,
  document_type text, -- 'invoice', 'contract', 'po', 'receipt', 'form', 'unknown'
  source_channel text check (source_channel in ('email', 'upload', 'scanner', 'api')),
  status text default 'processing' check (status in ('processing', 'classified', 'extracted', 'validated', 'routed', 'failed')),
  error_message text,
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique(tenant_id, file_hash)
);
alter table documents.uploads enable row level security;
create index idx_uploads_tenant on documents.uploads(tenant_id);
create index idx_uploads_status on documents.uploads(status);
create index idx_uploads_created_at on documents.uploads(created_at);
create index idx_uploads_document_type on documents.uploads(document_type);

-- Document extraction models (templates per document type and industry)
create table if not exists documents.extraction_models (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  created_by uuid not null references auth.users(id),
  name text not null, -- e.g., "Invoice Extraction Model", "Contract Key Terms"
  document_type text not null check (document_type in ('invoice', 'contract', 'po', 'receipt', 'form')),
  industry_id uuid references industries(id), -- null = all industries
  extraction_fields jsonb not null, -- array of {field_name, field_type, required, validation_rules}
  confidence_threshold numeric default 0.85, -- min confidence to auto-approve
  training_samples integer default 0, -- number of samples used to train model
  accuracy_rate numeric, -- last measured accuracy (0-1)
  is_active boolean default true,
  status text default 'draft' check (status in ('draft', 'training', 'active', 'deprecated')),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table documents.extraction_models enable row level security;
create index idx_extraction_models_tenant on documents.extraction_models(tenant_id);
create index idx_extraction_models_document_type on documents.extraction_models(document_type);
create index idx_extraction_models_industry_id on documents.extraction_models(industry_id);

-- Raw extractions (before human validation)
create table if not exists documents.extractions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  upload_id uuid not null references documents.uploads(id) on delete cascade,
  model_id uuid not null references documents.extraction_models(id),
  raw_data jsonb not null, -- {field_name: value, ...}
  confidence_score numeric default 0.5, -- 0-1, model's confidence
  field_scores jsonb default '{}', -- {field_name: confidence_score}
  processing_method text check (processing_method in ('ocr', 'ml', 'hybrid', 'manual')),
  processing_time_ms integer, -- time taken to extract
  status text default 'pending' check (status in ('pending', 'validated', 'approved', 'rejected', 'exceptions')),
  created_at timestamptz default now(),
  unique(upload_id, model_id)
);
alter table documents.extractions enable row level security;
create index idx_extractions_tenant on documents.extractions(tenant_id);
create index idx_extractions_upload_id on documents.extractions(upload_id);
create index idx_extractions_status on documents.extractions(status);

-- Human-in-the-loop validation queue
create table if not exists documents.extraction_validations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  extraction_id uuid not null references documents.extractions(id) on delete cascade,
  assigned_to uuid references auth.users(id),
  confidence_threshold_breach boolean default false, -- true if model_confidence < threshold
  validation_data jsonb default '{}', -- corrected/approved fields
  validator_notes text,
  validation_status text default 'pending' check (validation_status in ('pending', 'approved', 'corrections_made', 'rejected')),
  validated_by uuid references auth.users(id),
  validated_at timestamptz,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table documents.extraction_validations enable row level security;
create index idx_extraction_validations_tenant on documents.extraction_validations(tenant_id);
create index idx_extraction_validations_assigned_to on documents.extraction_validations(assigned_to);
create index idx_extraction_validations_status on documents.extraction_validations(validation_status);

-- Routing rules (where to send extracted data)
create table if not exists documents.routing_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  created_by uuid not null references auth.users(id),
  name text not null,
  document_type text not null check (document_type in ('invoice', 'contract', 'po', 'receipt', 'form')),
  industry_id uuid references industries(id), -- null = all industries
  conditions jsonb default '{}', -- filter logic: {field: value, ...}
  target_module text not null check (target_module in ('finance', 'procurement', 'hr', 'legal', 'custom')),
  target_action text not null, -- e.g., 'create_ap_bill', 'create_po', 'create_employee'
  route_data_mapping jsonb not null, -- {target_field: source_field}
  is_active boolean default true,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table documents.routing_rules enable row level security;
create index idx_routing_rules_tenant on documents.routing_rules(tenant_id);
create index idx_routing_rules_document_type on documents.routing_rules(document_type);
create index idx_routing_rules_target_module on documents.routing_rules(target_module);

-- Routing audit log (where data was sent and status)
create table if not exists documents.routing_log (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  extraction_id uuid not null references documents.extractions(id) on delete cascade,
  rule_id uuid references documents.routing_rules(id),
  target_module text not null,
  target_action text not null,
  target_record_id text, -- e.g., bill_id if routed to finance
  routed_data jsonb not null,
  routing_status text default 'pending' check (routing_status in ('pending', 'success', 'failed', 'manual_review')),
  error_message text,
  routed_at timestamptz default now(),
  created_at timestamptz default now()
);
alter table documents.routing_log enable row level security;
create index idx_routing_log_tenant on documents.routing_log(tenant_id);
create index idx_routing_log_extraction_id on documents.routing_log(extraction_id);
create index idx_routing_log_target_module on documents.routing_log(target_module);
create index idx_routing_log_routing_status on documents.routing_log(routing_status);

-- Document processing queue (for orchestration)
create table if not exists documents.processing_queue (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  upload_id uuid not null references documents.uploads(id) on delete cascade,
  processing_stage text not null check (processing_stage in ('ocr', 'classification', 'extraction', 'validation', 'routing', 'complete')),
  status text default 'pending' check (status in ('pending', 'in_progress', 'completed', 'failed', 'retry')),
  retry_count integer default 0,
  max_retries integer default 3,
  error_message text,
  processing_metadata jsonb default '{}',
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique(upload_id, processing_stage)
);
alter table documents.processing_queue enable row level security;
create index idx_processing_queue_tenant on documents.processing_queue(tenant_id);
create index idx_processing_queue_status on documents.processing_queue(status);
create index idx_processing_queue_upload_id on documents.processing_queue(upload_id);

-- Quality metrics and analytics
create table if not exists documents.extraction_metrics (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  model_id uuid references documents.extraction_models(id),
  metric_date date not null,
  total_documents_processed integer default 0,
  successful_extractions integer default 0,
  avg_confidence_score numeric,
  manual_corrections integer default 0, -- count of fields user had to correct
  straight_through_rate numeric, -- % that passed without manual correction
  avg_processing_time_ms integer,
  error_count integer default 0,
  created_at timestamptz default now(),
  unique(tenant_id, model_id, metric_date)
);
alter table documents.extraction_metrics enable row level security;
create index idx_extraction_metrics_tenant on documents.extraction_metrics(tenant_id);
create index idx_extraction_metrics_model_id on documents.extraction_metrics(model_id);
create index idx_extraction_metrics_metric_date on documents.extraction_metrics(metric_date);

-- RLS Policies
create policy "tenant_access_uploads" on documents.uploads
  for all using (tenant_id = auth.jwt() ->> 'tenant_id'::text);

create policy "tenant_access_models" on documents.extraction_models
  for all using (tenant_id = auth.jwt() ->> 'tenant_id'::text);

create policy "tenant_access_extractions" on documents.extractions
  for all using (tenant_id = auth.jwt() ->> 'tenant_id'::text);

create policy "tenant_access_validations" on documents.extraction_validations
  for all using (tenant_id = auth.jwt() ->> 'tenant_id'::text);

create policy "tenant_access_routing_rules" on documents.routing_rules
  for all using (tenant_id = auth.jwt() ->> 'tenant_id'::text);

create policy "tenant_access_routing_log" on documents.routing_log
  for all using (tenant_id = auth.jwt() ->> 'tenant_id'::text);

create policy "tenant_access_processing_queue" on documents.processing_queue
  for all using (tenant_id = auth.jwt() ->> 'tenant_id'::text);

create policy "tenant_access_metrics" on documents.extraction_metrics
  for all using (tenant_id = auth.jwt() ->> 'tenant_id'::text);
