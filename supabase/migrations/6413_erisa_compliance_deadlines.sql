-- Benefits Management gap register, category 16 "Benefits Management": ERISA compliance automation
-- (MEDIUM priority). Migration 6413. Wave 12; sibling agents in this same wave are building
-- "decision tree enrollment" and "benefits cost projections" against the same comp.benefit_plans-
-- shaped data -- nothing here renames or drops anything they might also touch.
--
-- Checked live before writing this (project tgnlwebvbuppafytztym):
--   - comp.benefit_plans, comp.enrollment_windows, comp.enrollments, comp.coverage_tiers,
--     comp.dependants and comp.benefit_waivers, plus the comp.enrolment_* functions (enrolment_admin,
--     enrolment_change, enrolment_decide, enrolment_window_save, my_enrol...), already exist live.
--     None of them are created by any migration file in this repo -- this base schema predates the
--     tracked migration history, the same situation compliance.sox_controls was already in when
--     migration 6393 referenced it without recreating it. comp.enrollments carries exactly one status
--     value in production data today ('approved'), plus decided_at / coverage_start / coverage_end and
--     a plan_id FK to comp.benefit_plans, so there is a real enrollment-event timeline to count from.
--     comp.benefit_plans already exists, so this migration does NOT create a CREATE TABLE IF NOT
--     EXISTS copy of it -- there is nothing to be a safe no-op against.
--   - hr.employees has start_date/end_date. hr.offboardings (status open/ended/cancelled, reason
--     resigned/dismissed/redundancy/contract_end/retired/other, last_day, ended_at) is the one real
--     termination-event record in this codebase, confirmed live.
--   - compliance.sox_control_overdue / sox_overdue_notify / sox_overdue_sweep_tenant /
--     sox_control_alerts (migration 6393) is the exact shape mirrored below: a next-due calc, a
--     notify-via-crm.notifications function, a per-tenant sweep, a nightly cron, and an on-demand
--     sweep route. public.tenant_members.role was confirmed live to hold only owner, admin,
--     accountant, viewer. This migration gates to owner/admin only -- tighter than SOX's
--     owner/admin/accountant -- because this is benefits data about named employees' health coverage.
--
-- What this builds, and why only this much:
--   ERISA imposes several deadline-driven obligations: a Summary Plan Description (SPD) within 90
--   days of enrollment, a Summary of Benefits and Coverage (SBC) at each plan's renewal, an annual
--   Form 5500 for plans with 100+ participants, and a COBRA election notice within 14 days of a
--   qualifying event (job loss, reduced hours). Of these four, only two have a real, mechanically
--   countable trigger date in this codebase's data today:
--     1. SPD: comp.enrollments gives a real enrollment date (decided_at, falling back to created_at
--        for any row decided_at never got backfilled on) to count 90 days from.
--     2. COBRA: hr.offboardings gives a real termination date (last_day) for an employee who was
--        actively enrolled in a benefit plan (comp.enrollments, status approved, coverage_end null or
--        on/after last_day) at the time they left, to count 14 days from.
--   Form 5500 and SBC are deliberately NOT built. Both run from each plan's *plan year* (5500: filed
--   within 7 months of plan year end; SBC: distributed at each plan's annual renewal / open
--   enrollment), and no plan-year or renewal-date field exists anywhere on comp.benefit_plans or
--   elsewhere live. The 100+ participant headcount Form 5500 needs is itself countable today (count
--   of approved comp.enrollments per plan), but without a plan year there is no due date to attach
--   it to -- comp.enrollment_windows gives open/close dates for a tenant's own enrollment *process*,
--   not "the plan's required annual SBC/5500 cycle", and treating one as the other would be a guessed
--   date, not a computed one. Inventing a plan-year field here just to hang a deadline off it would be
--   exactly the kind of fake-it compliance math this task says to avoid; it is left for whichever
--   future change actually adds plan-year data.
--
-- NOT APPLIED. Live database apply needs the founder's yes.

-- One row per notice a human has confirmed was actually sent, so the overdue check below stops
-- surfacing it. This is the one new table the task asks for -- a small deadline-tracking table, not a
-- duplicate of anything that exists (comp.* has enrollment and offboarding *events*, but nothing
-- records whether the ERISA notice those events trigger was ever distributed).
CREATE TABLE IF NOT EXISTS compliance.erisa_notice_acks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  notice_type TEXT NOT NULL CHECK (notice_type IN ('spd', 'cobra')),
  source_id UUID NOT NULL,
  sent_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  sent_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, notice_type, source_id)
);

CREATE INDEX IF NOT EXISTS erisa_notice_acks_tenant_idx ON compliance.erisa_notice_acks (tenant_id);

ALTER TABLE compliance.erisa_notice_acks ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS erisa_notice_acks_owner_admin ON compliance.erisa_notice_acks;
CREATE POLICY erisa_notice_acks_owner_admin ON compliance.erisa_notice_acks
  FOR ALL
  USING (EXISTS (
    SELECT 1 FROM public.tenant_members m
     WHERE m.tenant_id = erisa_notice_acks.tenant_id AND m.user_id = auth.uid()
       AND m.role IN ('owner', 'admin')
  ))
  WITH CHECK (EXISTS (
    SELECT 1 FROM public.tenant_members m
     WHERE m.tenant_id = erisa_notice_acks.tenant_id AND m.user_id = auth.uid()
       AND m.role IN ('owner', 'admin')
  ));

-- SPD distribution: due 90 days after the enrollment that triggered it. Mirrors sox_control_overdue's
-- shape (a next-due calc filtered to <= today) but the "next due" base is a one-off enrollment event,
-- not a recurring calendar cadence, so there is no sox_next_due-style cycle-length lookup here.
CREATE OR REPLACE FUNCTION compliance.erisa_spd_overdue(p_tenant UUID)
 RETURNS TABLE(id UUID, notice_type TEXT, employee_id UUID, employee_name TEXT, source_id UUID, trigger_date DATE, due_date DATE)
 LANGUAGE SQL STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT e.id, 'spd'::TEXT, e.employee_id,
         trim(coalesce(emp.first_name, '') || ' ' || coalesce(emp.last_name, '')),
         e.id, coalesce(e.decided_at::DATE, e.created_at::DATE),
         coalesce(e.decided_at::DATE, e.created_at::DATE) + 90
    FROM comp.enrollments e
    JOIN hr.employees emp ON emp.id = e.employee_id
   WHERE e.tenant_id = p_tenant AND e.status = 'approved'
     AND coalesce(e.decided_at::DATE, e.created_at::DATE) + 90 <= CURRENT_DATE
     AND NOT EXISTS (
       SELECT 1 FROM compliance.erisa_notice_acks a
        WHERE a.tenant_id = p_tenant AND a.notice_type = 'spd' AND a.source_id = e.id
     );
$$;

-- COBRA notice: due 14 days after a qualifying event (job loss) for an employee who was actively
-- enrolled in a benefit plan when they left. This codebase does not distinguish a "gross misconduct"
-- dismissal (the one termination reason COBRA itself excludes) from any other dismissal, so every
-- hr.offboardings reason is treated as qualifying here; that is a known, documented simplification,
-- not a silent one.
CREATE OR REPLACE FUNCTION compliance.erisa_cobra_overdue(p_tenant UUID)
 RETURNS TABLE(id UUID, notice_type TEXT, employee_id UUID, employee_name TEXT, source_id UUID, trigger_date DATE, due_date DATE)
 LANGUAGE SQL STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT o.id, 'cobra'::TEXT, o.employee_id,
         trim(coalesce(emp.first_name, '') || ' ' || coalesce(emp.last_name, '')),
         o.id, o.last_day, o.last_day + 14
    FROM hr.offboardings o
    JOIN hr.employees emp ON emp.id = o.employee_id
   WHERE o.tenant_id = p_tenant AND o.status = 'ended' AND o.last_day IS NOT NULL
     AND o.last_day + 14 <= CURRENT_DATE
     AND EXISTS (
       SELECT 1 FROM comp.enrollments e
        WHERE e.tenant_id = p_tenant AND e.employee_id = o.employee_id AND e.status = 'approved'
          AND (e.coverage_end IS NULL OR e.coverage_end >= o.last_day)
     )
     AND NOT EXISTS (
       SELECT 1 FROM compliance.erisa_notice_acks a
        WHERE a.tenant_id = p_tenant AND a.notice_type = 'cobra' AND a.source_id = o.id
     );
$$;

-- Both deadlines together, gated the same way compliance.sox_control_overdue gates its own read:
-- any tenant member can see the tenant's own data, but this one is tightened to owner/admin only
-- (see header) because it is benefits data about named employees.
CREATE OR REPLACE FUNCTION compliance.erisa_notices_overdue(p_tenant UUID)
 RETURNS TABLE(id UUID, notice_type TEXT, employee_id UUID, employee_name TEXT, source_id UUID, trigger_date DATE, due_date DATE)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.tenant_members m
     WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')
  ) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN QUERY
    SELECT * FROM compliance.erisa_spd_overdue(p_tenant)
    UNION ALL
    SELECT * FROM compliance.erisa_cobra_overdue(p_tenant)
    ORDER BY due_date;
END;
$$;

-- Mirrors compliance.sox_overdue_notify's shape exactly: one notification per overdue item, deduped
-- per tenant member so the nightly sweep never re-spams someone about the same notice.
CREATE OR REPLACE FUNCTION compliance.erisa_notify(
  p_tenant UUID, p_notice_type TEXT, p_employee_name TEXT, p_due_date DATE, p_source_id UUID
) RETURNS void
 LANGUAGE SQL SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  SELECT p_tenant, m.user_id,
         CASE p_notice_type WHEN 'spd' THEN 'SPD distribution is overdue' ELSE 'COBRA notice is overdue' END,
         CASE p_notice_type
           WHEN 'spd' THEN 'Summary Plan Description for ' || p_employee_name || ' was due '
             || to_char(p_due_date, 'DD Mon YYYY')
             || ' (90 days after enrollment). Distribute it, or mark it sent if it already went out.'
           ELSE 'COBRA election notice for ' || p_employee_name || ' was due '
             || to_char(p_due_date, 'DD Mon YYYY')
             || ' (14 days after their last day). Send it, or mark it sent if it already went out.'
         END,
         '/dashboard/hr/benefits/compliance?open=' || p_source_id,
         'erisa-' || p_notice_type || ':' || p_source_id || ':' || p_due_date,
         'hr'
    FROM public.tenant_members m
   WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- Mirrors compliance.sox_overdue_sweep_tenant: walk every overdue item for the tenant, notify each,
-- report a count. No role check here -- this is the shared body called by both the cron-wide sweep
-- (no requesting user) and the role-checked on-demand route below.
CREATE OR REPLACE FUNCTION compliance.erisa_overdue_sweep_tenant(p_tenant UUID)
 RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r RECORD;
  v_notified INT := 0;
BEGIN
  FOR r IN
    SELECT * FROM compliance.erisa_spd_overdue(p_tenant)
    UNION ALL
    SELECT * FROM compliance.erisa_cobra_overdue(p_tenant)
  LOOP
    PERFORM compliance.erisa_notify(p_tenant, r.notice_type, r.employee_name, r.due_date, r.source_id);
    v_notified := v_notified + 1;
  END LOOP;
  RETURN jsonb_build_object('checked_tenant', p_tenant, 'overdue_notified', v_notified);
END;
$$;

-- On-demand sweep for POST /benefits/erisa-compliance/overdue/alerts/run, gated to owner/admin.
-- Mirrors compliance.sox_control_alerts_run exactly.
CREATE OR REPLACE FUNCTION compliance.erisa_alerts_run(p_tenant UUID)
 RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF v_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only an owner or admin can run the ERISA notice overdue check';
  END IF;
  RETURN compliance.erisa_overdue_sweep_tenant(p_tenant);
END;
$$;

-- Marks one notice as actually distributed, so it drops out of erisa_*_overdue from here on. Gated to
-- owner/admin, same as the sweep.
CREATE OR REPLACE FUNCTION compliance.erisa_notice_mark_sent(p_tenant UUID, p_notice_type TEXT, p_source_id UUID)
 RETURNS compliance.erisa_notice_acks
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role TEXT;
  v_row compliance.erisa_notice_acks;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL OR v_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only an owner or admin can mark an ERISA notice sent';
  END IF;
  IF p_notice_type NOT IN ('spd', 'cobra') THEN
    RAISE EXCEPTION 'Unknown notice type';
  END IF;

  INSERT INTO compliance.erisa_notice_acks (tenant_id, notice_type, source_id, sent_by)
  VALUES (p_tenant, p_notice_type, p_source_id, auth.uid())
  ON CONFLICT (tenant_id, notice_type, source_id)
  DO UPDATE SET sent_at = now(), sent_by = excluded.sent_by
  RETURNING * INTO v_row;

  RETURN v_row;
END;
$$;

-- Nightly sweep across every tenant that has any enrollment or offboarding data at all. Mirrors
-- compliance.sox_control_alerts()'s no-arg, loop-every-tenant shape.
CREATE OR REPLACE FUNCTION compliance.erisa_alerts_all()
 RETURNS void
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_tenant UUID;
BEGIN
  FOR v_tenant IN
    SELECT tenant_id FROM comp.enrollments
    UNION
    SELECT tenant_id FROM hr.offboardings
  LOOP
    PERFORM compliance.erisa_overdue_sweep_tenant(v_tenant);
  END LOOP;
END;
$$;

SELECT cron.schedule('erisa-notice-overdue-alerts', '50 6 * * *', 'select compliance.erisa_alerts_all()');
