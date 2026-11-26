-- 1633: Financing Offers & Auto-Approval Logic
-- Instant financing offers based on risk scoring

create table if not exists capital.financing_scenarios (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  scenario_name text not null, -- "Q4 Build", "Emergency", "Growth"
  po_id text,
  total_amount numeric(18,2) not null,
  financing_requested_pct int not null check (financing_requested_pct between 50 and 100),
  suggested_rate_bps int check (suggested_rate_bps between 150 and 500),
  estimated_cost numeric(18,2) generated always as (
    total_amount * (financing_requested_pct::numeric / 100) * (suggested_rate_bps::numeric / 10000)
  ) stored,
  approval_probability_pct int check (approval_probability_pct between 1 and 100),
  created_at timestamptz not null default now(),
  constraint financing_scenarios_tenant check (tenant_id is not null)
);
create index on capital.financing_scenarios(tenant_id, company_id);
create index on capital.financing_scenarios(approval_probability_pct desc);

-- Auto-approval configuration per company (god-mode override allowed)
create table if not exists capital.auto_approval_config (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  auto_approve_enabled boolean not null default true,
  auto_approve_up_to_amount numeric(18,2), -- auto-approve below this amount
  auto_approve_min_risk_score int check (auto_approve_min_risk_score between 1 and 100), -- only if risk score >= this
  require_manual_approval_above_bps int check (require_manual_approval_above_bps between 200 and 500), -- manual if rate > this
  notify_on_auto_approval boolean default true,
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id),
  constraint auto_approval_config_tenant check (tenant_id is not null),
  unique(tenant_id, company_id)
);
create index on capital.auto_approval_config(tenant_id);

-- Financing approval audit trail (compliance + godmode overrides)
create table if not exists capital.financing_approvals_audit (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  loan_id uuid not null references capital.supply_chain_loans(id) on delete cascade,
  approval_method text not null check (approval_method in ('auto', 'manual_approval', 'manual_override', 'godmode')),
  approved_by uuid references auth.users(id),
  rate_bps_original int,
  rate_bps_approved int,
  amount_original numeric(18,2),
  amount_approved numeric(18,2),
  override_reason text, -- if godmode override
  approved_at timestamptz not null default now(),
  constraint financing_audit_tenant check (tenant_id is not null)
);
create index on capital.financing_approvals_audit(loan_id);
create index on capital.financing_approvals_audit(approved_at desc);

-- Interest rate bands by risk score (AI determines based on market conditions)
create table if not exists capital.interest_rate_bands (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  min_risk_score int not null check (min_risk_score between 1 and 100),
  max_risk_score int not null check (max_risk_score between 1 and 100),
  min_rate_bps int not null check (min_rate_bps >= 150),
  max_rate_bps int not null check (max_rate_bps <= 500),
  po_financing_rate_bps int, -- specific rate for PO financing
  inventory_financing_rate_bps int, -- typically lower (margin-backed)
  working_capital_rate_bps int,
  effective_from date not null default now()::date,
  effective_to date,
  created_at timestamptz not null default now(),
  constraint interest_rate_bands_tenant check (tenant_id is not null),
  constraint rate_order_check check (min_rate_bps <= max_rate_bps),
  constraint risk_order_check check (min_risk_score < max_risk_score)
);
create index on capital.interest_rate_bands(min_risk_score, max_risk_score);

-- Financing offer history (track all offers, accepted/declined/expired)
create table if not exists capital.financing_offer_history (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  loan_id uuid references capital.supply_chain_loans(id),
  offer_amount numeric(18,2) not null,
  offer_rate_bps int not null,
  offer_tenor_days int not null,
  offer_expires_at timestamptz not null,
  offer_status text not null check (offer_status in ('offered', 'accepted', 'declined', 'expired')),
  response_at timestamptz,
  created_at timestamptz not null default now(),
  constraint offer_history_tenant check (tenant_id is not null)
);
create index on capital.financing_offer_history(company_id, offer_status);
create index on capital.financing_offer_history(offer_expires_at);

alter table capital.financing_scenarios enable row level security;
alter table capital.auto_approval_config enable row level security;
alter table capital.financing_approvals_audit enable row level security;
alter table capital.interest_rate_bands enable row level security;
alter table capital.financing_offer_history enable row level security;

create policy capital_financing_scenarios_access on capital.financing_scenarios
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_auto_approval_access on capital.auto_approval_config
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_approvals_audit_access on capital.financing_approvals_audit
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_interest_rate_bands_access on capital.interest_rate_bands
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_offer_history_access on capital.financing_offer_history
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );
