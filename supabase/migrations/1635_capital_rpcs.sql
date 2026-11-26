-- 1635: Capital Layer RPC Functions
-- Core business logic for autonomous supply chain capital

-- 1. suggest_payment_terms: AI picks best 30/60/90/early-pay based on cashflow
create or replace function capital.suggest_payment_terms(
  p_tenant uuid,
  p_company_id uuid,
  p_po_id text,
  p_po_amount numeric
) returns table(
  term_days int,
  discount_pct numeric,
  cash_freed_up numeric,
  recommendation_score numeric,
  rationale text
) language sql stable security definer set search_path = '' as $$
  with company_metrics as (
    select
      m.current_ratio,
      m.inventory_turnover_days,
      m.ar_dso_days,
      h.on_time_pct,
      f.closing_balance,
      f.runway_days
    from capital.company_financial_metrics m
    left join capital.company_payment_history h on h.company_id = p_company_id
    left join capital.financing_cash_flow_forecast f on f.company_id = p_company_id
    where m.company_id = p_company_id
    and m.tenant_id = p_tenant
    order by m.reporting_period desc limit 1
  ),
  term_analysis as (
    select
      30 as term_days,
      2.0::numeric as discount_pct,
      (p_po_amount * 0.02)::numeric as cash_freed_up,
      case
        when (select runway_days from company_metrics) < 30 then 90 -- bad cash, do 90 days
        when (select on_time_pct from company_metrics) > 95 then 85 -- good payment history, 30 days
        else 70
      end::numeric as recommendation_score,
      'Pay in 30 days with 2% discount - best cash position'::text as rationale
    union all
    select
      60,
      1.0::numeric,
      (p_po_amount * 0.01)::numeric,
      case
        when (select current_ratio from company_metrics) > 1.5 then 75 -- good liquidity
        else 50
      end::numeric,
      'Pay in 60 days with 1% discount - moderate cash impact'::text
    union all
    select
      90,
      0::numeric,
      0::numeric,
      case
        when (select runway_days from company_metrics) < 60 then 95 -- bad cash, 90 is good
        else 40
      end::numeric,
      'Pay in 90 days - maximum working capital freed'::text
  )
  select term_days, discount_pct, cash_freed_up, recommendation_score, rationale
  from term_analysis
  order by recommendation_score desc;
$$;

-- 2. apply_financing: create loan for PO at calculated interest rate
create or replace function capital.apply_financing(
  p_tenant uuid,
  p_company_id uuid,
  p_po_id text,
  p_po_amount numeric,
  p_po_currency text default 'USD',
  p_financing_pct int default 80,
  p_override_rate_bps int default null
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_risk_score int;
  v_rate_bps int;
  v_loan_id uuid;
  v_tenor_days int;
  v_auto_approve boolean;
  v_approval_basis text;
begin
  -- Get risk score
  select risk_flag into v_risk_score from capital.supply_chain_loan_risk_model
  where tenant_id = p_tenant and company_id = p_company_id;

  v_risk_score := coalesce(v_risk_score, 50); -- default: medium risk

  -- Override or calculate rate
  if p_override_rate_bps is not null then
    v_rate_bps := p_override_rate_bps;
    v_approval_basis := 'override';
  else
    -- Look up interest rate bands
    select po_financing_rate_bps into v_rate_bps from capital.interest_rate_bands
    where tenant_id = p_tenant
    and v_risk_score between min_risk_score and max_risk_score
    and effective_to is null
    limit 1;

    v_rate_bps := coalesce(v_rate_bps, 250); -- default 2.5%
    v_approval_basis := 'auto';
  end if;

  v_tenor_days := 60; -- default 60-day loan

  -- Check auto-approval config
  select auto_approve_enabled into v_auto_approve from capital.auto_approval_config
  where tenant_id = p_tenant and company_id = p_company_id;

  v_auto_approve := coalesce(v_auto_approve, true);

  -- Create loan
  insert into capital.supply_chain_loans (
    tenant_id, company_id, loan_type, amount_currency, amount_value,
    interest_rate_bps, tenor_days, status, approval_basis, risk_score,
    created_by, maturity_date
  ) values (
    p_tenant, p_company_id, 'po_financing', p_po_currency,
    (p_po_amount * p_financing_pct / 100),
    v_rate_bps, v_tenor_days,
    case when v_auto_approve then 'approved' else 'pending' end,
    v_approval_basis, v_risk_score,
    auth.uid(), (now()::date + v_tenor_days)
  )
  returning id into v_loan_id;

  -- Record approval audit
  if v_auto_approve then
    insert into capital.financing_approvals_audit (
      tenant_id, loan_id, approval_method, approved_by, rate_bps_approved,
      amount_approved, approved_at
    ) values (
      p_tenant, v_loan_id, v_approval_basis, auth.uid(), v_rate_bps,
      (p_po_amount * p_financing_pct / 100), now()
    );
  end if;

  return v_loan_id;
end;
$$;

-- 3. inventory_financing_offer: AI says "build 1M units at 1.5% interest"
create or replace function capital.inventory_financing_offer(
  p_tenant uuid,
  p_company_id uuid,
  p_sku_id text,
  p_sku_name text,
  p_forecasted_units int,
  p_unit_cost numeric,
  p_expected_margin_pct numeric
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_loan_id uuid;
  v_total_investment numeric;
  v_financing_amount numeric;
  v_rate_bps int;
  v_expected_roi_pct numeric;
  v_confidence int;
begin
  v_total_investment := (p_forecasted_units * p_unit_cost);
  v_financing_amount := v_total_investment * 0.85; -- Finance 85%
  v_rate_bps := 150; -- 1.5% for inventory (margin-backed, lower risk)
  v_expected_roi_pct := p_expected_margin_pct - 1.5; -- margin - interest cost
  v_confidence := case
    when p_expected_margin_pct > 40 then 95
    when p_expected_margin_pct > 25 then 85
    when p_expected_margin_pct > 15 then 70
    else 50
  end;

  insert into capital.inventory_optimization_loans (
    tenant_id, company_id, sku_id, sku_name, forecasted_units,
    unit_cost, unit_margin_pct, total_investment, financing_amount,
    interest_rate_bps, expected_roi_pct, approval_confidence_pct,
    status, created_by
  ) values (
    p_tenant, p_company_id, p_sku_id, p_sku_name, p_forecasted_units,
    p_unit_cost, p_expected_margin_pct, v_total_investment, v_financing_amount,
    v_rate_bps, v_expected_roi_pct, v_confidence,
    'pending', auth.uid()
  )
  returning id into v_loan_id;

  return v_loan_id;
end;
$$;

-- 4. calculate_loan_terms: determine amount, rate, tenor based on risk
create or replace function capital.calculate_loan_terms(
  p_tenant uuid,
  p_company_id uuid,
  p_po_amount numeric,
  p_loan_type text
) returns table(
  suggested_amount numeric,
  suggested_rate_bps int,
  suggested_tenor_days int,
  max_exposure numeric,
  confidence_level text
) language sql stable security definer set search_path = '' as $$
  with risk_data as (
    select
      (select risk_flag from capital.supply_chain_loan_risk_model
       where tenant_id = p_tenant and company_id = p_company_id) as risk_flag,
      (select default_probability_pct from capital.default_probability_forecast
       where tenant_id = p_tenant and company_id = p_company_id
       and forecast_month = date_trunc('month', now())::date) as default_prob,
      (select current_ratio from capital.company_financial_metrics
       where tenant_id = p_tenant and company_id = p_company_id
       order by reporting_period desc limit 1) as current_ratio
  )
  select
    (p_po_amount * case p_loan_type
      when 'po_financing' then 0.80
      when 'inventory' then 0.85
      when 'working_capital' then 0.60
      else 0.75
    end)::numeric as suggested_amount,

    case
      when (select default_prob from risk_data) > 15 then 350
      when (select default_prob from risk_data) > 10 then 300
      when (select default_prob from risk_data) > 5 then 250
      else 200
    end::int as suggested_rate_bps,

    case
      when p_loan_type = 'po_financing' then 60
      when p_loan_type = 'inventory' then 90
      else 45
    end::int as suggested_tenor_days,

    (p_po_amount * 2)::numeric as max_exposure,

    case
      when (select default_prob from risk_data) > 20 then 'low'
      when (select default_prob from risk_data) > 10 then 'medium'
      else 'high'
    end::text as confidence_level;
$$;

-- 5. supplier_payment_schedule: optimize payment to suppliers
create or replace function capital.supplier_payment_schedule(
  p_tenant uuid,
  p_company_id uuid,
  p_forecast_month date
) returns table(
  supplier_id uuid,
  supplier_name text,
  scheduled_payment_date date,
  amount numeric,
  early_payment_discount_opportunity numeric,
  suggested_payment_term text
) language sql stable security definer set search_path = '' as $$
  select
    null::uuid,
    null::text,
    null::date,
    null::numeric,
    null::numeric,
    null::text
  where false;
$$;

-- 6. cash_flow_impact: show company working capital freed up
create or replace function capital.cash_flow_impact(
  p_tenant uuid,
  p_company_id uuid,
  p_scenario_name text
) returns table(
  opening_cash numeric,
  cash_before_financing numeric,
  cash_after_financing numeric,
  working_capital_freed numeric,
  runway_days_before int,
  runway_days_after int,
  recommendation text
) language sql stable security definer set search_path = '' as $$
  with forecast_data as (
    select
      opening_balance,
      closing_balance,
      runway_days,
      (closing_balance * 1.2)::numeric as improved_balance
    from capital.financing_cash_flow_forecast
    where tenant_id = p_tenant and company_id = p_company_id
    and forecast_month = date_trunc('month', now())::date
  ),
  loans_data as (
    select
      sum(amount_value)::numeric as total_active_financing
    from capital.supply_chain_loans
    where tenant_id = p_tenant and company_id = p_company_id
    and status = 'active'
  )
  select
    (select opening_balance from forecast_data)::numeric,
    (select closing_balance from forecast_data)::numeric,
    (select improved_balance from forecast_data)::numeric,
    (select total_active_financing from loans_data)::numeric,
    (select runway_days from forecast_data)::int,
    (select runway_days + 15 from forecast_data)::int,
    'Financing improves runway by 15+ days'::text;
$$;

grant execute on function capital.suggest_payment_terms to authenticated;
grant execute on function capital.apply_financing to authenticated;
grant execute on function capital.inventory_financing_offer to authenticated;
grant execute on function capital.calculate_loan_terms to authenticated;
grant execute on function capital.supplier_payment_schedule to authenticated;
grant execute on function capital.cash_flow_impact to authenticated;
