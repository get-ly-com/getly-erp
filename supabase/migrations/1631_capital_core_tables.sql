-- 1631: Supply Chain Capital Layer - Core Tables
-- Working capital financing, payment terms, risk modeling for supply chain operations

create schema if not exists capital;

-- Supply chain loans: working capital financing for companies
create table capital.supply_chain_loans (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null, -- the company borrowing
  loan_type text not null check (loan_type in ('po_financing', 'inventory', 'working_capital', 'emergency')),
  amount_currency text not null default 'USD',
  amount_value numeric(18,2) not null check (amount_value > 0),
  interest_rate_bps int not null check (interest_rate_bps between 150 and 500), -- 1.5% - 5%
  tenor_days int not null check (tenor_days between 7 and 180),
  status text not null default 'pending' check (status in ('pending', 'approved', 'active', 'paid', 'defaulted', 'cancelled')),
  approval_basis text, -- 'auto', 'manual', 'override'
  risk_score int check (risk_score between 1 and 100),
  created_at timestamptz not null default now(),
  approved_at timestamptz,
  disbursed_at timestamptz,
  maturity_date date,
  collateral_value numeric(18,2),
  notes text,
  created_by uuid references auth.users(id),
  approved_by uuid references auth.users(id),
  constraint supply_chain_loans_tenant_check check (tenant_id is not null)
);
create index on capital.supply_chain_loans(tenant_id, company_id, status);
create index on capital.supply_chain_loans(tenant_id, created_at desc);
create index on capital.supply_chain_loans(risk_score);

-- Payment term options: AI-suggested payment terms (30/60/90 vs early-pay discounts)
create table capital.payment_term_options (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  po_id text not null, -- reference to procurement order
  term_days int not null, -- 30, 60, 90
  discount_pct numeric(5,2), -- early pay discount: 1%, 2%, etc.
  cash_flow_impact numeric(18,2), -- working capital freed up
  score numeric(5,2) not null, -- AI score (0-100): best for company
  recommended boolean default false,
  selected boolean default false,
  selected_at timestamptz,
  created_at timestamptz not null default now(),
  constraint payment_term_options_tenant_check check (tenant_id is not null)
);
create index on capital.payment_term_options(tenant_id, company_id, recommended);
create index on capital.payment_term_options(po_id, score desc);

-- Supplier financing offers: Getly finances the PO, supplier gets paid now
create table capital.supplier_financing_offers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  po_id text not null,
  supplier_id uuid,
  supplier_name text not null,
  po_amount_currency text not null,
  po_amount_value numeric(18,2) not null,
  getly_finances_pct int not null check (getly_finances_pct between 50 and 100), -- how much Getly finances
  financing_rate_bps int not null check (financing_rate_bps between 150 and 400),
  company_repays_pct int not null, -- company pays back (usually 100% + interest)
  supplier_payment_timing text not null check (supplier_payment_timing in ('immediate', '48h', '5d')),
  status text not null default 'offered' check (status in ('offered', 'accepted', 'declined', 'funded', 'repaid')),
  offer_expires_at timestamptz not null,
  accepted_at timestamptz,
  funded_at timestamptz,
  repaid_at timestamptz,
  created_at timestamptz not null default now(),
  constraint supplier_financing_tenant_check check (tenant_id is not null)
);
create index on capital.supplier_financing_offers(tenant_id, po_id);
create index on capital.supplier_financing_offers(status, offer_expires_at);

-- Inventory optimization loans: finance high-margin inventory builds
create table capital.inventory_optimization_loans (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  sku_id text,
  sku_name text not null,
  forecasted_units int not null check (forecasted_units > 0),
  unit_cost numeric(18,2) not null,
  unit_margin_pct numeric(5,2) not null check (unit_margin_pct > 0), -- expected margin %
  total_investment numeric(18,2) not null, -- units * unit_cost
  financing_amount numeric(18,2) not null, -- typically 80-90% of investment
  interest_rate_bps int not null check (interest_rate_bps between 100 and 300), -- lower for high-margin
  expected_roi_pct numeric(5,2) not null, -- AI forecast: margin % - interest %
  approval_confidence_pct int check (approval_confidence_pct between 1 and 100),
  status text not null default 'pending' check (status in ('pending', 'approved', 'funded', 'inventory_built', 'sold_down', 'defaulted')),
  created_at timestamptz not null default now(),
  approved_at timestamptz,
  funded_at timestamptz,
  created_by uuid references auth.users(id),
  constraint inventory_optimization_tenant_check check (tenant_id is not null)
);
create index on capital.inventory_optimization_loans(tenant_id, company_id, status);
create index on capital.inventory_optimization_loans(expected_roi_pct desc);

-- Financing cash flow forecast: predict company runway, suggest financing need
create table capital.financing_cash_flow_forecast (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  forecast_month date not null, -- YYYY-MM-01
  opening_balance numeric(18,2) not null,
  forecasted_revenue numeric(18,2) not null,
  forecasted_expenses numeric(18,2) not null,
  forecasted_working_capital_need numeric(18,2), -- cash tied up in inventory
  closing_balance numeric(18,2) not null,
  runway_days int check (runway_days >= 0), -- days until zero cash
  financing_recommended boolean default false,
  suggested_financing_amount numeric(18,2),
  confidence_level text check (confidence_level in ('high', 'medium', 'low')),
  generated_at timestamptz not null default now(),
  constraint financing_forecast_tenant_check check (tenant_id is not null)
);
create index on capital.financing_cash_flow_forecast(tenant_id, company_id, forecast_month);
create index on capital.financing_cash_flow_forecast(runway_days);

-- Supply chain loan risk model: assess default risk per company/supplier
create table capital.supply_chain_loan_risk_model (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  revenue_stability_score int check (revenue_stability_score between 1 and 100), -- based on historical volatility
  payment_history_score int check (payment_history_score between 1 and 100), -- on-time payment %
  balance_sheet_health_score int check (balance_sheet_health_score between 1 and 100), -- debt ratio, liquidity
  inventory_turnover_score int check (inventory_turnover_score between 1 and 100), -- fast = good
  supplier_diversification_score int check (supplier_diversification_score between 1 and 100), -- multiple suppliers = good
  default_probability_pct numeric(5,2) check (default_probability_pct between 0 and 100), -- AI forecast
  suggested_max_loan_amount numeric(18,2), -- Getly's risk appetite limit
  suggested_interest_rate_bps int check (suggested_interest_rate_bps between 150 and 500),
  risk_flag text, -- 'green', 'yellow', 'red'
  updated_at timestamptz not null default now(),
  constraint risk_model_tenant_check check (tenant_id is not null),
  unique(tenant_id, company_id)
);
create index on capital.supply_chain_loan_risk_model(risk_flag);

-- RLS policies
alter table capital.supply_chain_loans enable row level security;
alter table capital.payment_term_options enable row level security;
alter table capital.supplier_financing_offers enable row level security;
alter table capital.inventory_optimization_loans enable row level security;
alter table capital.financing_cash_flow_forecast enable row level security;
alter table capital.supply_chain_loan_risk_model enable row level security;

create policy capital_supply_chain_loans_access on capital.supply_chain_loans
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_payment_terms_access on capital.payment_term_options
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_supplier_financing_access on capital.supplier_financing_offers
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_inventory_optimization_access on capital.inventory_optimization_loans
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_forecast_access on capital.financing_cash_flow_forecast
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_risk_model_access on capital.supply_chain_loan_risk_model
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );
