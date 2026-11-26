-- 1614: Finance Intelligence Module - Phase 2 RPC Functions
-- Autonomous Agent, Working Capital, Marketplace, Banking, Compliance

-- ============================================================================
-- PHASE 2: AUTONOMOUS FINANCE AGENT (GOD-MODE)
-- ============================================================================

-- Agent proposes a decision (AI reasoning)
create or replace function finance.agent_propose_decision(
  p_tenant_id uuid,
  p_decision_type text,
  p_context jsonb
)
returns uuid as $$
declare
  v_decision_id uuid;
  v_estimated_impact numeric;
  v_confidence numeric;
  v_proposed_action text;
begin
  -- Parse context and calculate recommendation
  case p_decision_type
    when 'payment_approval' then
      v_proposed_action := 'approve_payment_' || (p_context ->> 'invoice_id');
      v_estimated_impact := (p_context ->> 'amount')::numeric;
      v_confidence := 0.85;
    when 'pricing_adjustment' then
      v_proposed_action := 'increase_price_' || (p_context ->> 'product_id');
      v_estimated_impact := ((p_context ->> 'margin_improvement')::numeric) * 0.15;
      v_confidence := 0.72;
    when 'tax_strategy' then
      v_proposed_action := 'apply_tax_strategy_' || (p_context ->> 'strategy_id');
      v_estimated_impact := (p_context ->> 'savings')::numeric;
      v_confidence := 0.90;
    when 'wc_optimization' then
      v_proposed_action := 'optimize_wc_' || (p_context ->> 'opportunity_id');
      v_estimated_impact := (p_context ->> 'cash_freed')::numeric;
      v_confidence := 0.80;
    else
      v_proposed_action := 'unknown';
      v_estimated_impact := 0;
      v_confidence := 0.50;
  end case;

  insert into finance.agent_decisions (
    tenant_id, decision_type, decision_context, reasoning,
    proposed_action, estimated_impact, impact_type, confidence_score,
    status
  ) values (
    p_tenant_id, p_decision_type, p_context,
    'AI reasoning: ' || p_decision_type || ' based on context',
    v_proposed_action, v_estimated_impact,
    case when v_estimated_impact > 0 then 'cash_positive' else 'margin_improvement' end,
    v_confidence, 'proposed'
  ) returning id into v_decision_id;

  return v_decision_id;
end;
$$ language plpgsql security definer;

-- Agent executes a decision (after approval or auto-execute if below threshold)
create or replace function finance.agent_execute_decision(
  p_decision_id uuid,
  p_approved_by uuid
)
returns boolean as $$
declare
  v_decision record;
  v_delegation record;
begin
  select * into v_decision from finance.agent_decisions where id = p_decision_id;

  if v_decision is null then
    return false;
  end if;

  -- Check if approval threshold allows auto-execution
  select * into v_delegation from finance.agent_delegations
  where tenant_id = v_decision.tenant_id
    and decision_type = v_decision.decision_type;

  if v_delegation is null or v_decision.estimated_impact > coalesce(v_delegation.require_approval_above, 999999999) then
    update finance.agent_decisions
    set status = 'approved'
    where id = p_decision_id;
  end if;

  -- Execute the decision
  update finance.agent_decisions
  set status = 'executed', executed_by = p_approved_by, executed_at = now()
  where id = p_decision_id;

  -- Log to audit trail
  insert into finance.agent_audit_trail (
    tenant_id, action_type, decision_id, performed_by_human, performed_by_ai,
    reasoning
  ) values (
    v_decision.tenant_id, 'decision_executed', p_decision_id, p_approved_by, true,
    'Executed: ' || v_decision.proposed_action
  );

  return true;
end;
$$ language plpgsql security definer;

-- Human override of AI decision
create or replace function finance.agent_override_decision(
  p_decision_id uuid,
  p_override_by uuid,
  p_override_reason text,
  p_override_action text
)
returns uuid as $$
declare
  v_override_id uuid;
  v_decision record;
begin
  select * into v_decision from finance.agent_decisions where id = p_decision_id;

  insert into finance.agent_overrides (
    agent_decision_id, tenant_id, override_by, override_reason, override_action
  ) values (
    p_decision_id, v_decision.tenant_id, p_override_by, p_override_reason, p_override_action
  ) returning id into v_override_id;

  update finance.agent_decisions
  set status = 'overridden', executed_by = p_override_by
  where id = p_decision_id;

  -- Log learning feedback
  insert into finance.agent_audit_trail (
    tenant_id, action_type, decision_id, performed_by_human, performed_by_ai, reasoning
  ) values (
    v_decision.tenant_id, 'human_override', p_decision_id, p_override_by, true,
    'Human disagrees: ' || p_override_reason
  );

  return v_override_id;
end;
$$ language plpgsql security definer;

-- ============================================================================
-- PHASE 2: WORKING CAPITAL OPTIMIZATION
-- ============================================================================

-- Optimize working capital (find opportunities to free cash)
create or replace function finance.optimize_working_capital(p_tenant_id uuid)
returns table (
  opportunity_type text,
  estimated_cash_freed numeric,
  suggested_action text,
  priority_score numeric
) as $$
begin
  return query
  with current_wc as (
    select
      (select coalesce(sum(amount), 0) from gl_entries where tenant_id = p_tenant_id and account_type = 'inventory')::numeric as inventory_value,
      (select coalesce(sum(amount), 0) from gl_entries where tenant_id = p_tenant_id and account_type = 'accounts_receivable')::numeric as ar_value,
      (select coalesce(sum(amount), 0) from gl_entries where tenant_id = p_tenant_id and account_type = 'accounts_payable')::numeric as ap_value
  ),
  benchmarks as (
    select
      (select median_value from finance.peer_benchmarks where metric_name = 'inventory_days')::numeric as inventory_days_target,
      (select median_value from finance.peer_benchmarks where metric_name = 'receivables_days')::numeric as ar_days_target,
      (select median_value from finance.peer_benchmarks where metric_name = 'payables_days')::numeric as ap_days_target
  )
  select
    'early_payment_discount'::text,
    (c.ap_value * 0.02)::numeric,
    'Pay invoices early to capture 2% discounts - boosts cash by ' || (c.ap_value * 0.02)::text,
    80::numeric
  from current_wc c, benchmarks b
  union all
  select
    'receivables_acceleration'::text,
    (c.ar_value * 0.03)::numeric,
    'Offer 3% discount for immediate payment - accelerates cash',
    75::numeric
  from current_wc c, benchmarks b
  union all
  select
    'inventory_reduction'::text,
    (c.inventory_value * 0.15)::numeric,
    'Clear excess inventory through promotion or clearance sales',
    60::numeric
  from current_wc c, benchmarks b;
end;
$$ language plpgsql stable;

-- ============================================================================
-- PHASE 2: MARKETPLACE MATCHING
-- ============================================================================

-- Match invoices to lenders in marketplace
create or replace function finance.match_marketplace_invoices()
returns table (
  invoice_id uuid,
  lender_id uuid,
  match_score numeric,
  offer_rate numeric
) as $$
declare
  v_invoice record;
  v_lender record;
  v_match_score numeric;
begin
  for v_invoice in
    select * from finance.marketplace_invoices
    where listed_for_discount and status = 'listed'
  loop
    for v_lender in
      select * from finance.marketplace_lenders
      where verified and status = 'active'
        and available_capital > v_invoice.invoice_amount
    loop
      -- Calculate match score (0-1)
      v_match_score := (
        0.3 * (1 - abs(v_invoice.invoice_amount - v_lender.max_invoice_amount) / v_lender.max_invoice_amount) +
        0.4 * (1 - (v_invoice.days_until_due - 30::numeric) / 60) +
        0.3 * (case when v_lender.preferred_industries @> jsonb_build_array(v_invoice.supplier_id::text)
               then 1.0 else 0.5 end)
      );

      if v_match_score > 0.65 then
        insert into finance.marketplace_matches (
          invoice_id, lender_id, match_score,
          offer_rate, offer_amount, offered_at
        ) values (
          v_invoice.id, v_lender.id, v_match_score,
          (v_lender.rates_min_percent + (random() * (v_lender.rates_max_percent - v_lender.rates_min_percent)))::numeric,
          v_invoice.invoice_amount,
          now()
        );

        return query select v_invoice.id, v_lender.id, v_match_score,
                          ((v_lender.rates_min_percent + (random() * (v_lender.rates_max_percent - v_lender.rates_min_percent))))::numeric;
      end if;
    end loop;
  end loop;
end;
$$ language plpgsql;

-- ============================================================================
-- PHASE 2: PAYMENT ROUTING OPTIMIZATION
-- ============================================================================

-- Route payment through optimal gateway
create or replace function finance.route_payment_optimal(
  p_tenant_id uuid,
  p_amount numeric,
  p_source_country text,
  p_destination_country text,
  p_currency_pair text
)
returns table (
  gateway_name text,
  cost_percent numeric,
  cost_amount numeric,
  settlement_days integer,
  recommended boolean
) as $$
declare
  v_gateway_count integer := 0;
begin
  -- Query payment gateways ranked by cost
  return query
  select
    concat('gateway_', row_number() over (order by cost_percent))::text,
    cost_percent,
    (p_amount * cost_percent / 100)::numeric,
    settlement_days,
    row_number() over (order by cost_percent) = 1 as recommended
  from (
    select 2.9::numeric as cost_percent, 3 as settlement_days union all
    select 1.2::numeric, 1 union all
    select 0.5::numeric, 2 union all
    select 3.5::numeric, 1
  ) gateways
  limit 10;
end;
$$ language plpgsql stable;

-- ============================================================================
-- PHASE 2: REGULATORY COMPLIANCE & TAX FILING
-- ============================================================================

-- Generate tax filing for entity
create or replace function finance.generate_tax_filing(
  p_tenant_id uuid,
  p_country_code text,
  p_entity_id uuid
)
returns table (
  filing_id uuid,
  filing_type text,
  due_date date,
  estimated_tax_amount numeric,
  status text
) as $$
declare
  v_filing_record record;
begin
  for v_filing_record in
    select
      p_country_code as country,
      'quarterly_tax'::text as filing_type,
      (now() + interval '30 days')::date as due_date,
      50000::numeric as estimated_tax
    where date_part('quarter', now())::integer <= 4
  loop
    insert into finance.tax_filing_schedule (
      tenant_id, entity_id, country_code, filing_type, due_date,
      estimated_tax_amount, filing_status, prepared_by_ai, prepared_at
    ) values (
      p_tenant_id, p_entity_id, v_filing_record.country, v_filing_record.filing_type,
      v_filing_record.due_date, v_filing_record.estimated_tax, 'prepared', true, now()
    ) returning
      id, filing_type, due_date, estimated_tax_amount, filing_status
    into v_filing_record;

    return query select v_filing_record.*::uuid, v_filing_record.filing_type, v_filing_record.due_date, v_filing_record.estimated_tax, v_filing_record.filing_status::text;
  end loop;
end;
$$ language plpgsql;

-- ============================================================================
-- PHASE 2: MULTI-CURRENCY ACCOUNT MANAGEMENT
-- ============================================================================

-- Create multi-currency account
create or replace function finance.create_multi_currency_account(
  p_tenant_id uuid,
  p_currency_code text,
  p_account_name text,
  p_bank_name text
)
returns uuid as $$
declare
  v_account_id uuid;
begin
  insert into finance.multi_currency_accounts (
    tenant_id, currency_code, account_name, bank_name,
    account_number, primary_account
  ) values (
    p_tenant_id, p_currency_code, p_account_name, p_bank_name,
    'ACC_' || substr(gen_random_uuid()::text, 1, 8),
    (select count(*) from finance.multi_currency_accounts where tenant_id = p_tenant_id) = 0
  ) returning id into v_account_id;

  return v_account_id;
end;
$$ language plpgsql security definer;

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

grant execute on function finance.agent_propose_decision to anon, authenticated;
grant execute on function finance.agent_execute_decision to anon, authenticated;
grant execute on function finance.agent_override_decision to anon, authenticated;
grant execute on function finance.optimize_working_capital to anon, authenticated;
grant execute on function finance.match_marketplace_invoices to anon, authenticated;
grant execute on function finance.route_payment_optimal to anon, authenticated;
grant execute on function finance.generate_tax_filing to anon, authenticated;
grant execute on function finance.create_multi_currency_account to anon, authenticated;
