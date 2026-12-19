-- 6950: Subscription PPP Tracking - Columns, RPCs, and analytics for PPP-adjusted subscriptions
-- Extends 6943 to track local vs USD amounts, locked tiers, and addon charges

-- Add columns to billing.subscriptions for PPP tracking
alter table if exists billing.subscriptions
  add column if not exists amount_local numeric(12, 2),
  add column if not exists amount_usd_equivalent numeric(12, 2),
  add column if not exists ppp_multiplier numeric(4, 2),
  add column if not exists locked_country_code text,
  add column if not exists attach_modules_charged numeric(12, 2) default 0,
  add column if not exists transaction_upgrade_charged numeric(12, 2) default 0;

comment on column billing.subscriptions.amount_local is 'What user paid in local currency (from pricing tier)';
comment on column billing.subscriptions.amount_usd_equivalent is 'USD equivalent (local_price * ppp_multiplier)';
comment on column billing.subscriptions.ppp_multiplier is 'PPP tier at purchase time';
comment on column billing.subscriptions.locked_country_code is 'Country tier locked at first subscription';
comment on column billing.subscriptions.attach_modules_charged is 'Total add-on module charges in local currency';
comment on column billing.subscriptions.transaction_upgrade_charged is 'Total transaction pack charges in local currency';

-- Create billing invoice items table if it doesn't exist
create table if not exists billing.invoice_items (
  id uuid primary key default gen_random_uuid(),
  subscription_id uuid not null references billing.subscriptions(id) on delete cascade,
  stripe_invoice_item_id text,
  stripe_invoice_id text,
  type text not null check (type in ('subscription', 'module', 'transaction', 'addon')),
  amount_local numeric(12, 2) not null,
  amount_usd_equivalent numeric(12, 2),
  ppp_multiplier numeric(4, 2),
  locked_country text,
  currency_code text not null,
  description text,
  metadata jsonb,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create index if not exists invoice_items_subscription_idx on billing.invoice_items (subscription_id);
create index if not exists invoice_items_stripe_id_idx on billing.invoice_items (stripe_invoice_id);
create index if not exists invoice_items_type_idx on billing.invoice_items (type);

comment on table billing.invoice_items is 'Tracks all charges (subscriptions, modules, transactions) with PPP adjustments';

-- Create billing logs table for audit trail
create table if not exists billing.audit_log (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  subscription_id uuid references billing.subscriptions(id),
  event_type text not null check (event_type in ('subscription_created', 'subscription_updated', 'invoice_created', 'invoice_paid', 'addon_created', 'transaction_upgrade')),
  country_code text,
  ppp_multiplier numeric(4, 2),
  amount_local numeric(12, 2),
  amount_usd numeric(12, 2),
  metadata jsonb,
  created_at timestamptz default now()
);

create index if not exists audit_log_user_idx on billing.audit_log (user_id);
create index if not exists audit_log_event_type_idx on billing.audit_log (event_type);
create index if not exists audit_log_created_idx on billing.audit_log (created_at desc);

comment on table billing.audit_log is 'Audit trail for all subscription and payment events with PPP details';

-- RPC: Get subscription MRR grouped by PPP tier
create or replace function billing.get_subscription_mrr_by_ppp(
  p_start_date timestamp default now() - interval '30 days',
  p_end_date timestamp default now()
)
returns table (
  region text,
  ppp_multiplier numeric,
  currency text,
  total_subscriptions bigint,
  total_mrr_local numeric,
  total_mrr_usd numeric,
  avg_mrr_local numeric,
  avg_mrr_usd numeric
)
language sql stable security definer set search_path to ''
as $function$
  select
    s.locked_country_code as region,
    s.ppp_multiplier,
    pt.local_currency as currency,
    count(distinct s.id)::bigint as total_subscriptions,
    sum(s.amount_local)::numeric as total_mrr_local,
    sum(s.amount_usd_equivalent)::numeric as total_mrr_usd,
    avg(s.amount_local)::numeric as avg_mrr_local,
    avg(s.amount_usd_equivalent)::numeric as avg_mrr_usd
  from billing.subscriptions s
  left join sysadmin.pricing_tiers pt on s.locked_country_code = pt.country_code
  where s.created_at >= p_start_date
    and s.created_at <= p_end_date
    and s.status in ('active', 'trialing', 'past_due')
  group by s.locked_country_code, s.ppp_multiplier, pt.local_currency
  order by total_mrr_usd desc;
$function$;

grant execute on function billing.get_subscription_mrr_by_ppp(timestamp, timestamp) to authenticated;

-- RPC: Get subscription churn by PPP tier
create or replace function billing.get_subscription_churn_by_ppp(
  p_months integer default 12
)
returns table (
  region text,
  ppp_multiplier numeric,
  total_active bigint,
  total_churned bigint,
  churn_rate_percent numeric,
  avg_lifetime_days numeric
)
language sql stable security definer set search_path to ''
as $function$
  with churn_data as (
    select
      s.locked_country_code as region,
      s.ppp_multiplier,
      count(distinct s.id) filter (where s.status in ('active', 'trialing')) as active_count,
      count(distinct s.id) filter (where s.status = 'canceled' and s.canceled_at >= now() - (p_months || ' months')::interval) as churned_count,
      avg(extract(epoch from (coalesce(s.canceled_at, now()) - s.created_at)) / 86400)::numeric as avg_lifetime_days
    from billing.subscriptions s
    where s.created_at >= now() - (p_months || ' months')::interval
    group by s.locked_country_code, s.ppp_multiplier
  )
  select
    region,
    ppp_multiplier,
    active_count,
    churned_count,
    case when active_count > 0
      then (churned_count::numeric / (active_count + churned_count) * 100)::numeric
      else 0::numeric
    end as churn_rate_percent,
    avg_lifetime_days
  from churn_data
  order by churn_rate_percent asc;
$function$;

grant execute on function billing.get_subscription_churn_by_ppp(integer) to authenticated;

-- RPC: Get addon revenue by PPP tier
create or replace function billing.get_addon_revenue_by_ppp()
returns table (
  region text,
  ppp_multiplier numeric,
  currency_code text,
  total_addon_charges numeric,
  total_addon_charges_usd numeric,
  module_charges numeric,
  transaction_charges numeric,
  avg_addon_per_subscription numeric,
  subscriptions_with_addons bigint
)
language sql stable security definer set search_path to ''
as $function$
  select
    s.locked_country_code as region,
    s.ppp_multiplier,
    pt.local_currency as currency_code,
    sum(coalesce(ii.amount_local, 0))::numeric as total_addon_charges,
    sum(coalesce(ii.amount_usd_equivalent, 0))::numeric as total_addon_charges_usd,
    sum(coalesce(ii.amount_local, 0)) filter (where ii.type = 'module')::numeric as module_charges,
    sum(coalesce(ii.amount_local, 0)) filter (where ii.type = 'transaction')::numeric as transaction_charges,
    avg(coalesce(s.attach_modules_charged, 0) + coalesce(s.transaction_upgrade_charged, 0))::numeric as avg_addon_per_subscription,
    count(distinct s.id) filter (where coalesce(s.attach_modules_charged, 0) + coalesce(s.transaction_upgrade_charged, 0) > 0)::bigint as subscriptions_with_addons
  from billing.subscriptions s
  left join billing.invoice_items ii on s.id = ii.subscription_id and ii.type in ('module', 'transaction')
  left join sysadmin.pricing_tiers pt on s.locked_country_code = pt.country_code
  where s.status in ('active', 'trialing', 'past_due')
  group by s.locked_country_code, s.ppp_multiplier, pt.local_currency
  order by total_addon_charges_usd desc;
$function$;

grant execute on function billing.get_addon_revenue_by_ppp() to authenticated;

-- RLS Policies: Users can only see their own subscription data
create policy if not exists subscriptions_user_policy on billing.subscriptions
  for select using (auth.uid() = user_id);

create policy if not exists invoice_items_user_policy on billing.invoice_items
  for select using (
    exists (
      select 1 from billing.subscriptions
      where id = invoice_items.subscription_id and user_id = auth.uid()
    )
  );

create policy if not exists audit_log_user_policy on billing.audit_log
  for select using (auth.uid() = user_id);

-- Enable RLS on tables
alter table billing.subscriptions enable row level security;
alter table billing.invoice_items enable row level security;
alter table billing.audit_log enable row level security;
