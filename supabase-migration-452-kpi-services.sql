-- 452: Industry KPI measures for the services and people packs (on the 449 framework).
-- Packs: dental, diagnostic_lab, elder_care, healthcare, home_healthcare, optical, physiotherapy, veterinary, hospital,
-- childcare, driving_school, education, school, training_institute, tutoring, auto_workshop, car_wash, funeral,
-- gym_fitness, laundry_repair, salon_spa, accounting_firm, agency, engineering_consult, it_msp, legal, recruitment,
-- security_services, services, hotel_chain, coworking.
-- Each measure reads only the company's own rows. Money is invoice value before tax in the company's base currency
-- (subtotal x exchange rate) from issued invoices (sent, partial or paid; drafts and voids are left out).
-- Common names (sales per day, occupancy %, utilisation % ...) are mapped by migration 450; this file only adds
-- pack-specific overrides where the common meaning doesn't fit (hotel_chain, coworking, elder_care occupancy; car_wash takings).

-- ---------- Money ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_recurring_monthly_value(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(
      (SELECT coalesce(sum((li->>'quantity')::numeric * (li->>'unit_price')::numeric), 0) FROM jsonb_array_elements(r.line_items) li)
      * coalesce(r.exchange_rate, 1) / CASE r.frequency WHEN 'monthly' THEN 1 WHEN 'quarterly' THEN 3 ELSE 12 END), 0), 2)
  FROM accounting.recurring_invoices r
  WHERE r.tenant_id = p_tenant AND r.is_active AND (r.end_date IS NULL OR r.end_date >= current_date)
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_invoiced_this_month(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(coalesce(i.subtotal, i.amount) * coalesce(i.exchange_rate, 1)), 0), 2)
  FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date >= date_trunc('month', current_date)::date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_payments_per_day_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(coalesce(p.base_amount, p.amount)), 0) / 30, 2)
  FROM accounting.payments p
  WHERE p.tenant_id = p_tenant AND p.invoice_id IS NOT NULL AND p.voided_at IS NULL AND NOT coalesce(p.is_write_off, false)
    AND p.payment_date > current_date - 30 AND p.payment_date <= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_invoice_collection_pct_12m(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN sum(i.amount) > 0 THEN round(100 * sum(coalesce(i.amount_paid, 0)) / sum(i.amount), 1) END
  FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date > current_date - 365
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_revenue_per_bookable_staff_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN s.n > 0 THEN round(r.v / s.n, 2) END
  FROM (SELECT count(*) n FROM scheduler.staff WHERE tenant_id = p_tenant AND is_bookable) s,
       (SELECT coalesce(sum(coalesce(i.subtotal, i.amount) * coalesce(i.exchange_rate, 1)), 0) v FROM accounting.invoices i
        WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date > current_date - 30) r
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_revenue_per_subscriber_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN m.n > 0 THEN round(r.v / m.n, 2) END
  FROM (SELECT count(DISTINCT customer_id) n FROM billing.subscriptions WHERE tenant_id = p_tenant AND status IN ('trial', 'active', 'past_due')) m,
       (SELECT coalesce(sum(coalesce(i.subtotal, i.amount) * coalesce(i.exchange_rate, 1)), 0) v FROM accounting.invoices i
        WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date > current_date - 30) r
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_staff_cost_pct_12m(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN r.v > 0 THEN round(100 * c.v / r.v, 1) END
  FROM (SELECT coalesce(sum(coalesce(gross, 0) + coalesce(employer_costs, 0)), 0) v FROM hr.pay_runs
        WHERE tenant_id = p_tenant AND status IN ('approved', 'paid') AND pay_date > current_date - 365) c,
       (SELECT coalesce(sum(coalesce(i.subtotal, i.amount) * coalesce(i.exchange_rate, 1)), 0) v FROM accounting.invoices i
        WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date > current_date - 365) r
$$;

-- ---------- Customers, staff, tasks ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_tasks_due_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM crm.activities
  WHERE tenant_id = p_tenant AND kind = 'task' AND done_at IS NULL AND due_on IS NOT NULL AND due_on <= current_date + 30
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_customers_per_employee(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN e.n > 0 THEN round(c.n::numeric / e.n, 1) END
  FROM (SELECT count(*) n FROM accounting.customers WHERE tenant_id = p_tenant AND is_active) c,
       (SELECT count(*) n FROM hr.employees WHERE tenant_id = p_tenant AND (start_date IS NULL OR start_date <= current_date)
          AND (end_date IS NULL OR end_date >= current_date)) e
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_active_subscribers(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(DISTINCT customer_id)::numeric FROM billing.subscriptions WHERE tenant_id = p_tenant AND status IN ('trial', 'active', 'past_due')
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_subscription_renewals_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM billing.subscriptions
  WHERE tenant_id = p_tenant AND status IN ('active', 'past_due') AND next_billing_date BETWEEN current_date AND current_date + 30
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_staff_clocked_in_now(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(DISTINCT employee_id)::numeric FROM hr.attendance
  WHERE tenant_id = p_tenant AND work_date = current_date AND check_in IS NOT NULL AND check_out IS NULL
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_attendance_hours_this_week(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(hours), 0), 1) FROM hr.attendance
  WHERE tenant_id = p_tenant AND work_date >= date_trunc('week', current_date)::date AND work_date <= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_lead_conversion_pct_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN count(*) > 0 THEN round(100.0 * count(*) FILTER (WHERE status = 'converted') / count(*), 1) END
  FROM crm.leads WHERE tenant_id = p_tenant AND created_at > now() - interval '90 days'
$$;

-- ---------- Bookings (Scheduler) ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_bookings_next_7d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM scheduler.bookings
  WHERE tenant_id = p_tenant AND status = 'booked' AND starts_at >= now() AND starts_at < now() + interval '7 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_bookings_this_week(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM scheduler.bookings
  WHERE tenant_id = p_tenant AND status = 'booked' AND starts_at >= date_trunc('week', now()) AND starts_at < date_trunc('week', now()) + interval '7 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_bookings_this_month(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM scheduler.bookings
  WHERE tenant_id = p_tenant AND status = 'booked' AND starts_at >= date_trunc('month', now()) AND starts_at < date_trunc('month', now()) + interval '1 month'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_appointments_per_day_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(count(*)::numeric / 30, 1) FROM scheduler.bookings
  WHERE tenant_id = p_tenant AND status = 'booked' AND attendance IS DISTINCT FROM 'no_show'
    AND starts_at >= now() - interval '30 days' AND starts_at < now()
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_booked_hours_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(extract(epoch FROM (ends_at - starts_at))) / 3600, 0), 1) FROM scheduler.bookings
  WHERE tenant_id = p_tenant AND status = 'booked' AND attendance IS DISTINCT FROM 'no_show'
    AND starts_at >= now() - interval '30 days' AND starts_at < now()
$$;

-- Booked time over the next 7 days as a share of the working hours set for bookable staff.
CREATE OR REPLACE FUNCTION core.kpi_sv_staff_booked_pct_7d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN a.m > 0 THEN round(100 * b.m / a.m, 1) END
  FROM (SELECT coalesce(sum(extract(epoch FROM (h.end_time - h.start_time)) / 60), 0) m
        FROM generate_series(current_date, current_date + 6, interval '1 day') d(day)
        JOIN scheduler.hours h ON h.tenant_id = p_tenant AND h.weekday = extract(dow FROM d.day)
        JOIN scheduler.staff s ON s.tenant_id = h.tenant_id AND s.user_id = h.user_id AND s.is_bookable) a,
       (SELECT coalesce(sum(extract(epoch FROM (ends_at - starts_at)) / 60), 0) m FROM scheduler.bookings
        WHERE tenant_id = p_tenant AND status = 'booked' AND starts_at >= current_date AND starts_at < current_date + 7) b
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_class_fill_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN sum(cap) > 0 THEN round(100.0 * sum(n) / sum(cap), 1) END
  FROM (SELECT b.service_id, b.starts_at, count(*) n, max(s.capacity) cap
        FROM scheduler.bookings b JOIN scheduler.services s ON s.id = b.service_id
        WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND s.capacity > 1
          AND b.starts_at >= now() - interval '30 days' AND b.starts_at < now()
        GROUP BY b.service_id, b.starts_at) x
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_rebooking_pct_60d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH a AS (
    SELECT b.starts_at, coalesce(b.contact_id::text, lower(nullif(btrim(b.customer_email), ''))) who
    FROM scheduler.bookings b
    WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.attendance = 'attended'
      AND b.starts_at >= now() - interval '60 days' AND b.starts_at < now())
  SELECT CASE WHEN count(*) > 0 THEN round(100.0 * count(*) FILTER (WHERE EXISTS (
      SELECT 1 FROM scheduler.bookings n WHERE n.tenant_id = p_tenant AND n.status = 'booked' AND n.starts_at > a.starts_at
        AND coalesce(n.contact_id::text, lower(nullif(btrim(n.customer_email), ''))) = a.who)) / count(*), 1) END
  FROM a WHERE a.who IS NOT NULL
$$;

-- ---------- Clinics ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_plan_acceptance_pct_365d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN count(*) > 0 THEN round(100.0 * count(*) FILTER (WHERE decision = 'accepted') / count(*), 1) END
  FROM scheduler.clinic_plan_steps
  WHERE tenant_id = p_tenant AND decision IN ('accepted', 'declined') AND decided_at > now() - interval '365 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_insurance_claims_open(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM scheduler.clinic_claims WHERE tenant_id = p_tenant AND status IN ('draft', 'submitted', 'approved', 'part_paid')
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_vaccines_due_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM scheduler.clinic_vaccinations v
  WHERE v.tenant_id = p_tenant AND v.due_on BETWEEN current_date - 30 AND current_date + 30
    AND NOT EXISTS (SELECT 1 FROM scheduler.clinic_vaccinations l WHERE l.tenant_id = p_tenant AND l.patient_id = v.patient_id
      AND lower(l.vaccine) = lower(v.vaccine) AND l.given_on > v.given_on)
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_lab_turnaround_hours_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(extract(epoch FROM (reported_at - coalesce(collected_at, received_at, ordered_at))) / 3600)::numeric, 1)
  FROM scheduler.clinic_lab_orders
  WHERE tenant_id = p_tenant AND status = 'reported' AND reported_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_lab_tests_per_day_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(count(*)::numeric / 30, 1) FROM scheduler.clinic_lab_results WHERE tenant_id = p_tenant AND entered_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_lab_revenue_per_test_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN t.n > 0 THEN round(r.v / t.n, 2) END
  FROM (SELECT count(*) n FROM scheduler.clinic_lab_results WHERE tenant_id = p_tenant AND entered_at > now() - interval '30 days') t,
       (SELECT coalesce(sum(coalesce(i.subtotal, i.amount) * coalesce(i.exchange_rate, 1)), 0) v FROM accounting.invoices i
        WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date > current_date - 30) r
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_items_below_reorder(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM inventory.items
  WHERE tenant_id = p_tenant AND coalesce(reorder_level, 0) > 0 AND coalesce(quantity, 0) <= reorder_level
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_units_on_hand(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(quantity), 0)::numeric FROM inventory.items WHERE tenant_id = p_tenant AND quantity > 0
$$;

-- ---------- Hospital ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_bed_occupancy_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN b.n > 0 THEN round(100.0 * o.n / b.n, 1) END
  FROM (SELECT count(*) n FROM scheduler.hosp_beds WHERE tenant_id = p_tenant AND is_active AND status <> 'out_of_service') b,
       (SELECT count(DISTINCT m.bed_id) n FROM scheduler.hosp_bed_moves m JOIN scheduler.hosp_stays s ON s.id = m.stay_id
        WHERE m.tenant_id = p_tenant AND m.to_at IS NULL AND s.status = 'admitted') o
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_avg_length_of_stay_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(extract(epoch FROM (discharged_at - admitted_at)) / 86400)::numeric, 1) FROM scheduler.hosp_stays
  WHERE tenant_id = p_tenant AND status = 'discharged' AND discharged_at > now() - interval '90 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_revenue_per_bed_day_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN sum(quantity) FILTER (WHERE kind = 'bed') > 0
    THEN round(sum(quantity * unit_price) / sum(quantity) FILTER (WHERE kind = 'bed'), 2) END
  FROM scheduler.hosp_charges WHERE tenant_id = p_tenant AND charge_day > current_date - 30 AND charge_day <= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_beds_cleaning(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM scheduler.hosp_beds WHERE tenant_id = p_tenant AND is_active AND status = 'cleaning'
$$;

-- ---------- Hotels (chain) ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_hotel_occupancy_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN r.n > 0 THEN round(100.0 * s.nights / (r.n * 30), 1) END
  FROM (SELECT count(*) n FROM scheduler.hotel_rooms WHERE tenant_id = p_tenant AND is_active) r,
       (SELECT coalesce(sum(greatest(0, least(check_out, current_date) - greatest(check_in, current_date - 30))), 0) nights
        FROM scheduler.hotel_reservations WHERE tenant_id = p_tenant AND status IN ('checked_in', 'checked_out')
          AND check_in < current_date AND check_out > current_date - 30) s
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_hotel_adr_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN sum(quantity) > 0 THEN round(sum(quantity * unit_price) / sum(quantity), 2) END
  FROM scheduler.hotel_folio_lines WHERE tenant_id = p_tenant AND kind = 'room' AND night > current_date - 30 AND night <= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_hotel_revpar_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN r.n > 0 THEN round(v.v / (r.n * 30), 2) END
  FROM (SELECT count(*) n FROM scheduler.hotel_rooms WHERE tenant_id = p_tenant AND is_active) r,
       (SELECT coalesce(sum(quantity * unit_price), 0) v FROM scheduler.hotel_folio_lines
        WHERE tenant_id = p_tenant AND kind = 'room' AND night > current_date - 30 AND night <= current_date) v
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_hotel_room_income_per_property_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN p.n > 0 THEN round(v.v / p.n, 2) END
  FROM (SELECT count(*) n FROM scheduler.hotel_properties WHERE tenant_id = p_tenant AND is_active) p,
       (SELECT coalesce(sum(quantity * unit_price), 0) v FROM scheduler.hotel_folio_lines
        WHERE tenant_id = p_tenant AND kind = 'room' AND night > current_date - 30 AND night <= current_date) v
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_hotel_group_pickup_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN sum(b.rooms) > 0 THEN round(100.0 * sum(
      (SELECT count(*) FROM scheduler.hotel_reservations r WHERE r.tenant_id = p_tenant AND r.group_block_id = b.id
         AND r.status NOT IN ('cancelled', 'no_show'))) / sum(b.rooms), 1) END
  FROM scheduler.hotel_group_blocks b JOIN scheduler.hotel_groups g ON g.id = b.group_id
  WHERE b.tenant_id = p_tenant AND g.status = 'active' AND b.check_out >= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_hotel_loyalty_members(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(DISTINCT guest_id)::numeric FROM scheduler.hotel_loyalty_ledger WHERE tenant_id = p_tenant
$$;

-- Revenue less expenses posted to each property's cost centre over 30 days, averaged over properties that have one.
CREATE OR REPLACE FUNCTION core.kpi_sv_hotel_profit_per_property_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH props AS (SELECT DISTINCT cost_center_id FROM scheduler.hotel_properties
                 WHERE tenant_id = p_tenant AND is_active AND cost_center_id IS NOT NULL)
  SELECT CASE WHEN (SELECT count(*) FROM props) > 0 THEN round(coalesce((
      SELECT sum(l.credit - l.debit) FROM accounting.journal_lines l
      JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
      WHERE l.tenant_id = p_tenant AND a.type IN ('revenue', 'expense') AND e.entry_date > current_date - 30
        AND l.cost_center_id IN (SELECT cost_center_id FROM props)), 0) / (SELECT count(*) FROM props), 2) END
$$;

-- ---------- Projects and time ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_open_projects(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM projects.projects WHERE tenant_id = p_tenant AND status IN ('planned', 'active', 'on_hold')
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_hours_logged_7d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(hours), 0), 1) FROM projects.time_entries
  WHERE tenant_id = p_tenant AND status <> 'rejected' AND entry_date > current_date - 7 AND entry_date <= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_hours_per_person_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN count(DISTINCT user_id) > 0 THEN round(sum(hours) / count(DISTINCT user_id), 1) END
  FROM projects.time_entries WHERE tenant_id = p_tenant AND status <> 'rejected' AND entry_date > current_date - 30 AND entry_date <= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_billable_hours_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN sum(hours) > 0 THEN round(100 * coalesce(sum(hours) FILTER (WHERE billable), 0) / sum(hours), 1) END
  FROM projects.time_entries WHERE tenant_id = p_tenant AND status <> 'rejected' AND entry_date > current_date - 30 AND entry_date <= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_billed_hours_this_month(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(hours), 0), 1) FROM projects.time_entries
  WHERE tenant_id = p_tenant AND invoice_id IS NOT NULL AND entry_date >= date_trunc('month', current_date)::date
$$;

-- Billable value of time logged (hours x rate) divided by all hours logged, over 90 days.
CREATE OR REPLACE FUNCTION core.kpi_sv_effective_hourly_rate_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN sum(hours) > 0 THEN round(coalesce(sum(hours * coalesce(rate, 0)) FILTER (WHERE billable), 0) / sum(hours), 2) END
  FROM projects.time_entries WHERE tenant_id = p_tenant AND status <> 'rejected' AND entry_date > current_date - 90 AND entry_date <= current_date
$$;

-- ---------- Field jobs and workshop ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_jobs_completed_per_day_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(count(*)::numeric / 30, 1) FROM field.jobs
  WHERE tenant_id = p_tenant AND status = 'completed' AND completed_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_field_jobs_done_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM field.jobs WHERE tenant_id = p_tenant AND status = 'completed' AND completed_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_field_jobs_missed_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM field.jobs
  WHERE tenant_id = p_tenant AND status IN ('new', 'scheduled', 'travelling')
    AND scheduled_end < now() AND scheduled_end > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_parts_margin_pct_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN sum(p.quantity * p.unit_price) > 0
    THEN round(100 * (sum(p.quantity * p.unit_price) - sum(coalesce(p.cost, 0))) / sum(p.quantity * p.unit_price), 1) END
  FROM field.job_parts p JOIN field.jobs j ON j.id = p.job_id
  WHERE p.tenant_id = p_tenant AND j.status = 'completed' AND j.completed_at > now() - interval '90 days'
$$;

-- ---------- Car wash ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_cw_washes_per_day_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(count(*)::numeric / 30, 1) FROM commerce.cw_queue
  WHERE tenant_id = p_tenant AND status = 'paid' AND paid_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_cw_avg_wait_min_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(extract(epoch FROM (started_at - created_at)) / 60)::numeric, 1) FROM commerce.cw_queue
  WHERE tenant_id = p_tenant AND started_at IS NOT NULL AND started_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_cw_active_cards(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM commerce.cw_cards
  WHERE tenant_id = p_tenant AND (valid_to IS NULL OR valid_to >= current_date) AND (washes_left IS NULL OR washes_left > 0)
$$;

-- ---------- Shop orders (laundry and repair) ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_order_ready_hours_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(extract(epoch FROM (packed_at - created_at)) / 3600)::numeric, 1) FROM commerce.orders
  WHERE tenant_id = p_tenant AND packed_at IS NOT NULL AND created_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_unclaimed_orders(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM commerce.orders
  WHERE tenant_id = p_tenant AND status IN ('new', 'packed') AND cancelled_at IS NULL AND created_at < now() - interval '7 days'
$$;

-- ---------- Funeral ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_fn_cases_this_month(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM scheduler.fn_cases WHERE tenant_id = p_tenant AND created_at >= date_trunc('month', now())
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_fn_avg_case_value_12m(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(t), 2) FROM (
    SELECT sum(l.quantity * l.unit_price) t FROM scheduler.fn_cases c JOIN scheduler.fn_case_lines l ON l.case_id = c.id
    WHERE c.tenant_id = p_tenant AND c.created_at > now() - interval '365 days' GROUP BY c.id) x
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_fn_checklist_pct_open(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN count(*) > 0 THEN round(100.0 * count(*) FILTER (WHERE t.done_at IS NOT NULL) / count(*), 1) END
  FROM scheduler.fn_tasks t JOIN scheduler.fn_cases c ON c.id = t.case_id
  WHERE t.tenant_id = p_tenant AND c.status = 'open'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_fn_owed(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum((i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)) * coalesce(i.exchange_rate, 1)), 0), 2)
  FROM scheduler.fn_cases c JOIN accounting.invoices i ON i.id = c.invoice_id
  WHERE c.tenant_id = p_tenant AND i.status IN ('sent', 'partial')
$$;

-- ---------- School and training ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_students_enrolled(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(DISTINCT contact_id)::numeric FROM learning.school_enrolments WHERE tenant_id = p_tenant
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_school_attendance_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN count(*) FILTER (WHERE status <> 'excused') > 0
    THEN round(100.0 * count(*) FILTER (WHERE status IN ('present', 'late')) / count(*) FILTER (WHERE status <> 'excused'), 1) END
  FROM learning.school_attendance WHERE tenant_id = p_tenant AND day > current_date - 30 AND day <= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_exam_average_pct_365d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(100 * m.marks / e.max_marks), 1)
  FROM learning.school_exam_marks m JOIN learning.school_exams e ON e.id = m.exam_id
  WHERE m.tenant_id = p_tenant AND NOT coalesce(m.absent, false) AND m.marks IS NOT NULL AND e.max_marks > 0
    AND coalesce(e.held_on, e.created_at::date) > current_date - 365
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_transport_seats_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN sum(r.capacity) > 0 THEN round(100.0 * (
      SELECT count(*) FROM learning.school_route_students s JOIN learning.school_routes rr ON rr.id = s.route_id
      WHERE s.tenant_id = p_tenant AND rr.is_active AND (s.starts_on IS NULL OR s.starts_on <= current_date)) / sum(r.capacity), 1) END
  FROM learning.school_routes r WHERE r.tenant_id = p_tenant AND r.is_active
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_course_enrolments_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM learning.assignments WHERE tenant_id = p_tenant AND status <> 'cancelled' AND assigned_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_course_completion_pct_365d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN count(*) > 0 THEN round(100.0 * count(*) FILTER (WHERE status = 'completed') / count(*), 1) END
  FROM learning.assignments WHERE tenant_id = p_tenant AND status <> 'cancelled' AND assigned_at > now() - interval '365 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_revenue_per_course_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN c.n > 0 THEN round(r.v / c.n, 2) END
  FROM (SELECT count(*) n FROM learning.courses WHERE tenant_id = p_tenant AND status = 'published') c,
       (SELECT coalesce(sum(coalesce(i.subtotal, i.amount) * coalesce(i.exchange_rate, 1)), 0) v FROM accounting.invoices i
        WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date > current_date - 90) r
$$;

-- ---------- Records engine (template packs) ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_register_today(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'attendance' AND status <> 'cancelled'
    AND (data->>'date' = to_char(current_date, 'YYYY-MM-DD') OR (nullif(data->>'date', '') IS NULL AND created_at::date = current_date))
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_driving_tests_passed_90d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'driving_test' AND status <> 'cancelled' AND data->>'result' = 'Passed'
    AND CASE WHEN data->>'test_on' ~ '^\d{4}-\d{2}-\d{2}$' THEN (data->>'test_on')::date ELSE created_at::date END > current_date - 90
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_lens_orders_pending(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM commerce.ir_records
  WHERE tenant_id = p_tenant AND type_code = 'lab_order' AND status = 'open' AND coalesce(data->>'stage', '') <> 'Collected'
$$;

-- Sessions planned on open treatment plans less session notes written for that patient since the plan began.
CREATE OR REPLACE FUNCTION core.kpi_sv_plan_sessions_unused(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(greatest(
      CASE WHEN p.data->>'sessions' ~ '^\d+(\.\d+)?$' THEN (p.data->>'sessions')::numeric ELSE 0 END
      - (SELECT count(*) FROM commerce.ir_records s WHERE s.tenant_id = p_tenant AND s.type_code = 'session_note'
           AND s.customer_id IS NOT DISTINCT FROM p.customer_id AND s.created_at >= p.created_at AND s.status <> 'cancelled'), 0)), 0)
  FROM commerce.ir_records p WHERE p.tenant_id = p_tenant AND p.type_code = 'treatment_plan' AND p.status = 'open'
$$;

-- ---------- Recruitment ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_open_job_openings(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(greatest(coalesce(openings, 1), 1)), 0)::numeric FROM hr.jobs WHERE tenant_id = p_tenant AND status = 'open'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_hires_this_month(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM hr.applicants WHERE tenant_id = p_tenant AND stage = 'hired' AND stage_changed_at >= date_trunc('month', now())
$$;

-- ---------- Support desk ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_sla_breaches_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM chat.tickets t
  WHERE t.tenant_id = p_tenant AND t.merged_into IS NULL AND t.created_at > now() - interval '30 days'
    AND ((t.first_response_due_at IS NOT NULL AND coalesce(t.first_responded_at, now()) > t.first_response_due_at)
      OR (t.due_at IS NOT NULL AND coalesce(t.solved_at, t.closed_at, now()) > t.due_at))
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_tickets_per_client_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN count(DISTINCT coalesce(contact_id::text, lower(nullif(btrim(customer_email), '')))) > 0
    THEN round(count(*)::numeric / count(DISTINCT coalesce(contact_id::text, lower(nullif(btrim(customer_email), '')))), 1) END
  FROM chat.tickets WHERE tenant_id = p_tenant AND merged_into IS NULL AND created_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_first_reply_minutes_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(extract(epoch FROM (first_responded_at - created_at)) / 60)::numeric, 0) FROM chat.tickets
  WHERE tenant_id = p_tenant AND merged_into IS NULL AND first_responded_at IS NOT NULL AND created_at > now() - interval '30 days'
$$;

-- ---------- Security guarding ----------
CREATE OR REPLACE FUNCTION core.kpi_sv_guard_hours_billed_month(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(extract(epoch FROM (ends_at - starts_at))) / 3600, 0), 1) FROM hr.sg_shifts
  WHERE tenant_id = p_tenant AND invoice_id IS NOT NULL AND starts_at >= date_trunc('month', now())
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_shift_fill_pct_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN count(*) > 0 THEN round(100.0 * count(*) FILTER (WHERE checked_in_at IS NOT NULL) / count(*), 1) END
  FROM hr.sg_shifts WHERE tenant_id = p_tenant AND starts_at > now() - interval '30 days' AND starts_at < now()
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_patrol_scans_per_shift_30d(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT CASE WHEN s.n > 0 THEN round(c.n::numeric / s.n, 1) END
  FROM (SELECT count(*) n FROM hr.sg_shifts WHERE tenant_id = p_tenant AND starts_at > now() - interval '30 days' AND starts_at < now()) s,
       (SELECT count(*) n FROM hr.sg_scans WHERE tenant_id = p_tenant AND scanned_at > now() - interval '30 days') c
$$;

CREATE OR REPLACE FUNCTION core.kpi_sv_open_incidents(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM hr.sg_incidents WHERE tenant_id = p_tenant AND status = 'open'
$$;

-- ---------- Lock down: measures are only called through core.kpi_run ----------
DO $$
DECLARE f regprocedure;
BEGIN
  FOR f IN SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'core' AND p.proname LIKE 'kpi\_sv\_%' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;

-- ---------- Registry ----------
INSERT INTO core.kpi_measures (key, label, unit, period, fn, higher_is_better, description) VALUES
('sv_recurring_monthly_value', 'Recurring invoices per month', 'money', 'per month, now', 'kpi_sv_recurring_monthly_value', true, 'What your active recurring invoices bill each month, including ones starting soon, before tax (quarterly and yearly ones spread per month).'),
('sv_invoiced_this_month', 'Invoiced this month', 'money', 'this month', 'kpi_sv_invoiced_this_month', true, 'Invoices issued this month, before tax.'),
('sv_payments_per_day_30d', 'Money taken per day', 'money', 'last 30 days', 'kpi_sv_payments_per_day_30d', true, 'Customer payments received over the last 30 days, divided by 30.'),
('sv_invoice_collection_pct_12m', 'Invoices collected', 'percent', 'last 12 months', 'kpi_sv_invoice_collection_pct_12m', true, 'Share of the amount invoiced in the last 12 months that has been paid.'),
('sv_revenue_per_bookable_staff_30d', 'Revenue per bookable person', 'money', 'last 30 days', 'kpi_sv_revenue_per_bookable_staff_30d', true, 'Invoiced in the last 30 days (before tax) divided by the people customers can book in Scheduler.'),
('sv_revenue_per_subscriber_30d', 'Revenue per member', 'money', 'last 30 days', 'kpi_sv_revenue_per_subscriber_30d', true, 'Invoiced in the last 30 days (before tax) divided by customers with a live subscription.'),
('sv_staff_cost_pct_12m', 'Staff cost share of revenue', 'percent', 'last 12 months', 'kpi_sv_staff_cost_pct_12m', false, 'Approved payroll (gross pay plus employer costs) as a share of what was invoiced, over 12 months.'),
('sv_tasks_due_30d', 'Tasks due in 30 days', 'count', 'next 30 days', 'kpi_sv_tasks_due_30d', false, 'Open CRM tasks due in the next 30 days, including any already overdue.'),
('sv_customers_per_employee', 'Customers per employee', 'number', 'now', 'kpi_sv_customers_per_employee', true, 'Active customers divided by current employees.'),
('sv_active_subscribers', 'Active members', 'count', 'now', 'kpi_sv_active_subscribers', true, 'Customers with a live subscription (trial, active or payment due).'),
('sv_subscription_renewals_30d', 'Renewals coming up', 'count', 'next 30 days', 'kpi_sv_subscription_renewals_30d', true, 'Live subscriptions that bill again in the next 30 days.'),
('sv_staff_clocked_in_now', 'Staff clocked in', 'count', 'right now', 'kpi_sv_staff_clocked_in_now', null, 'People who clocked in today and have not clocked out.'),
('sv_attendance_hours_this_week', 'Staff hours this week', 'hours', 'this week', 'kpi_sv_attendance_hours_this_week', null, 'Hours recorded in HR attendance since Monday.'),
('sv_lead_conversion_pct_90d', 'Leads converted', 'percent', 'last 90 days', 'kpi_sv_lead_conversion_pct_90d', true, 'Share of leads added in the last 90 days that were converted.'),
('sv_bookings_next_7d', 'Bookings in the next 7 days', 'count', 'next 7 days', 'kpi_sv_bookings_next_7d', true, 'Bookings still on for the next 7 days.'),
('sv_bookings_this_week', 'Bookings this week', 'count', 'this week', 'kpi_sv_bookings_this_week', true, 'Bookings from Monday to Sunday this week that are not cancelled.'),
('sv_bookings_this_month', 'Bookings this month', 'count', 'this month', 'kpi_sv_bookings_this_month', true, 'Bookings this calendar month that are not cancelled.'),
('sv_appointments_per_day_30d', 'Appointments per day', 'number', 'last 30 days', 'kpi_sv_appointments_per_day_30d', true, 'Bookings in the last 30 days that were not cancelled or a no-show, divided by 30.'),
('sv_booked_hours_30d', 'Hours booked', 'hours', 'last 30 days', 'kpi_sv_booked_hours_30d', true, 'Total length of bookings in the last 30 days, leaving out cancellations and no-shows.'),
('sv_staff_booked_pct_7d', 'Staff time booked', 'percent', 'next 7 days', 'kpi_sv_staff_booked_pct_7d', true, 'Booked time in the next 7 days as a share of the working hours set for bookable staff.'),
('sv_class_fill_pct_30d', 'Class fill', 'percent', 'last 30 days', 'kpi_sv_class_fill_pct_30d', true, 'Places booked in group classes (services with more than one place) as a share of places offered.'),
('sv_rebooking_pct_60d', 'Customers who rebooked', 'percent', 'last 60 days', 'kpi_sv_rebooking_pct_60d', true, 'Share of visits marked attended in the last 60 days where the customer has booked again since.'),
('sv_plan_acceptance_pct_365d', 'Treatment plan acceptance', 'percent', 'last 12 months', 'kpi_sv_plan_acceptance_pct_365d', true, 'Share of treatment plan steps decided in the last year that the patient accepted.'),
('sv_insurance_claims_open', 'Insurance claims open', 'count', 'now', 'kpi_sv_insurance_claims_open', false, 'Insurance claims not yet paid in full or rejected.'),
('sv_vaccines_due_30d', 'Vaccines due', 'count', 'within 30 days either side', 'kpi_sv_vaccines_due_30d', null, 'Vaccinations due in the next 30 days or overdue by up to 30, not yet given again.'),
('sv_lab_turnaround_hours_30d', 'Lab turnaround', 'hours', 'last 30 days', 'kpi_sv_lab_turnaround_hours_30d', false, 'Average hours from sample collection to report, for reports issued in the last 30 days.'),
('sv_lab_tests_per_day_30d', 'Tests per day', 'number', 'last 30 days', 'kpi_sv_lab_tests_per_day_30d', true, 'Test results entered in the last 30 days, divided by 30.'),
('sv_lab_revenue_per_test_30d', 'Revenue per test', 'money', 'last 30 days', 'kpi_sv_lab_revenue_per_test_30d', true, 'Invoiced in the last 30 days (before tax) divided by test results entered.'),
('sv_items_below_reorder', 'Stock items at or below reorder level', 'count', 'now', 'kpi_sv_items_below_reorder', false, 'Stock items with a reorder level whose quantity on hand has fallen to it or below.'),
('sv_units_on_hand', 'Units in stock', 'count', 'now', 'kpi_sv_units_on_hand', null, 'Units on hand across all stock items.'),
('sv_bed_occupancy_pct', 'Bed occupancy', 'percent', 'right now', 'kpi_sv_bed_occupancy_pct', true, 'Beds with an admitted patient as a share of beds in service.'),
('sv_avg_length_of_stay_90d', 'Average length of stay', 'days', 'last 90 days', 'kpi_sv_avg_length_of_stay_90d', null, 'Average days from admission to discharge for patients discharged in the last 90 days.'),
('sv_revenue_per_bed_day_30d', 'Revenue per bed day', 'money', 'last 30 days', 'kpi_sv_revenue_per_bed_day_30d', true, 'All ward charges in the last 30 days divided by bed days charged.'),
('sv_beds_cleaning', 'Beds waiting for cleaning', 'count', 'right now', 'kpi_sv_beds_cleaning', false, 'Beds marked as being cleaned.'),
('sv_hotel_occupancy_pct_30d', 'Room occupancy', 'percent', 'last 30 days', 'kpi_sv_hotel_occupancy_pct_30d', true, 'Room nights stayed in the last 30 days as a share of active rooms x 30.'),
('sv_hotel_adr_30d', 'Average daily rate', 'money', 'last 30 days', 'kpi_sv_hotel_adr_30d', true, 'Room charges on guest folios divided by room nights charged, last 30 days.'),
('sv_hotel_revpar_30d', 'Revenue per available room', 'money', 'last 30 days', 'kpi_sv_hotel_revpar_30d', true, 'Room charges in the last 30 days divided by active rooms x 30.'),
('sv_hotel_room_income_per_property_30d', 'Room income per property', 'money', 'last 30 days', 'kpi_sv_hotel_room_income_per_property_30d', true, 'Room charges in the last 30 days divided by active properties.'),
('sv_hotel_group_pickup_pct', 'Group rooms picked up', 'percent', 'current groups', 'kpi_sv_hotel_group_pickup_pct', true, 'Reservations made against active group blocks as a share of rooms held for them.'),
('sv_hotel_loyalty_members', 'Loyalty members', 'count', 'all time', 'kpi_sv_hotel_loyalty_members', true, 'Guests who have earned or used loyalty points.'),
('sv_hotel_profit_per_property_30d', 'Profit per property', 'money', 'last 30 days', 'kpi_sv_hotel_profit_per_property_30d', true, 'Revenue less expenses posted to each property''s cost centre in the last 30 days, averaged over properties linked to one.'),
('sv_open_projects', 'Open projects', 'count', 'now', 'kpi_sv_open_projects', null, 'Projects planned, active or on hold.'),
('sv_hours_logged_7d', 'Hours logged', 'hours', 'last 7 days', 'kpi_sv_hours_logged_7d', null, 'Time logged against projects in the last 7 days (rejected entries left out).'),
('sv_hours_per_person_30d', 'Hours per person', 'hours', 'last 30 days', 'kpi_sv_hours_per_person_30d', null, 'Hours logged in the last 30 days divided by the people who logged time.'),
('sv_billable_hours_pct_30d', 'Billable hours', 'percent', 'last 30 days', 'kpi_sv_billable_hours_pct_30d', true, 'Share of hours logged in the last 30 days that are billable.'),
('sv_billed_hours_this_month', 'Hours billed this month', 'hours', 'this month', 'kpi_sv_billed_hours_this_month', true, 'Hours logged this month that are already on an invoice.'),
('sv_effective_hourly_rate_90d', 'Effective hourly rate', 'money', 'last 90 days', 'kpi_sv_effective_hourly_rate_90d', true, 'Billable value of time logged (hours x rate) divided by all hours logged, last 90 days.'),
('sv_jobs_completed_per_day_30d', 'Jobs completed per day', 'number', 'last 30 days', 'kpi_sv_jobs_completed_per_day_30d', true, 'Jobs completed in the last 30 days, divided by 30.'),
('sv_field_jobs_done_30d', 'Visits completed', 'count', 'last 30 days', 'kpi_sv_field_jobs_done_30d', true, 'Jobs completed in the last 30 days.'),
('sv_field_jobs_missed_30d', 'Visits missed', 'count', 'last 30 days', 'kpi_sv_field_jobs_missed_30d', false, 'Jobs whose booked time passed in the last 30 days without being completed or cancelled.'),
('sv_parts_margin_pct_90d', 'Parts margin', 'percent', 'last 90 days', 'kpi_sv_parts_margin_pct_90d', true, 'Price of parts used on completed jobs less their stock cost, as a share of the price, last 90 days.'),
('sv_cw_washes_per_day_30d', 'Cars washed per day', 'number', 'last 30 days', 'kpi_sv_cw_washes_per_day_30d', true, 'Washes settled in the last 30 days, divided by 30.'),
('sv_cw_avg_wait_min_30d', 'Average wait', 'minutes', 'last 30 days', 'kpi_sv_cw_avg_wait_min_30d', false, 'Average minutes from joining the queue to the wash starting, last 30 days.'),
('sv_cw_active_cards', 'Active cards and memberships', 'count', 'now', 'kpi_sv_cw_active_cards', true, 'Wash cards and memberships still valid with washes left.'),
('sv_order_ready_hours_30d', 'Order turnaround', 'hours', 'last 30 days', 'kpi_sv_order_ready_hours_30d', false, 'Average hours from taking an order to marking it packed (ready), last 30 days.'),
('sv_unclaimed_orders', 'Unclaimed orders', 'count', 'older than 7 days', 'kpi_sv_unclaimed_orders', false, 'Orders not yet paid or collected more than 7 days after they were taken.'),
('sv_fn_cases_this_month', 'Cases this month', 'count', 'this month', 'kpi_sv_fn_cases_this_month', null, 'Funeral cases opened this month.'),
('sv_fn_avg_case_value_12m', 'Average case value', 'money', 'last 12 months', 'kpi_sv_fn_avg_case_value_12m', true, 'Average total of the lines on each case opened in the last 12 months.'),
('sv_fn_checklist_pct_open', 'Arrangements checklist done', 'percent', 'open cases', 'kpi_sv_fn_checklist_pct_open', true, 'Share of checklist tasks done across cases still open.'),
('sv_fn_owed', 'Owed by families', 'money', 'now', 'kpi_sv_fn_owed', false, 'Unpaid balance on case invoices.'),
('sv_students_enrolled', 'Students enrolled', 'count', 'now', 'kpi_sv_students_enrolled', true, 'Students enrolled in at least one class.'),
('sv_school_attendance_pct_30d', 'Attendance', 'percent', 'last 30 days', 'kpi_sv_school_attendance_pct_30d', true, 'Present or late as a share of attendance marked in the last 30 days (excused left out).'),
('sv_exam_average_pct_365d', 'Average exam result', 'percent', 'last 12 months', 'kpi_sv_exam_average_pct_365d', true, 'Average mark as a percentage of the exam''s maximum, exams in the last 12 months.'),
('sv_transport_seats_pct', 'Transport seats filled', 'percent', 'now', 'kpi_sv_transport_seats_pct', true, 'Riders on active bus routes as a share of their seats.'),
('sv_course_enrolments_30d', 'Enrolments', 'count', 'last 30 days', 'kpi_sv_course_enrolments_30d', true, 'Course places assigned in the last 30 days.'),
('sv_course_completion_pct_365d', 'Course completion', 'percent', 'last 12 months', 'kpi_sv_course_completion_pct_365d', true, 'Share of course places assigned in the last year that were completed.'),
('sv_revenue_per_course_90d', 'Revenue per course', 'money', 'last 90 days', 'kpi_sv_revenue_per_course_90d', true, 'Invoiced in the last 90 days (before tax) divided by published courses.'),
('sv_register_today', 'Children signed in today', 'count', 'today', 'kpi_sv_register_today', null, 'Daily register records for today.'),
('sv_driving_tests_passed_90d', 'Driving tests passed', 'count', 'last 90 days', 'kpi_sv_driving_tests_passed_90d', true, 'Driving test records marked Passed in the last 90 days.'),
('sv_lens_orders_pending', 'Lens orders pending', 'count', 'now', 'kpi_sv_lens_orders_pending', false, 'Open lens lab orders not yet collected by the customer.'),
('sv_plan_sessions_unused', 'Planned sessions not yet used', 'count', 'open plans', 'kpi_sv_plan_sessions_unused', null, 'Sessions on open treatment plans less session notes written for that patient since the plan began.'),
('sv_open_job_openings', 'Open roles', 'count', 'now', 'kpi_sv_open_job_openings', null, 'Openings on jobs that are open in Recruitment.'),
('sv_hires_this_month', 'Placements this month', 'count', 'this month', 'kpi_sv_hires_this_month', true, 'Candidates moved to hired this month.'),
('sv_sla_breaches_30d', 'SLA breaches', 'count', 'last 30 days', 'kpi_sv_sla_breaches_30d', false, 'Tickets from the last 30 days that missed their first-reply or resolution target.'),
('sv_tickets_per_client_30d', 'Tickets per client', 'number', 'last 30 days', 'kpi_sv_tickets_per_client_30d', false, 'Tickets in the last 30 days divided by the clients who raised them.'),
('sv_first_reply_minutes_30d', 'First reply time', 'minutes', 'last 30 days', 'kpi_sv_first_reply_minutes_30d', false, 'Average minutes to the first reply on tickets from the last 30 days.'),
('sv_guard_hours_billed_month', 'Guard hours billed', 'hours', 'this month', 'kpi_sv_guard_hours_billed_month', true, 'Hours of guard shifts this month that are on a client invoice.'),
('sv_shift_fill_pct_30d', 'Shift fill rate', 'percent', 'last 30 days', 'kpi_sv_shift_fill_pct_30d', true, 'Share of shifts in the last 30 days where the guard checked in.'),
('sv_patrol_scans_per_shift_30d', 'Patrol scans per shift', 'number', 'last 30 days', 'kpi_sv_patrol_scans_per_shift_30d', true, 'Checkpoint scans in the last 30 days divided by shifts.'),
('sv_open_incidents', 'Open incidents', 'count', 'now', 'kpi_sv_open_incidents', false, 'Site incidents not yet closed.')
ON CONFLICT (key) DO UPDATE SET label = EXCLUDED.label, unit = EXCLUDED.unit, period = EXCLUDED.period, fn = EXCLUDED.fn,
  higher_is_better = EXCLUDED.higher_is_better, description = EXCLUDED.description;

-- ---------- KPI names -> measures ----------
INSERT INTO core.kpi_label_map (label_key, pack, measure, note) VALUES
('filings due', '', 'sv_tasks_due_30d', NULL),
('clients per staff', '', 'sv_customers_per_employee', NULL),
('retainer revenue', '', 'sv_recurring_monthly_value', NULL),
('jobs per day', '', 'sv_jobs_completed_per_day_30d', NULL),
('bay use', '', NULL, 'Workshop bays aren''t recorded in the app yet, so bay use can''t be measured.'),
('parts margin', '', 'sv_parts_margin_pct_90d', NULL),
('cars per day', '', 'sv_cw_washes_per_day_30d', NULL),
('takings per day', 'car_wash', 'sv_payments_per_day_30d', NULL),
('average wait', '', 'sv_cw_avg_wait_min_30d', NULL),
('active cards and memberships', '', 'sv_cw_active_cards', NULL),
('children enrolled', '', 'sv_active_subscribers', NULL),
('attendance today', '', 'sv_register_today', NULL),
('staff on shift', '', 'sv_staff_clocked_in_now', NULL),
('occupancy %', 'coworking', NULL, 'Desk and office capacity isn''t recorded in the app yet, so occupancy can''t be measured.'),
('members', '', 'sv_active_subscribers', NULL),
('room bookings', '', 'sv_bookings_this_month', NULL),
('plan acceptance', '', 'sv_plan_acceptance_pct_365d', NULL),
('revenue per chair', '', 'sv_revenue_per_bookable_staff_30d', NULL),
('turnaround time', '', 'sv_lab_turnaround_hours_30d', NULL),
('tests per day', '', 'sv_lab_tests_per_day_30d', NULL),
('reagent stock', '', 'sv_items_below_reorder', NULL),
('revenue per test', '', 'sv_lab_revenue_per_test_30d', NULL),
('lessons booked', '', 'sv_bookings_next_7d', NULL),
('instructor utilisation %', '', 'sv_staff_booked_pct_7d', NULL),
('packages unused', '', NULL, 'Prepaid lesson packages aren''t tracked lesson by lesson yet.'),
('test passes', '', 'sv_driving_tests_passed_90d', NULL),
('fee collection %', '', 'sv_invoice_collection_pct_12m', NULL),
('students enrolled', '', 'sv_students_enrolled', NULL),
('staff cost %', '', 'sv_staff_cost_pct_12m', NULL),
('occupancy %', 'elder_care', NULL, 'Room and bed capacity isn''t recorded for care homes yet, so occupancy can''t be measured.'),
('staff hours this week', '', 'sv_attendance_hours_this_week', NULL),
('billable hours %', '', 'sv_billable_hours_pct_30d', NULL),
('fees invoiced', '', 'sv_invoiced_this_month', NULL),
('cases this month', '', 'sv_fn_cases_this_month', NULL),
('average case value', '', 'sv_fn_avg_case_value_12m', NULL),
('checklist completion', '', 'sv_fn_checklist_pct_open', NULL),
('amount owed by families', '', 'sv_fn_owed', NULL),
('active members', '', 'sv_active_subscribers', NULL),
('class fill %', '', 'sv_class_fill_pct_30d', NULL),
('revenue per member', '', 'sv_revenue_per_subscriber_30d', NULL),
('patients per day', '', 'sv_appointments_per_day_30d', NULL),
('revenue per doctor', '', 'sv_revenue_per_bookable_staff_30d', NULL),
('insurance claims open', '', 'sv_insurance_claims_open', NULL),
('visits completed', '', 'sv_field_jobs_done_30d', NULL),
('missed visits', '', 'sv_field_jobs_missed_30d', NULL),
('carer hours', '', 'sv_hours_logged_7d', NULL),
('bed occupancy %', '', 'sv_bed_occupancy_pct', NULL),
('average length of stay', '', 'sv_avg_length_of_stay_90d', NULL),
('revenue per bed day', '', 'sv_revenue_per_bed_day_30d', NULL),
('beds waiting for cleaning', '', 'sv_beds_cleaning', NULL),
('occupancy %', 'hotel_chain', 'sv_hotel_occupancy_pct_30d', NULL),
('adr', '', 'sv_hotel_adr_30d', NULL),
('revpar', 'hotel_chain', 'sv_hotel_revpar_30d', NULL),
('room income per property', '', 'sv_hotel_room_income_per_property_30d', NULL),
('group rooms picked up', '', 'sv_hotel_group_pickup_pct', NULL),
('loyalty members', '', 'sv_hotel_loyalty_members', NULL),
('profit per property', '', 'sv_hotel_profit_per_property_30d', NULL),
('sla breaches', '', 'sv_sla_breaches_30d', NULL),
('tickets per client', '', 'sv_tickets_per_client_30d', NULL),
('first reply time', '', 'sv_first_reply_minutes_30d', NULL),
('turnaround', '', 'sv_order_ready_hours_30d', NULL),
('unclaimed orders', '', 'sv_unclaimed_orders', NULL),
('matters open', '', 'sv_open_projects', NULL),
('hours per lawyer', '', 'sv_hours_per_person_30d', NULL),
('eye tests booked', '', 'sv_bookings_next_7d', NULL),
('frames in stock', '', 'sv_units_on_hand', NULL),
('lab orders pending', '', 'sv_lens_orders_pending', NULL),
('sessions this week', '', 'sv_bookings_this_week', NULL),
('therapist utilisation %', '', 'sv_staff_booked_pct_7d', NULL),
('package sessions unused', '', 'sv_plan_sessions_unused', NULL),
('open roles', '', 'sv_open_job_openings', NULL),
('placements this month', '', 'sv_hires_this_month', NULL),
('temp hours billed', '', 'sv_billed_hours_this_month', NULL),
('fee income', '', 'sv_invoiced_this_month', NULL),
('rebooking %', '', 'sv_rebooking_pct_60d', NULL),
('attendance %', '', 'sv_school_attendance_pct_30d', NULL),
('average exam result', '', 'sv_exam_average_pct_365d', NULL),
('fees collected vs billed', '', 'sv_invoice_collection_pct_12m', NULL),
('transport seats filled', '', 'sv_transport_seats_pct', NULL),
('guard-hours billed', '', 'sv_guard_hours_billed_month', NULL),
('shift fill rate', '', 'sv_shift_fill_pct_30d', NULL),
('patrol scans per shift', '', 'sv_patrol_scans_per_shift_30d', NULL),
('open incidents', '', 'sv_open_incidents', NULL),
('effective hourly rate', '', 'sv_effective_hourly_rate_90d', NULL),
('enrolments', '', 'sv_course_enrolments_30d', NULL),
('completion %', '', 'sv_course_completion_pct_365d', NULL),
('revenue per course', '', 'sv_revenue_per_course_90d', NULL),
('leads to enrolment', '', 'sv_lead_conversion_pct_90d', NULL),
('hours sold', '', 'sv_booked_hours_30d', NULL),
('tutor use %', '', 'sv_staff_booked_pct_7d', NULL),
('renewals', '', 'sv_subscription_renewals_30d', NULL),
('visits per day', '', 'sv_appointments_per_day_30d', NULL),
('vaccines due', '', 'sv_vaccines_due_30d', NULL)
ON CONFLICT (label_key, pack) DO UPDATE SET measure = EXCLUDED.measure, note = EXCLUDED.note;
