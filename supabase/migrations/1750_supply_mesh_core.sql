-- 1750: Supply Chain OS - Layer 1 Core Tables (Real-Time Supply Mesh)
-- Global supplier directory, live auction infrastructure, bid tracking
-- Supports 1,350 industries, 189 countries, multi-currency

create schema if not exists supply_mesh;

-- Suppliers: Global directory (1-to-many per company, shared across trades)
create table supply_mesh.suppliers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  name text not null,
  code text not null, -- Unique supplier code
  country text not null, -- ISO-3166 country code
  industry_code text, -- e.g., 'electronics', 'pharma', 'textiles'
  contact_email text,
  contact_phone text,

  -- Financial health
  is_active boolean default true,
  credit_rating text, -- 'AAA', 'AA', 'A', 'BBB', etc.
  bankruptcy_risk numeric(3,1) default 0, -- 0-100 score
  dun_number text, -- D&B identifier

  -- Capability
  min_order_value numeric(15,2),
  max_monthly_capacity numeric(15,0), -- units
  lead_time_days int default 14,
  avg_delivery_accuracy numeric(3,1), -- % on-time (0-100)

  -- Certifications & compliance
  iso_certified boolean,
  cert_iso_number text,
  environmental_cert text, -- e.g., 'ISO14001', 'B-Corp'
  labor_cert text, -- e.g., 'FLA', 'SA8000'
  export_license text,

  -- Integration
  api_key text, -- For real-time bidding
  webhook_url text,

  created_at timestamptz default now(),
  updated_at timestamptz default now(),

  unique(tenant_id, code)
);
create index on supply_mesh.suppliers(tenant_id, country);
create index on supply_mesh.suppliers(industry_code);
create index on supply_mesh.suppliers(bankruptcy_risk) where is_active;

-- Auctions: Live bidding for every PO
create table supply_mesh.auctions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  po_id text not null, -- Link to PO
  po_line_id text not null,

  -- What we're buying
  material_code text,
  description text,
  quantity numeric(15,3) not null,
  unit_of_measure text, -- kg, pcs, units, etc.

  -- Where we need it
  origin_country text not null, -- ISO-3166
  destination_country text not null,
  required_date date not null,
  desired_date date, -- Preferred delivery

  -- Auction parameters
  status text default 'open', -- open, closed, awarded, cancelled
  created_by uuid references auth.users,
  started_at timestamptz default now(),
  closed_at timestamptz,
  awarded_at timestamptz,

  -- Requirements
  required_certifications text[], -- ['ISO14001', 'FLA']
  preferred_suppliers uuid[], -- Guide AI

  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
create index on supply_mesh.auctions(tenant_id, status);
create index on supply_mesh.auctions(po_id, po_line_id);
create index on supply_mesh.auctions(required_date);

-- Supplier Bids: Real-time bidding stream
create table supply_mesh.supplier_bids (
  id uuid primary key default gen_random_uuid(),
  auction_id uuid not null references supply_mesh.auctions on delete cascade,
  supplier_id uuid not null references supply_mesh.suppliers,

  -- Pricing (all in USD equivalent + home currency)
  unit_price numeric(15,4) not null,
  total_price numeric(15,2) not null,
  currency text default 'USD',
  exchange_rate numeric(10,6) default 1.0,

  -- Delivery terms
  delivery_date date not null,
  incoterm text, -- 'FOB', 'CIF', 'DDP', etc.
  shipping_cost numeric(15,2),
  insurance_cost numeric(15,2),

  -- Terms
  payment_terms text, -- '30 days', 'COD', 'advance'

  -- Status
  status text default 'submitted', -- submitted, accepted, rejected, withdrawn
  ranked_position int, -- AI ranking (lower = better)

  submitted_at timestamptz default now(),
  accepted_at timestamptz,
  created_at timestamptz default now()
);
create index on supply_mesh.supplier_bids(auction_id);
create index on supply_mesh.supplier_bids(supplier_id);
create index on supply_mesh.supplier_bids(status);

-- Risk Scores: Supplier risk assessment per order
create table supply_mesh.supplier_risk_scores (
  id uuid primary key default gen_random_uuid(),
  auction_id uuid not null references supply_mesh.auctions on delete cascade,
  supplier_id uuid not null references supply_mesh.suppliers,
  bid_id uuid references supply_mesh.supplier_bids on delete set null,

  -- Financial risk (0-100)
  financial_risk numeric(3,1) default 0,
  credit_risk numeric(3,1) default 0,

  -- Geopolitical risk (0-100)
  country_risk numeric(3,1) default 0,
  sanctions_risk numeric(3,1) default 0,

  -- Delivery risk (0-100)
  delivery_reliability numeric(3,1) default 0,
  capacity_risk numeric(3,1) default 0,

  -- Compliance risk (0-100)
  certification_risk numeric(3,1) default 0,
  regulatory_risk numeric(3,1) default 0,

  -- Composite score (0-100, lower is better)
  overall_risk_score numeric(3,1) default 0,

  -- Flags
  red_flags text[], -- ['Sanctions', 'Bankruptcy', 'Missing cert']

  calculated_at timestamptz default now(),
  updated_at timestamptz default now()
);
create index on supply_mesh.supplier_risk_scores(auction_id, overall_risk_score);

-- Supply Mesh Routing: Winner selection & audit trail
create table supply_mesh.routing (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  auction_id uuid not null references supply_mesh.auctions on delete cascade,
  po_id text not null,
  po_line_id text not null,

  -- Winner
  selected_supplier_id uuid not null references supply_mesh.suppliers,
  selected_bid_id uuid not null references supply_mesh.supplier_bids,

  -- Selection method
  selection_method text, -- 'ai_automatic', 'godmode_override', 'manual_human'
  selection_reason text,

  -- God-mode override (if applicable)
  overridden_by uuid references auth.users,
  override_reason text,
  override_note text,

  -- Cost summary
  total_cost numeric(15,2) not null,
  currency text default 'USD',
  estimated_savings numeric(15,2), -- vs. next best bid
  savings_percent numeric(5,2),

  -- Terms
  agreed_delivery_date date not null,
  po_status text default 'confirmed', -- confirmed, shipped, delivered

  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
create index on supply_mesh.routing(tenant_id, po_id);
create index on supply_mesh.routing(selected_supplier_id);
create index on supply_mesh.routing(overridden_by) where overridden_by is not null;

-- Enable RLS
alter table supply_mesh.suppliers enable row level security;
alter table supply_mesh.auctions enable row level security;
alter table supply_mesh.supplier_bids enable row level security;
alter table supply_mesh.supplier_risk_scores enable row level security;
alter table supply_mesh.routing enable row level security;

-- RLS Policies (tenant isolation)
create policy "suppliers: tenant sees own" on supply_mesh.suppliers
  for all using (tenant_id = auth.jwt() ->> 'tenant_id' or auth.jwt() ->> 'role' = 'admin');

create policy "auctions: tenant sees own" on supply_mesh.auctions
  for all using (tenant_id = auth.jwt() ->> 'tenant_id' or auth.jwt() ->> 'role' = 'admin');

create policy "bids: tenant sees own auction" on supply_mesh.supplier_bids
  for all using (
    auction_id in (
      select id from supply_mesh.auctions
      where tenant_id = auth.jwt() ->> 'tenant_id' or auth.jwt() ->> 'role' = 'admin'
    )
  );

create policy "risk_scores: tenant sees own" on supply_mesh.supplier_risk_scores
  for all using (
    auction_id in (
      select id from supply_mesh.auctions
      where tenant_id = auth.jwt() ->> 'tenant_id' or auth.jwt() ->> 'role' = 'admin'
    )
  );

create policy "routing: tenant sees own" on supply_mesh.routing
  for all using (tenant_id = auth.jwt() ->> 'tenant_id' or auth.jwt() ->> 'role' = 'admin');

-- Grants (authenticated users can read/write own tenant data)
grant select, insert, update on supply_mesh.suppliers to authenticated;
grant select, insert, update on supply_mesh.auctions to authenticated;
grant select, insert on supply_mesh.supplier_bids to authenticated;
grant select on supply_mesh.supplier_risk_scores to authenticated;
grant select, insert, update on supply_mesh.routing to authenticated;
