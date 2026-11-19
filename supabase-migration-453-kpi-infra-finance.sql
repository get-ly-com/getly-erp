-- 453: Industry KPI measures for infrastructure, finance and logistics packs (on the 449 framework).
-- Each measure reads the company's own data; names the app has no data for get an honest note instead.
-- Packs: construction, property_mgmt, real_estate_dev, trades, courier_transport, fleet_logistics, import_export, trading,
-- warehousing, energy, oil_gas, mining, public_sector, media, bank_coop, community_religious, insurance_agency, insurer,
-- microfinance, nonprofit, saas, cleaning_facility, equipment_rental, photography_studio, travel_agency, waste_recycling,
-- isp_telecom, car_rental, air_charter, parking, water_utility, car_dealer.

-- Construction and property -----------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_retention_held(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(c.retention_amount) FILTER (WHERE c.kind = 'progress' AND i.status IN ('sent', 'partial', 'paid')), 0)
       - coalesce(sum(c.retention_amount) FILTER (WHERE c.kind = 'release' AND i.status <> 'void'), 0)
  FROM projects.progress_claims c JOIN accounting.invoices i ON i.id = c.invoice_id WHERE c.tenant_id = p_tenant;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_job_cost_to_complete(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT sum(greatest(p.budget_amount - coalesce((SELECT sum(b.actual_cost) FROM projects.boq_lines b WHERE b.project_id = p.id), 0), 0))
  FROM projects.projects p WHERE p.tenant_id = p_tenant AND p.status IN ('planned', 'active', 'on_hold') AND p.budget_amount IS NOT NULL;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_repairs_open(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM accounting.rental_repairs r JOIN field.jobs j ON j.id = r.job_id
  WHERE r.tenant_id = p_tenant AND j.status NOT IN ('completed', 'cancelled');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_units_sold(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM accounting.rental_units WHERE tenant_id = p_tenant AND sale_status = 'sold';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_overdue_instalments(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)), 0)
  FROM accounting.sale_milestones m JOIN accounting.sale_plans p ON p.id = m.plan_id JOIN accounting.invoices i ON i.id = m.invoice_id
  WHERE m.tenant_id = p_tenant AND p.status <> 'cancelled' AND i.status IN ('sent', 'partial') AND i.due_date < current_date;
$$;

-- Field service, courier and fleet ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_jobs_per_technician(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round((SELECT count(*) FROM field.jobs WHERE tenant_id = p_tenant AND status = 'completed' AND completed_at >= now() - interval '30 days')::numeric
    / nullif((SELECT count(*) FROM field.technicians WHERE tenant_id = p_tenant AND active), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_first_time_fix_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * count(*) FILTER (WHERE first_time_fix) / nullif(count(*) FILTER (WHERE first_time_fix IS NOT NULL), 0), 1)
  FROM field.jobs WHERE tenant_id = p_tenant AND status = 'completed' AND completed_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_on_time_jobs_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * count(*) FILTER (WHERE completed_at <= window_end) / nullif(count(*), 0), 1)
  FROM field.jobs WHERE tenant_id = p_tenant AND status = 'completed' AND completed_at >= now() - interval '30 days' AND window_end IS NOT NULL;
$$;

-- Kilometres driven in the last 30 days: from finished trips, else from fuel-log odometer readings.
CREATE OR REPLACE FUNCTION core.kpi_if_km_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(
    nullif((SELECT sum(end_km - start_km) FROM field.trips WHERE tenant_id = p_tenant AND status IN ('done', 'invoiced')
      AND trip_date >= current_date - 30 AND end_km > start_km), 0),
    nullif((SELECT sum(span) FROM (SELECT max(odometer_km) - min(odometer_km) AS span FROM field.fuel_logs
      WHERE tenant_id = p_tenant AND fill_date >= current_date - 30 AND odometer_km IS NOT NULL GROUP BY vehicle_id) s), 0));
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_fuel_spend(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(cost), 0) FROM field.fuel_logs WHERE tenant_id = p_tenant AND fill_date >= current_date - 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_cost_per_km(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round((
      core.kpi_if_fuel_spend(p_tenant)
      + coalesce((SELECT sum(cost) FROM field.vehicle_services WHERE tenant_id = p_tenant AND service_date >= current_date - 30), 0)
      + coalesce((SELECT sum(coalesce(toll_cost, 0) + coalesce(driver_cost, 0) + coalesce(other_cost, 0)) FROM field.trips
          WHERE tenant_id = p_tenant AND status IN ('done', 'invoiced') AND trip_date >= current_date - 30), 0)
    ) / nullif(core.kpi_if_km_30d(p_tenant), 0), 2);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_fuel_cost_per_km(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(core.kpi_if_fuel_spend(p_tenant) / nullif(core.kpi_if_km_30d(p_tenant), 0), 2);
$$;

-- Litres per 100 km over 90 days: per vehicle, fuel after the first fill in the window over the distance between fills.
CREATE OR REPLACE FUNCTION core.kpi_if_litres_per_100km(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * sum(litres) / nullif(sum(span), 0), 1) FROM (
    SELECT sum(litres) FILTER (WHERE rn > 1) AS litres, max(odometer_km) - min(odometer_km) AS span
    FROM (SELECT vehicle_id, litres, odometer_km, row_number() OVER (PARTITION BY vehicle_id ORDER BY odometer_km, fill_date) rn
          FROM field.fuel_logs WHERE tenant_id = p_tenant AND fill_date >= current_date - 90 AND odometer_km IS NOT NULL) f
    GROUP BY vehicle_id HAVING count(*) > 1) v;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_profit_per_vehicle(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round((
      coalesce((SELECT sum(coalesce(revenue, 0) - coalesce(toll_cost, 0) - coalesce(driver_cost, 0) - coalesce(other_cost, 0)) FROM field.trips
        WHERE tenant_id = p_tenant AND status IN ('done', 'invoiced') AND trip_date >= current_date - 30), 0)
      - core.kpi_if_fuel_spend(p_tenant)
      - coalesce((SELECT sum(cost) FROM field.vehicle_services WHERE tenant_id = p_tenant AND service_date >= current_date - 30), 0)
    ) / nullif((SELECT count(*) FROM field.vehicles WHERE tenant_id = p_tenant AND status <> 'retired'), 0), 2);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_revenue_per_trip(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(revenue), 2) FROM field.trips
  WHERE tenant_id = p_tenant AND status IN ('done', 'invoiced') AND trip_date >= current_date - 30 AND revenue IS NOT NULL;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_driver_shifts_over_limit(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM field.driver_shifts
  WHERE tenant_id = p_tenant AND started_at >= now() - interval '7 days' AND nullif(btrim(over_limit), '') IS NOT NULL;
$$;

-- Trade, import and warehousing -------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_landed_cost_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * sum(lc.total) / nullif(sum(v.value), 0), 1)
  FROM inventory.landed_costs lc
  JOIN LATERAL (SELECT sum((rl.quantity - coalesce(rl.rejected, 0)) * coalesce(l.cost_before, 0)) AS value
    FROM inventory.landed_cost_lines l JOIN procure.receipt_lines rl ON rl.receipt_id = lc.receipt_id AND rl.item_id = l.item_id
    WHERE l.landed_cost_id = lc.id) v ON true
  WHERE lc.tenant_id = p_tenant AND lc.entry_date >= current_date - 90;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_orders_awaiting_receipt(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM accounting.purchase_orders po
  WHERE po.tenant_id = p_tenant AND po.status IN ('approved', 'billed')
    AND NOT EXISTS (SELECT 1 FROM procure.receipts r WHERE r.po_id = po.id);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_fx_gain_loss_ytd(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(l.credit - l.debit), 0)
  FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
  WHERE l.tenant_id = p_tenant AND a.code IN ('7100', '7110') AND e.entry_date >= date_trunc('year', current_date)::date;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_pick_fill_rate(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * sum(least(coalesce(pl.picked, 0), pl.quantity)) / nullif(sum(pl.quantity), 0), 1)
  FROM procure.pick_lines pl JOIN procure.pick_lists p ON p.id = pl.pick_list_id
  WHERE p.tenant_id = p_tenant AND p.status = 'shipped' AND p.shipped_on >= current_date - 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_pick_accuracy(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * count(*) FILTER (WHERE coalesce(pl.picked, 0) = pl.quantity) / nullif(count(*), 0), 1)
  FROM procure.pick_lines pl JOIN procure.pick_lists p ON p.id = pl.pick_list_id
  WHERE p.tenant_id = p_tenant AND p.status = 'shipped' AND p.shipped_on >= current_date - 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_orders_shipped(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM procure.pick_lists WHERE tenant_id = p_tenant AND status = 'shipped' AND shipped_on >= current_date - 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_client_bins_used(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(greatest(b, 0)), 0) FROM (
    SELECT sum(coalesce(bins, 0)) AS b FROM inventory.client_stock_moves WHERE tenant_id = p_tenant GROUP BY customer_id, sku) x;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_storage_revenue(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(amount), 0) FROM inventory.storage_bills
  WHERE tenant_id = p_tenant AND month = date_trunc('month', current_date - interval '1 month')::date;
$$;

-- Energy, oil and gas, mining ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_energy_mwh_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(CASE WHEN lower(unit) = 'mwh' THEN quantity WHEN lower(unit) = 'kwh' THEN quantity / 1000 WHEN lower(unit) = 'gwh' THEN quantity * 1000 END), 2)
  FROM mfg.res_production WHERE tenant_id = p_tenant AND log_date >= current_date - 30 AND lower(unit) IN ('mwh', 'kwh', 'gwh');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_energy_billed_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(i.amount), 0) FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status <> 'void' AND i.invoice_date >= current_date - 30 AND i.id IN (
    SELECT invoice_id FROM mfg.res_meter_readings WHERE tenant_id = p_tenant AND invoice_id IS NOT NULL
    UNION SELECT invoice_id FROM mfg.en_intervals WHERE tenant_id = p_tenant AND invoice_id IS NOT NULL
    UNION SELECT invoice_id FROM mfg.en_capacity_bills WHERE tenant_id = p_tenant AND invoice_id IS NOT NULL
    UNION SELECT invoice_id FROM mfg.en_claims WHERE tenant_id = p_tenant AND invoice_id IS NOT NULL);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_unbilled_readings(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM mfg.res_meter_readings WHERE tenant_id = p_tenant AND invoice_id IS NULL AND consumption > 0;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_equipment_hours_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(hours), 0) FROM mfg.res_equipment_hours WHERE tenant_id = p_tenant AND log_date >= current_date - 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_days_since_lti(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT current_date - max(occurred_on) FROM mfg.res_incidents WHERE tenant_id = p_tenant AND lost_days > 0;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_barrels_per_day(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(quantity) / 30, 1) FROM mfg.res_production
  WHERE tenant_id = p_tenant AND log_date >= current_date - 30 AND lower(unit) IN ('bbl', 'bbls', 'barrel', 'barrels');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_production_value_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(value), 0) FROM mfg.res_production WHERE tenant_id = p_tenant AND log_date >= current_date - 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_tonnes_produced_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(CASE WHEN lower(unit) = 'kg' THEN quantity / 1000 ELSE quantity END), 1) FROM mfg.res_production
  WHERE tenant_id = p_tenant AND log_date >= current_date - 30 AND lower(unit) IN ('t', 'ton', 'tons', 'tonne', 'tonnes', 'kg');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_open_hse_actions(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM mfg.res_incident_actions WHERE tenant_id = p_tenant AND done_on IS NULL;
$$;

-- Royalties and levies payable (account 2450, created when royalties are first posted).
CREATE OR REPLACE FUNCTION core.kpi_if_royalties_owed(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(l.credit - l.debit), 0)
  FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
  WHERE l.tenant_id = p_tenant AND a.code = '2450';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_services_overdue(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM mfg.maint_schedules s JOIN mfg.equipment e ON e.id = s.equipment_id
  WHERE s.tenant_id = p_tenant AND s.active AND e.status = 'active' AND (
    (s.every_days IS NOT NULL AND coalesce(s.last_done_on, s.created_at::date) + s.every_days < current_date)
    OR (s.every_hours IS NOT NULL AND coalesce(e.usage_hours, 0) - coalesce(s.last_done_hours, 0) >= s.every_hours));
$$;

-- Public sector ------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_ps_budget_available(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT sum(accounting.ps_available(p_tenant, a.fiscal_year, a.fund_id, a.account_id))
  FROM accounting.ps_appropriations a
  WHERE a.tenant_id = p_tenant AND a.fiscal_year = accounting.ps_fy(p_tenant, current_date);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_ps_committed(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(accounting.ps_committed(p_tenant, a.fiscal_year, a.fund_id, a.account_id)), 0)
  FROM accounting.ps_appropriations a
  WHERE a.tenant_id = p_tenant AND a.fiscal_year = accounting.ps_fy(p_tenant, current_date);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_ps_budget_used_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * sum(accounting.ps_spent(p_tenant, a.fiscal_year, a.fund_id, a.account_id)) / nullif(sum(a.original + a.amended), 0), 1)
  FROM accounting.ps_appropriations a
  WHERE a.tenant_id = p_tenant AND a.fiscal_year = accounting.ps_fy(p_tenant, current_date);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_permits_due_renewal(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM accounting.ps_permits
  WHERE tenant_id = p_tenant AND status = 'approved' AND expires_on BETWEEN current_date AND current_date + 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_permit_fees_invoiced(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(i.amount), 0) FROM accounting.ps_permits p JOIN accounting.invoices i ON i.id = p.invoice_id
  WHERE p.tenant_id = p_tenant AND i.status <> 'void' AND i.invoice_date >= date_trunc('year', current_date)::date;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_grants_paid(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(amount), 0) FROM accounting.ps_award_payments
  WHERE tenant_id = p_tenant AND paid_on >= accounting.ps_fy_start(p_tenant, accounting.ps_fy(p_tenant, current_date));
$$;

-- Media ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_production_spend_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * (SELECT sum(c.amount) FROM projects.media_costs c JOIN projects.projects p ON p.id = c.project_id
      WHERE c.tenant_id = p_tenant AND p.status IN ('planned', 'active', 'on_hold'))
    / nullif((SELECT sum(b.budget) FROM projects.media_budget_lines b JOIN projects.projects p ON p.id = b.project_id
      WHERE b.tenant_id = p_tenant AND p.status IN ('planned', 'active', 'on_hold')), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_media_royalties_owed(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(coalesce(payable_fx, payable)), 0) FROM projects.media_royalty_statements
  WHERE tenant_id = p_tenant AND paid_at IS NULL AND coalesce(payable_fx, payable) > 0;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_advances_unrecouped(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(greatest(c.advance - coalesce((SELECT sum(s.recouped) FROM projects.media_royalty_statements s WHERE s.contract_id = c.id), 0), 0)), 0)
  FROM projects.media_royalty_contracts c WHERE c.tenant_id = p_tenant AND c.active AND coalesce(c.advance, 0) > 0;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_ad_inventory_sold_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * (SELECT sum(l.quantity) FROM projects.media_io_lines l JOIN projects.media_insertion_orders o ON o.id = l.io_id
      JOIN projects.media_ad_slots s ON s.id = l.slot_id
      WHERE l.tenant_id = p_tenant AND o.status <> 'cancelled' AND s.active AND l.run_date BETWEEN current_date AND current_date + 29)
    / nullif((SELECT sum(capacity_per_day) * 30 FROM projects.media_ad_slots WHERE tenant_id = p_tenant AND active AND capacity_per_day > 0), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_licence_fees_invoiced(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(i.amount), 0) FROM projects.media_rights r JOIN accounting.invoices i ON i.id = r.invoice_id
  WHERE r.tenant_id = p_tenant AND r.direction = 'out' AND i.status <> 'void' AND i.invoice_date >= date_trunc('year', current_date)::date;
$$;

-- Banking, lending and insurance --------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_total_deposits(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(balance), 0) FROM accounting.deposit_accounts WHERE tenant_id = p_tenant AND status = 'open';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_interest_owed_depositors(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(accrued_unposted), 0) FROM accounting.deposit_accounts WHERE tenant_id = p_tenant AND status = 'open';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_till_differences(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(abs(difference)), 0) FROM accounting.teller_sessions
  WHERE tenant_id = p_tenant AND status = 'closed' AND closed_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_txns_awaiting_approval(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT (SELECT count(*) FROM accounting.deposit_txns WHERE tenant_id = p_tenant AND status = 'pending')
       + (SELECT count(*) FROM accounting.fin_payment_orders WHERE tenant_id = p_tenant AND status = 'draft');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_loan_loss_provision(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT required FROM accounting.loan_provision_runs WHERE tenant_id = p_tenant ORDER BY as_of DESC, created_at DESC LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_loans_outstanding(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(s.principal_due - s.principal_paid), 0)
  FROM accounting.loan_schedule s JOIN accounting.loans l ON l.id = s.loan_id
  WHERE l.tenant_id = p_tenant AND l.status = 'active';
$$;

-- Share of outstanding principal on loans whose oldest unpaid instalment is more than p_days late (as accounting.portfolio_at_risk).
CREATE OR REPLACE FUNCTION core.kpi_if_loans_at_risk_pct(p_tenant uuid, p_days int) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH l AS (
    SELECT (SELECT sum(principal_due - principal_paid) FROM accounting.loan_schedule s WHERE s.loan_id = ln.id) AS principal_left,
      (SELECT current_date - min(due_date) FROM accounting.loan_schedule s WHERE s.loan_id = ln.id AND s.due_date < current_date
        AND principal_paid + interest_paid < principal_due + interest_due) AS days
    FROM accounting.loans ln WHERE ln.tenant_id = p_tenant AND ln.status = 'active')
  SELECT round(100 * coalesce(sum(principal_left) FILTER (WHERE days > p_days), 0) / nullif(sum(principal_left), 0), 1) FROM l;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_par30_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT core.kpi_if_loans_at_risk_pct(p_tenant, 30);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_default_rate_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT core.kpi_if_loans_at_risk_pct(p_tenant, 90);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_written_premium_12m(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(premium), 0) FROM accounting.ins_policies WHERE tenant_id = p_tenant AND start_date >= current_date - 365;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_unearned_premium(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT upr FROM accounting.ins_upr_runs WHERE tenant_id = p_tenant ORDER BY as_of DESC, created_at DESC LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_open_claims(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM accounting.ins_claims WHERE tenant_id = p_tenant AND status IN ('notified', 'approved');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_claim_reserves(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(reserve), 0) FROM accounting.ins_claims WHERE tenant_id = p_tenant AND status IN ('notified', 'approved');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_loss_ratio_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * (
      SELECT coalesce(sum(CASE WHEN status = 'paid' THEN coalesce(paid_amount, 0) WHEN status IN ('notified', 'approved') THEN coalesce(reserve, 0) ELSE 0 END), 0)
      FROM accounting.ins_claims WHERE tenant_id = p_tenant AND loss_date >= current_date - 365)
    / nullif(core.kpi_if_written_premium_12m(p_tenant), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_commission_income_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(l.credit - l.debit), 0)
  FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
  WHERE l.tenant_id = p_tenant AND a.type = 'revenue' AND a.name ILIKE 'commission%' AND e.entry_date >= current_date - 30;
$$;

-- Of policies (subscriptions) that reached the end of their first term, the share still running.
CREATE OR REPLACE FUNCTION core.kpi_if_policy_renewal_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * count(*) FILTER (WHERE status IN ('active', 'past_due') AND periods_billed >= 2) / nullif(count(*), 0), 1)
  FROM billing.subscriptions
  WHERE tenant_id = p_tenant AND start_date + (interval_count * CASE interval_unit WHEN 'week' THEN interval '1 week'
    WHEN 'month' THEN interval '1 month' ELSE interval '1 year' END) <= current_date;
$$;

-- Giving, non-profit and SaaS ------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_monthly_giving(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(mrr), 0) FROM billing.subscriptions WHERE tenant_id = p_tenant AND status IN ('active', 'past_due');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_recurring_givers(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(DISTINCT customer_id) FROM billing.subscriptions WHERE tenant_id = p_tenant AND status IN ('active', 'past_due');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_event_attendance_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM scheduler.bookings
  WHERE tenant_id = p_tenant AND attendance = 'attended' AND starts_at >= now() - interval '30 days' AND starts_at <= now();
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_fund_balances(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(l.credit - l.debit), 0)
  FROM accounting.funds f JOIN accounting.journal_lines l ON l.tenant_id = f.tenant_id AND l.cost_center_id = f.cost_center_id
  JOIN accounting.accounts a ON a.id = l.account_id
  WHERE f.tenant_id = p_tenant AND a.type IN ('revenue', 'expense');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_fund_income_month(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(l.credit - l.debit), 0)
  FROM accounting.funds f JOIN accounting.journal_lines l ON l.tenant_id = f.tenant_id AND l.cost_center_id = f.cost_center_id
  JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
  WHERE f.tenant_id = p_tenant AND a.type = 'revenue' AND e.entry_date >= date_trunc('month', current_date)::date;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_grant_spend_ytd(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(l.debit - l.credit), 0)
  FROM accounting.funds f JOIN accounting.journal_lines l ON l.tenant_id = f.tenant_id AND l.cost_center_id = f.cost_center_id
  JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
  WHERE f.tenant_id = p_tenant AND a.type = 'expense' AND e.entry_date >= date_trunc('year', current_date)::date
    AND EXISTS (SELECT 1 FROM accounting.grants g WHERE g.fund_id = f.id);
$$;

-- Donors who paid in the 12 months before last and paid again in the last 12 months.
CREATE OR REPLACE FUNCTION core.kpi_if_donor_retention_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH p AS (
    SELECT DISTINCT i.customer_id, (p.payment_date >= current_date - 365) AS recent
    FROM accounting.payments p JOIN accounting.invoices i ON i.id = p.invoice_id
    WHERE p.tenant_id = p_tenant AND p.voided_at IS NULL AND NOT coalesce(p.is_write_off, false) AND i.customer_id IS NOT NULL
      AND p.payment_date >= current_date - 730)
  SELECT round(100.0 * count(*) FILTER (WHERE EXISTS (SELECT 1 FROM p r WHERE r.customer_id = o.customer_id AND r.recent)) / nullif(count(*), 0), 1)
  FROM p o WHERE NOT o.recent;
$$;

-- Invoiced last 30 days by customers who were invoiced 12-13 months ago, over what they were invoiced then.
CREATE OR REPLACE FUNCTION core.kpi_if_net_revenue_retention_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH x AS (
    SELECT i.customer_id, i.invoice_date, i.amount FROM billing.subscription_invoices si JOIN accounting.invoices i ON i.id = si.invoice_id
    WHERE si.tenant_id = p_tenant AND i.status <> 'void' AND i.customer_id IS NOT NULL),
  base AS (SELECT customer_id, sum(amount) amt FROM x WHERE invoice_date BETWEEN current_date - 395 AND current_date - 366 GROUP BY customer_id)
  SELECT round(100 * coalesce((SELECT sum(x.amount) FROM x WHERE x.invoice_date > current_date - 30 AND x.customer_id IN (SELECT customer_id FROM base)), 0)
    / nullif((SELECT sum(amt) FROM base), 0), 1);
$$;

-- Months of new recurring revenue needed to earn back marketing spend (last 90 days).
CREATE OR REPLACE FUNCTION core.kpi_if_cac_payback_months(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round((SELECT sum(amount) FROM marketing.spend WHERE tenant_id = p_tenant AND spent_on >= current_date - 90)
    / nullif((SELECT sum(mrr) FROM billing.subscriptions WHERE tenant_id = p_tenant AND activated_at >= now() - interval '90 days'
        AND status IN ('active', 'past_due')), 0), 1);
$$;

-- Services, rentals and records ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_site_checks_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'site_check' AND status <> 'cancelled' AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_active_sites_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(DISTINCT coalesce(customer_id::text, '') || '|' || lower(btrim(coalesce(data->>'area', '')))) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'site_check' AND status <> 'cancelled' AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_staff_hours_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(hours), 0) FROM hr.attendance WHERE tenant_id = p_tenant AND work_date >= current_date - 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_rental_units_out(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(l.quantity), 0) FROM billing.rental_lines l JOIN billing.rental_orders o ON o.id = l.order_id
  WHERE o.tenant_id = p_tenant AND o.status IN ('picked_up', 'late');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_rental_overdue_returns(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM billing.rental_orders
  WHERE tenant_id = p_tenant AND (status = 'late' OR (status = 'picked_up' AND return_at < now()));
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_rental_utilisation_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * core.kpi_if_rental_units_out(p_tenant)
    / nullif((SELECT sum(units) FROM billing.rental_items WHERE tenant_id = p_tenant AND is_active), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_repairs_pending(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM mfg.maint_requests WHERE tenant_id = p_tenant AND status IN ('new', 'in_progress');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_vehicles_in_service(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM field.vehicles WHERE tenant_id = p_tenant AND status = 'active';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_bookings_next_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM scheduler.bookings
  WHERE tenant_id = p_tenant AND status = 'booked' AND starts_at BETWEEN now() AND now() + interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_galleries_open(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM commerce.ir_records WHERE tenant_id = p_tenant AND type_code = 'gallery' AND status = 'open';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_average_invoice_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(amount), 2) FROM accounting.invoices
  WHERE tenant_id = p_tenant AND status IN ('sent', 'partial', 'paid') AND invoice_date >= current_date - 90;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_supplier_bookings_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'booking' AND status <> 'cancelled' AND created_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_supplier_balance(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(amount - coalesce(amount_paid, 0)), 0) FROM accounting.bills WHERE tenant_id = p_tenant AND status IN ('open', 'partial');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_weighbridge_today(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'weighbridge' AND status <> 'cancelled' AND created_at >= date_trunc('day', now());
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_tonnes_weighed_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(greatest((data->>'gross_kg')::numeric - (data->>'tare_kg')::numeric, 0)) / 1000, 2) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'weighbridge' AND status <> 'cancelled' AND created_at >= now() - interval '30 days'
    AND (data->>'gross_kg') ~ '^[0-9]+(\.[0-9]+)?$' AND (data->>'tare_kg') ~ '^[0-9]+(\.[0-9]+)?$';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_water_connections(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(DISTINCT lower(btrim(data->>'meter'))) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'meter_reading' AND status <> 'cancelled' AND nullif(btrim(data->>'meter'), '') IS NOT NULL;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_water_billed_volume_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum((data->>'_usage')::numeric), 2) FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'meter_reading' AND status <> 'cancelled' AND billed_invoice_id IS NOT NULL
    AND created_at >= now() - interval '30 days' AND (data->>'_usage') ~ '^-?[0-9]+(\.[0-9]+)?$';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_water_collection_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100 * sum(coalesce(i.amount_paid, 0)) / nullif(sum(i.amount - coalesce(i.amount_credited, 0)), 0), 1)
  FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date >= current_date - 90
    AND i.id IN (SELECT billed_invoice_id FROM commerce.ir_records WHERE tenant_id = p_tenant AND type_code = 'meter_reading' AND billed_invoice_id IS NOT NULL);
$$;

-- Telecoms ------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_isp_active_lines(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM billing.isp_connections WHERE tenant_id = p_tenant AND status = 'active';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_isp_suspended_lines(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM billing.isp_connections WHERE tenant_id = p_tenant AND status = 'suspended';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_isp_overdue_past_grace(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM billing.isp_connections c
  WHERE c.tenant_id = p_tenant AND c.status IN ('active', 'suspended') AND EXISTS (
    SELECT 1 FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = c.customer_id AND i.status IN ('sent', 'partial')
      AND i.due_date < current_date - coalesce((SELECT grace_days FROM billing.isp_settings WHERE tenant_id = p_tenant), 15));
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_isp_extra_data_billed(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(overage_amount), 0) FROM billing.isp_usage
  WHERE tenant_id = p_tenant AND invoice_id IS NOT NULL AND period >= (date_trunc('month', current_date) - interval '1 month')::date;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_isp_open_outages(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM billing.isp_outages WHERE tenant_id = p_tenant AND resolved_at IS NULL;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_isp_lines_per_asset(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(core.kpi_if_isp_active_lines(p_tenant)
    / nullif((SELECT count(*) FROM billing.isp_assets WHERE tenant_id = p_tenant AND status <> 'retired'), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_isp_call_text_revenue(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(cost), 0) FROM billing.isp_cdrs WHERE tenant_id = p_tenant AND started_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_isp_numbers_in_use(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM billing.isp_numbers WHERE tenant_id = p_tenant AND status = 'assigned';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_isp_ip_pool_use_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * (SELECT count(*) FROM billing.isp_ip_assignments a JOIN billing.isp_ip_pools p ON p.id = a.pool_id
      WHERE a.tenant_id = p_tenant AND family(p.cidr) = 4)
    / nullif((SELECT sum(power(2, 32 - masklen(cidr))::bigint - 2) FROM billing.isp_ip_pools WHERE tenant_id = p_tenant AND family(cidr) = 4), 0), 1);
$$;

-- Aviation ------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_flight_hours_per_aircraft(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce((SELECT sum(block_hours) FROM field.aircraft_flights WHERE tenant_id = p_tenant AND flight_date >= current_date - 30), 0)
    / nullif((SELECT count(*) FROM field.aircraft WHERE tenant_id = p_tenant AND status <> 'retired'), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_charter_revenue_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(coalesce(i.amount, coalesce(c.est_hours, 0) * coalesce(c.hourly_rate, 0) + coalesce(c.fees, 0))), 0)
  FROM field.charters c LEFT JOIN accounting.invoices i ON i.id = c.invoice_id AND i.status <> 'void'
  WHERE c.tenant_id = p_tenant AND c.status IN ('flown', 'invoiced') AND c.depart_on >= current_date - 30;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_charter_quote_to_booking_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * count(*) FILTER (WHERE status IN ('booked', 'flown', 'invoiced')) / nullif(count(*), 0), 1)
  FROM field.charters WHERE tenant_id = p_tenant AND created_at >= now() - interval '90 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_aircraft_maint_overdue(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM field.aircraft_maint_items m JOIN field.aircraft a ON a.id = m.aircraft_id
  WHERE m.tenant_id = p_tenant AND m.active AND a.status <> 'retired' AND (
    (m.every_hours IS NOT NULL AND coalesce(a.total_hours, 0) - coalesce(m.last_done_hours, 0) >= m.every_hours)
    OR (m.every_cycles IS NOT NULL AND coalesce(a.total_cycles, 0) - coalesce(m.last_done_cycles, 0) >= m.every_cycles)
    OR (m.every_months IS NOT NULL AND coalesce(m.last_done_on, m.created_at::date) + make_interval(months => m.every_months) < current_date));
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_crew_max_hours_28d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT max(h) FROM (SELECT sum(flight_hours) AS h FROM field.crew_duty
    WHERE tenant_id = p_tenant AND duty_start >= now() - interval '28 days' GROUP BY crew_id) x;
$$;

-- Parking -------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_parking_occupancy_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(100.0 * (SELECT count(*) FROM commerce.pk_tickets t JOIN commerce.pk_lots l ON l.id = t.lot_id
      WHERE t.tenant_id = p_tenant AND t.status = 'in' AND l.active)
    / nullif((SELECT sum(capacity) FROM commerce.pk_lots WHERE tenant_id = p_tenant AND active), 0), 1);
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_parking_takings_per_day(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(fee), 0) / 30, 2) FROM commerce.pk_tickets
  WHERE tenant_id = p_tenant AND paid_at >= now() - interval '30 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_parking_average_stay(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(minutes)) FROM commerce.pk_tickets
  WHERE tenant_id = p_tenant AND status = 'out' AND exited_at >= now() - interval '30 days' AND minutes IS NOT NULL;
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_parking_active_passes(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM commerce.pk_passes WHERE tenant_id = p_tenant AND current_date BETWEEN valid_from AND valid_to;
$$;

-- Car dealers ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_if_dealer_profit_per_car(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(d.sale_price - coalesce(v.purchase_cost, 0)
    - coalesce((SELECT sum(r.amount) FROM field.dealer_recon_costs r WHERE r.vehicle_id = v.id), 0)), 2)
  FROM field.dealer_deals d JOIN field.dealer_vehicles v ON v.id = d.vehicle_id
  WHERE d.tenant_id = p_tenant AND d.status = 'invoiced' AND d.invoiced_at >= now() - interval '90 days';
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_dealer_days_in_stock(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(current_date - coalesce(purchased_on, created_at::date))) FROM field.dealer_vehicles
  WHERE tenant_id = p_tenant AND status IN ('in_stock', 'reserved');
$$;

CREATE OR REPLACE FUNCTION core.kpi_if_dealer_cars_sold_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*) FROM field.dealer_deals WHERE tenant_id = p_tenant AND status = 'invoiced' AND invoiced_at >= now() - interval '30 days';
$$;

-- Lock every measure down: only core.kpi_run (via core.industry_kpis) calls them.
DO $$
DECLARE f regprocedure;
BEGIN
  FOR f IN SELECT p.oid::regprocedure FROM pg_proc p WHERE p.pronamespace = 'core'::regnamespace AND p.proname LIKE 'kpi\_if\_%' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;

-- Registry ------------------------------------------------------------------------------------------
INSERT INTO core.kpi_measures (key, label, unit, period, fn, higher_is_better, description) VALUES
('if_retention_held', 'Retention held', 'money', 'now', 'kpi_if_retention_held', NULL, 'Retention customers are holding back on sent progress claims, less retention already released.'),
('if_job_cost_to_complete', 'Cost to complete', 'money', 'now', 'kpi_if_job_cost_to_complete', false, 'Open jobs'' budgets less the actual costs entered on their bill of quantities (bills and purchase orders are not linked to jobs yet).'),
('if_repairs_open', 'Repairs open', 'count', 'now', 'kpi_if_repairs_open', false, 'Tenant repair requests whose job is not completed or cancelled.'),
('if_units_sold', 'Units sold', 'count', 'to date', 'kpi_if_units_sold', true, 'Units marked sold on the unit board.'),
('if_overdue_instalments', 'Overdue instalments', 'money', 'now', 'kpi_if_overdue_instalments', false, 'Unpaid amount on instalment invoices that are past their due date.'),
('if_jobs_per_technician', 'Jobs per technician', 'number', 'last 30 days', 'kpi_if_jobs_per_technician', true, 'Jobs completed in the last 30 days for each active technician.'),
('if_first_time_fix_pct', 'First-time fix', 'percent', 'last 30 days', 'kpi_if_first_time_fix_pct', true, 'Share of completed jobs fixed on the first visit, where the technician recorded it.'),
('if_on_time_jobs_pct', 'On time', 'percent', 'last 30 days', 'kpi_if_on_time_jobs_pct', true, 'Share of completed jobs finished before the end of their time window.'),
('if_km_30d', 'Kilometres driven', 'number', 'last 30 days', 'kpi_if_km_30d', NULL, 'Kilometres from finished trips, or from fuel-log odometer readings when there are no trips.'),
('if_fuel_spend', 'Fuel spend', 'money', 'last 30 days', 'kpi_if_fuel_spend', false, 'Cost of fuel logged in the last 30 days.'),
('if_cost_per_km', 'Cost per km', 'money', 'last 30 days', 'kpi_if_cost_per_km', false, 'Fuel, servicing and trip costs divided by kilometres driven.'),
('if_fuel_cost_per_km', 'Fuel cost per km', 'money', 'last 30 days', 'kpi_if_fuel_cost_per_km', false, 'Fuel cost divided by kilometres driven.'),
('if_litres_per_100km', 'Litres per 100 km', 'number', 'last 90 days', 'kpi_if_litres_per_100km', false, 'Fuel used per 100 km, worked out from fill-ups and odometer readings.'),
('if_profit_per_vehicle', 'Profit per vehicle', 'money', 'last 30 days', 'kpi_if_profit_per_vehicle', true, 'Trip revenue less trip, fuel and servicing costs, for each vehicle in the fleet.'),
('if_revenue_per_trip', 'Revenue per trip', 'money', 'last 30 days', 'kpi_if_revenue_per_trip', true, 'Average revenue of finished trips.'),
('if_driver_shifts_over_limit', 'Shifts over driving limits', 'count', 'last 7 days', 'kpi_if_driver_shifts_over_limit', false, 'Driver shifts flagged over the driving-hour limits.'),
('if_landed_cost_pct', 'Landed cost', 'percent', 'last 90 days', 'kpi_if_landed_cost_pct', false, 'Freight, duty and other landed charges as a share of the goods'' cost.'),
('if_orders_awaiting_receipt', 'Shipments in transit', 'count', 'now', 'kpi_if_orders_awaiting_receipt', NULL, 'Approved purchase orders whose goods have not been received yet.'),
('if_fx_gain_loss_ytd', 'FX gain or loss', 'money', 'this year', 'kpi_if_fx_gain_loss_ytd', true, 'Exchange gains less losses booked this year (a negative number is a loss).'),
('if_pick_fill_rate', 'Fill rate', 'percent', 'last 30 days', 'kpi_if_pick_fill_rate', true, 'Units picked as a share of units ordered on shipped orders.'),
('if_pick_accuracy', 'Pick accuracy', 'percent', 'last 30 days', 'kpi_if_pick_accuracy', true, 'Share of pick lines on shipped orders picked exactly as ordered.'),
('if_orders_shipped', 'Orders shipped', 'count', 'last 30 days', 'kpi_if_orders_shipped', true, 'Pick lists shipped in the last 30 days.'),
('if_client_bins_used', 'Client bins in use', 'count', 'now', 'kpi_if_client_bins_used', NULL, 'Bins currently holding clients'' stock.'),
('if_storage_revenue', 'Storage revenue', 'money', 'last month', 'kpi_if_storage_revenue', true, 'Storage billed to clients for last month.'),
('if_energy_mwh_30d', 'Energy generated', 'number', 'last 30 days', 'kpi_if_energy_mwh_30d', true, 'MWh produced, from production logged in kWh, MWh or GWh.'),
('if_energy_billed_30d', 'Energy billed', 'money', 'last 30 days', 'kpi_if_energy_billed_30d', true, 'Invoices raised from meter readings, interval data, capacity bills and deemed-energy claims.'),
('if_unbilled_readings', 'Unbilled readings', 'count', 'now', 'kpi_if_unbilled_readings', false, 'Meter readings with usage that have not been invoiced.'),
('if_equipment_hours_30d', 'Equipment hours', 'hours', 'last 30 days', 'kpi_if_equipment_hours_30d', NULL, 'Running hours logged on site equipment.'),
('if_days_since_lti', 'Days since lost-time incident', 'days', 'now', 'kpi_if_days_since_lti', true, 'Days since the last incident that cost working days; blank when none has been logged.'),
('if_barrels_per_day', 'Barrels per day', 'number', 'last 30 days', 'kpi_if_barrels_per_day', true, 'Average daily production logged in barrels.'),
('if_production_value_30d', 'Production value', 'money', 'last 30 days', 'kpi_if_production_value_30d', true, 'Value of production logged at the site prices.'),
('if_tonnes_produced_30d', 'Tonnes produced', 'number', 'last 30 days', 'kpi_if_tonnes_produced_30d', true, 'Production logged in tonnes (kilograms converted).'),
('if_open_hse_actions', 'Open HSE actions', 'count', 'now', 'kpi_if_open_hse_actions', false, 'Incident follow-up actions not yet done.'),
('if_royalties_owed', 'Royalties owed', 'money', 'now', 'kpi_if_royalties_owed', NULL, 'Balance of royalties and levies payable posted from production.'),
('if_services_overdue', 'Services overdue', 'count', 'now', 'kpi_if_services_overdue', false, 'Equipment maintenance schedules past their due date or running hours.'),
('if_ps_budget_available', 'Budget available', 'money', 'this fiscal year', 'kpi_if_ps_budget_available', true, 'Appropriations less committed orders and spending this fiscal year.'),
('if_ps_committed', 'Committed by orders', 'money', 'this fiscal year', 'kpi_if_ps_committed', NULL, 'Budget held by approved purchase orders not yet billed.'),
('if_ps_budget_used_pct', 'Budget used', 'percent', 'this fiscal year', 'kpi_if_ps_budget_used_pct', NULL, 'Spending as a share of this fiscal year''s appropriations.'),
('if_permits_due_renewal', 'Permits due for renewal', 'count', 'next 30 days', 'kpi_if_permits_due_renewal', NULL, 'Approved permits that expire in the next 30 days.'),
('if_permit_fees_invoiced', 'Permit fees invoiced', 'money', 'this year', 'kpi_if_permit_fees_invoiced', true, 'Permit fee invoices raised this year.'),
('if_grants_paid', 'Grants paid', 'money', 'this fiscal year', 'kpi_if_grants_paid', NULL, 'Grant and award payments made this fiscal year.'),
('if_production_spend_pct', 'Production spend vs budget', 'percent', 'open productions', 'kpi_if_production_spend_pct', false, 'Costs on open productions as a share of their budgets.'),
('if_media_royalties_owed', 'Royalties owed', 'money', 'now', 'kpi_if_media_royalties_owed', NULL, 'Royalty statements due to rights holders and not yet paid.'),
('if_advances_unrecouped', 'Advances not yet earned back', 'money', 'now', 'kpi_if_advances_unrecouped', false, 'Advances on active royalty contracts not yet recouped from royalties.'),
('if_ad_inventory_sold_pct', 'Ad inventory sold', 'percent', 'next 30 days', 'kpi_if_ad_inventory_sold_pct', true, 'Booked ad spots as a share of slot capacity for the next 30 days.'),
('if_licence_fees_invoiced', 'Licence fees invoiced', 'money', 'this year', 'kpi_if_licence_fees_invoiced', true, 'Invoices for rights licensed out this year.'),
('if_total_deposits', 'Total deposits', 'money', 'now', 'kpi_if_total_deposits', true, 'Balances of open member deposit accounts.'),
('if_interest_owed_depositors', 'Interest owed to depositors', 'money', 'now', 'kpi_if_interest_owed_depositors', NULL, 'Interest accrued on deposits and not yet posted to accounts.'),
('if_till_differences', 'Till differences', 'money', 'last 30 days', 'kpi_if_till_differences', false, 'Total over and short at teller till close-outs.'),
('if_txns_awaiting_approval', 'Transactions waiting for approval', 'count', 'now', 'kpi_if_txns_awaiting_approval', false, 'Deposit transactions and payment orders waiting for a second person to approve.'),
('if_loan_loss_provision', 'Loan loss provision', 'money', 'latest run', 'kpi_if_loan_loss_provision', NULL, 'Provision required at the latest loan-loss run.'),
('if_loans_outstanding', 'Loans out', 'money', 'now', 'kpi_if_loans_outstanding', NULL, 'Principal still owed on active loans.'),
('if_par30_pct', 'Portfolio at risk (30 days)', 'percent', 'now', 'kpi_if_par30_pct', false, 'Share of outstanding principal on loans with an instalment more than 30 days late.'),
('if_default_rate_pct', 'Default rate', 'percent', 'now', 'kpi_if_default_rate_pct', false, 'Share of outstanding principal on loans with an instalment more than 90 days late.'),
('if_written_premium_12m', 'Written premium', 'money', 'last 12 months', 'kpi_if_written_premium_12m', true, 'Premium on policies that started in the last 12 months.'),
('if_unearned_premium', 'Unearned premium', 'money', 'latest run', 'kpi_if_unearned_premium', NULL, 'Unearned premium reserve at the latest calculation.'),
('if_open_claims', 'Open claims', 'count', 'now', 'kpi_if_open_claims', false, 'Claims notified or approved and not yet paid or rejected.'),
('if_claim_reserves', 'Claim reserves', 'money', 'now', 'kpi_if_claim_reserves', NULL, 'Reserves held on open claims.'),
('if_loss_ratio_pct', 'Loss ratio', 'percent', 'last 12 months', 'kpi_if_loss_ratio_pct', false, 'Claims paid plus reserves on losses in the last 12 months, over premium written in that time.'),
('if_commission_income_30d', 'Commission earned', 'money', 'last 30 days', 'kpi_if_commission_income_30d', true, 'Income booked to commission revenue accounts.'),
('if_policy_renewal_pct', 'Renewal rate', 'percent', 'to date', 'kpi_if_policy_renewal_pct', true, 'Of policies past their first term, the share renewed and still running.'),
('if_monthly_giving', 'Monthly giving', 'money', 'per month', 'kpi_if_monthly_giving', true, 'Monthly value of active recurring giving plans.'),
('if_recurring_givers', 'Recurring donors', 'count', 'now', 'kpi_if_recurring_givers', true, 'People with an active recurring giving plan.'),
('if_event_attendance_30d', 'Event attendance', 'count', 'last 30 days', 'kpi_if_event_attendance_30d', true, 'Bookings marked attended in the last 30 days.'),
('if_fund_balances', 'Fund balances', 'money', 'now', 'kpi_if_fund_balances', NULL, 'Income less spending tagged to funds, all time.'),
('if_fund_income_month', 'Donations this month', 'money', 'this month', 'kpi_if_fund_income_month', true, 'Income tagged to funds this month.'),
('if_grant_spend_ytd', 'Grant spend', 'money', 'this year', 'kpi_if_grant_spend_ytd', NULL, 'Spending this year on funds that hold grants.'),
('if_donor_retention_pct', 'Donor retention', 'percent', 'last 12 months', 'kpi_if_donor_retention_pct', true, 'Of people who gave in the year before last, the share who gave again in the last 12 months.'),
('if_net_revenue_retention_pct', 'Net revenue retention', 'percent', 'last 30 days vs a year ago', 'kpi_if_net_revenue_retention_pct', true, 'Subscription billing in the last 30 days from customers billed a year ago, over what they were billed then.'),
('if_cac_payback_months', 'CAC payback', 'number', 'last 90 days', 'kpi_if_cac_payback_months', false, 'Months of new recurring revenue needed to earn back marketing spend.'),
('if_site_checks_30d', 'Visits done', 'count', 'last 30 days', 'kpi_if_site_checks_30d', true, 'Site checklists recorded in the last 30 days.'),
('if_active_sites_30d', 'Active sites', 'count', 'last 30 days', 'kpi_if_active_sites_30d', true, 'Client sites with a checklist recorded in the last 30 days.'),
('if_staff_hours_30d', 'Staff hours', 'hours', 'last 30 days', 'kpi_if_staff_hours_30d', NULL, 'Hours worked from attendance records.'),
('if_rental_units_out', 'Items out', 'count', 'now', 'kpi_if_rental_units_out', NULL, 'Rental units currently picked up by customers.'),
('if_rental_overdue_returns', 'Overdue returns', 'count', 'now', 'kpi_if_rental_overdue_returns', false, 'Rentals past their return time and not yet returned.'),
('if_rental_utilisation_pct', 'Rental utilisation', 'percent', 'now', 'kpi_if_rental_utilisation_pct', true, 'Units out as a share of all active rental units.'),
('if_repairs_pending', 'Repairs pending', 'count', 'now', 'kpi_if_repairs_pending', false, 'Maintenance requests new or in progress.'),
('if_vehicles_in_service', 'Vehicles in service', 'count', 'now', 'kpi_if_vehicles_in_service', true, 'Vehicles active in the fleet (not in the workshop or retired).'),
('if_bookings_next_30d', 'Bookings ahead', 'count', 'next 30 days', 'kpi_if_bookings_next_30d', true, 'Bookings in the next 30 days.'),
('if_galleries_open', 'Edits pending', 'count', 'now', 'kpi_if_galleries_open', false, 'Client galleries still open (not delivered).'),
('if_average_invoice_90d', 'Average invoice', 'money', 'last 90 days', 'kpi_if_average_invoice_90d', true, 'Average value of invoices sent in the last 90 days.'),
('if_supplier_bookings_30d', 'Trips booked', 'count', 'last 30 days', 'kpi_if_supplier_bookings_30d', true, 'Supplier bookings recorded in the last 30 days.'),
('if_supplier_balance', 'Supplier balance', 'money', 'now', 'kpi_if_supplier_balance', NULL, 'Unpaid supplier bills.'),
('if_weighbridge_today', 'Collections today', 'count', 'today', 'kpi_if_weighbridge_today', true, 'Weighbridge tickets recorded today.'),
('if_tonnes_weighed_30d', 'Tonnes collected', 'number', 'last 30 days', 'kpi_if_tonnes_weighed_30d', true, 'Net tonnes on weighbridge tickets (gross less tare).'),
('if_water_connections', 'Connections', 'count', 'now', 'kpi_if_water_connections', true, 'Meters with readings recorded.'),
('if_water_billed_volume_30d', 'Billed volume', 'number', 'last 30 days', 'kpi_if_water_billed_volume_30d', true, 'Usage billed from meter readings recorded in the last 30 days.'),
('if_water_collection_pct', 'Collection rate', 'percent', 'last 90 days', 'kpi_if_water_collection_pct', true, 'Paid as a share of billed on tariff bills raised in the last 90 days.'),
('if_isp_active_lines', 'Active lines', 'count', 'now', 'kpi_if_isp_active_lines', true, 'Customer connections that are active.'),
('if_isp_suspended_lines', 'Suspended lines', 'count', 'now', 'kpi_if_isp_suspended_lines', false, 'Customer connections that are suspended.'),
('if_isp_overdue_past_grace', 'Overdue past grace', 'count', 'now', 'kpi_if_isp_overdue_past_grace', false, 'Connections whose customer has a bill overdue beyond the grace period.'),
('if_isp_extra_data_billed', 'Extra data billed', 'money', 'this and last month', 'kpi_if_isp_extra_data_billed', true, 'Data overage invoiced for this month and last.'),
('if_isp_open_outages', 'Open outages', 'count', 'now', 'kpi_if_isp_open_outages', false, 'Network outages not yet resolved.'),
('if_isp_lines_per_asset', 'Lines per network asset', 'number', 'now', 'kpi_if_isp_lines_per_asset', NULL, 'Active lines for each network asset in service.'),
('if_isp_call_text_revenue', 'Call and text revenue', 'money', 'last 30 days', 'kpi_if_isp_call_text_revenue', true, 'Rated call and SMS charges.'),
('if_isp_numbers_in_use', 'Numbers in use', 'count', 'now', 'kpi_if_isp_numbers_in_use', NULL, 'Phone numbers assigned to customers.'),
('if_isp_ip_pool_use_pct', 'IP pool use', 'percent', 'now', 'kpi_if_isp_ip_pool_use_pct', NULL, 'Assigned addresses as a share of usable IPv4 pool addresses.'),
('if_flight_hours_per_aircraft', 'Flight hours per aircraft', 'hours', 'last 30 days', 'kpi_if_flight_hours_per_aircraft', true, 'Block hours flown for each aircraft in service.'),
('if_charter_revenue_30d', 'Charter revenue', 'money', 'last 30 days', 'kpi_if_charter_revenue_30d', true, 'Charters flown, at their invoice value or quoted value.'),
('if_charter_quote_to_booking_pct', 'Quote to booking', 'percent', 'last 90 days', 'kpi_if_charter_quote_to_booking_pct', true, 'Share of charter quotes that became bookings.'),
('if_aircraft_maint_overdue', 'Maintenance items overdue', 'count', 'now', 'kpi_if_aircraft_maint_overdue', false, 'Aircraft maintenance items past their hours, cycles or months.'),
('if_crew_max_hours_28d', 'Crew flight hours (28 days)', 'hours', 'last 28 days', 'kpi_if_crew_max_hours_28d', false, 'Most flight hours flown by any one crew member in the last 28 days.'),
('if_parking_occupancy_pct', 'Occupancy', 'percent', 'now', 'kpi_if_parking_occupancy_pct', true, 'Cars parked now as a share of spaces in open lots.'),
('if_parking_takings_per_day', 'Takings per day', 'money', 'last 30 days', 'kpi_if_parking_takings_per_day', true, 'Average daily parking fees paid.'),
('if_parking_average_stay', 'Average stay', 'minutes', 'last 30 days', 'kpi_if_parking_average_stay', NULL, 'Average minutes parked for cars that left.'),
('if_parking_active_passes', 'Active monthly passes', 'count', 'now', 'kpi_if_parking_active_passes', true, 'Parking passes valid today.'),
('if_dealer_profit_per_car', 'Profit per car', 'money', 'last 90 days', 'kpi_if_dealer_profit_per_car', true, 'Sale price less purchase and reconditioning cost on cars sold.'),
('if_dealer_days_in_stock', 'Days in stock', 'days', 'now', 'kpi_if_dealer_days_in_stock', false, 'Average days cars in stock have been on the lot.'),
('if_dealer_cars_sold_30d', 'Cars sold', 'count', 'last 30 days', 'kpi_if_dealer_cars_sold_30d', true, 'Car deals invoiced in the last 30 days.')
ON CONFLICT (key) DO UPDATE SET label = EXCLUDED.label, unit = EXCLUDED.unit, period = EXCLUDED.period, fn = EXCLUDED.fn,
  higher_is_better = EXCLUDED.higher_is_better, description = EXCLUDED.description;

-- KPI names -> measures (pack '' = this name is only used by these packs; a pack code overrides a common name)
INSERT INTO core.kpi_label_map (label_key, pack, measure, note) VALUES
('retention held', '', 'if_retention_held', NULL),
('cost to complete', 'construction', 'if_job_cost_to_complete', NULL),
('cost to complete', 'real_estate_dev', 'if_job_cost_to_complete', NULL),
('repairs open', '', 'if_repairs_open', NULL),
('renewals due', 'property_mgmt', 'leases_ending_60', NULL),
('units sold', '', 'if_units_sold', NULL),
('overdue instalments', '', 'if_overdue_instalments', NULL),
('jobs per technician', '', 'if_jobs_per_technician', NULL),
('first-time fix %', '', 'if_first_time_fix_pct', NULL),
('on-time %', '', 'if_on_time_jobs_pct', NULL),
('cost per km', '', 'if_cost_per_km', NULL),
('deliveries per driver', '', 'if_jobs_per_technician', NULL),
('fuel spend', '', 'if_fuel_spend', NULL),
('profit per vehicle', '', 'if_profit_per_vehicle', NULL),
('fuel cost per km', '', 'if_fuel_cost_per_km', NULL),
('litres per 100 km', '', 'if_litres_per_100km', NULL),
('revenue per trip', '', 'if_revenue_per_trip', NULL),
('driver hours over limit', '', 'if_driver_shifts_over_limit', NULL),
('landed cost %', '', 'if_landed_cost_pct', NULL),
('shipments in transit', '', 'if_orders_awaiting_receipt', NULL),
('fx gain or loss', '', 'if_fx_gain_loss_ytd', NULL),
('margin per shipment', '', NULL, 'Not tracked yet: costs and sales are not linked to individual shipments.'),
('fill rate', '', 'if_pick_fill_rate', NULL),
('pick accuracy', '', 'if_pick_accuracy', NULL),
('space used', '', 'if_client_bins_used', NULL),
('orders shipped', '', 'if_orders_shipped', NULL),
('storage revenue', '', 'if_storage_revenue', NULL),
('mwh generated', '', 'if_energy_mwh_30d', NULL),
('energy billed', '', 'if_energy_billed_30d', NULL),
('unbilled readings', '', 'if_unbilled_readings', NULL),
('plant hours', '', 'if_equipment_hours_30d', NULL),
('rig hours', '', 'if_equipment_hours_30d', NULL),
('machine hours', '', 'if_equipment_hours_30d', NULL),
('days since lost-time incident', '', 'if_days_since_lti', NULL),
('barrels per day', '', 'if_barrels_per_day', NULL),
('production value', '', 'if_production_value_30d', NULL),
('value produced', '', 'if_production_value_30d', NULL),
('tonnes produced', '', 'if_tonnes_produced_30d', NULL),
('open hse actions', '', 'if_open_hse_actions', NULL),
('royalties owed', '', 'if_royalties_owed', NULL),
('royalties owed', 'media', 'if_media_royalties_owed', NULL),
('services overdue', '', 'if_services_overdue', NULL),
('budget available', '', 'if_ps_budget_available', NULL),
('committed by orders', '', 'if_ps_committed', NULL),
('budget used %', '', 'if_ps_budget_used_pct', NULL),
('permits due for renewal', '', 'if_permits_due_renewal', NULL),
('permit fees invoiced', '', 'if_permit_fees_invoiced', NULL),
('grants paid', '', 'if_grants_paid', NULL),
('production spend vs budget %', '', 'if_production_spend_pct', NULL),
('advances not yet earned back', '', 'if_advances_unrecouped', NULL),
('ad inventory sold %', '', 'if_ad_inventory_sold_pct', NULL),
('licence fees invoiced', '', 'if_licence_fees_invoiced', NULL),
('total deposits', '', 'if_total_deposits', NULL),
('interest owed to depositors', '', 'if_interest_owed_depositors', NULL),
('till differences', '', 'if_till_differences', NULL),
('transactions waiting for approval', '', 'if_txns_awaiting_approval', NULL),
('loan loss provision', '', 'if_loan_loss_provision', NULL),
('loans out', '', 'if_loans_outstanding', NULL),
('portfolio at risk (30 days)', '', 'if_par30_pct', NULL),
('default rate', '', 'if_default_rate_pct', NULL),
('written premium', '', 'if_written_premium_12m', NULL),
('unearned premium', '', 'if_unearned_premium', NULL),
('open claims', '', 'if_open_claims', NULL),
('claim reserves', '', 'if_claim_reserves', NULL),
('loss ratio', '', 'if_loss_ratio_pct', NULL),
('commission earned', '', 'if_commission_income_30d', NULL),
('renewal rate', '', 'if_policy_renewal_pct', NULL),
('claims open', '', NULL, 'Not tracked yet: the agency setup has no claims register; insurers record claims under Insurance.'),
('monthly giving', '', 'if_monthly_giving', NULL),
('recurring donors', '', 'if_recurring_givers', NULL),
('event attendance', '', 'if_event_attendance_30d', NULL),
('fund balances', '', 'if_fund_balances', NULL),
('donations this month', '', 'if_fund_income_month', NULL),
('grant spend', '', 'if_grant_spend_ytd', NULL),
('donor retention', '', 'if_donor_retention_pct', NULL),
('programme cost %', '', NULL, 'Not tracked yet: costs are not marked as programme or running costs.'),
('net revenue retention', '', 'if_net_revenue_retention_pct', NULL),
('cac payback', '', 'if_cac_payback_months', NULL),
('active sites', '', 'if_active_sites_30d', NULL),
('visits done', '', 'if_site_checks_30d', NULL),
('crew hours', '', 'if_staff_hours_30d', NULL),
('supplies cost %', '', NULL, 'Not tracked yet: supplies used on sites are not separated from other costs.'),
('items out', '', 'if_rental_units_out', NULL),
('cars out', '', 'if_rental_units_out', NULL),
('overdue returns', '', 'if_rental_overdue_returns', NULL),
('utilisation %', 'equipment_rental', 'if_rental_utilisation_pct', NULL),
('fleet utilisation %', '', 'if_rental_utilisation_pct', NULL),
('repairs pending', '', 'if_repairs_pending', NULL),
('cars in service', '', 'if_vehicles_in_service', NULL),
('shoots booked', '', 'if_bookings_next_30d', NULL),
('edits pending', '', 'if_galleries_open', NULL),
('average package', '', 'if_average_invoice_90d', NULL),
('trips booked', '', 'if_supplier_bookings_30d', NULL),
('supplier balance', '', 'if_supplier_balance', NULL),
('collections today', '', 'if_weighbridge_today', NULL),
('tonnes collected', '', 'if_tonnes_weighed_30d', NULL),
('recycled stock', '', NULL, 'Not tracked yet: recovered material is not booked into stock by material.'),
('overdue bills', '', 'overdue_receivables', NULL),
('connections', '', 'if_water_connections', NULL),
('billed volume', '', 'if_water_billed_volume_30d', NULL),
('collection rate %', 'water_utility', 'if_water_collection_pct', NULL),
('leaks reported', '', NULL, 'Not tracked yet: there is no leak or fault log for the network.'),
('active lines', '', 'if_isp_active_lines', NULL),
('suspended lines', '', 'if_isp_suspended_lines', NULL),
('overdue past grace', '', 'if_isp_overdue_past_grace', NULL),
('extra data billed', '', 'if_isp_extra_data_billed', NULL),
('open outages', '', 'if_isp_open_outages', NULL),
('lines per network asset', '', 'if_isp_lines_per_asset', NULL),
('call and text revenue', '', 'if_isp_call_text_revenue', NULL),
('numbers in use', '', 'if_isp_numbers_in_use', NULL),
('ip pool use %', '', 'if_isp_ip_pool_use_pct', NULL),
('flight hours per aircraft', '', 'if_flight_hours_per_aircraft', NULL),
('charter revenue', '', 'if_charter_revenue_30d', NULL),
('quote to booking %', '', 'if_charter_quote_to_booking_pct', NULL),
('maintenance items overdue', '', 'if_aircraft_maint_overdue', NULL),
('crew flight hours (28 days)', '', 'if_crew_max_hours_28d', NULL),
('occupancy %', 'parking', 'if_parking_occupancy_pct', NULL),
('takings per day', 'parking', 'if_parking_takings_per_day', NULL),
('average stay', '', 'if_parking_average_stay', NULL),
('active monthly passes', '', 'if_parking_active_passes', NULL),
('profit per car', '', 'if_dealer_profit_per_car', NULL),
('days in stock', '', 'if_dealer_days_in_stock', NULL),
('cars sold per month', '', 'if_dealer_cars_sold_30d', NULL)
ON CONFLICT (label_key, pack) DO UPDATE SET measure = EXCLUDED.measure, note = EXCLUDED.note;
