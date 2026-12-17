-- SOX gap register: "Control testing automation" (SOX Compliance, CRITICAL). Migration 6391.
--
-- Findings before writing a single line here (see the build report for the full detail):
--   - compliance.sox_controls / sox_control_samples / sox_test_runs already exist live (migration
--     6180). sox-controls.js already seeds a 14-control COSO-framework key-control library
--     (KEY_CONTROLS in sox-control-calc.js: P2P, O2C, R2R, inventory, payroll, ITGC, financial
--     reporting) via POST /sox-controls/library, and POST /sox-controls/:id/test already runs a real
--     pass/fail evaluation (evidence present and in-period, segregation of duties, minimum sample size
--     by frequency) against recorded samples. audit-sampling.js's engagement steps already link to a
--     SOX control via sox_control_id, so an audit engagement can point a checklist step at the control
--     it is testing. Both the control library and single-control testing were already closed.
--   - The one real gap: nothing ever runs that test on its own. compliance.sox_controls has no
--     "last tested" or "next due" concept, and there is no cron job anywhere that tests a SOX control
--     or even flags one as overdue (confirmed live: no cron.job row named or commanding anything SOX;
--     the one SOX-adjacent-looking job, audit-readiness-weekly, runs analytics.audit_ready_notify_all,
--     a general bookkeeping health score unrelated to SOX controls). A control with a monthly or
--     quarterly frequency could sit untested indefinitely and nobody would be told.
--
-- This migration adds only that missing piece: a next-due calculation per control's calendar cadence
-- (mirrored in backend/services/accounting-service/sox-control-calc.js's FREQUENCY_CYCLE_DAYS for the
-- read side's day-count display -- see rankOverdue), a notify-on-overdue sweep, and a nightly
-- pg_cron schedule, plus an on-demand version for the new GET /sox-controls/overdue and
-- POST /sox-controls/overdue/alerts/run routes. No new tables. per_event controls are event-driven,
-- not calendar-driven, and are deliberately left out of the overdue check -- nothing here invents a
-- due date for them.
--
-- This migration does not re-test any control (that evaluation already exists and needs human-entered
-- evidence); it only makes sure a control that has gone past its own testing frequency is surfaced,
-- the same "detect and notify" shape as procure.purchase_contract_alerts (migration 6372).
--
-- Access: owner, admin, accountant and viewer can all read compliance.sox_control_overdue (same read
-- access sox_controls_view already grants); only owner, admin or accountant can trigger the on-demand
-- sweep via compliance.sox_control_alerts_run, and no role outside {owner, admin, accountant, viewer}
-- is referenced anywhere in this migration.

-- Calendar cycle length per frequency, in days. Mirrors FREQUENCY_CYCLE_DAYS in sox-control-calc.js
-- (simple day-count arithmetic only; the actual pass/fail evaluation is never duplicated in SQL).
-- per_event has no entry and so is never due by the calendar.
CREATE OR REPLACE FUNCTION compliance.sox_cycle_days(p_frequency TEXT)
 RETURNS INT
 LANGUAGE SQL IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_frequency
    WHEN 'daily' THEN 1
    WHEN 'weekly' THEN 7
    WHEN 'monthly' THEN 30
    WHEN 'quarterly' THEN 91
    WHEN 'annually' THEN 365
    ELSE NULL
  END;
$$;

-- Next due date for one control: a cycle after the end of its latest recorded test period, or a
-- cycle after it was created when it has never been tested. NULL for per_event (never due by date).
CREATE OR REPLACE FUNCTION compliance.sox_next_due(p_frequency TEXT, p_since DATE)
 RETURNS DATE
 LANGUAGE SQL IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN compliance.sox_cycle_days(p_frequency) IS NULL OR p_since IS NULL THEN NULL
              ELSE p_since + (compliance.sox_cycle_days(p_frequency) || ' days')::interval
         END::date;
$$;

-- Every active, calendar-cadence control for a tenant that is due for a fresh test today, with its
-- next_due date. Read side for GET /sox-controls/overdue; same membership check as sox_controls_view.
CREATE OR REPLACE FUNCTION compliance.sox_control_overdue(p_tenant UUID)
 RETURNS TABLE(id UUID, code TEXT, name TEXT, frequency TEXT, last_period_end DATE, next_due DATE)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN QUERY
  SELECT c.id, c.code, c.name, c.frequency, r.last_period_end,
         compliance.sox_next_due(c.frequency, coalesce(r.last_period_end, c.created_at::date))
    FROM compliance.sox_controls c
    LEFT JOIN LATERAL (
      SELECT MAX(period_end) AS last_period_end FROM compliance.sox_test_runs
       WHERE control_id = c.id AND tenant_id = p_tenant
    ) r ON TRUE
   WHERE c.tenant_id = p_tenant AND c.status = 'active' AND c.frequency <> 'per_event'
     AND compliance.sox_next_due(c.frequency, coalesce(r.last_period_end, c.created_at::date)) <= CURRENT_DATE
   ORDER BY c.code;
END;
$$;

-- Tells the owner, admin and accountant members that a control is overdue. Deduped by control and
-- next_due so the nightly sweep does not repeat itself every night until the control is tested (which
-- moves next_due forward) or the day rolls past a new cycle boundary.
CREATE OR REPLACE FUNCTION compliance.sox_overdue_notify(c compliance.sox_controls, p_next_due DATE)
 RETURNS VOID
 LANGUAGE SQL SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  SELECT c.tenant_id, m.user_id,
         c.code || ' is overdue for testing',
         c.name || ' (' || c.frequency || ') was due for a fresh test on ' || to_char(p_next_due, 'DD Mon YYYY')
           || '. Record evidence for a sample and run the test, or use "run overdue tests now".',
         '/dashboard/accounting/sox-controls?open=' || c.id,
         'sox-overdue:' || c.id || ':' || p_next_due,
         'accounting'
    FROM public.tenant_members m
   WHERE m.tenant_id = c.tenant_id AND m.role IN ('owner', 'admin', 'accountant')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- The sweep for one tenant: notify once per overdue control. Returns a count so an on-demand run can
-- report what it did. Shared by the cron-wide compliance.sox_control_alerts() and the on-demand
-- compliance.sox_control_alerts_run(p_tenant).
CREATE OR REPLACE FUNCTION compliance.sox_overdue_sweep_tenant(p_tenant UUID)
 RETURNS JSONB
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c compliance.sox_controls;
  v_next_due DATE;
  v_notified INT := 0;
  v_last_end DATE;
BEGIN
  FOR c IN
    SELECT * FROM compliance.sox_controls
     WHERE tenant_id = p_tenant AND status = 'active' AND frequency <> 'per_event'
  LOOP
    SELECT MAX(period_end) INTO v_last_end FROM compliance.sox_test_runs
     WHERE control_id = c.id AND tenant_id = p_tenant;
    v_next_due := compliance.sox_next_due(c.frequency, coalesce(v_last_end, c.created_at::date));
    IF v_next_due IS NOT NULL AND v_next_due <= CURRENT_DATE THEN
      PERFORM compliance.sox_overdue_notify(c, v_next_due);
      v_notified := v_notified + 1;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('checked_tenant', p_tenant, 'overdue_notified', v_notified);
END;
$$;

-- Cron target: every tenant with at least one SOX control, once a night.
CREATE OR REPLACE FUNCTION compliance.sox_control_alerts()
 RETURNS VOID
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_tenant UUID;
BEGIN
  FOR v_tenant IN SELECT DISTINCT tenant_id FROM compliance.sox_controls LOOP
    PERFORM compliance.sox_overdue_sweep_tenant(v_tenant);
  END LOOP;
END;
$$;

-- On-demand run for one tenant, from a "run overdue tests now"-adjacent action on the SOX controls
-- screen (POST /sox-controls/overdue/alerts/run). Restricted to owner, admin or accountant -- the
-- same set sox_controls_insert/update already allow for editing a control, minus 'manager'/'auditor'
-- (this is a notification side effect across the whole tenant, not a single record), and never a role
-- outside {owner, admin, accountant, viewer}.
CREATE OR REPLACE FUNCTION compliance.sox_control_alerts_run(p_tenant UUID)
 RETURNS JSONB
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF v_role NOT IN ('owner', 'admin', 'accountant') THEN
    RAISE EXCEPTION 'Only an owner, admin or accountant can run the SOX control overdue check';
  END IF;
  RETURN compliance.sox_overdue_sweep_tenant(p_tenant);
END;
$$;

REVOKE ALL ON FUNCTION compliance.sox_overdue_notify(compliance.sox_controls, DATE) FROM PUBLIC;
REVOKE ALL ON FUNCTION compliance.sox_overdue_sweep_tenant(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION compliance.sox_control_alerts() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION compliance.sox_control_overdue(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION compliance.sox_control_alerts_run(UUID) TO authenticated;

SELECT cron.schedule('sox-control-overdue-alerts', '45 6 * * *', 'select compliance.sox_control_alerts()');
