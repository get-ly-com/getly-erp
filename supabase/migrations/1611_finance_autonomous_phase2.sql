-- 1611: Finance Intelligence Module - Phase 2 (Godmode Execution)
-- Autonomous Finance Agent, Working Capital, Marketplace, Banking, Compliance

-- ============================================================================
-- PHASE 2: AUTONOMOUS FINANCE AGENT (GOD-MODE)
-- ============================================================================

-- AI CFO decisions and actions
create table if not exists finance.agent_decisions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  decision_date timestamptz default now(),
  decision_type text, -- 'payment_approval', 'pricing_adjustment', 'tax_strategy', 'wc_optimization'
  decision_context jsonb, -- full context used to make decision
  reasoning text, -- why the AI made this decision
  proposed_action text,
  estimated_impact numeric, -- financial impact in $
  impact_type text, -- 'cash_positive', 'margin_improvement', 'risk_reduction'
  confidence_score numeric check (confidence_score >= 0 and confidence_score <= 1),
  requires_approval boolean default true,
  approval_threshold numeric, -- if impact < this, auto-execute
  status text default 'proposed' check (status in ('proposed', 'approved', 'executed', 'rejected', 'overridden')),
  executed_by uuid references auth.users(id),
  executed_at timestamptz
);
alter table finance.agent_decisions enable row level security;
create index idx_agent_decisions_tenant on finance.agent_decisions(tenant_id);
create index idx_agent_decisions_status on finance.agent_decisions(status);
create index idx_agent_decisions_created_at on finance.agent_decisions(decision_date desc);

-- Human overrides of AI decisions
create table if not exists finance.agent_overrides (
  id uuid primary key default gen_random_uuid(),
  agent_decision_id uuid not null references finance.agent_decisions(id) on delete cascade,
  tenant_id uuid not null references tenants(id) on delete cascade,
  override_by uuid not null references auth.users(id),
  override_reason text not null,
  override_action text, -- what the human decided instead
  override_impact numeric,
  created_at timestamptz default now()
);
alter table finance.agent_overrides enable row level security;
create index idx_overrides_tenant on finance.agent_overrides(tenant_id);
create index idx_overrides_created_at on finance.agent_overrides(created_at desc);

-- Agent delegation & approval thresholds
create table if not exists finance.agent_delegations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  delegated_to uuid not null references auth.users(id), -- finance controller
  decision_type text,
  auto_approve_threshold numeric, -- auto-execute if impact < this
  require_approval_above numeric, -- require manual approval if impact > this
  max_daily_impact numeric, -- max total $ impact AI can execute in a day
  enabled boolean default true,
  created_by uuid not null references auth.users(id),
  created_at timestamptz default now()
);
alter table finance.agent_delegations enable row level security;
create index idx_delegations_tenant on finance.agent_delegations(tenant_id);

-- Complete audit trail of AI actions
create table if not exists finance.agent_audit_trail (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  action_timestamp timestamptz default now(),
  action_type text,
  action_entity_id uuid,
  entity_type text,
  full_state_before jsonb,
  full_state_after jsonb,
  decision_id uuid references finance.agent_decisions(id),
  performed_by_human uuid references auth.users(id),
  performed_by_ai boolean default true,
  reasoning text
);
alter table finance.agent_audit_trail enable row level security;
create index idx_audit_tenant_timestamp on finance.agent_audit_trail(tenant_id, action_timestamp desc);

-- ============================================================================
-- PHASE 2: WORKING CAPITAL OPTIMIZATION
-- ============================================================================

-- Working capital optimization opportunities
create table if not exists finance.wc_optimization_opportunities (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  opportunity_type text, -- 'early_payment_discount', 'receivables_acceleration', 'inventory_reduction'
  opportunity_description text,
  estimated_cash_freed numeric,
  estimated_implementation_time_hours integer,
  difficulty_level text check (difficulty_level in ('easy', 'medium', 'hard')),
  suggested_actions jsonb, -- array of action steps
  priority_score numeric,
  created_at timestamptz default now()
);
alter table finance.wc_optimization_opportunities enable row level security;
create index idx_wc_opps_tenant on finance.wc_optimization_opportunities(tenant_id);

-- Working capital forecasting
create table if not exists finance.wc_cash_forecast (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  forecast_date date,
  inventory_value numeric,
  ar_value numeric,
  ap_value numeric,
  ar_days numeric,
  ap_days numeric,
  ccc_days numeric, -- cash conversion cycle
  projected_cash_impact numeric,
  created_at timestamptz default now()
);
alter table finance.wc_cash_forecast enable row level security;
create index idx_wc_forecast_tenant_date on finance.wc_cash_forecast(tenant_id, forecast_date);

-- Supplier discount tracking (early payment ROI)
create table if not exists finance.supplier_discount_tracker (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  supplier_id uuid,
  invoice_id uuid,
  base_amount numeric,
  discount_percent numeric,
  discount_amount numeric,
  discount_deadline date,
  days_to_deadline integer,
  roi_if_pay_early numeric,
  recommendation text,
  action_taken text,
  created_at timestamptz default now()
);
alter table finance.supplier_discount_tracker enable row level security;
create index idx_discount_tracker_tenant on finance.supplier_discount_tracker(tenant_id);

-- Receivables acceleration tracking
create table if not exists finance.receivables_acceleration (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  customer_id uuid,
  invoice_id uuid,
  original_amount numeric,
  discount_offered numeric,
  discount_percent numeric,
  accepted boolean,
  cash_received_early_days integer,
  created_at timestamptz default now()
);
alter table finance.receivables_acceleration enable row level security;
create index idx_receivables_accel_tenant on finance.receivables_acceleration(tenant_id);

-- ============================================================================
-- PHASE 2: SUPPLY CHAIN FINANCING MARKETPLACE
-- ============================================================================

-- Invoices available for discounting
create table if not exists finance.marketplace_invoices (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  original_invoice_id uuid,
  supplier_id uuid,
  invoice_amount numeric,
  invoice_due_date date,
  days_until_due integer,
  buyer_credit_score numeric,
  supplier_credit_score numeric,
  listed_for_discount boolean default true,
  discount_rate_offered numeric, -- e.g., 0.02 = 2% discount
  discount_amount numeric,
  lender_id uuid references finance.marketplace_invoices(id), -- will be filled when matched
  status text default 'listed' check (status in ('listed', 'matched', 'settled', 'withdrawn')),
  created_at timestamptz default now()
);
alter table finance.marketplace_invoices enable row level security;
create index idx_marketplace_invoices_listed on finance.marketplace_invoices(listed_for_discount)
  where listed_for_discount = true;
create index idx_marketplace_invoices_tenant on finance.marketplace_invoices(tenant_id);

-- Lenders/capital providers in marketplace
create table if not exists finance.marketplace_lenders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  lender_name text,
  lender_type text, -- 'fintech', 'bank', 'fund', 'factoring'
  available_capital numeric,
  capital_deployed numeric,
  min_invoice_amount numeric,
  max_invoice_amount numeric,
  preferred_industries jsonb, -- array of industry IDs
  preferred_countries jsonb, -- array of country codes
  rates_min_percent numeric,
  rates_max_percent numeric,
  approval_speed_hours integer,
  settlement_days integer,
  verified boolean default false,
  status text default 'active' check (status in ('active', 'paused', 'inactive')),
  created_at timestamptz default now()
);
alter table finance.marketplace_lenders enable row level security;
create index idx_lenders_verified_active on finance.marketplace_lenders(verified, status)
  where verified = true and status = 'active';

-- Invoice-to-lender matches
create table if not exists finance.marketplace_matches (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references finance.marketplace_invoices(id),
  lender_id uuid not null references finance.marketplace_lenders(id),
  match_score numeric, -- quality of match (0-1)
  offer_rate numeric,
  offer_amount numeric,
  offered_at timestamptz,
  accepted boolean,
  accepted_at timestamptz,
  settlement_date date,
  settlement_complete boolean default false,
  created_at timestamptz default now()
);
alter table finance.marketplace_matches enable row level security;
create index idx_matches_invoice on finance.marketplace_matches(invoice_id);
create index idx_matches_lender on finance.marketplace_matches(lender_id);

-- ============================================================================
-- PHASE 2: EMBEDDED BANKING & PAYMENT ORCHESTRATION
-- ============================================================================

-- Payment routing optimization
create table if not exists finance.payment_routing_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  source_country text,
  destination_country text,
  payment_type text, -- 'payroll', 'supplier', 'customer_refund'
  currency_pair text, -- 'USD-AED'
  gateway_preference jsonb, -- [{gateway: "stripe", cost_percent: 2.9}, {gateway: "wise", cost_percent: 1.2}]
  created_at timestamptz default now()
);
alter table finance.payment_routing_rules enable row level security;
create index idx_routing_rules_tenant on finance.payment_routing_rules(tenant_id);

-- Multi-currency accounts per user/tenant
create table if not exists finance.multi_currency_accounts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  currency_code text, -- 'USD', 'EUR', 'AED', 'INR'
  account_number text,
  account_name text,
  balance numeric default 0,
  iban text,
  swift_code text,
  bank_name text,
  account_type text, -- 'checking', 'savings', 'merchant'
  primary_account boolean default false,
  verified boolean default false,
  created_at timestamptz default now()
);
alter table finance.multi_currency_accounts enable row level security;
create index idx_currency_accounts_tenant on finance.multi_currency_accounts(tenant_id);

-- Settlement tracking (24-hour vs 3-5 day optimization)
create table if not exists finance.settlement_tracking (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  payment_id uuid,
  source_currency text,
  destination_currency text,
  amount numeric,
  gateway_used text,
  settlement_time_hours integer,
  cost_percent numeric,
  cost_amount numeric,
  optimized_routing boolean,
  created_at timestamptz default now()
);
alter table finance.settlement_tracking enable row level security;
create index idx_settlement_tenant on finance.settlement_tracking(tenant_id);

-- AML/KYC automation status
create table if not exists finance.aml_kyc_status (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  country_code text,
  kyc_status text check (kyc_status in ('not_started', 'in_progress', 'verified', 'rejected')),
  aml_status text check (aml_status in ('pending', 'clear', 'flagged', 'suspended')),
  verification_documents jsonb,
  verified_at timestamptz,
  verified_by text, -- 'manual' or 'automated'
  created_at timestamptz default now()
);
alter table finance.aml_kyc_status enable row level security;
create index idx_aml_kyc_tenant_country on finance.aml_kyc_status(tenant_id, country_code);

-- ============================================================================
-- PHASE 2: REGULATORY COMPLIANCE AUTOMATION
-- ============================================================================

-- Tax filing schedule (auto-generated by country/entity)
create table if not exists finance.tax_filing_schedule (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  entity_id uuid,
  country_code text,
  filing_type text, -- 'quarterly_tax', 'annual_tax', 'payroll_tax', 'vat'
  due_date date,
  estimated_tax_amount numeric,
  filing_status text default 'pending' check (filing_status in ('pending', 'prepared', 'filed', 'extension_requested')),
  prepared_by_ai boolean default true,
  prepared_at timestamptz,
  filed_at timestamptz,
  confirmed_by_accountant boolean default false,
  created_at timestamptz default now()
);
alter table finance.tax_filing_schedule enable row level security;
create index idx_tax_schedule_tenant on finance.tax_filing_schedule(tenant_id, due_date);

-- Comprehensive audit trail for compliance
create table if not exists finance.compliance_audit_trail (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  audit_date timestamptz default now(),
  transaction_id uuid,
  gl_account text,
  debit_amount numeric,
  credit_amount numeric,
  source_document text,
  justification text,
  approver uuid references auth.users(id),
  compliance_rule_applied text,
  created_at timestamptz default now()
);
alter table finance.compliance_audit_trail enable row level security;
create index idx_compliance_tenant_date on finance.compliance_audit_trail(tenant_id, audit_date desc);

-- Accounting standard rules (IFRS/GAAP/local)
create table if not exists finance.accounting_standard_rules (
  id uuid primary key default gen_random_uuid(),
  country_code text,
  accounting_standard text, -- 'IFRS', 'US_GAAP', 'local'
  rule_name text,
  rule_description text,
  applies_to jsonb, -- {industries: [], account_types: []}
  implementation_logic jsonb,
  created_at timestamptz default now()
);
alter table finance.accounting_standard_rules enable row level security;

-- Regulatory feed updates (new laws applied automatically)
create table if not exists finance.regulatory_feeds (
  id uuid primary key default gen_random_uuid(),
  country_code text,
  update_date date,
  update_type text, -- 'tax_law_change', 'reporting_requirement', 'audit_standard'
  update_title text,
  update_description text,
  effective_date date,
  impact_assessment text,
  applied boolean default false,
  applied_at timestamptz,
  created_at timestamptz default now()
);
alter table finance.regulatory_feeds enable row level security;

-- ============================================================================
-- PHASE 2 INTEGRATION: Notify & trigger automation
-- ============================================================================

create or replace function finance.notify_agent_decision()
returns trigger as $$
begin
  perform pg_notify('finance_agent:' || new.tenant_id::text, json_build_object(
    'decision_id', new.id,
    'decision_type', new.decision_type,
    'status', new.status,
    'estimated_impact', new.estimated_impact
  )::text);
  return new;
end;
$$ language plpgsql;

create trigger on_agent_decision after insert or update on finance.agent_decisions
  for each row execute function finance.notify_agent_decision();

grant usage on schema finance to anon, authenticated;
grant all on all tables in schema finance to anon, authenticated;
grant all on all functions in schema finance to anon, authenticated;
