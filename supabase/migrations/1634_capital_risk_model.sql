-- 1634: Supply Chain Loan Risk Model & Default Prediction
-- ML-based risk assessment, default probability forecasting

create table if not exists capital.company_financial_metrics (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  reporting_period date not null, -- YYYY-MM-01
  total_revenue numeric(18,2) not null check (total_revenue >= 0),
  revenue_ytd numeric(18,2) not null,
  revenue_prev_year numeric(18,2),
  revenue_volatility_pct numeric(5,2), -- std dev of monthly revenue
  total_expenses numeric(18,2) not null check (total_expenses >= 0),
  operating_cash_flow numeric(18,2),
  inventory_value numeric(18,2),
  inventory_turnover_days int check (inventory_turnover_days > 0),
  accounts_payable numeric(18,2),
  accounts_receivable numeric(18,2),
  ar_dso_days int check (ar_dso_days > 0), -- Days Sales Outstanding
  current_ratio numeric(5,2), -- current assets / current liabilities
  debt_to_equity_ratio numeric(5,2),
  profit_margin_pct numeric(5,2),
  updated_at timestamptz not null default now(),
  constraint financial_metrics_tenant check (tenant_id is not null),
  unique(tenant_id, company_id, reporting_period)
);
create index on capital.company_financial_metrics(company_id, reporting_period desc);

-- Payment history (on-time %, late %, defaults, early payments)
create table if not exists capital.company_payment_history (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  analysis_period date not null, -- YYYY-MM-01
  total_payments int not null,
  on_time_payments int not null,
  on_time_pct numeric(5,2) generated always as (
    case when total_payments = 0 then 0 else (on_time_payments::numeric / total_payments::numeric * 100) end
  ) stored,
  early_payments int not null default 0,
  late_payments int not null default 0,
  avg_days_late numeric(5,2),
  default_count int not null default 0,
  avg_payment_amount numeric(18,2),
  updated_at timestamptz not null default now(),
  constraint payment_history_tenant check (tenant_id is not null),
  unique(tenant_id, company_id, analysis_period)
);
create index on capital.company_payment_history(on_time_pct desc);

-- Supplier concentration risk (too many orders with one supplier = risky)
create table if not exists capital.supplier_concentration_risk (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  analysis_period date not null,
  total_suppliers int not null check (total_suppliers > 0),
  top_supplier_pct numeric(5,2) not null, -- % of spend on top supplier
  top_5_suppliers_pct numeric(5,2) not null, -- % of spend on top 5
  herfindahl_index numeric(5,2), -- HHI: concentration measure (0-10000)
  diversification_risk_score int check (diversification_risk_score between 1 and 100), -- lower = more concentrated = risky
  created_at timestamptz not null default now(),
  constraint supplier_concentration_tenant check (tenant_id is not null),
  unique(tenant_id, company_id, analysis_period)
);
create index on capital.supplier_concentration_risk(diversification_risk_score);

-- Risk factor signals (discrete events that affect risk score)
create table if not exists capital.risk_factor_signals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  signal_type text not null check (signal_type in ('revenue_drop', 'cash_burn', 'late_payment_trend', 'supplier_concentration', 'leverage_increase', 'inventory_spike', 'ar_increase')),
  signal_severity text not null check (signal_severity in ('low', 'medium', 'high', 'critical')),
  signal_value numeric(18,2), -- amount or percentage
  signal_date date not null,
  detected_at timestamptz not null default now(),
  acknowledged_by uuid references auth.users(id),
  acknowledged_at timestamptz,
  mitigation_note text,
  constraint risk_signals_tenant check (tenant_id is not null)
);
create index on capital.risk_factor_signals(company_id, signal_date desc);
create index on capital.risk_factor_signals(signal_severity);

-- Default probability forecast (AI output)
create table if not exists capital.default_probability_forecast (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  forecast_month date not null, -- YYYY-MM-01
  default_probability_pct numeric(5,2) check (default_probability_pct between 0 and 100),
  confidence_level text check (confidence_level in ('high', 'medium', 'low')),
  key_risk_factors text[], -- array of risk signals
  suggested_max_exposure numeric(18,2), -- max we should lend
  model_version int, -- track AI model version
  generated_at timestamptz not null default now(),
  constraint default_forecast_tenant check (tenant_id is not null),
  unique(tenant_id, company_id, forecast_month)
);
create index on capital.default_probability_forecast(company_id, forecast_month desc);

-- Loan performance tracking (actual default, prepayment, behavior vs forecast)
create table if not exists capital.loan_performance (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  loan_id uuid not null references capital.supply_chain_loans(id) on delete cascade,
  expected_return numeric(18,2), -- interest + principal
  actual_return numeric(18,2),
  status_as_of date not null,
  days_to_maturity int,
  current_delinquency_days int check (current_delinquency_days >= 0),
  prepayment_amount numeric(18,2),
  recovery_amount numeric(18,2), -- if defaulted
  actual_default_rate_bps int, -- final realized rate
  created_at timestamptz not null default now(),
  constraint loan_performance_tenant check (tenant_id is not null)
);
create index on capital.loan_performance(loan_id);

alter table capital.company_financial_metrics enable row level security;
alter table capital.company_payment_history enable row level security;
alter table capital.supplier_concentration_risk enable row level security;
alter table capital.risk_factor_signals enable row level security;
alter table capital.default_probability_forecast enable row level security;
alter table capital.loan_performance enable row level security;

create policy capital_financial_metrics_access on capital.company_financial_metrics
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_payment_history_access on capital.company_payment_history
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_supplier_concentration_access on capital.supplier_concentration_risk
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_risk_signals_access on capital.risk_factor_signals
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_default_forecast_access on capital.default_probability_forecast
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_loan_performance_access on capital.loan_performance
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );
