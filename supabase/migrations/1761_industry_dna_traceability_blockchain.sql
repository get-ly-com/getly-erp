-- 1761: Industry DNA - Traceability & Blockchain (Phase 5 Extension)
-- Track shipments through supply chain for high-value, regulated industries
-- Pharma: Batch traceability + serialization
-- Luxury: Blockchain provenance
-- Food: Farm-to-table traceability + recall capability
-- Electronics: Serial number tracking + counterfeiting detection

create table industry_dna.traceability_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  shipment_id text not null,
  po_id text not null,

  -- What's being tracked
  industry_code text not null,
  material_code text,
  batch_number text, -- Pharma batches
  serial_number text, -- Electronics serial
  blockchain_id text, -- Luxury blockchain hash

  -- Event: each step in supply chain
  event_type text not null, -- 'manufacture', 'quality_check', 'shipment', 'receipt', 'storage', 'sale'
  event_location text, -- GPS or facility name
  event_timestamp timestamptz default now(),

  -- Who: supplier/warehouse/distributor
  event_by_party_id text not null, -- Supplier, warehouse, or distributor ID
  event_by_party_name text,
  event_by_party_country text,

  -- Data recorded
  quantity numeric(15,3),
  unit_of_measure text,
  condition_observed text, -- temperature, humidity, packaging condition
  quality_check_passed boolean,

  -- Pharma-specific
  pharma_cold_chain_maintained boolean,
  pharma_temperature_logs jsonb, -- [{timestamp, celsius, location}]
  pharma_handling_verification text, -- compliance check

  -- Food-specific
  food_temperature_range text,
  food_freshness_estimate text, -- days remaining
  food_recall_eligible boolean,

  -- Electronics-specific
  electronics_serial_verified boolean,
  electronics_counterfeiting_risk text, -- 'low', 'medium', 'high'

  -- Luxury-specific
  luxury_authentication_check boolean,
  luxury_blockchain_immutable boolean,
  luxury_provenance_chain text,

  -- Blockchain integration (for high-value trades)
  blockchain_recorded boolean default false,
  blockchain_transaction_hash text,
  blockchain_verified_at timestamptz,

  created_at timestamptz default now()
);
create index on industry_dna.traceability_events(tenant_id, shipment_id);
create index on industry_dna.traceability_events(batch_number);
create index on industry_dna.traceability_events(serial_number);
create index on industry_dna.traceability_events(event_type, event_timestamp);

-- Blockchain records: immutable ledger for luxury, pharma, food
create table industry_dna.blockchain_ledger (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,

  -- What's on chain
  industry_code text not null,
  shipment_id text not null,
  batch_number text,

  -- Blockchain details
  blockchain_network text, -- 'ethereum', 'hyperledger', 'polygon'
  blockchain_smart_contract text,
  transaction_hash text unique not null,
  block_number bigint,
  timestamp_on_chain timestamptz,

  -- Data recorded
  provenance_data jsonb, -- Complete chain of custody
  verification_proof jsonb, -- Digital signatures

  -- Immutability
  is_finalized boolean default true,
  verification_status text, -- 'pending', 'verified', 'failed'

  created_at timestamptz default now()
);
create index on industry_dna.blockchain_ledger(tenant_id, shipment_id);
create index on industry_dna.blockchain_ledger(transaction_hash);

-- Traceability queries: find product origin & history
create table industry_dna.traceability_queries (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,

  -- Query metadata
  query_type text not null, -- 'origin', 'history', 'current_location', 'quality_check'
  queried_by_user_id uuid references auth.users,

  -- What's being queried
  search_term text, -- Batch number, serial, shipment ID
  search_category text, -- 'batch', 'serial', 'shipment'

  -- Results
  result_found boolean,
  result_data jsonb,
  result_confidence numeric(3,1), -- 0-100

  created_at timestamptz default now()
);
create index on industry_dna.traceability_queries(tenant_id, search_term);

-- Industry-specific traceability requirements
create table industry_dna.traceability_requirements (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  industry_code text not null,
  country_code text not null,

  -- Requirement definition
  traceability_depth text not null, -- 'tier_1_only', 'tier_1_2', 'full'
  event_recording_requirement text, -- 'per_shipment', 'per_batch', 'per_unit'
  timestamp_precision text, -- 'second', 'hour', 'day'
  location_precision text, -- 'gps', 'facility', 'region'

  -- Blockchain requirement
  blockchain_required boolean default false,
  blockchain_network text,

  -- Pharma-specific
  pharma_batch_serialization_required boolean,
  pharma_temperature_logging_required boolean,
  pharma_temperature_min_celsius numeric(5,2),
  pharma_temperature_max_celsius numeric(5,2),
  pharma_excursion_tolerance_minutes int,

  -- Food-specific
  food_farm_identification_required boolean,
  food_lot_code_required boolean,
  food_shelf_life_tracking boolean,
  food_allergen_tracking boolean,

  -- Electronics-specific
  electronics_serial_requirement text, -- 'required', 'recommended', 'optional'
  electronics_qr_code_required boolean,
  electronics_anti_counterfeiting_tech text, -- 'hologram', 'rfid', 'nfc'

  -- Luxury-specific
  luxury_certificate_of_authenticity boolean,
  luxury_serial_number_required boolean,
  luxury_photography_required boolean,

  created_at timestamptz default now()
);
create index on industry_dna.traceability_requirements(industry_code, country_code);

grant select on all tables in schema industry_dna to anon, authenticated;
