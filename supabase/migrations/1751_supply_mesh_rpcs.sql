-- 1751: Supply Mesh RPC Functions
-- Core operations: start auction, receive bids, select suppliers, rank by score

create or replace function supply_mesh.start_auction(
  p_tenant uuid,
  p_po_id text,
  p_po_line_id text,
  p_material_code text,
  p_description text,
  p_quantity numeric,
  p_uom text,
  p_origin_country text,
  p_destination_country text,
  p_required_date date,
  p_desired_date date default null,
  p_required_certs text[] default null,
  p_preferred_suppliers uuid[] default null
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_auction_id uuid;
  v_user_id uuid;
begin
  v_user_id := auth.uid();

  -- Verify tenant access
  if v_user_id is null then
    raise exception 'Not authenticated' using errcode = '42501';
  end if;

  if not exists (
    select 1 from public.tenant_members
    where tenant_id = p_tenant and user_id = v_user_id
  ) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;

  -- Create auction
  insert into supply_mesh.auctions (
    tenant_id, po_id, po_line_id,
    material_code, description,
    quantity, unit_of_measure,
    origin_country, destination_country,
    required_date, desired_date,
    required_certifications, preferred_suppliers,
    created_by, status
  ) values (
    p_tenant, p_po_id, p_po_line_id,
    p_material_code, p_description,
    p_quantity, p_uom,
    p_origin_country, p_destination_country,
    p_required_date, p_desired_date,
    p_required_certs, p_preferred_suppliers,
    v_user_id, 'open'
  ) returning id into v_auction_id;

  return v_auction_id;
end $$;

create or replace function supply_mesh.receive_bid(
  p_auction_id uuid,
  p_supplier_id uuid,
  p_unit_price numeric,
  p_total_price numeric,
  p_currency text default 'USD',
  p_delivery_date date default null,
  p_incoterm text default 'FOB',
  p_shipping_cost numeric default 0,
  p_insurance_cost numeric default 0,
  p_payment_terms text default '30 days'
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_bid_id uuid;
  v_exchange_rate numeric := 1.0;
  v_audit record;
begin
  -- Get exchange rate if not USD
  if p_currency != 'USD' then
    -- Simplified: would use real FX API
    v_exchange_rate := 1.0; -- Placeholder
  end if;

  -- Create bid
  insert into supply_mesh.supplier_bids (
    auction_id, supplier_id,
    unit_price, total_price, currency, exchange_rate,
    delivery_date, incoterm,
    shipping_cost, insurance_cost,
    payment_terms, status, submitted_at
  ) values (
    p_auction_id, p_supplier_id,
    p_unit_price, p_total_price, p_currency, v_exchange_rate,
    p_delivery_date, p_incoterm,
    p_shipping_cost, p_insurance_cost,
    p_payment_terms, 'submitted', now()
  ) returning id into v_bid_id;

  return v_bid_id;
end $$;

create or replace function supply_mesh.get_supplier_rank(
  p_auction_id uuid,
  p_supplier_id uuid
)
returns table (
  rank_position int,
  supplier_name text,
  unit_price numeric,
  total_price numeric,
  delivery_date date,
  financial_risk numeric,
  country_risk numeric,
  overall_risk numeric,
  score_breakdown jsonb
)
language plpgsql security definer set search_path = ''
as $$
declare
  v_bid record;
  v_risk record;
  v_auction record;
  v_cost_weight numeric := 0.5;
  v_delivery_weight numeric := 0.2;
  v_risk_weight numeric := 0.3;
  v_cost_score numeric;
  v_delivery_score numeric;
  v_risk_score numeric;
  v_final_score numeric;
begin

  -- Get bid
  select * into v_bid from supply_mesh.supplier_bids
  where auction_id = p_auction_id and supplier_id = p_supplier_id
  limit 1;

  if v_bid is null then
    return;
  end if;

  -- Get risk
  select * into v_risk from supply_mesh.supplier_risk_scores
  where auction_id = p_auction_id and supplier_id = p_supplier_id
  limit 1;

  -- Get auction (for comparison)
  select * into v_auction from supply_mesh.auctions
  where id = p_auction_id;

  if v_auction is null then
    return;
  end if;

  -- Calculate scores
  -- Cost score: 0-100 (lower total_price = higher score)
  select (100 - least(100, (v_bid.total_price / 1000)::int))::numeric into v_cost_score;

  -- Delivery score: 0-100 (closer to required_date = higher score)
  v_delivery_score := case
    when v_bid.delivery_date <= v_auction.required_date then 100
    when v_bid.delivery_date <= v_auction.desired_date then 75
    else greatest(0, 100 - extract(day from v_bid.delivery_date - v_auction.required_date))
  end;

  -- Risk score: 0-100 (lower overall_risk = higher score)
  v_risk_score := case
    when v_risk.overall_risk_score is null then 50
    else (100 - v_risk.overall_risk_score)
  end;

  -- Final composite score
  v_final_score := (
    (v_cost_score * v_cost_weight) +
    (v_delivery_score * v_delivery_weight) +
    (v_risk_score * v_risk_weight)
  );

  return query
  select
    row_number() over (order by v_final_score desc)::int as rank_position,
    s.name as supplier_name,
    v_bid.unit_price,
    v_bid.total_price,
    v_bid.delivery_date,
    coalesce(v_risk.financial_risk, 0)::numeric,
    coalesce(v_risk.country_risk, 0)::numeric,
    coalesce(v_risk.overall_risk_score, 0)::numeric,
    jsonb_build_object(
      'cost_score', v_cost_score,
      'delivery_score', v_delivery_score,
      'risk_score', v_risk_score,
      'final_score', v_final_score
    ) as score_breakdown
  from supply_mesh.suppliers s
  where s.id = p_supplier_id;

end $$;

create or replace function supply_mesh.select_supplier(
  p_auction_id uuid,
  p_supplier_id uuid,
  p_bid_id uuid,
  p_selection_method text default 'ai_automatic',
  p_selection_reason text default null,
  p_override_reason text default null,
  p_override_note text default null
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_routing_id uuid;
  v_auction record;
  v_bid record;
  v_user_id uuid;
  v_total_savings numeric := 0;
  v_next_best_bid numeric;
begin
  v_user_id := auth.uid();

  if v_user_id is null then
    raise exception 'Not authenticated' using errcode = '42501';
  end if;

  -- Get auction & bid
  select * into v_auction from supply_mesh.auctions where id = p_auction_id;
  select * into v_bid from supply_mesh.supplier_bids where id = p_bid_id and supplier_id = p_supplier_id;

  if v_auction is null or v_bid is null then
    raise exception 'Auction or bid not found';
  end if;

  -- Calculate savings vs next best bid
  select min(total_price) into v_next_best_bid
  from supply_mesh.supplier_bids
  where auction_id = p_auction_id and supplier_id != p_supplier_id and status = 'submitted';

  if v_next_best_bid is not null then
    v_total_savings := v_next_best_bid - v_bid.total_price;
  end if;

  -- Create routing
  insert into supply_mesh.routing (
    tenant_id, auction_id, po_id, po_line_id,
    selected_supplier_id, selected_bid_id,
    selection_method, selection_reason,
    overridden_by, override_reason, override_note,
    total_cost, currency,
    estimated_savings, savings_percent,
    agreed_delivery_date, po_status
  ) values (
    v_auction.tenant_id, p_auction_id, v_auction.po_id, v_auction.po_line_id,
    p_supplier_id, p_bid_id,
    p_selection_method, p_selection_reason,
    case when p_selection_method = 'godmode_override' then v_user_id else null end,
    p_override_reason, p_override_note,
    v_bid.total_price, v_bid.currency,
    v_total_savings, case when v_next_best_bid is not null then round((v_total_savings / v_next_best_bid) * 100, 2) else 0 end,
    v_bid.delivery_date, 'confirmed'
  ) returning id into v_routing_id;

  -- Update auction status
  update supply_mesh.auctions
  set status = 'awarded', awarded_at = now()
  where id = p_auction_id;

  -- Update bid status
  update supply_mesh.supplier_bids
  set status = 'accepted', accepted_at = now()
  where id = p_bid_id;

  return v_routing_id;
end $$;

-- Grant execute permissions
grant execute on function supply_mesh.start_auction to authenticated;
grant execute on function supply_mesh.receive_bid to authenticated;
grant execute on function supply_mesh.get_supplier_rank to authenticated;
grant execute on function supply_mesh.select_supplier to authenticated;
