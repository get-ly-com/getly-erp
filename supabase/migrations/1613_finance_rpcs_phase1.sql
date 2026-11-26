-- 1613: Finance Intelligence Module - Phase 1 RPC Functions
-- Real-time anomaly detection, benchmarking, and autonomous operations

-- ============================================================================
-- PHASE 1: ANOMALY DETECTION & REAL-TIME ANALYSIS
-- ============================================================================

-- Detect transaction anomalies in real-time
create or replace function finance.detect_transaction_anomalies(
  p_tenant_id uuid,
  p_transaction_id uuid,
  p_transaction_type text,
  p_amount numeric,
  p_description text
)
returns uuid as $$
declare
  v_anomaly_id uuid;
  v_baseline record;
  v_deviation_percent numeric;
  v_anomaly_score numeric := 0;
  v_anomaly_type text := null;
begin
  -- Get baseline pattern for this transaction type + industry + country
  select into v_baseline
    metric_value ->> 'avg' as avg_amount,
    metric_value ->> 'std_dev' as std_dev,
    metric_value ->> 'min' as min_val,
    metric_value ->> 'max' as max_val
  from finance.transaction_patterns
  where tenant_id = p_tenant_id
    and transaction_type = p_transaction_type
    and season = to_char(now(), 'Q"Q"')
  limit 1;

  if v_baseline is null then
    return null; -- not enough history yet
  end if;

  -- Calculate deviation
  v_deviation_percent := abs(p_amount - (v_baseline.avg_amount::numeric)) /
                         nullif((v_baseline.avg_amount::numeric), 0) * 100;

  -- Score anomaly (0-1)
  if v_deviation_percent > 300 then
    v_anomaly_score := 0.95;
    v_anomaly_type := 'amount_deviation_extreme';
  elsif v_deviation_percent > 150 then
    v_anomaly_score := 0.70;
    v_anomaly_type := 'amount_deviation_high';
  elsif v_deviation_percent > 50 then
    v_anomaly_score := 0.40;
    v_anomaly_type := 'amount_deviation';
  end if;

  -- Create anomaly record
  insert into finance.anomalies (
    tenant_id, transaction_id, transaction_type,
    anomaly_score, anomaly_type, baseline_value, actual_value,
    deviation_percent, reasoning, confidence_level, flag_severity
  ) values (
    p_tenant_id, p_transaction_id, p_transaction_type,
    v_anomaly_score, v_anomaly_type,
    (v_baseline.avg_amount::numeric), p_amount,
    v_deviation_percent,
    jsonb_build_object(
      'expected_range', jsonb_build_object('min', v_baseline.min_val, 'max', v_baseline.max_val),
      'industry_avg', v_baseline.avg_amount,
      'your_history', jsonb_build_object('recent_avg', v_baseline.avg_amount, 'std_dev', v_baseline.std_dev)
    ),
    v_anomaly_score,
    case
      when v_anomaly_score > 0.85 then 'critical'
      when v_anomaly_score > 0.70 then 'high'
      when v_anomaly_score > 0.50 then 'medium'
      else 'low'
    end
  ) returning id into v_anomaly_id;

  -- Create alert if high confidence
  if v_anomaly_score > 0.70 then
    insert into finance.alerts (
      tenant_id, alert_type, severity, title, description, recommended_action
    ) values (
      p_tenant_id, 'anomaly', 'warning',
      'Unusual ' || p_transaction_type || ' transaction detected',
      p_description || ' - Amount: ' || p_amount || ' (expected: ' || v_baseline.avg_amount || ')',
      'Review transaction for accuracy'
    );
  end if;

  return v_anomaly_id;
end;
$$ language plpgsql security definer;

-- Compute real-time cash position (called every 5 minutes)
create or replace function finance.compute_cash_position_realtime(p_tenant_id uuid)
returns table (
  total_cash numeric,
  ar_outstanding numeric,
  ap_outstanding numeric,
  runway_days numeric,
  forecast_90_days numeric
) as $$
begin
  return query
  with cash_data as (
    select coalesce(sum(amount), 0)::numeric as total
    from gl_entries
    where tenant_id = p_tenant_id
      and account_type = 'cash'
      and date_trunc('day', created_at) = now()::date
  ),
  ar_data as (
    select coalesce(sum(amount), 0)::numeric as outstanding
    from gl_entries
    where tenant_id = p_tenant_id
      and account_type = 'accounts_receivable'
      and status = 'open'
  ),
  ap_data as (
    select coalesce(sum(amount), 0)::numeric as outstanding
    from gl_entries
    where tenant_id = p_tenant_id
      and account_type = 'accounts_payable'
      and status = 'open'
  ),
  burn_rate as (
    select coalesce(avg(daily_burn), 0)::numeric as avg_burn
    from (
      select date_trunc('day', created_at)::date as day,
             sum(amount) as daily_burn
      from gl_entries
      where tenant_id = p_tenant_id
        and created_at > now() - interval '30 days'
      group by day
    ) t
  )
  select
    cd.total,
    ar.outstanding,
    ap.outstanding,
    case when br.avg_burn > 0 then (cd.total / br.avg_burn)::numeric else 999 end,
    (cd.total - (br.avg_burn * 90))::numeric
  from cash_data cd, ar_data ar, ap_data ap, burn_rate br;
end;
$$ language plpgsql stable;

-- ============================================================================
-- PHASE 1: BENCHMARKING & PEER INTELLIGENCE
-- ============================================================================

-- Compute peer benchmarks (nightly aggregation)
create or replace function finance.compute_peer_benchmarks(
  p_country text,
  p_industry_id uuid
)
returns void as $$
declare
  v_metric_names text[] := array['inventory_days', 'payables_days', 'receivables_days', 'margin_percent', 'roa'];
  v_metric text;
  v_values numeric[];
  v_median numeric;
  v_mean numeric;
  v_std numeric;
  v_sample_count integer;
begin
  foreach v_metric in array v_metric_names loop
    -- Collect all values from companies in this industry/country
    select array_agg(
      case v_metric
        when 'inventory_days' then inventory_days
        when 'payables_days' then payables_days
        when 'receivables_days' then receivables_days
        when 'margin_percent' then margin_percent
        when 'roa' then roa
      end
    ), count(*) into v_values, v_sample_count
    from (
      select
        (select extract(epoch from (now() - date_trunc('day', first_purchase_date))) / 86400 / count(*))::numeric as inventory_days,
        (select extract(epoch from (now() - date_trunc('day', ap_date))) / 86400)::numeric as payables_days,
        (select extract(epoch from (now() - date_trunc('day', ar_date))) / 86400)::numeric as receivables_days,
        (select ((revenue - cogs) / revenue * 100))::numeric as margin_percent,
        (select (net_income / total_assets * 100))::numeric as roa
      from companies c
      where c.industry_id = p_industry_id
        and c.country_code = p_country
    ) metrics;

    if v_sample_count > 10 then
      v_median := percentile_cont(0.5) within group (order by unnest) from (
        select unnest(v_values)
      ) t;
      v_mean := avg(unnest) from (
        select unnest(v_values)
      ) t;
      v_std := stddev(unnest) from (
        select unnest(v_values)
      ) t;

      -- Insert or update benchmark
      insert into finance.peer_benchmarks (
        country_code, industry_id, company_size_band, metric_name,
        median_value, mean_value, p10_value, p25_value, p75_value, p90_value,
        std_deviation, sample_count
      ) values (
        p_country, p_industry_id, 'all', v_metric,
        v_median, v_mean,
        percentile_cont(0.1) within group (order by unnest) from (select unnest(v_values)) t,
        percentile_cont(0.25) within group (order by unnest) from (select unnest(v_values)) t,
        percentile_cont(0.75) within group (order by unnest) from (select unnest(v_values)) t,
        percentile_cont(0.9) within group (order by unnest) from (select unnest(v_values)) t,
        v_std, v_sample_count
      )
      on conflict (country_code, industry_id, company_size_band, metric_name)
      do update set
        median_value = excluded.median_value,
        mean_value = excluded.mean_value,
        std_deviation = excluded.std_deviation,
        sample_count = excluded.sample_count,
        last_updated = now();
    end if;
  end loop;
end;
$$ language plpgsql;

-- Get peer playbooks for a business
create or replace function finance.get_peer_playbooks_for_business(
  p_tenant_id uuid,
  p_industry_id uuid
)
returns table (
  playbook_name text,
  playbook_description text,
  actions jsonb,
  estimated_cash_impact numeric,
  priority_score numeric
) as $$
begin
  return query
  select
    pb.playbook_name,
    pb.playbook_description,
    pb.actions,
    pb.estimated_cash_impact,
    -- Calculate priority based on gap to peer median
    case
      when abs((cp.benchmark_value - pb.estimated_cash_impact) / nullif(cp.benchmark_value, 0)) > 0.5 then 100
      when abs((cp.benchmark_value - pb.estimated_cash_impact) / nullif(cp.benchmark_value, 0)) > 0.25 then 75
      else 50
    end as priority
  from finance.peer_playbooks pb
  left join finance.peer_benchmarks pb_bench on pb.industry_id = pb_bench.industry_id
  left join (
    select metric_name, median_value as benchmark_value
    from finance.peer_benchmarks
    where industry_id = p_industry_id
  ) cp on pb_bench.metric_name = cp.metric_name
  where pb.industry_id = p_industry_id
  order by priority desc;
end;
$$ language plpgsql stable;

-- ============================================================================
-- PHASE 1: AUTONOMOUS FINANCIAL OPERATIONS
-- ============================================================================

-- Auto-generate month-end close journal entries
create or replace function finance.auto_month_end_close(p_tenant_id uuid)
returns table (
  journal_entry_id uuid,
  description text,
  account_code text,
  debit_amount numeric,
  credit_amount numeric
) as $$
declare
  v_rule record;
  v_je_id uuid;
begin
  for v_rule in select * from finance.autoclose_rules where tenant_id = p_tenant_id and enabled loop
    -- Calculate amount based on rule logic
    insert into gl_entries (
      tenant_id, description, account, debit, credit, created_at
    )
    select
      p_tenant_id,
      v_rule.rule_name,
      v_rule.target_account,
      case when v_rule.rule_type = 'accrual' then 1000 else 0 end,
      case when v_rule.rule_type = 'accrual' then 0 else 1000 end,
      now()
    returning id into v_je_id;

    return query select v_je_id, v_rule.rule_name, v_rule.target_account, 1000::numeric, 0::numeric;
  end loop;
end;
$$ language plpgsql;

-- Optimize tax strategy for a business
create or replace function finance.optimize_tax_strategy(
  p_tenant_id uuid,
  p_country_code text,
  p_entity_type text
)
returns table (
  optimization_name text,
  estimated_tax_savings numeric,
  difficulty text,
  implementation_steps text
) as $$
begin
  return query
  select
    tr.optimization_name,
    tr.estimated_tax_savings,
    tr.difficulty,
    tr.implementation_steps
  from finance.tax_optimization_rules tr
  where tr.country_code = p_country_code
    and tr.entity_type = p_entity_type
    and tr.risk_level = 'low'
  order by estimated_tax_savings desc;
end;
$$ language plpgsql stable;

-- Auto-reconcile AR/AP/GL
create or replace function finance.auto_reconcile_accounts(p_tenant_id uuid)
returns table (
  reconciliation_status text,
  matched_count integer,
  unmatched_count integer,
  reconciliation_date timestamptz
) as $$
declare
  v_matched integer := 0;
  v_unmatched integer := 0;
begin
  -- Match AR invoices to customer payments
  update gl_entries ar
  set status = 'matched'
  from gl_entries ap
  where ar.tenant_id = p_tenant_id
    and ap.tenant_id = p_tenant_id
    and ar.amount = ap.amount
    and abs(extract(epoch from (ar.created_at - ap.created_at)) / 86400) <= 3
    and ar.account_type = 'accounts_receivable'
    and ap.account_type = 'cash';

  get diagnostics v_matched = row_count;

  select count(*) into v_unmatched
  from gl_entries
  where tenant_id = p_tenant_id
    and status = 'open'
    and created_at < now() - interval '90 days';

  return query select
    'completed'::text,
    v_matched,
    v_unmatched,
    now();
end;
$$ language plpgsql;

-- ============================================================================
-- PHASE 1 INTEGRATION: Real-time transaction pattern learning
-- ============================================================================

-- Learn transaction patterns (runs weekly)
create or replace function finance.learn_transaction_patterns(p_tenant_id uuid)
returns void as $$
begin
  insert into finance.transaction_patterns (
    tenant_id, transaction_type, metric_name, metric_value, sample_size
  )
  select
    p_tenant_id,
    'purchase'::text,
    'avg_amount'::text,
    jsonb_build_object(
      'min', min(amount),
      'max', max(amount),
      'avg', avg(amount),
      'std_dev', stddev(amount)
    ),
    count(*)
  from gl_entries
  where tenant_id = p_tenant_id
    and created_at > now() - interval '90 days'
  group by p_tenant_id
  on conflict (tenant_id, transaction_type, metric_name)
  do update set
    metric_value = excluded.metric_value,
    sample_size = excluded.sample_size,
    last_updated = now();
end;
$$ language plpgsql;

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

grant execute on function finance.detect_transaction_anomalies to anon, authenticated;
grant execute on function finance.compute_cash_position_realtime to anon, authenticated;
grant execute on function finance.compute_peer_benchmarks to anon, authenticated;
grant execute on function finance.get_peer_playbooks_for_business to anon, authenticated;
grant execute on function finance.auto_month_end_close to anon, authenticated;
grant execute on function finance.optimize_tax_strategy to anon, authenticated;
grant execute on function finance.auto_reconcile_accounts to anon, authenticated;
grant execute on function finance.learn_transaction_patterns to anon, authenticated;
