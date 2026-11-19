-- 451: Industry KPI measures for the commerce and production packs (retail, trade, manufacturing, food and hospitality,
-- agriculture, fishing and aquaculture), on the framework from 449. Each measure reads the company's own data; names the
-- app has no data for get a NULL measure with a note. Common names are mapped in 450; rows here with pack = '<code>'
-- override a common meaning that is wrong for that industry.

-- ---------------------------------------------------------------- agriculture
CREATE OR REPLACE FUNCTION core.kpi_crop_yield_per_acre(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(c.yield_qty) / nullif(sum(c.area * CASE c.area_unit WHEN 'acre' THEN 1 WHEN 'hectare' THEN 2.47105
      WHEN 'kanal' THEN 0.125 WHEN 'feddan' THEN 1.0381 WHEN 'm2' THEN 0.000247105 END), 0), 2)
  FROM projects.crop_cycles c
  WHERE c.tenant_id = p_tenant AND c.status = 'harvested' AND c.harvested_on >= current_date - 365
    AND c.yield_qty > 0 AND c.area > 0 AND c.area_unit IN ('acre', 'hectare', 'kanal', 'feddan', 'm2');
$$;

CREATE OR REPLACE FUNCTION core.kpi_crop_cost_per_cycle(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(coalesce(x.cost, 0)), 2)
  FROM projects.crop_cycles c
  LEFT JOIN LATERAL (SELECT sum(k.amount) AS cost FROM projects.crop_costs k WHERE k.cycle_id = c.id AND k.tenant_id = p_tenant) x ON true
  WHERE c.tenant_id = p_tenant AND c.status = 'harvested' AND c.harvested_on >= current_date - 365;
$$;

CREATE OR REPLACE FUNCTION core.kpi_crop_sales_latest_season(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH latest AS (
    SELECT season FROM projects.crop_cycles
    WHERE tenant_id = p_tenant AND nullif(btrim(season), '') IS NOT NULL
    ORDER BY coalesce(planted_on, created_at::date) DESC LIMIT 1)
  SELECT round(coalesce(sum(c.sale_value), 0), 2) FROM projects.crop_cycles c, latest
  WHERE c.tenant_id = p_tenant AND c.season = latest.season AND c.status <> 'failed'
  HAVING (SELECT count(*) FROM latest) > 0;
$$;

-- ---------------------------------------------------------------- aquaculture (figures from projects.aqua_batch_figures)
CREATE OR REPLACE FUNCTION core.kpi_aqua_survival_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * sum((f->>'alive')::numeric) / nullif(sum(b.stocked_count), 0), 1)
  FROM projects.aqua_batches b, LATERAL (SELECT projects.aqua_batch_figures(b.id) AS f) x
  WHERE b.tenant_id = p_tenant AND b.status = 'growing';
$$;

CREATE OR REPLACE FUNCTION core.kpi_aqua_biomass_kg(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum((f->>'biomass_kg')::numeric), 1)
  FROM projects.aqua_batches b, LATERAL (SELECT projects.aqua_batch_figures(b.id) AS f) x
  WHERE b.tenant_id = p_tenant AND b.status = 'growing';
$$;

CREATE OR REPLACE FUNCTION core.kpi_aqua_fcr(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum((f->>'feed_kg')::numeric) / nullif(sum((f->>'biomass_kg')::numeric - (f->>'stocked_kg')::numeric), 0), 2)
  FROM projects.aqua_batches b, LATERAL (SELECT projects.aqua_batch_figures(b.id) AS f) x
  WHERE b.tenant_id = p_tenant
    AND (b.status = 'growing' OR (b.status = 'harvested' AND b.harvested_on >= current_date - 365))
    AND (f->>'biomass_kg')::numeric > (f->>'stocked_kg')::numeric AND (f->>'feed_kg')::numeric > 0;
$$;

CREATE OR REPLACE FUNCTION core.kpi_aqua_cost_per_kg(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum((f->>'total_cost')::numeric) / nullif(sum(b.harvested_kg), 0), 2)
  FROM projects.aqua_batches b, LATERAL (SELECT projects.aqua_batch_figures(b.id) AS f) x
  WHERE b.tenant_id = p_tenant AND b.status = 'harvested' AND b.harvested_on >= current_date - 365 AND b.harvested_kg > 0;
$$;

CREATE OR REPLACE FUNCTION core.kpi_aqua_cost_in_water(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum((f->>'total_cost')::numeric), 0), 2)
  FROM projects.aqua_batches b, LATERAL (SELECT projects.aqua_batch_figures(b.id) AS f) x
  WHERE b.tenant_id = p_tenant AND b.status = 'growing';
$$;

-- ---------------------------------------------------------------- fishing
CREATE OR REPLACE FUNCTION core.kpi_fish_catch_kg_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(c.weight_kg), 0), 1)
  FROM projects.fish_trips t JOIN projects.fish_catch c ON c.trip_id = t.id AND c.tenant_id = p_tenant
  WHERE t.tenant_id = p_tenant AND t.status IN ('landed', 'settled') AND t.returned_on >= current_date - 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_fish_landed_value_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(c.landed_value), 0), 2)
  FROM projects.fish_trips t JOIN projects.fish_catch c ON c.trip_id = t.id AND c.tenant_id = p_tenant
  WHERE t.tenant_id = p_tenant AND t.status IN ('landed', 'settled') AND t.returned_on >= current_date - 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_fish_value_per_trip_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg((projects.fish_trip_figures(t.id)->>'gross')::numeric), 2)
  FROM projects.fish_trips t
  WHERE t.tenant_id = p_tenant AND t.status IN ('landed', 'settled') AND t.returned_on >= current_date - 90;
$$;

CREATE OR REPLACE FUNCTION core.kpi_fish_crew_pool_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum((projects.fish_trip_figures(t.id)->>'crew_pool')::numeric), 0), 2)
  FROM projects.fish_trips t
  WHERE t.tenant_id = p_tenant AND t.status IN ('landed', 'settled') AND t.returned_on >= current_date - 30;
$$;

-- ---------------------------------------------------------------- manufacturing (mfg.orders, productions, work orders, quality)
CREATE OR REPLACE FUNCTION core.kpi_mfg_units_made_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(quantity), 0) FROM mfg.productions WHERE tenant_id = p_tenant AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_batches_done_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM mfg.orders WHERE tenant_id = p_tenant AND status = 'done' AND done_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_yield_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * sum(quantity) / nullif(sum(quantity + scrapped), 0), 1)
  FROM mfg.productions WHERE tenant_id = p_tenant AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_scrap_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * sum(scrapped) / nullif(sum(quantity + scrapped), 0), 1)
  FROM mfg.productions WHERE tenant_id = p_tenant AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_scrap_cost_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(scrap_cost), 0), 2) FROM mfg.productions WHERE tenant_id = p_tenant AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_orders_in_progress(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM mfg.orders WHERE tenant_id = p_tenant AND status = 'in_progress';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_order_backlog(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM mfg.orders WHERE tenant_id = p_tenant AND status IN ('confirmed', 'in_progress');
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_orders_late(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM mfg.orders
  WHERE tenant_id = p_tenant AND status IN ('draft', 'confirmed', 'in_progress') AND due_date < current_date;
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_on_time_pct_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * count(*) FILTER (WHERE done_at::date <= due_date) / nullif(count(*), 0), 1)
  FROM mfg.orders WHERE tenant_id = p_tenant AND status = 'done' AND due_date IS NOT NULL AND done_at >= now() - interval '90 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_lead_days_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(extract(epoch FROM (done_at - created_at)) / 86400)::numeric, 1)
  FROM mfg.orders WHERE tenant_id = p_tenant AND status = 'done' AND done_at >= now() - interval '90 days' AND done_at > created_at;
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_time_variance_pct_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * (sum(charged_minutes) - sum(planned_minutes)) / nullif(sum(planned_minutes), 0), 1)
  FROM mfg.work_orders WHERE tenant_id = p_tenant AND status = 'done' AND finished_at >= now() - interval '90 days' AND planned_minutes > 0;
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_capacity_used_pct_7d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * (SELECT coalesce(sum(extract(epoch FROM (l.ended_at - l.started_at)) / 3600), 0)
      FROM mfg.work_logs l WHERE l.tenant_id = p_tenant AND l.ended_at IS NOT NULL AND l.started_at >= now() - interval '7 days')::numeric
    / nullif((SELECT sum(c.capacity_hours * coalesce(cardinality(c.working_days), 0)) FROM mfg.work_centres c
      WHERE c.tenant_id = p_tenant AND c.active), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_cost_per_unit_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(material_cost + labour_cost + scrap_cost) / nullif(sum(quantity), 0), 2)
  FROM mfg.productions WHERE tenant_id = p_tenant AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_cost_per_batch_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(coalesce(material_cost, 0) + coalesce(labour_cost, 0) + coalesce(scrap_cost, 0)), 2)
  FROM mfg.orders WHERE tenant_id = p_tenant AND status = 'done' AND done_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_materials_share_pct_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * sum(material_cost) / nullif(sum(material_cost + labour_cost + scrap_cost), 0), 1)
  FROM mfg.productions WHERE tenant_id = p_tenant AND created_at >= now() - interval '90 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_downtime_hours_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(extract(epoch FROM (done_at - reported_at)) / 3600), 0)::numeric, 1)
  FROM mfg.maint_requests
  WHERE tenant_id = p_tenant AND kind = 'corrective' AND status IN ('repaired', 'scrapped') AND done_at >= now() - interval '30 days'
    AND done_at > reported_at;
$$;

CREATE OR REPLACE FUNCTION core.kpi_qc_failures_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT (SELECT count(*) FROM mfg.qc_checks WHERE tenant_id = p_tenant AND status = 'fail' AND checked_at >= now() - interval '30 days')
    + (SELECT count(*) FROM commerce.ir_records WHERE tenant_id = p_tenant AND type_code = 'haccp_check' AND status <> 'cancelled'
        AND created_at >= now() - interval '30 days' AND lower(coalesce(data->>'within_limit', '')) IN ('false', 'no', '0'));
$$;

CREATE OR REPLACE FUNCTION core.kpi_qc_reject_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * count(*) FILTER (WHERE status = 'fail') / nullif(count(*) FILTER (WHERE status IN ('pass', 'fail')), 0), 1)
  FROM mfg.qc_checks WHERE tenant_id = p_tenant AND checked_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_mfg_failed_batches_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(DISTINCT order_id) FROM mfg.qc_checks
  WHERE tenant_id = p_tenant AND status = 'fail' AND order_id IS NOT NULL AND checked_at >= now() - interval '30 days';
$$;

-- ---------------------------------------------------------------- records engine (pharma GMP, crates, flocks, book lists)
CREATE OR REPLACE FUNCTION core.kpi_gmp_batches_released_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'batch_record' AND status <> 'cancelled' AND data->>'release' = 'Released'
    AND updated_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_gmp_batches_on_hold(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'batch_record' AND status <> 'cancelled' AND coalesce(data->>'release', 'Pending') = 'Pending';
$$;

CREATE OR REPLACE FUNCTION core.kpi_gmp_deviations_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'batch_record' AND status <> 'cancelled' AND nullif(btrim(data->>'deviation'), '') IS NOT NULL
    AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_crates_outstanding(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(
      CASE WHEN data->>'crates_out' ~ '^\s*-?\d+(\.\d+)?\s*$' THEN (data->>'crates_out')::numeric ELSE 0 END
    - CASE WHEN data->>'crates_in' ~ '^\s*-?\d+(\.\d+)?\s*$' THEN (data->>'crates_in')::numeric ELSE 0 END), 0)
  FROM commerce.ir_records WHERE tenant_id = p_tenant AND type_code = 'crates' AND status <> 'cancelled';
$$;

CREATE OR REPLACE FUNCTION core.kpi_flock_output_per_day_7d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH r AS (
    SELECT CASE WHEN data->>'date' ~ '^\d{4}-\d{2}-\d{2}$' THEN (data->>'date')::date ELSE created_at::date END AS day,
      CASE WHEN data->>'output' ~ '^\s*\d+(\.\d+)?\s*$' THEN (data->>'output')::numeric END AS output
    FROM commerce.ir_records WHERE tenant_id = p_tenant AND type_code = 'flock_record' AND status <> 'cancelled'
      AND created_at >= now() - interval '14 days')
  SELECT round(sum(output) / nullif(count(DISTINCT day), 0), 1) FROM r WHERE day >= current_date - 7 AND output IS NOT NULL;
$$;

CREATE OR REPLACE FUNCTION core.kpi_flock_mortality_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH r AS (
    SELECT data->>'batch' AS batch,
      CASE WHEN data->>'date' ~ '^\d{4}-\d{2}-\d{2}$' THEN (data->>'date')::date ELSE created_at::date END AS day,
      CASE WHEN data->>'head_count' ~ '^\s*\d+(\.\d+)?\s*$' THEN (data->>'head_count')::numeric END AS heads,
      CASE WHEN data->>'mortality' ~ '^\s*\d+(\.\d+)?\s*$' THEN (data->>'mortality')::numeric ELSE 0 END AS deaths, created_at
    FROM commerce.ir_records WHERE tenant_id = p_tenant AND type_code = 'flock_record' AND status <> 'cancelled'),
  latest AS (SELECT DISTINCT ON (batch) heads FROM r WHERE heads IS NOT NULL ORDER BY batch, day DESC, created_at DESC)
  SELECT round(100 * (SELECT sum(deaths) FROM r WHERE day >= current_date - 30) / nullif((SELECT sum(heads) FROM latest), 0), 2);
$$;

CREATE OR REPLACE FUNCTION core.kpi_book_lists_365d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'book_list' AND status <> 'cancelled' AND created_at >= now() - interval '365 days';
$$;

-- ---------------------------------------------------------------- deliveries (field jobs)
CREATE OR REPLACE FUNCTION core.kpi_deliveries_today(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM field.jobs
  WHERE tenant_id = p_tenant AND status <> 'cancelled' AND scheduled_start::date = current_date;
$$;

CREATE OR REPLACE FUNCTION core.kpi_deliveries_open(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM field.jobs WHERE tenant_id = p_tenant AND status IN ('new', 'scheduled', 'travelling', 'on_site');
$$;

-- ---------------------------------------------------------------- shop, kitchen and retail
CREATE OR REPLACE FUNCTION core.kpi_items_in_stock_count(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM inventory.items WHERE tenant_id = p_tenant AND quantity > 0;
$$;

CREATE OR REPLACE FUNCTION core.kpi_delivery_orders_per_platform_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(count(*)::numeric / nullif(count(DISTINCT platform), 0), 1)
  FROM commerce.delivery_orders WHERE tenant_id = p_tenant AND status <> 'cancelled' AND received_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_channel_commission_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * sum(commission) / nullif(sum(gross), 0), 1)
  FROM commerce.channel_orders WHERE tenant_id = p_tenant AND status = 'created' AND received_at >= now() - interval '30 days';
$$;

-- Ingredient cost used by recipes against what those dishes sold for, on the same orders.
CREATE OR REPLACE FUNCTION core.kpi_food_cost_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH u AS (SELECT order_id, dish_id, cost FROM commerce.recipe_usage WHERE tenant_id = p_tenant AND created_at >= now() - interval '30 days'),
  sold AS (
    SELECT sum(l.net) AS net FROM commerce.order_lines l JOIN commerce.orders o ON o.id = l.order_id
    WHERE l.tenant_id = p_tenant AND o.status IN ('paid', 'packed', 'shipped')
      AND EXISTS (SELECT 1 FROM u WHERE u.order_id = l.order_id AND u.dish_id = l.item_id))
  SELECT round(100 * (SELECT sum(cost) FROM u u2 WHERE EXISTS (SELECT 1 FROM commerce.orders o WHERE o.id = u2.order_id AND o.status IN ('paid', 'packed', 'shipped')))
    / nullif((SELECT net FROM sold), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_kitchen_prep_minutes_7d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(extract(epoch FROM (status_at - sent_at)) / 60)::numeric, 1)
  FROM commerce.tab_items
  WHERE tenant_id = p_tenant AND kitchen_status IN ('ready', 'served') AND sent_at >= now() - interval '7 days' AND status_at > sent_at;
$$;

CREATE OR REPLACE FUNCTION core.kpi_covers_per_day_7d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(guests), 0) / 7.0, 1)
  FROM commerce.table_tabs WHERE tenant_id = p_tenant AND source = 'table' AND status <> 'void' AND opened_at >= now() - interval '7 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_courier_cost_per_order_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(coalesce(courier_fee, 0)), 2)
  FROM commerce.shipments WHERE tenant_id = p_tenant AND status <> 'cancelled' AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_margin_per_unit_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(l.net - l.quantity * i.avg_cost) / nullif(sum(l.quantity), 0), 2)
  FROM commerce.order_lines l JOIN commerce.orders o ON o.id = l.order_id JOIN inventory.items i ON i.id = l.item_id
  WHERE l.tenant_id = p_tenant AND o.status IN ('paid', 'packed', 'shipped') AND o.created_at >= now() - interval '30 days'
    AND i.avg_cost IS NOT NULL AND l.quantity > 0;
$$;

CREATE OR REPLACE FUNCTION core.kpi_warranty_repairs_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM mfg.repairs
  WHERE tenant_id = p_tenant AND under_warranty AND status <> 'cancelled' AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_repair_turnaround_days_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(extract(epoch FROM (repaired_at - created_at)) / 86400)::numeric, 1)
  FROM mfg.repairs WHERE tenant_id = p_tenant AND repaired_at >= now() - interval '90 days' AND repaired_at > created_at;
$$;

CREATE OR REPLACE FUNCTION core.kpi_sell_through_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH sold AS (
    SELECT coalesce(sum(l.quantity - coalesce(l.returned, 0)), 0) AS units
    FROM commerce.order_lines l JOIN commerce.orders o ON o.id = l.order_id
    WHERE l.tenant_id = p_tenant AND o.status IN ('paid', 'packed', 'shipped') AND o.created_at >= now() - interval '30 days' AND l.item_id IS NOT NULL),
  onhand AS (SELECT coalesce(sum(quantity), 0) AS units FROM inventory.items WHERE tenant_id = p_tenant AND quantity > 0)
  SELECT round(100.0 * sold.units / nullif(sold.units + onhand.units, 0), 1) FROM sold, onhand;
$$;

CREATE OR REPLACE FUNCTION core.kpi_markdown_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * sum(l.discount) / nullif(sum(l.quantity * l.unit_price), 0), 1)
  FROM commerce.order_lines l JOIN commerce.orders o ON o.id = l.order_id
  WHERE l.tenant_id = p_tenant AND o.status IN ('paid', 'packed', 'shipped') AND o.created_at >= now() - interval '30 days';
$$;

-- Stock lost on applied stock counts (counted below what the books said).
CREATE OR REPLACE FUNCTION core.kpi_count_losses_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(-value_change), 0), 2) FROM inventory.counts
  WHERE tenant_id = p_tenant AND status = 'applied' AND value_change < 0 AND applied_at >= now() - interval '90 days';
$$;

-- ---------------------------------------------------------------- events and catering
CREATE OR REPLACE FUNCTION core.kpi_bookings_this_month(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM scheduler.bookings
  WHERE tenant_id = p_tenant AND status = 'booked' AND starts_at >= date_trunc('month', now()) AND starts_at < date_trunc('month', now()) + interval '1 month';
$$;

-- Booked hours this month against the hours set as bookable (Scheduler > Hours) for the same month.
CREATE OR REPLACE FUNCTION core.kpi_venue_use_pct_month(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * (SELECT coalesce(sum(extract(epoch FROM (ends_at - starts_at))), 0) FROM scheduler.bookings
      WHERE tenant_id = p_tenant AND status = 'booked'
        AND starts_at >= date_trunc('month', now()) AND starts_at < date_trunc('month', now()) + interval '1 month')::numeric
    / nullif((SELECT sum(extract(epoch FROM (h.end_time - h.start_time)))
      FROM generate_series(date_trunc('month', now())::date, (date_trunc('month', now()) + interval '1 month - 1 day')::date, interval '1 day') d(day)
      JOIN scheduler.hours h ON h.tenant_id = p_tenant AND h.weekday = extract(dow FROM d.day)), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_upcoming_events(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM projects.projects
  WHERE tenant_id = p_tenant AND status IN ('planned', 'active') AND start_date >= current_date;
$$;

-- ---------------------------------------------------------------- franchise
CREATE OR REPLACE FUNCTION core.kpi_franchise_same_store_growth_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH m AS (SELECT (date_trunc('month', current_date) - interval '1 month')::date AS last_month),
  pairs AS (
    SELECT a.reported_sales AS now_sales, b.reported_sales AS before_sales
    FROM m JOIN billing.franchise_sales a ON a.tenant_id = p_tenant AND date_trunc('month', a.period) = m.last_month
    JOIN billing.franchise_sales b ON b.tenant_id = p_tenant AND b.franchisee_id = a.franchisee_id
      AND date_trunc('month', b.period) = (m.last_month - interval '1 year'))
  SELECT round(100 * (sum(now_sales) - sum(before_sales)) / nullif(sum(before_sales), 0), 1) FROM pairs;
$$;

CREATE OR REPLACE FUNCTION core.kpi_franchise_sales_per_branch(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(reported_sales), 2) FROM billing.franchise_sales
  WHERE tenant_id = p_tenant AND date_trunc('month', period) = (SELECT date_trunc('month', max(period)) FROM billing.franchise_sales WHERE tenant_id = p_tenant);
$$;

CREATE OR REPLACE FUNCTION core.kpi_franchise_royalty_due(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)), 0), 2)
  FROM billing.royalty_invoices r JOIN accounting.invoices i ON i.id = r.invoice_id
  WHERE r.tenant_id = p_tenant AND i.status IN ('sent', 'partial');
$$;

CREATE OR REPLACE FUNCTION core.kpi_stock_value_per_location(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(s.quantity * coalesce(i.avg_cost, 0)) / nullif(count(DISTINCT s.location_id), 0), 2)
  FROM inventory.stock_levels s JOIN inventory.items i ON i.id = s.item_id JOIN inventory.locations lo ON lo.id = s.location_id AND lo.active
  WHERE s.tenant_id = p_tenant AND s.quantity > 0;
$$;

-- ---------------------------------------------------------------- hotel and guesthouse (single property: Scheduler > Hotel)
CREATE OR REPLACE FUNCTION core.kpi_guesthouse_occupancy_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * (SELECT count(*) FROM scheduler.hotel_reservations r
      JOIN generate_series(current_date - 30, current_date - 1, interval '1 day') d(day) ON d.day >= r.check_in AND d.day < r.check_out
      WHERE r.tenant_id = p_tenant AND r.status IN ('booked', 'checked_in', 'checked_out'))
    / nullif((SELECT count(*) FROM scheduler.hotel_rooms WHERE tenant_id = p_tenant AND is_active) * 30, 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_guesthouse_adr_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(r.nightly_rate), 2) FROM scheduler.hotel_reservations r
  JOIN generate_series(current_date - 30, current_date - 1, interval '1 day') d(day) ON d.day >= r.check_in AND d.day < r.check_out
  WHERE r.tenant_id = p_tenant AND r.status IN ('booked', 'checked_in', 'checked_out') AND r.nightly_rate IS NOT NULL;
$$;

CREATE OR REPLACE FUNCTION core.kpi_guesthouse_revpar_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round((SELECT coalesce(sum(r.nightly_rate), 0) FROM scheduler.hotel_reservations r
      JOIN generate_series(current_date - 30, current_date - 1, interval '1 day') d(day) ON d.day >= r.check_in AND d.day < r.check_out
      WHERE r.tenant_id = p_tenant AND r.status IN ('booked', 'checked_in', 'checked_out'))
    / nullif((SELECT count(*) FROM scheduler.hotel_rooms WHERE tenant_id = p_tenant AND is_active) * 30, 0), 2);
$$;

-- ---------------------------------------------------------------- jewellery
CREATE OR REPLACE FUNCTION core.kpi_jw_grams_in_stock(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(net_weight), 0), 2) FROM commerce.jw_items WHERE tenant_id = p_tenant AND status = 'in_stock';
$$;

CREATE OR REPLACE FUNCTION core.kpi_jw_karigar_wastage_pct_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * sum(wastage_grams) / nullif(sum(issued_grams), 0), 2)
  FROM commerce.jw_karigar_jobs WHERE tenant_id = p_tenant AND status = 'received' AND received_at >= now() - interval '90 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_jw_buyback_value_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(value), 0), 2) FROM commerce.jw_buybacks WHERE tenant_id = p_tenant AND created_at >= now() - interval '30 days';
$$;

-- ---------------------------------------------------------------- quotes, commodity
CREATE OR REPLACE FUNCTION core.kpi_quote_win_pct_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * count(*) FILTER (WHERE status = 'accepted') / nullif(count(*) FILTER (WHERE status IN ('accepted', 'declined')), 0), 1)
  FROM crm.quotes WHERE tenant_id = p_tenant AND coalesce(issue_date, created_at::date) >= current_date - 90;
$$;

CREATE OR REPLACE FUNCTION core.kpi_warehouse_receipt_tonnes(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(net_kg), 0) / 1000, 2) FROM inventory.warehouse_receipts WHERE tenant_id = p_tenant AND status = 'issued';
$$;

CREATE OR REPLACE FUNCTION core.kpi_steel_tonnes_in_stock(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(quantity * weight_kg) / 1000, 2) FROM inventory.items
  WHERE tenant_id = p_tenant AND quantity > 0 AND weight_kg > 0;
$$;

DO $$
DECLARE f text;
BEGIN
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'core' AND p.proname IN ('kpi_crop_yield_per_acre', 'kpi_crop_cost_per_cycle', 'kpi_crop_sales_latest_season',
      'kpi_aqua_survival_pct', 'kpi_aqua_biomass_kg', 'kpi_aqua_fcr', 'kpi_aqua_cost_per_kg', 'kpi_aqua_cost_in_water',
      'kpi_fish_catch_kg_30d', 'kpi_fish_landed_value_30d', 'kpi_fish_value_per_trip_90d', 'kpi_fish_crew_pool_30d',
      'kpi_mfg_units_made_30d', 'kpi_mfg_batches_done_30d', 'kpi_mfg_yield_pct_30d', 'kpi_mfg_scrap_pct_30d', 'kpi_mfg_scrap_cost_30d',
      'kpi_mfg_orders_in_progress', 'kpi_mfg_order_backlog', 'kpi_mfg_orders_late', 'kpi_mfg_on_time_pct_90d', 'kpi_mfg_lead_days_90d',
      'kpi_mfg_time_variance_pct_90d', 'kpi_mfg_capacity_used_pct_7d', 'kpi_mfg_cost_per_unit_30d', 'kpi_mfg_cost_per_batch_30d',
      'kpi_mfg_materials_share_pct_90d', 'kpi_mfg_downtime_hours_30d', 'kpi_qc_failures_30d', 'kpi_qc_reject_pct_30d', 'kpi_mfg_failed_batches_30d',
      'kpi_gmp_batches_released_30d', 'kpi_gmp_batches_on_hold', 'kpi_gmp_deviations_30d', 'kpi_crates_outstanding',
      'kpi_flock_output_per_day_7d', 'kpi_flock_mortality_pct_30d', 'kpi_book_lists_365d', 'kpi_deliveries_today', 'kpi_deliveries_open',
      'kpi_items_in_stock_count', 'kpi_delivery_orders_per_platform_30d', 'kpi_channel_commission_pct_30d', 'kpi_food_cost_pct_30d',
      'kpi_kitchen_prep_minutes_7d', 'kpi_covers_per_day_7d', 'kpi_courier_cost_per_order_30d', 'kpi_margin_per_unit_30d',
      'kpi_warranty_repairs_30d', 'kpi_repair_turnaround_days_90d', 'kpi_sell_through_pct_30d', 'kpi_markdown_pct_30d', 'kpi_count_losses_90d',
      'kpi_bookings_this_month', 'kpi_venue_use_pct_month', 'kpi_upcoming_events', 'kpi_franchise_same_store_growth_pct',
      'kpi_franchise_sales_per_branch', 'kpi_franchise_royalty_due', 'kpi_stock_value_per_location', 'kpi_guesthouse_occupancy_pct_30d',
      'kpi_guesthouse_adr_30d', 'kpi_guesthouse_revpar_30d', 'kpi_jw_grams_in_stock', 'kpi_jw_karigar_wastage_pct_90d', 'kpi_jw_buyback_value_30d',
      'kpi_quote_win_pct_90d', 'kpi_warehouse_receipt_tonnes', 'kpi_steel_tonnes_in_stock') LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;

INSERT INTO core.kpi_measures (key, label, unit, period, fn, higher_is_better, description) VALUES
('crop_yield_per_acre', 'Yield per acre', 'number', 'harvests in the last 12 months', 'kpi_crop_yield_per_acre', true, 'Harvested yield divided by field area in acres (hectares, kanal, feddan and m² converted), in your crops'' own yield units.'),
('crop_cost_per_cycle', 'Cost per crop', 'money', 'harvests in the last 12 months', 'kpi_crop_cost_per_cycle', false, 'Average recorded cost of each crop cycle harvested in the last year.'),
('crop_sales_latest_season', 'Sales this season', 'money', 'latest season', 'kpi_crop_sales_latest_season', true, 'Sale value of all crop cycles in your most recent season.'),
('aqua_survival_pct', 'Survival %', 'percent', 'growing batches now', 'kpi_aqua_survival_pct', true, 'Fish still alive as a share of all fish stocked in batches that are growing now.'),
('aqua_biomass_kg', 'Biomass', 'number', 'now', 'kpi_aqua_biomass_kg', true, 'Kilograms of fish in the water now, from live count and the latest sample weight.'),
('aqua_fcr', 'Feed conversion ratio', 'number', 'growing batches and harvests in the last 12 months', 'kpi_aqua_fcr', false, 'Kilograms of feed for every kilogram of weight gained.'),
('aqua_cost_per_kg', 'Cost per kg', 'money', 'harvests in the last 12 months', 'kpi_aqua_cost_per_kg', false, 'Total cost of harvested batches divided by kilograms harvested.'),
('aqua_cost_in_water', 'Cost in the water', 'money', 'now', 'kpi_aqua_cost_in_water', null, 'Stocking, feed and other costs sunk into batches that are still growing.'),
('fish_catch_kg_30d', 'Catch', 'number', 'trips back in the last 30 days', 'kpi_fish_catch_kg_30d', true, 'Kilograms landed from trips that came back in the last 30 days.'),
('fish_landed_value_30d', 'Landed value', 'money', 'trips back in the last 30 days', 'kpi_fish_landed_value_30d', true, 'Value of the catch landed from trips back in the last 30 days.'),
('fish_value_per_trip_90d', 'Value per trip', 'money', 'trips back in the last 90 days', 'kpi_fish_value_per_trip_90d', true, 'Average landed value of each trip back in the last 90 days.'),
('fish_crew_pool_30d', 'Crew pool', 'money', 'trips back in the last 30 days', 'kpi_fish_crew_pool_30d', null, 'The crew''s share of net catch value on trips back in the last 30 days.'),
('mfg_units_made_30d', 'Units produced', 'count', 'last 30 days', 'kpi_mfg_units_made_30d', true, 'Good units finished on production orders in the last 30 days.'),
('mfg_batches_done_30d', 'Batches produced', 'count', 'last 30 days', 'kpi_mfg_batches_done_30d', true, 'Production orders finished in the last 30 days.'),
('mfg_yield_pct_30d', 'Yield %', 'percent', 'last 30 days', 'kpi_mfg_yield_pct_30d', true, 'Good units as a share of everything produced, good plus scrapped.'),
('mfg_scrap_pct_30d', 'Scrap %', 'percent', 'last 30 days', 'kpi_mfg_scrap_pct_30d', false, 'Scrapped units as a share of everything produced.'),
('mfg_scrap_cost_30d', 'Production waste', 'money', 'last 30 days', 'kpi_mfg_scrap_cost_30d', false, 'Cost of units scrapped during production in the last 30 days.'),
('mfg_orders_in_progress', 'Orders in production', 'count', 'now', 'kpi_mfg_orders_in_progress', null, 'Production orders being worked on now.'),
('mfg_order_backlog', 'Order backlog', 'count', 'now', 'kpi_mfg_order_backlog', null, 'Production orders confirmed or in progress and not yet finished.'),
('mfg_orders_late', 'Production orders late', 'count', 'now', 'kpi_mfg_orders_late', false, 'Unfinished production orders past their due date.'),
('mfg_on_time_pct_90d', 'On-time production', 'percent', 'last 90 days', 'kpi_mfg_on_time_pct_90d', true, 'Production orders finished on or before their due date.'),
('mfg_lead_days_90d', 'Production lead time', 'days', 'last 90 days', 'kpi_mfg_lead_days_90d', false, 'Average days from creating a production order to finishing it.'),
('mfg_time_variance_pct_90d', 'Labour time variance', 'percent', 'last 90 days', 'kpi_mfg_time_variance_pct_90d', false, 'Minutes actually charged on finished work orders against the minutes planned; above 0 means over plan.'),
('mfg_capacity_used_pct_7d', 'Capacity used', 'percent', 'last 7 days', 'kpi_mfg_capacity_used_pct_7d', true, 'Hours logged on work orders against the weekly hours of your active work centres.'),
('mfg_cost_per_unit_30d', 'Cost per unit', 'money', 'last 30 days', 'kpi_mfg_cost_per_unit_30d', false, 'Material, labour and scrap cost of production divided by good units made.'),
('mfg_cost_per_batch_30d', 'Cost per batch', 'money', 'last 30 days', 'kpi_mfg_cost_per_batch_30d', false, 'Average material, labour and scrap cost of production orders finished in the last 30 days.'),
('mfg_materials_share_pct_90d', 'Materials share of cost', 'percent', 'last 90 days', 'kpi_mfg_materials_share_pct_90d', null, 'Materials as a share of total production cost (materials, labour and scrap).'),
('mfg_downtime_hours_30d', 'Machine downtime', 'hours', 'last 30 days', 'kpi_mfg_downtime_hours_30d', false, 'Hours from a breakdown being reported to it being fixed, for repairs finished in the last 30 days.'),
('qc_failures_30d', 'Quality failures', 'count', 'last 30 days', 'kpi_qc_failures_30d', false, 'Failed quality checks plus HACCP checks outside their limit.'),
('qc_reject_pct_30d', 'Rejection rate', 'percent', 'last 30 days', 'kpi_qc_reject_pct_30d', false, 'Failed quality checks as a share of all checks passed or failed.'),
('mfg_failed_batches_30d', 'Failed batches', 'count', 'last 30 days', 'kpi_mfg_failed_batches_30d', false, 'Production orders with at least one failed quality check.'),
('gmp_batches_released_30d', 'Batches released', 'count', 'last 30 days', 'kpi_gmp_batches_released_30d', true, 'GMP batch records marked Released by QA.'),
('gmp_batches_on_hold', 'Batches on QC hold', 'count', 'now', 'kpi_gmp_batches_on_hold', false, 'GMP batch records still waiting for a QA decision.'),
('gmp_deviations_30d', 'Deviations', 'count', 'last 30 days', 'kpi_gmp_deviations_30d', false, 'GMP batch records with a deviation written down.'),
('crates_outstanding', 'Crates outstanding', 'count', 'now', 'kpi_crates_outstanding', false, 'Crates delivered to customers and not yet returned, from crate movement records.'),
('flock_output_per_day_7d', 'Daily output', 'number', 'last 7 days', 'kpi_flock_output_per_day_7d', true, 'Average eggs or litres of milk recorded per day across your flocks and herds.'),
('flock_mortality_pct_30d', 'Mortality %', 'percent', 'last 30 days', 'kpi_flock_mortality_pct_30d', false, 'Deaths recorded in 30 days as a share of your latest head count.'),
('book_lists_365d', 'School book lists', 'count', 'last 12 months', 'kpi_book_lists_365d', true, 'School book lists recorded in the last year.'),
('deliveries_today', 'Deliveries today', 'count', 'today', 'kpi_deliveries_today', null, 'Delivery and field jobs scheduled for today.'),
('deliveries_open', 'Deliveries due', 'count', 'now', 'kpi_deliveries_open', null, 'Delivery and field jobs not yet completed.'),
('items_in_stock_count', 'Items in stock', 'count', 'now', 'kpi_items_in_stock_count', true, 'Different items with at least one in stock.'),
('delivery_orders_per_platform_30d', 'Orders per channel', 'number', 'last 30 days', 'kpi_delivery_orders_per_platform_30d', true, 'Delivery orders per delivery platform.'),
('channel_commission_pct_30d', 'Commission %', 'percent', 'last 30 days', 'kpi_channel_commission_pct_30d', false, 'Platform commission as a share of the gross value of orders from sales channels.'),
('food_cost_pct_30d', 'Food cost %', 'percent', 'last 30 days', 'kpi_food_cost_pct_30d', false, 'Ingredient cost used by recipes as a share of what those dishes sold for.'),
('kitchen_prep_minutes_7d', 'Prep time', 'minutes', 'last 7 days', 'kpi_kitchen_prep_minutes_7d', false, 'Average minutes from sending an item to the kitchen to it being ready.'),
('covers_per_day_7d', 'Covers per day', 'number', 'last 7 days', 'kpi_covers_per_day_7d', true, 'Average guests seated at tables per day.'),
('courier_cost_per_order_30d', 'Cost per order', 'money', 'last 30 days', 'kpi_courier_cost_per_order_30d', false, 'Average courier fee per shipment.'),
('margin_per_unit_30d', 'Margin per unit', 'money', 'last 30 days', 'kpi_margin_per_unit_30d', true, 'Sale price less average cost, per unit sold through the shop or register.'),
('warranty_repairs_30d', 'Warranty claims', 'count', 'last 30 days', 'kpi_warranty_repairs_30d', false, 'Repairs logged under warranty.'),
('repair_turnaround_days_90d', 'Repair turnaround', 'days', 'last 90 days', 'kpi_repair_turnaround_days_90d', false, 'Average days from logging a repair to it being repaired.'),
('sell_through_pct_30d', 'Sell-through %', 'percent', 'last 30 days', 'kpi_sell_through_pct_30d', true, 'Units sold as a share of units sold plus units still on hand.'),
('markdown_pct_30d', 'Markdown %', 'percent', 'last 30 days', 'kpi_markdown_pct_30d', false, 'Discounts given as a share of full-price sales value.'),
('count_losses_90d', 'Shrinkage', 'money', 'last 90 days', 'kpi_count_losses_90d', false, 'Value of stock found missing when stock counts were applied.'),
('bookings_this_month', 'Bookings this month', 'count', 'this month', 'kpi_bookings_this_month', true, 'Confirmed bookings starting this month.'),
('venue_use_pct_month', 'Venue use %', 'percent', 'this month', 'kpi_venue_use_pct_month', true, 'Booked hours against the bookable hours set for this month.'),
('upcoming_events', 'Events booked', 'count', 'from today', 'kpi_upcoming_events', true, 'Planned or active events (projects) starting today or later.'),
('franchise_same_store_growth_pct', 'Same-store growth', 'percent', 'last month vs a year before', 'kpi_franchise_same_store_growth_pct', true, 'Sales growth of franchisees who reported both last month and the same month a year earlier.'),
('franchise_sales_per_branch', 'Sales per branch', 'money', 'latest month reported', 'kpi_franchise_sales_per_branch', true, 'Average sales reported per franchisee for the latest month.'),
('franchise_royalty_due', 'Royalty due', 'money', 'now', 'kpi_franchise_royalty_due', null, 'Unpaid balance on royalty invoices sent to franchisees.'),
('stock_value_per_location', 'Stock by branch', 'money', 'now', 'kpi_stock_value_per_location', null, 'Average stock value held at each active location.'),
('guesthouse_occupancy_pct_30d', 'Occupancy %', 'percent', 'last 30 days', 'kpi_guesthouse_occupancy_pct_30d', true, 'Room nights sold against room nights available.'),
('guesthouse_adr_30d', 'Average daily rate', 'money', 'last 30 days', 'kpi_guesthouse_adr_30d', true, 'Average nightly rate of room nights sold.'),
('guesthouse_revpar_30d', 'RevPAR', 'money', 'last 30 days', 'kpi_guesthouse_revpar_30d', true, 'Room revenue divided by room nights available.'),
('jw_grams_in_stock', 'Grams in stock', 'number', 'now', 'kpi_jw_grams_in_stock', null, 'Net grams of jewellery pieces in stock; the split by karat is on the Jewellery page.'),
('jw_karigar_wastage_pct_90d', 'Karigar wastage %', 'percent', 'last 90 days', 'kpi_jw_karigar_wastage_pct_90d', false, 'Grams wasted by karigars as a share of grams issued, on jobs received back.'),
('jw_buyback_value_30d', 'Old gold bought back', 'money', 'last 30 days', 'kpi_jw_buyback_value_30d', null, 'Value of old gold bought back from customers.'),
('quote_win_pct_90d', 'Quote win rate', 'percent', 'last 90 days', 'kpi_quote_win_pct_90d', true, 'Quotes accepted as a share of quotes accepted or declined.'),
('warehouse_receipt_tonnes', 'Tonnes in warehouse', 'number', 'now', 'kpi_warehouse_receipt_tonnes', null, 'Net tonnes on warehouse receipts that are issued and not yet delivered.'),
('steel_tonnes_in_stock', 'Steel in stock', 'number', 'now', 'kpi_steel_tonnes_in_stock', null, 'Tonnes in stock, from quantity times each item''s weight in kg.')
ON CONFLICT (key) DO UPDATE SET label = EXCLUDED.label, unit = EXCLUDED.unit, period = EXCLUDED.period, fn = EXCLUDED.fn,
  higher_is_better = EXCLUDED.higher_is_better, description = EXCLUDED.description;

INSERT INTO core.kpi_label_map (label_key, pack, measure, note) VALUES
-- agriculture
('yield per acre', '', 'crop_yield_per_acre', NULL),
('cost per crop', '', 'crop_cost_per_cycle', NULL),
('input stock', '', 'stock_value', NULL),
('sales per season', '', 'crop_sales_latest_season', NULL),
-- aquaculture
('survival %', '', 'aqua_survival_pct', NULL),
('feed conversion ratio', '', 'aqua_fcr', NULL),
('biomass kg', '', 'aqua_biomass_kg', NULL),
('cost per kg', '', 'aqua_cost_per_kg', NULL),
('cost in the water', '', 'aqua_cost_in_water', NULL),
-- fishing
('catch kg', '', 'fish_catch_kg_30d', NULL),
('landed value', '', 'fish_landed_value_30d', NULL),
('value per trip', '', 'fish_value_per_trip_90d', NULL),
('crew pool', '', 'fish_crew_pool_30d', NULL),
('top species', '', NULL, 'This is a name, not a number; see the top species on the Fishing page.'),
-- trade customers
('workshop balance', '', 'open_receivables', NULL),
('dealer balance', '', 'open_receivables', NULL),
('buyer balance', '', 'open_receivables', NULL),
('fill rate %', '', NULL, 'Needs back-orders: the app records what was sold, not what was ordered but couldn''t be supplied.'),
-- bakery and catering
('production waste', '', 'mfg_scrap_cost_30d', NULL),
('events booked', '', 'upcoming_events', NULL),
('margin per order', '', NULL, 'Needs each order''s sale price linked to its production cost; the app doesn''t join the two yet.'),
-- beverage bottling
('cases produced', '', 'mfg_units_made_30d', NULL),
('crates outstanding', '', 'crates_outstanding', NULL),
('deliveries today', '', 'deliveries_today', NULL),
-- bookstore
('titles in stock', '', 'items_in_stock_count', NULL),
('school orders', '', 'book_lists_365d', NULL),
-- cloud kitchen and restaurant
('orders per channel', '', 'delivery_orders_per_platform_30d', NULL),
('commission %', '', 'channel_commission_pct_30d', NULL),
('food cost %', '', 'food_cost_pct_30d', NULL),
('prep time', '', 'kitchen_prep_minutes_7d', NULL),
('covers', '', 'covers_per_day_7d', NULL),
('waste %', '', NULL, 'Needs stock write-offs marked as waste; the app records adjustments but not why stock was thrown away.'),
-- commodity trading
('open positions', '', NULL, 'Needs purchase and sale contracts with quantities; the app keeps warehouse receipts but not open trading positions.'),
('margin per tonne', '', NULL, 'Needs purchase and sale contracts priced per tonne to match buys against sells.'),
('price exposure', '', NULL, 'Needs open positions and a market price feed.'),
('stock in warehouse', 'commodity_trading', 'warehouse_receipt_tonnes', NULL),
-- dairy and poultry
('daily output', '', 'flock_output_per_day_7d', NULL),
('feed cost per unit', '', NULL, 'Flock records hold feed in kg but not its cost; needs feed priced per kg.'),
('mortality %', '', 'flock_mortality_pct_30d', NULL),
-- e-commerce, electronics, fashion
('cost per order', '', 'courier_cost_per_order_30d', NULL),
('margin per unit', '', 'margin_per_unit_30d', NULL),
('warranty claims', '', 'warranty_repairs_30d', NULL),
('repair turnaround', '', 'repair_turnaround_days_90d', NULL),
('sell-through %', '', 'sell_through_pct_30d', NULL),
('markdown %', '', 'markdown_pct_30d', NULL),
-- events venue
('venue use %', '', 'venue_use_pct_month', NULL),
('events this month', '', 'bookings_this_month', NULL),
-- food processing, process and pharma manufacturing, plastics
('batches produced', '', 'mfg_batches_done_30d', NULL),
('yield %', '', 'mfg_yield_pct_30d', NULL),
('batch yield %', '', 'mfg_yield_pct_30d', NULL),
('qc failures', '', 'qc_failures_30d', NULL),
('failed batches', '', 'mfg_failed_batches_30d', NULL),
('cost per batch', '', 'mfg_cost_per_batch_30d', NULL),
('batches released', '', 'gmp_batches_released_30d', NULL),
('batches on qc hold', '', 'gmp_batches_on_hold', NULL),
('deviations', '', 'gmp_deviations_30d', NULL),
('scrap %', '', 'mfg_scrap_pct_30d', NULL),
('lots on hold', '', NULL, 'Needs a hold status on stock lots; quality checks don''t put lots on hold yet.'),
('machine downtime', '', 'mfg_downtime_hours_30d', NULL),
-- franchise
('same-store growth', '', 'franchise_same_store_growth_pct', NULL),
('sales by branch', '', 'franchise_sales_per_branch', NULL),
('royalty due', '', 'franchise_royalty_due', NULL),
('stock by branch', '', 'stock_value_per_location', NULL),
-- furniture and hardware
('orders in workshop', '', 'mfg_orders_in_progress', NULL),
('materials cost %', '', 'mfg_materials_share_pct_90d', NULL),
('deliveries due', '', 'deliveries_open', NULL),
-- garments
('rejection rate', '', 'qc_reject_pct_30d', NULL),
('on-time shipment', '', 'mfg_on_time_pct_90d', NULL),
('cost per piece', '', 'mfg_cost_per_unit_30d', NULL),
('work in progress', 'garments', 'mfg_orders_in_progress', NULL),
-- grocery
('shrinkage', '', 'count_losses_90d', NULL),
-- hotel and guesthouse
('average daily rate', 'hospitality', 'guesthouse_adr_30d', NULL),
('revpar', 'hospitality', 'guesthouse_revpar_30d', NULL),
('occupancy %', 'hospitality', 'guesthouse_occupancy_pct_30d', NULL),
('guest rating', '', NULL, 'Needs guest reviews of stays; the app collects product reviews, not hotel ratings.'),
-- jewellery
('grams in stock by karat', '', 'jw_grams_in_stock', NULL),
('karigar wastage %', '', 'jw_karigar_wastage_pct_90d', NULL),
('old gold bought back', '', 'jw_buyback_value_30d', NULL),
-- make to order, manufacturing, print, steel
('order backlog', '', 'mfg_order_backlog', NULL),
('lead time', 'make_to_order', 'mfg_lead_days_90d', NULL),
('on-time delivery', 'make_to_order', 'mfg_on_time_pct_90d', NULL),
('on-time production', '', 'mfg_on_time_pct_90d', NULL),
('cost variance', '', 'mfg_time_variance_pct_90d', NULL),
('scrap rate', '', 'mfg_scrap_pct_30d', NULL),
('capacity used', '', 'mfg_capacity_used_pct_7d', NULL),
('quote win rate', '', 'quote_win_pct_90d', NULL),
('machine use', '', 'mfg_capacity_used_pct_7d', NULL),
('margin per job', '', NULL, 'Needs each job''s invoice linked to its production cost; the app doesn''t join the two yet.'),
('jobs late', 'print_packaging', 'mfg_orders_late', NULL),
('overdue jobs', 'steel_fabrication', 'mfg_orders_late', NULL),
('jobs in progress', '', 'mfg_orders_in_progress', NULL),
('steel in stock (t)', '', 'steel_tonnes_in_stock', NULL)
ON CONFLICT (label_key, pack) DO UPDATE SET measure = EXCLUDED.measure, note = EXCLUDED.note;
