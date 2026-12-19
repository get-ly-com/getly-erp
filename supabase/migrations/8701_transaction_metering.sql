-- 8701: transaction-based metering with auto-upgrade triggers
-- Users hit transaction caps → system shows auto-upgrade prompt
-- Tracks: invoices, POS transactions, payroll runs, inventory receipts
-- Free: 1,000 tx/month | Starter: 50,000 | Pro: 500,000

-- Transaction usage table: tracks tenant usage by year_month
create table if not exists sysadmin.transaction_usage (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  year_month date not null,  -- first day of the month
  transaction_count integer not null default 0,
  invoice_count integer not null default 0,
  pos_count integer not null default 0,
  payroll_count integer not null default 0,
  receipt_count integer not null default 0,
  alert_sent_at timestamptz,  -- prevents alert spam (sent once per threshold)
  upgrade_triggered_at timestamptz,  -- when hard-block at 110% first triggered
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, year_month)
);

create index if not exists idx_transaction_usage_tenant on sysadmin.transaction_usage(tenant_id);
create index if not exists idx_transaction_usage_month on sysadmin.transaction_usage(year_month);

-- Plan limits: add transaction_cap to existing sysadmin.plan_limits
alter table sysadmin.plan_limits
add column if not exists max_transactions_per_month integer;

-- Set transaction caps for each plan
update sysadmin.plan_limits set max_transactions_per_month = 1000 where plan = 'free';
update sysadmin.plan_limits set max_transactions_per_month = 50000 where plan = 'starter';
update sysadmin.plan_limits set max_transactions_per_month = 500000 where plan = 'pro';
update sysadmin.plan_limits set max_transactions_per_month = null where plan = 'paid';

-- RPC: increment_transaction_count
-- Called on each transaction-generating action
-- Returns: { used, limit, percent_used, alert_shown, hard_blocked }
create or replace function public.increment_transaction_count(
  p_tenant_id uuid,
  p_count integer default 1,
  p_tx_type text default 'general'
)
returns jsonb
language plpgsql security definer set search_path = ''
as $function$
declare
  v_this_month date;
  v_usage_record sysadmin.transaction_usage;
  v_limit integer;
  v_used integer;
  v_percent_used numeric;
  v_alert_shown boolean := false;
  v_hard_blocked boolean := false;
  v_plan text;
begin
  -- Get current month (first day)
  v_this_month := date_trunc('month', now())::date;

  -- Get the tenant's current plan
  v_plan := sysadmin.tenant_plan(p_tenant_id);

  -- Get the transaction limit for this plan
  v_limit := (select max_transactions_per_month from sysadmin.plan_limits where plan = v_plan);

  -- Unlimited plan
  if v_limit is null then
    return jsonb_build_object(
      'used', 0,
      'limit', null,
      'percent_used', 0,
      'alert_shown', false,
      'hard_blocked', false
    );
  end if;

  -- Get or create usage record for this month
  insert into sysadmin.transaction_usage (tenant_id, year_month, transaction_count)
  values (p_tenant_id, v_this_month, 0)
  on conflict (tenant_id, year_month) do nothing;

  -- Increment the appropriate counter
  update sysadmin.transaction_usage
  set
    transaction_count = transaction_count + p_count,
    invoice_count = case when p_tx_type = 'invoice' then invoice_count + p_count else invoice_count end,
    pos_count = case when p_tx_type = 'pos' then pos_count + p_count else pos_count end,
    payroll_count = case when p_tx_type = 'payroll' then payroll_count + p_count else payroll_count end,
    receipt_count = case when p_tx_type = 'receipt' then receipt_count + p_count else receipt_count end,
    updated_at = now()
  where tenant_id = p_tenant_id and year_month = v_this_month
  returning * into v_usage_record;

  v_used := v_usage_record.transaction_count;
  v_percent_used := round(100.0 * v_used / v_limit, 1);

  -- Hard block at 110% usage
  if v_percent_used >= 110 then
    if v_usage_record.upgrade_triggered_at is null then
      update sysadmin.transaction_usage
      set upgrade_triggered_at = now()
      where tenant_id = p_tenant_id and year_month = v_this_month;
    end if;
    v_hard_blocked := true;

  -- Alert thresholds: 70%, 85%, 95%
  elsif v_percent_used >= 95 and v_usage_record.alert_sent_at is null then
    update sysadmin.transaction_usage
    set alert_sent_at = now()
    where tenant_id = p_tenant_id and year_month = v_this_month;
    v_alert_shown := true;

  elsif v_percent_used >= 85 and v_usage_record.alert_sent_at is null then
    update sysadmin.transaction_usage
    set alert_sent_at = now()
    where tenant_id = p_tenant_id and year_month = v_this_month;
    v_alert_shown := true;

  elsif v_percent_used >= 70 and v_usage_record.alert_sent_at is null then
    update sysadmin.transaction_usage
    set alert_sent_at = now()
    where tenant_id = p_tenant_id and year_month = v_this_month;
    v_alert_shown := true;
  end if;

  return jsonb_build_object(
    'used', v_used,
    'limit', v_limit,
    'percent_used', v_percent_used,
    'alert_shown', v_alert_shown,
    'hard_blocked', v_hard_blocked
  );
end;
$function$;

-- RPC: get_transaction_status
-- Returns current transaction usage for display
create or replace function public.get_transaction_status(p_tenant_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $function$
  select jsonb_build_object(
    'plan', sysadmin.tenant_plan(p_tenant_id),
    'used', coalesce(tu.transaction_count, 0),
    'limit', pl.max_transactions_per_month,
    'percent_used', case
      when pl.max_transactions_per_month is null then 0
      else round(100.0 * coalesce(tu.transaction_count, 0) / pl.max_transactions_per_month, 1)
    end,
    'breakdown', jsonb_build_object(
      'invoices', coalesce(tu.invoice_count, 0),
      'pos', coalesce(tu.pos_count, 0),
      'payroll', coalesce(tu.payroll_count, 0),
      'receipts', coalesce(tu.receipt_count, 0)
    ),
    'this_month', date_trunc('month', now())::date,
    'can_proceed', case
      when pl.max_transactions_per_month is null then true
      else coalesce(tu.transaction_count, 0) < (pl.max_transactions_per_month * 1.1)
    end
  )
  from sysadmin.plan_limits pl
  left join sysadmin.transaction_usage tu on tu.tenant_id = p_tenant_id
    and tu.year_month = date_trunc('month', now())::date
  where pl.plan = sysadmin.tenant_plan(p_tenant_id);
$function$;

-- RPC: get_transaction_history
-- Get usage over last 3 months for analytics
create or replace function public.get_transaction_history(p_tenant_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $function$
  select jsonb_agg(
    jsonb_build_object(
      'month', tu.year_month,
      'total', tu.transaction_count,
      'invoices', tu.invoice_count,
      'pos', tu.pos_count,
      'payroll', tu.payroll_count,
      'receipts', tu.receipt_count,
      'limit', pl.max_transactions_per_month,
      'percent_used', case
        when pl.max_transactions_per_month is null then 0
        else round(100.0 * tu.transaction_count / pl.max_transactions_per_month, 1)
      end
    ) order by tu.year_month desc
  )
  from sysadmin.transaction_usage tu
  cross join sysadmin.plan_limits pl
  where tu.tenant_id = p_tenant_id
    and tu.year_month >= date_trunc('month', now())::date - interval '3 months'
    and pl.plan = sysadmin.tenant_plan(p_tenant_id)
  order by tu.year_month desc;
$function$;

-- RPC: get_transaction_cap_alerts
-- For alert system: find all tenants that need alerts
create or replace function sysadmin.get_transaction_cap_alerts()
returns table (
  tenant_id uuid,
  plan text,
  used integer,
  limit integer,
  percent_used numeric,
  alert_level text,
  email text
)
language sql stable security definer set search_path = ''
as $function$
  select
    tu.tenant_id,
    sysadmin.tenant_plan(tu.tenant_id),
    tu.transaction_count,
    pl.max_transactions_per_month,
    round(100.0 * tu.transaction_count / pl.max_transactions_per_month, 1),
    case
      when tu.transaction_count >= (pl.max_transactions_per_month * 1.1) then 'hard_block'
      when tu.transaction_count >= (pl.max_transactions_per_month * 0.95) then 'urgent'
      when tu.transaction_count >= (pl.max_transactions_per_month * 0.85) then 'warning'
      when tu.transaction_count >= (pl.max_transactions_per_month * 0.70) then 'info'
    end,
    t.email_domain
  from sysadmin.transaction_usage tu
  join public.tenants t on t.id = tu.tenant_id
  join sysadmin.plan_limits pl on pl.plan = sysadmin.tenant_plan(tu.tenant_id)
  where tu.year_month = date_trunc('month', now())::date
    and pl.max_transactions_per_month is not null
    and tu.transaction_count >= (pl.max_transactions_per_month * 0.70)
  order by tu.transaction_count desc;
$function$;

-- Audit log entry
select sysadmin.log('migration', 'transaction_metering', null,
  jsonb_build_object(
    'migration', '8701',
    'tables', array['sysadmin.transaction_usage'],
    'rpcs', array['public.increment_transaction_count', 'public.get_transaction_status',
                   'public.get_transaction_history', 'sysadmin.get_transaction_cap_alerts']
  )
);
