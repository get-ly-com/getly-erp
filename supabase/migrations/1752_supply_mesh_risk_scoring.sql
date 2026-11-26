-- 1752: Supply Mesh Risk Scoring Engine
-- Financial, geopolitical, delivery, compliance risk assessment

create or replace function supply_mesh.calculate_financial_risk(
  p_supplier_id uuid,
  p_auction_id uuid
)
returns numeric
language plpgsql security definer set search_path = ''
as $$
declare
  v_supplier record;
  v_bankruptcy_risk numeric := 0;
  v_credit_risk numeric := 0;
  v_payment_history numeric := 0;
  v_total_risk numeric;
begin

  select * into v_supplier from supply_mesh.suppliers
  where id = p_supplier_id;

  if v_supplier is null then
    return 50;
  end if;

  -- Bankruptcy risk (from dun_number if available)
  v_bankruptcy_risk := coalesce(v_supplier.bankruptcy_risk, 0);

  -- Credit rating mapping to numeric risk
  v_credit_risk := case v_supplier.credit_rating
    when 'AAA' then 5
    when 'AA' then 10
    when 'A' then 15
    when 'BBB' then 30
    when 'BB' then 50
    when 'B' then 75
    when 'CCC' then 90
    else 50
  end;

  -- Composite financial risk (0-100)
  v_total_risk := least(100, (v_bankruptcy_risk * 0.5 + v_credit_risk * 0.5)::numeric);

  return round(v_total_risk, 1);
end $$;

create or replace function supply_mesh.calculate_country_risk(
  p_country text,
  p_auction_id uuid
)
returns table (country_risk numeric, sanctions_risk numeric)
language plpgsql security definer set search_path = ''
as $$
declare
  v_country_risk numeric := 0;
  v_sanctions_risk numeric := 0;
begin

  -- Sanctions risk (simplified - would integrate with real sanctions list)
  v_sanctions_risk := case p_country
    when 'IR' then 100 -- Iran
    when 'KP' then 100 -- North Korea
    when 'CU' then 85  -- Cuba
    when 'SY' then 90  -- Syria
    when 'VE' then 75  -- Venezuela
    else 0
  end;

  -- Country stability risk (simplified - would use real geopolitical data)
  v_country_risk := case p_country
    when 'US' then 5
    when 'GB' then 5
    when 'DE' then 5
    when 'JP' then 5
    when 'CN' then 25
    when 'IN' then 20
    when 'VN' then 25
    when 'TH' then 30
    when 'BR' then 35
    when 'NG' then 55
    when 'PK' then 50
    when 'AF' then 90
    when 'YE' then 85
    when 'SO' then 85
    else 40 -- Default for unknown
  end;

  return query select v_country_risk::numeric, v_sanctions_risk::numeric;
end $$;

create or replace function supply_mesh.calculate_delivery_risk(
  p_supplier_id uuid,
  p_required_days int
)
returns numeric
language plpgsql security definer set search_path = ''
as $$
declare
  v_supplier record;
  v_reliability_risk numeric := 0;
  v_capacity_risk numeric := 0;
  v_total_risk numeric;
begin

  select * into v_supplier from supply_mesh.suppliers
  where id = p_supplier_id;

  if v_supplier is null then
    return 50;
  end if;

  -- Delivery reliability risk (inverse of avg_delivery_accuracy)
  v_reliability_risk := case
    when v_supplier.avg_delivery_accuracy >= 98 then 5
    when v_supplier.avg_delivery_accuracy >= 95 then 10
    when v_supplier.avg_delivery_accuracy >= 90 then 20
    when v_supplier.avg_delivery_accuracy >= 85 then 35
    else 60
  end;

  -- Capacity risk (can they handle the volume?)
  v_capacity_risk := case
    when v_supplier.max_monthly_capacity is null then 40
    when v_supplier.max_monthly_capacity > 100000 then 5
    when v_supplier.max_monthly_capacity > 50000 then 10
    when v_supplier.max_monthly_capacity > 10000 then 20
    else 50
  end;

  -- Lead time risk (can they meet deadline?)
  v_capacity_risk := case
    when v_supplier.lead_time_days <= p_required_days then v_capacity_risk
    else v_capacity_risk + 30
  end;

  v_total_risk := least(100, (v_reliability_risk * 0.6 + v_capacity_risk * 0.4)::numeric);

  return round(v_total_risk, 1);
end $$;

create or replace function supply_mesh.calculate_compliance_risk(
  p_supplier_id uuid,
  p_required_certs text[]
)
returns numeric
language plpgsql security definer set search_path = ''
as $$
declare
  v_supplier record;
  v_cert_risk numeric := 0;
  v_missing_cert_count int := 0;
  v_total_risk numeric;
begin

  select * into v_supplier from supply_mesh.suppliers
  where id = p_supplier_id;

  if v_supplier is null then
    return 50;
  end if;

  -- Check if required certs are present
  if p_required_certs is not null and array_length(p_required_certs, 1) > 0 then
    v_missing_cert_count := array_length(p_required_certs, 1);

    -- Deduct for each cert they have
    if v_supplier.iso_certified then
      v_missing_cert_count := v_missing_cert_count - 1;
    end if;
    if v_supplier.environmental_cert is not null then
      v_missing_cert_count := v_missing_cert_count - 1;
    end if;
    if v_supplier.labor_cert is not null then
      v_missing_cert_count := v_missing_cert_count - 1;
    end if;

    v_cert_risk := least(100, (v_missing_cert_count * 25)::numeric);
  end if;

  -- Export license risk
  if v_supplier.export_license is null then
    v_cert_risk := least(100, v_cert_risk + 15);
  end if;

  v_total_risk := v_cert_risk;

  return round(v_total_risk, 1);
end $$;

create or replace function supply_mesh.score_supplier_for_auction(
  p_auction_id uuid,
  p_supplier_id uuid
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_auction record;
  v_supplier record;
  v_bid record;
  v_score_id uuid;
  v_financial_risk numeric;
  v_country_risk record;
  v_delivery_risk numeric;
  v_compliance_risk numeric;
  v_overall_risk numeric;
  v_red_flags text[] := array[]::text[];
begin

  select * into v_auction from supply_mesh.auctions where id = p_auction_id;
  select * into v_supplier from supply_mesh.suppliers where id = p_supplier_id;
  select * into v_bid from supply_mesh.supplier_bids
  where auction_id = p_auction_id and supplier_id = p_supplier_id limit 1;

  if v_auction is null or v_supplier is null then
    return null;
  end if;

  -- Calculate each risk component
  v_financial_risk := supply_mesh.calculate_financial_risk(p_supplier_id, p_auction_id);

  select * into v_country_risk from supply_mesh.calculate_country_risk(v_supplier.country, p_auction_id);

  v_delivery_risk := supply_mesh.calculate_delivery_risk(
    p_supplier_id,
    extract(day from v_auction.required_date - now())::int
  );

  v_compliance_risk := supply_mesh.calculate_compliance_risk(p_supplier_id, v_auction.required_certifications);

  -- Flag critical issues
  if v_financial_risk > 70 then
    v_red_flags := array_append(v_red_flags, 'High financial risk');
  end if;

  if v_country_risk.sanctions_risk > 50 then
    v_red_flags := array_append(v_red_flags, 'Sanctions risk');
  end if;

  if v_country_risk.country_risk > 75 then
    v_red_flags := array_append(v_red_flags, 'High geopolitical risk');
  end if;

  if v_delivery_risk > 60 then
    v_red_flags := array_append(v_red_flags, 'High delivery risk');
  end if;

  if v_compliance_risk > 50 then
    v_red_flags := array_append(v_red_flags, 'Missing certifications');
  end if;

  -- Overall risk (weighted average)
  v_overall_risk := (
    (v_financial_risk * 0.25) +
    (v_country_risk.country_risk * 0.2) +
    (v_delivery_risk * 0.3) +
    (v_compliance_risk * 0.25)
  );

  v_overall_risk := least(100, v_overall_risk);

  -- Upsert risk score
  insert into supply_mesh.supplier_risk_scores (
    auction_id, supplier_id, bid_id,
    financial_risk, country_risk, sanctions_risk,
    delivery_reliability, capacity_risk,
    certification_risk, regulatory_risk,
    overall_risk_score, red_flags
  ) values (
    p_auction_id, p_supplier_id, v_bid.id,
    v_financial_risk, v_country_risk.country_risk, v_country_risk.sanctions_risk,
    v_delivery_risk, 0,
    v_compliance_risk, 0,
    v_overall_risk, v_red_flags
  )
  on conflict (auction_id, supplier_id) do update set
    financial_risk = excluded.financial_risk,
    country_risk = excluded.country_risk,
    sanctions_risk = excluded.sanctions_risk,
    delivery_reliability = excluded.delivery_reliability,
    overall_risk_score = excluded.overall_risk_score,
    red_flags = excluded.red_flags,
    updated_at = now()
  returning id into v_score_id;

  return v_score_id;
end $$;

grant execute on function supply_mesh.calculate_financial_risk to authenticated;
grant execute on function supply_mesh.calculate_country_risk to authenticated;
grant execute on function supply_mesh.calculate_delivery_risk to authenticated;
grant execute on function supply_mesh.calculate_compliance_risk to authenticated;
grant execute on function supply_mesh.score_supplier_for_auction to authenticated;
