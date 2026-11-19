-- Run after supabase-migration-098 (needs the AP approval and payment run tables).
-- Segregation of duties and SOX-style controls (SAP GRC style).
--   1. Finance duties catalogue: each duty mapped to the tables / functions that perform it.
--   2. Per-company duty assignments per member. With no assignment a member's duties come from their role
--      (owner/admin: all; accountant: everything except approvals, lock dates and write-offs; viewer: none),
--      so nothing changes for anyone until a manager edits the matrix.
--   3. Conflict rules (standard pairs seeded per company) with severity, mitigating control and an enforcement
--      mode: 'report' (default, never blocks) or 'block'.
--   4. Conflict report: members whose duties conflict, and actual violations found in history
--      (audit_log, ap_bill_approvals, ap_payment_runs, sod_activity): the same person did both sides of a record.
--   5. Block mode: accounting.sod_check(p_tenant, p_duty, p_record), wired in only through NEW BEFORE triggers on
--      payments, ap_bill_approvals, ap_payment_runs and ap_vendor_terms. In report mode the triggers only record.
--   6. Control register with test results, evidence notes and deficiency status.
--   7. Quarterly access review: snapshot of members and duties, reviewer signs off each line.
-- No ledger postings.

-- ---------------------------------------------------------------- tables
CREATE TABLE accounting.sod_duties (
  code text PRIMARY KEY,
  name text NOT NULL,
  area text NOT NULL,
  performed_by text NOT NULL,
  sort integer NOT NULL DEFAULT 0
);

INSERT INTO accounting.sod_duties (code, name, area, performed_by, sort) VALUES
  ('create_vendor', 'Create or edit vendors', 'Payables', 'accounting.vendors (insert/update)', 10),
  ('change_vendor_bank', 'Change vendor bank details', 'Payables', 'accounting.ap_vendor_terms bank fields', 20),
  ('create_bill', 'Create bills', 'Payables', 'accounting.bills (insert), bill posting', 30),
  ('approve_bill', 'Approve bills', 'Payables', 'accounting.ap_bill_approvals status -> approved', 40),
  ('create_payment_run', 'Create payment runs', 'Payables', 'accounting.ap_payment_runs (insert)', 50),
  ('approve_payment_run', 'Approve payment runs', 'Payables', 'accounting.ap_payment_runs status -> approved', 60),
  ('pay', 'Pay vendors', 'Payables', 'accounting.payments with bill_id (record_payment, payment runs)', 70),
  ('post_journal', 'Post manual journals', 'General ledger', 'accounting.journal_entries (manual)', 80),
  ('approve_journal', 'Approve journals', 'General ledger', 'accounting.sod_log_activity(''approve_journal'')', 90),
  ('set_lock_date', 'Set lock dates / close periods', 'General ledger', 'accounting.settings lock date, close_periods', 100),
  ('create_customer', 'Create or edit customers', 'Receivables', 'accounting.customers (insert/update)', 110),
  ('issue_credit_note', 'Issue credit notes', 'Receivables', 'accounting.credit_notes (insert)', 120),
  ('write_off', 'Write off receivables', 'Receivables', 'accounting.payments with is_write_off', 130),
  ('reconcile_bank', 'Reconcile bank accounts', 'Cash', 'accounting.reconciliations, bank_lines', 140);

CREATE TABLE accounting.sod_assignments (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  duty text NOT NULL REFERENCES accounting.sod_duties(code) ON DELETE CASCADE,
  allowed boolean NOT NULL,
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id, duty)
);
CREATE INDEX idx_sod_assign_duty ON accounting.sod_assignments (duty);

CREATE TABLE accounting.sod_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code text NOT NULL,
  duty_a text NOT NULL REFERENCES accounting.sod_duties(code),
  duty_b text NOT NULL REFERENCES accounting.sod_duties(code),
  severity text NOT NULL DEFAULT 'high' CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  mitigation text,
  mode text NOT NULL DEFAULT 'report' CHECK (mode IN ('report', 'block')),
  is_active boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code),
  CHECK (duty_a <> duty_b)
);
CREATE INDEX idx_sod_rules_a ON accounting.sod_rules (duty_a);
CREATE INDEX idx_sod_rules_b ON accounting.sod_rules (duty_b);

-- Who did a duty on which record, for duties that have no actor column elsewhere.
CREATE TABLE accounting.sod_activity (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  duty text NOT NULL REFERENCES accounting.sod_duties(code),
  record_id uuid NOT NULL,
  user_id uuid,
  note text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_sod_activity ON accounting.sod_activity (tenant_id, duty, record_id);
CREATE INDEX idx_sod_activity_duty ON accounting.sod_activity (duty);

CREATE TABLE accounting.sod_controls (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code text NOT NULL,
  title text NOT NULL,
  objective text,
  rule_id uuid REFERENCES accounting.sod_rules(id) ON DELETE SET NULL,
  owner_user uuid,
  frequency text NOT NULL DEFAULT 'quarterly' CHECK (frequency IN ('daily', 'weekly', 'monthly', 'quarterly', 'annually', 'per_event')),
  test_steps text,
  deficiency text NOT NULL DEFAULT 'none' CHECK (deficiency IN ('none', 'deficiency', 'significant', 'material_weakness')),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);
CREATE INDEX idx_sod_controls_rule ON accounting.sod_controls (rule_id);

CREATE TABLE accounting.sod_control_tests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  control_id uuid NOT NULL REFERENCES accounting.sod_controls(id) ON DELETE CASCADE,
  tested_on date NOT NULL DEFAULT current_date,
  tester uuid,
  result text NOT NULL CHECK (result IN ('pass', 'fail', 'not_applicable')),
  evidence text,
  deficiency text NOT NULL DEFAULT 'none' CHECK (deficiency IN ('none', 'deficiency', 'significant', 'material_weakness')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_sod_tests_tenant ON accounting.sod_control_tests (tenant_id);
CREATE INDEX idx_sod_tests_control ON accounting.sod_control_tests (control_id, tested_on DESC);

CREATE TABLE accounting.sod_access_reviews (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period text NOT NULL,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'completed')),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  UNIQUE (tenant_id, period)
);

CREATE TABLE accounting.sod_access_review_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  review_id uuid NOT NULL REFERENCES accounting.sod_access_reviews(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  email text,
  role text,
  duties text[] NOT NULL DEFAULT '{}',
  conflicts integer NOT NULL DEFAULT 0,
  decision text NOT NULL DEFAULT 'pending' CHECK (decision IN ('pending', 'keep', 'change', 'revoke')),
  note text,
  reviewer uuid,
  signed_at timestamptz,
  UNIQUE (review_id, user_id)
);
CREATE INDEX idx_sod_review_items_tenant ON accounting.sod_access_review_items (tenant_id);
CREATE INDEX idx_sod_review_items_review ON accounting.sod_access_review_items (review_id);

ALTER TABLE accounting.sod_duties ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.sod_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.sod_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.sod_activity ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.sod_controls ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.sod_control_tests ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.sod_access_reviews ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.sod_access_review_items ENABLE ROW LEVEL SECURITY;
CREATE POLICY read_all ON accounting.sod_duties FOR SELECT TO authenticated USING (true);
CREATE POLICY tenant_rows ON accounting.sod_assignments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.sod_rules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.sod_activity FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.sod_controls FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.sod_control_tests FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.sod_access_reviews FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.sod_access_review_items FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.sod_duties, accounting.sod_assignments, accounting.sod_rules, accounting.sod_activity,
  accounting.sod_controls, accounting.sod_control_tests, accounting.sod_access_reviews,
  accounting.sod_access_review_items TO authenticated;

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION accounting.sod_role_default(p_role text, p_duty text)
 RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN p_role IN ('owner', 'admin') THEN true
    WHEN p_role = 'accountant' THEN p_duty NOT IN ('approve_bill', 'approve_payment_run', 'approve_journal', 'set_lock_date', 'write_off')
    ELSE false END;
$function$;

-- Effective duties of every member: explicit assignment, else the role default.
CREATE OR REPLACE FUNCTION accounting.sod_member_duties(p_tenant uuid)
 RETURNS TABLE (user_id uuid, role text, duty text, allowed boolean, is_override boolean)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT m.user_id, m.role, d.code,
         coalesce(a.allowed, accounting.sod_role_default(m.role, d.code)), a.allowed IS NOT NULL
  FROM public.tenant_members m
  CROSS JOIN accounting.sod_duties d
  LEFT JOIN accounting.sod_assignments a ON a.tenant_id = m.tenant_id AND a.user_id = m.user_id AND a.duty = d.code
  WHERE m.tenant_id = p_tenant;
$function$;

CREATE OR REPLACE FUNCTION accounting.sod_seed(p_tenant uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  INSERT INTO accounting.sod_rules (tenant_id, code, duty_a, duty_b, severity, mitigation) VALUES
    (p_tenant, 'bank_vs_pay', 'change_vendor_bank', 'pay', 'critical',
     'A second person checks every vendor bank change against an independent source (call-back) before the next payment.'),
    (p_tenant, 'bill_vs_approve', 'create_bill', 'approve_bill', 'high',
     'Bills are approved by someone other than the person who entered them; approvals over threshold are reviewed monthly.'),
    (p_tenant, 'run_vs_approve', 'create_payment_run', 'approve_payment_run', 'high',
     'Payment runs are approved by a different person who checks each line to an approved bill.'),
    (p_tenant, 'journal_vs_approve', 'post_journal', 'approve_journal', 'medium',
     'Manual journals are reviewed and approved by a second person each month before close.'),
    (p_tenant, 'customer_vs_writeoff', 'create_customer', 'write_off', 'high',
     'Write-offs need sign-off from a manager who did not set up the customer; write-offs are reviewed quarterly.')
  ON CONFLICT (tenant_id, code) DO NOTHING;

  INSERT INTO accounting.sod_controls (tenant_id, code, title, objective, rule_id, frequency, test_steps)
  SELECT p_tenant, 'SOD-' || upper(replace(r.code, '_', '-')),
         d1.name || ' is separated from ' || lower(d2.name),
         r.mitigation, r.id,
         CASE r.code WHEN 'bank_vs_pay' THEN 'per_event' WHEN 'journal_vs_approve' THEN 'monthly' ELSE 'quarterly' END,
         'Run the conflict report for the period. For each violation found, inspect the record and evidence of the mitigating review. Pick a sample of 5 records and confirm two different people did each side.'
  FROM accounting.sod_rules r
  JOIN accounting.sod_duties d1 ON d1.code = r.duty_a
  JOIN accounting.sod_duties d2 ON d2.code = r.duty_b
  WHERE r.tenant_id = p_tenant
  ON CONFLICT (tenant_id, code) DO NOTHING;

  INSERT INTO accounting.sod_controls (tenant_id, code, title, objective, frequency, test_steps) VALUES
    (p_tenant, 'SOD-ACCESS-REVIEW', 'Quarterly user access review',
     'Finance access is reviewed each quarter and every member''s duties are confirmed or removed.', 'quarterly',
     'Confirm an access review exists for the quarter, every line is signed off and changes marked "change" or "revoke" were made.')
  ON CONFLICT (tenant_id, code) DO NOTHING;
END;
$function$;

-- Users who performed p_duty on p_record (record type depends on the duty).
CREATE OR REPLACE FUNCTION accounting.sod_performers(p_tenant uuid, p_duty text, p_record uuid)
 RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT DISTINCT u FROM (
    -- audit log: inserts on the duty's table
    SELECT l.user_id AS u FROM accounting.audit_log l
    WHERE l.tenant_id = p_tenant AND l.row_id = p_record::text AND l.action IN ('insert', 'update')
      AND ((p_duty = 'create_vendor' AND l.table_name = 'vendors')
        OR (p_duty = 'create_customer' AND l.table_name = 'customers')
        OR (p_duty = 'create_bill' AND l.table_name = 'bills' AND l.action = 'insert')
        OR (p_duty = 'post_journal' AND l.table_name = 'journal_entries' AND l.action = 'insert')
        OR (p_duty = 'issue_credit_note' AND l.table_name = 'credit_notes' AND l.action = 'insert'))
    UNION ALL SELECT a.created_by FROM accounting.ap_bill_approvals a
      WHERE p_duty = 'create_bill' AND a.tenant_id = p_tenant AND a.bill_id = p_record
    UNION ALL SELECT a.decided_by FROM accounting.ap_bill_approvals a
      WHERE p_duty = 'approve_bill' AND a.tenant_id = p_tenant AND a.bill_id = p_record AND a.status = 'approved'
    UNION ALL SELECT b.approved_by FROM accounting.bills b
      WHERE p_duty = 'approve_bill' AND b.tenant_id = p_tenant AND b.id = p_record
    UNION ALL SELECT r.created_by FROM accounting.ap_payment_runs r
      WHERE p_duty = 'create_payment_run' AND r.tenant_id = p_tenant AND r.id = p_record
    UNION ALL SELECT r.approved_by FROM accounting.ap_payment_runs r
      WHERE p_duty = 'approve_payment_run' AND r.tenant_id = p_tenant AND r.id = p_record
    UNION ALL SELECT s.user_id FROM accounting.sod_activity s
      WHERE s.tenant_id = p_tenant AND s.duty = p_duty AND s.record_id = p_record
  ) x WHERE u IS NOT NULL;
$function$;

-- Block-mode check. Raises when an active 'block' rule would be broken by the current user doing p_duty on
-- p_record. Report-mode rules never raise. Without a signed-in user (service jobs) it does nothing.
CREATE OR REPLACE FUNCTION accounting.sod_check(p_tenant uuid, p_duty text, p_record uuid)
 RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  r record;
  v_key uuid;
  v_other text;
BEGIN
  IF v_user IS NULL OR p_record IS NULL THEN RETURN; END IF;
  FOR r IN SELECT * FROM accounting.sod_rules
           WHERE tenant_id = p_tenant AND is_active AND mode = 'block' AND p_duty IN (duty_a, duty_b) LOOP
    v_other := CASE WHEN r.duty_a = p_duty THEN r.duty_b ELSE r.duty_a END;
    v_key := p_record;
    -- translate the record to the one the other side acts on
    IF p_duty = 'pay' AND v_other = 'change_vendor_bank' THEN
      SELECT vendor_id INTO v_key FROM accounting.bills WHERE id = p_record;
    ELSIF p_duty = 'write_off' AND v_other = 'create_customer' THEN
      SELECT customer_id INTO v_key FROM accounting.invoices WHERE id = p_record;
    END IF;
    IF p_duty = 'change_vendor_bank' AND v_other = 'pay' THEN
      IF EXISTS (SELECT 1 FROM accounting.payments p JOIN accounting.bills b ON b.id = p.bill_id
                 JOIN accounting.audit_log l ON l.tenant_id = p_tenant AND l.table_name = 'payments' AND l.row_id = p.id::text AND l.action = 'insert'
                 WHERE b.vendor_id = p_record AND p.voided_at IS NULL AND l.user_id = v_user) THEN
        RAISE EXCEPTION 'Segregation of duties: you have paid this vendor, so someone else must change its bank details (rule %)', r.code;
      END IF;
    ELSIF p_duty = 'create_customer' AND v_other = 'write_off' THEN
      IF EXISTS (SELECT 1 FROM accounting.payments p JOIN accounting.invoices i ON i.id = p.invoice_id
                 JOIN accounting.audit_log l ON l.tenant_id = p_tenant AND l.table_name = 'payments' AND l.row_id = p.id::text AND l.action = 'insert'
                 WHERE i.customer_id = p_record AND p.is_write_off AND l.user_id = v_user) THEN
        RAISE EXCEPTION 'Segregation of duties: you wrote off this customer''s balance (rule %)', r.code;
      END IF;
    ELSIF v_key IS NOT NULL AND v_user IN (SELECT accounting.sod_performers(p_tenant, v_other, v_key)) THEN
      RAISE EXCEPTION 'Segregation of duties: you already did "%" on this record, so someone else must do "%" (rule %)',
        (SELECT name FROM accounting.sod_duties WHERE code = v_other),
        (SELECT name FROM accounting.sod_duties WHERE code = p_duty), r.code;
    END IF;
  END LOOP;
END;
$function$;

-- Record that the current user performed a duty (for flows with no actor column, e.g. journal approval).
CREATE OR REPLACE FUNCTION accounting.sod_log_activity(p_tenant uuid, p_duty text, p_record uuid, p_note text DEFAULT NULL)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.sod_duties WHERE code = p_duty) THEN RAISE EXCEPTION 'Unknown duty'; END IF;
  PERFORM accounting.sod_check(p_tenant, p_duty, p_record);
  INSERT INTO accounting.sod_activity (tenant_id, duty, record_id, user_id, note)
  VALUES (p_tenant, p_duty, p_record, auth.uid(), p_note);
END;
$function$;

-- ---------------------------------------------------------------- triggers (new, on tables not otherwise changed)
CREATE OR REPLACE FUNCTION accounting.sod_trg_payments()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NEW.bill_id IS NOT NULL THEN
    PERFORM accounting.sod_check(NEW.tenant_id, 'pay', NEW.bill_id);
  END IF;
  IF NEW.invoice_id IS NOT NULL AND coalesce(NEW.is_write_off, false) THEN
    PERFORM accounting.sod_check(NEW.tenant_id, 'write_off', NEW.invoice_id);
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER sod_check_payment BEFORE INSERT ON accounting.payments
  FOR EACH ROW EXECUTE FUNCTION accounting.sod_trg_payments();

CREATE OR REPLACE FUNCTION accounting.sod_trg_bill_approval()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status = 'approved' AND OLD.status IS DISTINCT FROM 'approved' THEN
    PERFORM accounting.sod_check(NEW.tenant_id, 'approve_bill', NEW.bill_id);
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER sod_check_bill_approval BEFORE UPDATE ON accounting.ap_bill_approvals
  FOR EACH ROW EXECUTE FUNCTION accounting.sod_trg_bill_approval();

CREATE OR REPLACE FUNCTION accounting.sod_trg_payment_run()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status = 'approved' AND OLD.status IS DISTINCT FROM 'approved' THEN
    PERFORM accounting.sod_check(NEW.tenant_id, 'approve_payment_run', NEW.id);
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER sod_check_payment_run BEFORE UPDATE ON accounting.ap_payment_runs
  FOR EACH ROW EXECUTE FUNCTION accounting.sod_trg_payment_run();

CREATE OR REPLACE FUNCTION accounting.sod_trg_vendor_bank()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF TG_OP = 'INSERT' AND num_nonnulls(NEW.bank_name, NEW.account_number, NEW.iban, NEW.routing_code, NEW.swift) = 0 THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' AND (NEW.bank_name, NEW.account_name, NEW.account_number, NEW.routing_code, NEW.iban, NEW.swift)
       IS NOT DISTINCT FROM (OLD.bank_name, OLD.account_name, OLD.account_number, OLD.routing_code, OLD.iban, OLD.swift) THEN
    RETURN NEW;
  END IF;
  PERFORM accounting.sod_check(NEW.tenant_id, 'change_vendor_bank', NEW.vendor_id);
  INSERT INTO accounting.sod_activity (tenant_id, duty, record_id, user_id, note)
  VALUES (NEW.tenant_id, 'change_vendor_bank', NEW.vendor_id, auth.uid(), 'Bank details ' || lower(TG_OP) || 'd');
  RETURN NEW;
END;
$function$;
CREATE TRIGGER sod_check_vendor_bank BEFORE INSERT OR UPDATE ON accounting.ap_vendor_terms
  FOR EACH ROW EXECUTE FUNCTION accounting.sod_trg_vendor_bank();

-- ---------------------------------------------------------------- report
CREATE OR REPLACE FUNCTION accounting.sod_violations(p_tenant uuid)
 RETURNS TABLE (rule_code text, user_id uuid, record_type text, record_id uuid, record_label text, happened_at timestamptz)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  -- vendor bank change and payment to that vendor by the same person
  SELECT DISTINCT ON (s.user_id, v.id) 'bank_vs_pay', s.user_id, 'vendor', v.id, v.name, greatest(s.created_at, l.created_at)
  FROM accounting.sod_activity s
  JOIN accounting.vendors v ON v.id = s.record_id
  JOIN accounting.bills b ON b.vendor_id = v.id
  JOIN accounting.payments p ON p.bill_id = b.id AND p.voided_at IS NULL
  JOIN accounting.audit_log l ON l.tenant_id = p_tenant AND l.table_name = 'payments' AND l.row_id = p.id::text AND l.action = 'insert'
  WHERE s.tenant_id = p_tenant AND s.duty = 'change_vendor_bank' AND l.user_id = s.user_id
  UNION ALL
  -- bill created and approved by the same person
  SELECT 'bill_vs_approve', ap.u, 'bill', b.id, b.bill_number, b.approved_at
  FROM accounting.bills b
  CROSS JOIN LATERAL (SELECT coalesce(
      (SELECT a.decided_by FROM accounting.ap_bill_approvals a WHERE a.bill_id = b.id AND a.status = 'approved'),
      b.approved_by) AS u) ap
  WHERE b.tenant_id = p_tenant AND ap.u IS NOT NULL
    AND ap.u IN (SELECT accounting.sod_performers(p_tenant, 'create_bill', b.id))
  UNION ALL
  SELECT 'run_vs_approve', r.created_by, 'payment_run', r.id, r.run_number, r.approved_at
  FROM accounting.ap_payment_runs r
  WHERE r.tenant_id = p_tenant AND r.created_by IS NOT NULL AND r.created_by = r.approved_by
  UNION ALL
  SELECT 'journal_vs_approve', s.user_id, 'journal', j.id, j.entry_number::text, s.created_at
  FROM accounting.sod_activity s JOIN accounting.journal_entries j ON j.id = s.record_id
  JOIN accounting.audit_log l ON l.tenant_id = p_tenant AND l.table_name = 'journal_entries' AND l.row_id = j.id::text AND l.action = 'insert'
  WHERE s.tenant_id = p_tenant AND s.duty = 'approve_journal' AND l.user_id = s.user_id
  UNION ALL
  SELECT DISTINCT ON (lc.user_id, c.id) 'customer_vs_writeoff', lc.user_id, 'customer', c.id, c.name, lp.created_at
  FROM accounting.payments p
  JOIN accounting.invoices i ON i.id = p.invoice_id
  JOIN accounting.customers c ON c.id = i.customer_id
  JOIN accounting.audit_log lp ON lp.tenant_id = p_tenant AND lp.table_name = 'payments' AND lp.row_id = p.id::text AND lp.action = 'insert'
  JOIN accounting.audit_log lc ON lc.tenant_id = p_tenant AND lc.table_name = 'customers' AND lc.row_id = c.id::text AND lc.action = 'insert'
  WHERE p.tenant_id = p_tenant AND p.is_write_off AND p.voided_at IS NULL AND lc.user_id = lp.user_id;
$function$;

CREATE OR REPLACE FUNCTION accounting.sod_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_role text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM accounting.sod_seed(p_tenant);
  RETURN jsonb_build_object(
    'can_manage', v_role IN ('owner', 'admin'),
    'duties', (SELECT jsonb_agg(to_jsonb(d) ORDER BY d.sort) FROM accounting.sod_duties d),
    'members', (SELECT coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'role', m.role, 'email', u.email,
        'duties', (SELECT coalesce(jsonb_object_agg(x.duty, x.allowed), '{}') FROM accounting.sod_member_duties(p_tenant) x WHERE x.user_id = m.user_id),
        'overrides', (SELECT coalesce(jsonb_agg(x.duty), '[]') FROM accounting.sod_member_duties(p_tenant) x WHERE x.user_id = m.user_id AND x.is_override))
        ORDER BY u.email), '[]')
      FROM public.tenant_members m LEFT JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant),
    'rules', (SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.code), '[]') FROM accounting.sod_rules r WHERE r.tenant_id = p_tenant),
    'conflicts', (SELECT coalesce(jsonb_agg(jsonb_build_object('user_id', a.user_id, 'email', u.email, 'role', a.role,
        'rule_code', r.code, 'severity', r.severity, 'mode', r.mode, 'mitigation', r.mitigation, 'duty_a', r.duty_a, 'duty_b', r.duty_b)), '[]')
      FROM accounting.sod_rules r
      JOIN accounting.sod_member_duties(p_tenant) a ON a.duty = r.duty_a AND a.allowed
      JOIN accounting.sod_member_duties(p_tenant) b ON b.user_id = a.user_id AND b.duty = r.duty_b AND b.allowed
      LEFT JOIN auth.users u ON u.id = a.user_id
      WHERE r.tenant_id = p_tenant AND r.is_active),
    'violations', (SELECT coalesce(jsonb_agg(jsonb_build_object('rule_code', v.rule_code, 'user_id', v.user_id, 'email', u.email,
        'record_type', v.record_type, 'record_id', v.record_id, 'record_label', v.record_label, 'happened_at', v.happened_at,
        'severity', r.severity) ORDER BY v.happened_at DESC NULLS LAST), '[]')
      FROM accounting.sod_violations(p_tenant) v
      LEFT JOIN accounting.sod_rules r ON r.tenant_id = p_tenant AND r.code = v.rule_code
      LEFT JOIN auth.users u ON u.id = v.user_id
      WHERE r.is_active IS NOT FALSE),
    'controls', (SELECT coalesce(jsonb_agg(to_jsonb(c) || jsonb_build_object('owner_email', u.email,
        'tests', (SELECT coalesce(jsonb_agg(to_jsonb(t) || jsonb_build_object('tester_email', tu.email) ORDER BY t.tested_on DESC, t.created_at DESC), '[]')
                  FROM accounting.sod_control_tests t LEFT JOIN auth.users tu ON tu.id = t.tester WHERE t.control_id = c.id))
        ORDER BY c.code), '[]')
      FROM accounting.sod_controls c LEFT JOIN auth.users u ON u.id = c.owner_user WHERE c.tenant_id = p_tenant),
    'reviews', (SELECT coalesce(jsonb_agg(to_jsonb(rv) || jsonb_build_object(
        'items', (SELECT coalesce(jsonb_agg(to_jsonb(i) || jsonb_build_object('reviewer_email', ru.email) ORDER BY i.email), '[]')
                  FROM accounting.sod_access_review_items i LEFT JOIN auth.users ru ON ru.id = i.reviewer WHERE i.review_id = rv.id))
        ORDER BY rv.created_at DESC), '[]')
      FROM accounting.sod_access_reviews rv WHERE rv.tenant_id = p_tenant)
  );
END;
$function$;

-- ---------------------------------------------------------------- writes
CREATE OR REPLACE FUNCTION accounting.sod_set_duty(p_tenant uuid, p_user uuid, p_duty text, p_allowed boolean)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user) THEN
    RAISE EXCEPTION 'That person is not a member of this company';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.sod_duties WHERE code = p_duty) THEN RAISE EXCEPTION 'Unknown duty'; END IF;
  IF p_allowed IS NULL THEN
    DELETE FROM accounting.sod_assignments WHERE tenant_id = p_tenant AND user_id = p_user AND duty = p_duty;
  ELSE
    INSERT INTO accounting.sod_assignments (tenant_id, user_id, duty, allowed, updated_by)
    VALUES (p_tenant, p_user, p_duty, p_allowed, auth.uid())
    ON CONFLICT (tenant_id, user_id, duty) DO UPDATE SET allowed = EXCLUDED.allowed, updated_by = EXCLUDED.updated_by, updated_at = now();
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.sod_save_rule(p_tenant uuid, p_rule uuid, p_severity text, p_mode text,
  p_mitigation text, p_active boolean)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.sod_rules SET severity = p_severity, mode = p_mode, mitigation = nullif(trim(p_mitigation), ''),
    is_active = coalesce(p_active, true), updated_at = now()
  WHERE id = p_rule AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.sod_save_control(p_tenant uuid, p_id uuid, p_code text, p_title text, p_objective text,
  p_owner uuid, p_frequency text, p_test_steps text, p_deficiency text DEFAULT 'none')
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(trim(p_title), '') = '' THEN RAISE EXCEPTION 'Give the control a title'; END IF;
  IF p_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_owner) THEN
    RAISE EXCEPTION 'The owner must be a member of this company';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.sod_controls (tenant_id, code, title, objective, owner_user, frequency, test_steps, deficiency)
    VALUES (p_tenant, coalesce(nullif(trim(p_code), ''), 'CTL-' || to_char(now(), 'YYMMDDHH24MISS')), trim(p_title),
            p_objective, p_owner, p_frequency, p_test_steps, coalesce(p_deficiency, 'none'))
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.sod_controls SET title = trim(p_title), objective = p_objective, owner_user = p_owner,
      frequency = p_frequency, test_steps = p_test_steps, deficiency = coalesce(p_deficiency, deficiency)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Control not found'; END IF;
  END IF;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.sod_record_test(p_tenant uuid, p_control uuid, p_tested_on date, p_result text,
  p_evidence text, p_deficiency text DEFAULT 'none')
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.sod_controls WHERE id = p_control AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Control not found';
  END IF;
  IF p_result = 'fail' AND coalesce(p_deficiency, 'none') = 'none' THEN
    RAISE EXCEPTION 'A failed test needs a deficiency level';
  END IF;
  INSERT INTO accounting.sod_control_tests (tenant_id, control_id, tested_on, tester, result, evidence, deficiency)
  VALUES (p_tenant, p_control, coalesce(p_tested_on, current_date), auth.uid(), p_result, nullif(trim(p_evidence), ''),
          coalesce(p_deficiency, 'none'))
  RETURNING id INTO v_id;
  UPDATE accounting.sod_controls SET deficiency = coalesce(p_deficiency, 'none') WHERE id = p_control;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.sod_start_review(p_tenant uuid, p_period text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(trim(p_period), '') = '' THEN RAISE EXCEPTION 'Name the review period, e.g. 2026-Q4'; END IF;
  PERFORM accounting.sod_seed(p_tenant);
  INSERT INTO accounting.sod_access_reviews (tenant_id, period, created_by)
  VALUES (p_tenant, trim(p_period), auth.uid())
  ON CONFLICT (tenant_id, period) DO NOTHING
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'A review for % already exists', trim(p_period); END IF;
  INSERT INTO accounting.sod_access_review_items (tenant_id, review_id, user_id, email, role, duties, conflicts)
  SELECT p_tenant, v_id, m.user_id, u.email, m.role,
    coalesce((SELECT array_agg(x.duty ORDER BY x.duty) FROM accounting.sod_member_duties(p_tenant) x WHERE x.user_id = m.user_id AND x.allowed), '{}'),
    (SELECT count(*) FROM accounting.sod_rules r
       JOIN accounting.sod_member_duties(p_tenant) a ON a.user_id = m.user_id AND a.duty = r.duty_a AND a.allowed
       JOIN accounting.sod_member_duties(p_tenant) b ON b.user_id = m.user_id AND b.duty = r.duty_b AND b.allowed
     WHERE r.tenant_id = p_tenant AND r.is_active)
  FROM public.tenant_members m LEFT JOIN auth.users u ON u.id = m.user_id
  WHERE m.tenant_id = p_tenant;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.sod_sign_review_item(p_tenant uuid, p_item uuid, p_decision text, p_note text DEFAULT NULL)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_review uuid;
  v_user uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_decision NOT IN ('keep', 'change', 'revoke') THEN RAISE EXCEPTION 'Choose keep, change or revoke'; END IF;
  SELECT i.review_id, i.user_id INTO v_review, v_user FROM accounting.sod_access_review_items i
    JOIN accounting.sod_access_reviews r ON r.id = i.review_id
  WHERE i.id = p_item AND i.tenant_id = p_tenant AND r.status = 'open';
  IF v_review IS NULL THEN RAISE EXCEPTION 'Review line not found or review already completed'; END IF;
  IF v_user = auth.uid() THEN RAISE EXCEPTION 'You cannot sign off your own access; ask another owner or admin'; END IF;
  UPDATE accounting.sod_access_review_items SET decision = p_decision, note = nullif(trim(p_note), ''),
    reviewer = auth.uid(), signed_at = now()
  WHERE id = p_item;
  IF NOT EXISTS (SELECT 1 FROM accounting.sod_access_review_items WHERE review_id = v_review AND decision = 'pending') THEN
    UPDATE accounting.sod_access_reviews SET status = 'completed', completed_at = now() WHERE id = v_review;
  END IF;
END;
$function$;

-- ---------------------------------------------------------------- seed + grants
SELECT accounting.sod_seed(t.id) FROM public.tenants t;

REVOKE ALL ON FUNCTION accounting.sod_role_default(text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.sod_member_duties(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.sod_seed(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.sod_performers(uuid, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.sod_violations(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.sod_trg_payments() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.sod_trg_bill_approval() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.sod_trg_payment_run() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.sod_trg_vendor_bank() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.sod_check(uuid, text, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.sod_log_activity(uuid, text, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.sod_overview(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.sod_set_duty(uuid, uuid, text, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.sod_save_rule(uuid, uuid, text, text, text, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.sod_save_control(uuid, uuid, text, text, text, uuid, text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.sod_record_test(uuid, uuid, date, text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.sod_start_review(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.sod_sign_review_item(uuid, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.sod_role_default(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.sod_check(uuid, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.sod_log_activity(uuid, text, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.sod_overview(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.sod_set_duty(uuid, uuid, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.sod_save_rule(uuid, uuid, text, text, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.sod_save_control(uuid, uuid, text, text, text, uuid, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.sod_record_test(uuid, uuid, date, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.sod_start_review(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.sod_sign_review_item(uuid, uuid, text, text) TO authenticated;

NOTIFY pgrst, 'reload schema';
