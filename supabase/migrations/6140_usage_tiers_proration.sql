-- 6140: Usage charges per period and proration audit for subscriptions.
-- The arithmetic lives in backend/services/accounting-service/billing-usage-calc.js. These two tables store its
-- results: one usage charge per subscription add-on per period (a period is billed once), and one row per
-- mid-cycle plan change showing the credit for unused days and the charge for the same days on the new plan.
-- Both are tenant-scoped with RLS through public.tenant_members (owners and managers). Rows are never edited or deleted from the app: a
-- correction is a new row. Additive only. Undo: supabase/rollback/6140_usage_tiers_proration_down.sql

create table if not exists billing.usage_period_charges (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants (id) on delete cascade,
  subscription_id uuid not null references billing.subscriptions (id) on delete cascade,
  addon_id uuid not null references billing.addons (id) on delete cascade,
  period_start date not null,
  period_end date not null,
  quantity numeric(14, 3) not null check (quantity >= 0),
  pricing_mode text not null check (pricing_mode in ('flat', 'graduated', 'volume')),
  currency text not null check (char_length(currency) = 3),
  amount numeric(14, 2) not null check (amount >= 0),
  created_at timestamptz not null default now(),
  constraint usage_period_charges_period_order check (period_end > period_start),
  constraint usage_period_charges_once unique (tenant_id, subscription_id, addon_id, period_start)
);

create table if not exists billing.plan_change_prorations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants (id) on delete cascade,
  subscription_id uuid not null references billing.subscriptions (id) on delete cascade,
  period_start date not null,
  period_end date not null,
  change_date date not null,
  cycle_days integer not null check (cycle_days > 0),
  old_amount numeric(14, 2) not null check (old_amount >= 0),
  new_amount numeric(14, 2) not null check (new_amount >= 0),
  credit numeric(14, 2) not null check (credit >= 0),
  charge numeric(14, 2) not null check (charge >= 0),
  net numeric(14, 2) not null,
  currency text not null check (char_length(currency) = 3),
  created_at timestamptz not null default now(),
  constraint plan_change_prorations_period_order check (period_end > period_start),
  constraint plan_change_prorations_inside_period check (change_date >= period_start and change_date < period_end),
  constraint plan_change_prorations_cycle check (cycle_days = period_end - period_start),
  constraint plan_change_prorations_net check (net = charge - credit),
  constraint plan_change_prorations_credit_bound check (credit <= old_amount),
  constraint plan_change_prorations_charge_bound check (charge <= new_amount)
);

create index if not exists usage_period_charges_sub_idx on billing.usage_period_charges (tenant_id, subscription_id, period_start desc);
create index if not exists plan_change_prorations_sub_idx on billing.plan_change_prorations (tenant_id, subscription_id, change_date desc);

alter table billing.usage_period_charges enable row level security;
alter table billing.plan_change_prorations enable row level security;

create policy usage_period_charges_view on billing.usage_period_charges for select
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'manager')));
create policy usage_period_charges_insert on billing.usage_period_charges for insert
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'manager')));

create policy plan_change_prorations_view on billing.plan_change_prorations for select
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'manager')));
create policy plan_change_prorations_insert on billing.plan_change_prorations for insert
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'manager')));

revoke all on billing.usage_period_charges from public, anon;
revoke all on billing.plan_change_prorations from public, anon;
grant select, insert on billing.usage_period_charges to authenticated;
grant select, insert on billing.plan_change_prorations to authenticated;

notify pgrst, 'reload schema';
