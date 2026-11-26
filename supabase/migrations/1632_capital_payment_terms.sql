-- 1632: Payment Terms Optimization & Supplier Financing Integration
-- Smart payment term selection based on company cash flow

create table if not exists capital.payment_term_history (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  po_id text not null,
  term_days_chosen int not null,
  discount_applied_pct numeric(5,2),
  cash_freed_up numeric(18,2),
  actual_payment_date date,
  created_at timestamptz not null default now(),
  constraint payment_term_history_tenant check (tenant_id is not null)
);
create index on capital.payment_term_history(tenant_id, company_id);
create index on capital.payment_term_history(po_id);

-- Supplier financing requests (supplier initiates financing for their own receivables)
create table if not exists capital.supplier_financing_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  supplier_id uuid not null,
  supplier_name text not null,
  invoice_id text not null,
  invoice_amount_currency text not null,
  invoice_amount_value numeric(18,2) not null,
  buyer_company_id uuid,
  buyer_company_name text,
  financing_requested_pct int not null check (financing_requested_pct between 50 and 100),
  financing_term_days int not null check (financing_term_days between 7 and 90),
  status text not null default 'submitted' check (status in ('submitted', 'approved', 'declined', 'funded', 'repaid')),
  getly_rate_offered_bps int check (getly_rate_offered_bps between 150 and 400),
  submitted_at timestamptz not null default now(),
  approved_at timestamptz,
  funded_at timestamptz,
  constraint supplier_financing_requests_tenant check (tenant_id is not null)
);
create index on capital.supplier_financing_requests(supplier_id, status);
create index on capital.supplier_financing_requests(invoice_id);

-- Working capital optimization: track available working capital per company
create table if not exists capital.working_capital_pool (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  current_cash numeric(18,2) not null check (current_cash >= 0),
  reserved_for_operations numeric(18,2) not null check (reserved_for_operations >= 0), -- safety buffer
  available_for_growth numeric(18,2) not null check (available_for_growth >= 0),
  total_active_financing numeric(18,2) not null default 0, -- sum of active loans
  credit_limit_suggested numeric(18,2), -- Getly's max credit offer
  last_updated_at timestamptz not null default now(),
  constraint working_capital_pool_tenant check (tenant_id is not null),
  unique(tenant_id, company_id)
);
create index on capital.working_capital_pool(available_for_growth);

-- Early payment incentives tracking
create table if not exists capital.early_payment_incentives (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  company_id uuid not null,
  po_id text not null,
  invoice_amount numeric(18,2) not null,
  full_term_days int not null, -- standard 30/60/90
  early_payment_days int not null, -- if paid by this day
  discount_pct numeric(5,2) not null check (discount_pct between 0.5 and 5), -- 0.5% - 5%
  discount_amount numeric(18,2) generated always as (invoice_amount * discount_pct / 100) stored,
  status text not null default 'active' check (status in ('active', 'paid_early', 'paid_on_time', 'paid_late')),
  actual_payment_date date,
  created_at timestamptz not null default now(),
  constraint early_incentives_tenant check (tenant_id is not null)
);
create index on capital.early_payment_incentives(po_id);
create index on capital.early_payment_incentives(early_payment_days, status);

alter table capital.payment_term_history enable row level security;
alter table capital.supplier_financing_requests enable row level security;
alter table capital.working_capital_pool enable row level security;
alter table capital.early_payment_incentives enable row level security;

create policy capital_payment_term_history_access on capital.payment_term_history
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_supplier_financing_requests_access on capital.supplier_financing_requests
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_working_capital_access on capital.working_capital_pool
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );

create policy capital_early_payment_access on capital.early_payment_incentives
  for all using (
    tenant_id in (select t.id from public.tenants t join public.tenant_members m on m.tenant_id = t.id where m.user_id = auth.uid())
  );
