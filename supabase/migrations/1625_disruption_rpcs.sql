-- 1625: Disruption Engine RPC Functions
-- Core business logic for geopolitical, weather, supplier health, and demand forecasting

create or replace function disruption.predict_supply_break(
  p_tenant uuid,
  p_supplier_id uuid,
  p_days_ahead int default 60
) returns jsonb language plpgsql stable as $$
declare
  v_supplier_risk_score numeric;
  v_geo_risk numeric;
  v_health_signals jsonb;
  v_forecast_impact numeric;
  v_break_probability numeric;
  v_recommendation text;
begin
  -- Aggregate supplier risk from multiple sources
  select coalesce(avg(score), 0) into v_supplier_risk_score
    from disruption.supplier_health_signals
   where supplier_id = p_supplier_id
     and tenant_id = p_tenant
     and detected_at > now() - interval '30 days';

  -- Get geopolitical risk for supplier's country (would need country resolution)
  select coalesce(avg(overall_risk_score), 0) into v_geo_risk
    from disruption.geopolitical_risk_index
   where watch_list = true limit 10; -- simplified

  -- Collect recent health signals
  select jsonb_agg(jsonb_build_object('type', signal_type, 'score', score))
    into v_health_signals
    from disruption.supplier_health_signals
   where supplier_id = p_supplier_id
     and tenant_id = p_tenant
     and detected_at > now() - interval '30 days'
   limit 10;

  -- Calculate composite break probability
  v_break_probability := (v_supplier_risk_score * 0.4 + v_geo_risk * 0.3) / 100.0;

  if v_break_probability > 0.7 then
    v_recommendation := 'CRITICAL: Diversify supplier immediately';
  elsif v_break_probability > 0.5 then
    v_recommendation := 'HIGH: Begin alternative sourcing discussions';
  elsif v_break_probability > 0.3 then
    v_recommendation := 'MEDIUM: Monitor closely, build safety stock';
  else
    v_recommendation := 'LOW: Continue normal monitoring';
  end if;

  return jsonb_build_object(
    'break_probability', round(v_break_probability * 100, 1),
    'days_ahead', p_days_ahead,
    'supplier_risk_score', round(v_supplier_risk_score, 1),
    'geopolitical_risk', round(v_geo_risk, 1),
    'health_signals', v_health_signals,
    'recommendation', v_recommendation,
    'calculated_at', now()
  );
end $$;

create or replace function disruption.geopolitical_risk_score(p_country_code text)
returns numeric language plpgsql stable as $$
declare v_score numeric;
begin
  select overall_risk_score into v_score
    from disruption.geopolitical_risk_index
   where country_code = p_country_code;

  return coalesce(v_score, 25); -- default moderate if not found
end $$;

create or replace function disruption.weather_impact_assessment(
  p_port_code text,
  p_days_ahead int default 14
) returns jsonb language plpgsql stable as $$
declare
  v_active_weather jsonb;
  v_port_operations text;
  v_estimated_delay_hours numeric;
  v_alternative_ports text[];
begin
  -- Check for active weather events affecting this port
  select jsonb_agg(jsonb_build_object(
      'event_type', event_type,
      'severity', severity_level,
      'status', current_status,
      'expected_duration_hours', expected_duration_hours
    ))
    into v_active_weather
    from disruption.weather_events w
   where affected_zones @> (
      select jsonb_agg(id)::text[]
        from disruption.weather_zones
       where key_ports @> array[p_port_code]
      )
     and expected_impact_end > now();

  -- Get port operational status
  select shipping_forecast into v_port_operations
    from disruption.port_status
   where port_code = p_port_code
   order by last_updated desc limit 1;

  -- Estimate delay
  v_estimated_delay_hours := case
    when v_port_operations = 'closed' then 72
    when v_port_operations = 'strikes' then 48
    when v_port_operations = 'congested' then 24
    else 0
  end;

  return jsonb_build_object(
    'port_code', p_port_code,
    'operational_status', coalesce(v_port_operations, 'normal'),
    'active_weather_events', coalesce(v_active_weather, '[]'::jsonb),
    'estimated_delay_hours', v_estimated_delay_hours,
    'forecast_window_days', p_days_ahead,
    'assessment_at', now()
  );
end $$;

create or replace function disruption.demand_forecast(
  p_tenant uuid,
  p_industry_code text,
  p_country_code text,
  p_days_ahead int default 30
) returns jsonb language plpgsql stable as $$
declare
  v_forecast record;
  v_demand_pattern record;
  v_anomalies int;
begin
  -- Get latest forecast for this combination
  select * into v_forecast
    from disruption.ml_demand_forecasts
   where tenant_id = p_tenant
     and industry_code = p_industry_code
     and country_code = p_country_code
     and forecast_period = case
       when p_days_ahead <= 7 then '7_days'
       when p_days_ahead <= 14 then '14_days'
       when p_days_ahead <= 30 then '30_days'
       when p_days_ahead <= 60 then '60_days'
       else '90_days'
     end
   order by generated_at desc limit 1;

  -- Get demand patterns for context
  select * into v_demand_pattern
    from disruption.demand_patterns
   where industry_code = p_industry_code
     and country_code = p_country_code
   order by last_updated desc limit 1;

  -- Count recent anomalies
  select count(*) into v_anomalies
    from disruption.demand_anomalies
   where industry_code = p_industry_code
     and country_code = p_country_code
     and resolved = false
     and detected_on > now()::date - interval '30 days';

  if v_forecast is null then
    return jsonb_build_object(
      'status', 'no_forecast',
      'message', 'No recent forecast available. Data may be insufficient.',
      'requested_at', now()
    );
  end if;

  return jsonb_build_object(
    'industry_code', v_forecast.industry_code,
    'country_code', v_forecast.country_code,
    'forecast_date', v_forecast.forecast_date,
    'forecasted_orders', v_forecast.forecasted_order_count,
    'forecasted_avg_value', round(v_forecast.forecasted_avg_order_value, 2),
    'forecasted_total_usd', round(v_forecast.forecasted_total_volume_usd, 2),
    'confidence_level', round(v_forecast.confidence_level * 100, 1),
    'historical_accuracy_mape_pct', round(v_forecast.mape_on_similar_periods_pct, 1),
    'seasonal_adjustment_pct', round(coalesce(v_forecast.seasonal_adjustment_pct, 0), 1),
    'trend_adjustment_pct', round(coalesce(v_forecast.trend_adjustment_pct, 0), 1),
    'disruption_impact_pct', round(coalesce(v_forecast.disruption_impact_pct, 0), 1),
    'active_anomalies', v_anomalies,
    'generated_at', v_forecast.generated_at,
    'requested_at', now()
  );
end $$;

create or replace function disruption.suggest_alternate_routing(
  p_tenant uuid,
  p_po_id uuid,
  p_original_supplier_id uuid
) returns jsonb language plpgsql stable as $$
declare
  v_disruption_events jsonb;
  v_supplier_health jsonb;
  v_suggested_suppliers jsonb;
  v_routing_options jsonb array;
begin
  -- Get active disruptions affecting original supplier
  select jsonb_agg(jsonb_build_object(
      'event_id', id,
      'type', event_type,
      'severity', severity,
      'impact_pct', impact_estimate_pct
    ))
    into v_disruption_events
    from disruption.events
   where tenant_id = p_tenant
     and p_original_supplier_id = any(affected_suppliers)
     and severity in ('high', 'critical')
   limit 5;

  -- Get supplier health signals
  select jsonb_agg(jsonb_build_object(
      'signal_type', signal_type,
      'score', score,
      'confidence', confidence
    ))
    into v_supplier_health
    from disruption.supplier_health_signals
   where tenant_id = p_tenant
     and supplier_id = p_original_supplier_id
     and detected_at > now() - interval '14 days'
   limit 5;

  return jsonb_build_object(
    'po_id', p_po_id,
    'original_supplier_id', p_original_supplier_id,
    'disruption_events', coalesce(v_disruption_events, '[]'::jsonb),
    'supplier_health_signals', coalesce(v_supplier_health, '[]'::jsonb),
    'routing_recommendation', case
      when v_disruption_events is not null then 'URGENT: Reroute immediately'
      when v_supplier_health is not null then 'Consider alternative suppliers'
      else 'Continue with current supplier'
    end,
    'suggested_at', now()
  );
end $$;

create or replace function disruption.auto_reroute_check(
  p_tenant uuid,
  p_po_id uuid,
  p_supplier_id uuid
) returns table(
  should_reroute boolean,
  reason text,
  confidence_pct numeric,
  recommendation jsonb
) language plpgsql stable as $$
declare
  v_disruption_count int;
  v_health_risk numeric;
  v_should_reroute boolean := false;
  v_reason text := 'No issues detected';
  v_confidence numeric := 0;
begin
  -- Check for active disruptions
  select count(*) into v_disruption_count
    from disruption.events
   where tenant_id = p_tenant
     and p_supplier_id = any(affected_suppliers)
     and severity in ('high', 'critical')
     and impact_end_date > now()::date;

  if v_disruption_count > 0 then
    v_should_reroute := true;
    v_reason := 'Critical disruption event detected';
    v_confidence := 95;
  end if;

  -- Check supplier health
  select coalesce(avg(score), 0) into v_health_risk
    from disruption.supplier_health_signals
   where supplier_id = p_supplier_id
     and tenant_id = p_tenant
     and detected_at > now() - interval '7 days';

  if v_health_risk > 70 then
    v_should_reroute := true;
    v_reason := 'High supplier health risk detected';
    v_confidence := 85;
  end if;

  return query select
    v_should_reroute,
    v_reason,
    v_confidence,
    jsonb_build_object(
      'check_time', now(),
      'disruption_events_count', v_disruption_count,
      'supplier_health_risk_score', round(v_health_risk, 1)
    );
end $$;

-- Grant execute to authenticated users
grant execute on function disruption.predict_supply_break(uuid, uuid, int) to authenticated;
grant execute on function disruption.geopolitical_risk_score(text) to authenticated;
grant execute on function disruption.weather_impact_assessment(text, int) to authenticated;
grant execute on function disruption.demand_forecast(uuid, text, text, int) to authenticated;
grant execute on function disruption.suggest_alternate_routing(uuid, uuid, uuid) to authenticated;
grant execute on function disruption.auto_reroute_check(uuid, uuid, uuid) to authenticated;
