-- Run after supabase-migration-096.
-- AP automation (Bill.com / NetSuite style), layered on top of the existing bill flow without changing it.
--   1. Bill approval rules per company: amount threshold (optionally per vendor) -> named approver or role.
--      When a bill is posted (draft -> open) and a rule matches, or its three-way match has exceptions, a row in
--      accounting.ap_bill_approvals is created as 'pending'. A trigger on accounting.payments blocks payments for
--      bills whose approval is not 'approved'. The bills status check and posting triggers are untouched.
--      The approver cannot be the person who created the bill (from the audit log). Every action is logged.
--   2. Three-way match: bill lines vs purchase order (ordered qty / price) vs goods received (procure.receipts),
--      reusing procure.match_rows, with the company's own tolerance (% and amount). Exceptions block approval
--      unless an owner or admin overrides them with a reason.
--   3. Payment runs: pick approved open bills due by a date (or still inside an early-payment discount window),
--      choose a bank account, take vendor discounts (discount_pct within discount_days of the bill date),
--      draft -> approved -> paid. Paying posts each bill through accounting.record_payment (the same function the
--      Bills page uses) and the discount as a vendor credit Dr 2000 / Cr 7300 Purchase Discounts Received, so the
--      AP subledger (amount_paid / base_settled) stays in sync. Base-currency bills only.

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, '7300', 'Purchase Discounts Received', 'revenue', true, false FROM public.tenants t
ON CONFLICT (tenant_id, code) DO NOTHING;

CREATE OR REPLACE FUNCTION accounting.ap_accounts(p_tenant uuid)
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  VALUES (p_tenant, '7300', 'Purchase Discounts Received', 'revenue', true, false)
  ON CONFLICT (tenant_id, code) DO NOTHING;
$function$;

-- ---------------------------------------------------------------- tables
CREATE TABLE accounting.ap_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  match_tolerance_pct numeric NOT NULL DEFAULT 2 CHECK (match_tolerance_pct >= 0 AND match_tolerance_pct <= 100),
  match_tolerance_amount numeric NOT NULL DEFAULT 0 CHECK (match_tolerance_amount >= 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.ap_approval_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  min_amount numeric NOT NULL CHECK (min_amount >= 0),
  vendor_id uuid REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  approver_user uuid,
  approver_role text CHECK (approver_role IN ('owner', 'admin', 'manager', 'member')),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (num_nonnulls(approver_user, approver_role) = 1)
);
CREATE INDEX idx_ap_rules_tenant ON accounting.ap_approval_rules (tenant_id);

CREATE TABLE accounting.ap_bill_approvals (
  bill_id uuid PRIMARY KEY REFERENCES accounting.bills(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_id uuid REFERENCES accounting.ap_approval_rules(id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  amount numeric NOT NULL,
  created_by uuid,
  match_status text NOT NULL DEFAULT 'no_po' CHECK (match_status IN ('no_po', 'matched', 'exceptions')),
  match_exceptions jsonb NOT NULL DEFAULT '[]'::jsonb,
  override_by uuid,
  override_reason text,
  override_at timestamptz,
  decided_by uuid,
  decided_at timestamptz,
  comment text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_ap_bill_approvals_tenant ON accounting.ap_bill_approvals (tenant_id, status);

CREATE TABLE accounting.ap_approval_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  bill_id uuid NOT NULL REFERENCES accounting.bills(id) ON DELETE CASCADE,
  action text NOT NULL CHECK (action IN ('requested', 'approved', 'rejected', 'override', 'reset')),
  user_id uuid,
  comment text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_ap_approval_log ON accounting.ap_approval_log (tenant_id, bill_id);

CREATE TABLE accounting.ap_vendor_terms (
  vendor_id uuid PRIMARY KEY REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  discount_pct numeric NOT NULL DEFAULT 0 CHECK (discount_pct >= 0 AND discount_pct < 100),
  discount_days integer NOT NULL DEFAULT 0 CHECK (discount_days >= 0),
  bank_name text,
  account_name text,
  account_number text,
  routing_code text,
  iban text,
  swift text,
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_ap_vendor_terms_tenant ON accounting.ap_vendor_terms (tenant_id);

CREATE TABLE accounting.ap_payment_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  run_number text NOT NULL,
  pay_date date NOT NULL,
  due_by date NOT NULL,
  bank_account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'approved', 'paid', 'cancelled')),
  note text,
  total_gross numeric NOT NULL DEFAULT 0,
  total_discount numeric NOT NULL DEFAULT 0,
  total_cash numeric NOT NULL DEFAULT 0,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  approved_by uuid,
  approved_at timestamptz,
  paid_by uuid,
  paid_at timestamptz,
  UNIQUE (tenant_id, run_number)
);

CREATE TABLE accounting.ap_payment_run_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  run_id uuid NOT NULL REFERENCES accounting.ap_payment_runs(id) ON DELETE CASCADE,
  bill_id uuid NOT NULL REFERENCES accounting.bills(id),
  gross numeric NOT NULL CHECK (gross > 0),
  discount numeric NOT NULL DEFAULT 0 CHECK (discount >= 0),
  cash numeric NOT NULL CHECK (cash > 0),
  payment_id uuid REFERENCES accounting.payments(id),
  credit_id uuid REFERENCES accounting.vendor_credits(id),
  UNIQUE (run_id, bill_id)
);
CREATE INDEX idx_ap_run_lines_run ON accounting.ap_payment_run_lines (run_id);
CREATE INDEX idx_ap_run_lines_bill ON accounting.ap_payment_run_lines (bill_id);

ALTER TABLE accounting.ap_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.ap_approval_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.ap_bill_approvals ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.ap_approval_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.ap_vendor_terms ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.ap_payment_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.ap_payment_run_lines ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.ap_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.ap_approval_rules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.ap_bill_approvals FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.ap_approval_log FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.ap_vendor_terms FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.ap_payment_runs FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.ap_payment_run_lines FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.ap_settings, accounting.ap_approval_rules, accounting.ap_bill_approvals, accounting.ap_approval_log,
  accounting.ap_vendor_terms, accounting.ap_payment_runs, accounting.ap_payment_run_lines TO authenticated;

-- ---------------------------------------------------------------- three-way match
CREATE OR REPLACE FUNCTION accounting.ap_match_result(p_tenant uuid, p_bill uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  b accounting.bills;
  pct numeric := 2;
  tol numeric := 0;
  lines jsonb;
  problems jsonb;
BEGIN
  SELECT * INTO b FROM accounting.bills WHERE id = p_bill AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found'; END IF;
  IF b.po_id IS NULL THEN
    RETURN jsonb_build_object('status', 'no_po', 'lines', '[]'::jsonb, 'exceptions', '[]'::jsonb);
  END IF;
  SELECT s.match_tolerance_pct, s.match_tolerance_amount INTO pct, tol FROM accounting.ap_settings s WHERE s.tenant_id = p_tenant;
  pct := coalesce(pct, 2); tol := coalesce(tol, 0);

  WITH m AS (
    SELECT r.*, CASE WHEN r.stock THEN round(r.billed * coalesce(r.po_price, 0), 2) ELSE r.po_amount END AS expected
    FROM procure.match_rows(p_tenant, b.po_id, b.id, b.line_items) r WHERE r.on_this_bill
  ), j AS (
    SELECT m.*, round(m.billed_amount - m.expected, 2) AS over_amount,
      (m.stock AND m.billed > m.received * (1 + pct / 100)) AS bad_received,
      (m.stock AND m.billed > m.ordered * (1 + pct / 100)) AS bad_ordered,
      (m.billed_amount - m.expected > greatest(m.expected * pct / 100, tol) + 0.005) AS bad_price
    FROM m
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'description', j.description, 'stock', j.stock, 'ordered', j.ordered, 'received', j.received, 'billed', j.billed,
      'po_price', j.po_price, 'bill_price', j.bill_price, 'po_amount', j.po_amount, 'billed_amount', j.billed_amount,
      'over_amount', j.over_amount, 'matched', NOT (j.bad_received OR j.bad_ordered OR j.bad_price))), '[]'::jsonb),
    coalesce(jsonb_agg(jsonb_build_object('kind', CASE WHEN j.bad_received THEN 'received' WHEN j.bad_ordered THEN 'ordered' ELSE 'price' END,
      'message', j.description || CASE
        WHEN j.bad_received THEN ': billed ' || j.billed || ' but ' || j.received || ' received'
        WHEN j.bad_ordered THEN ': billed ' || j.billed || ' but ' || j.ordered || ' ordered'
        ELSE ': billed ' || j.billed_amount || ', ' || j.over_amount || ' over the order value of ' || j.expected END))
      FILTER (WHERE j.bad_received OR j.bad_ordered OR j.bad_price), '[]'::jsonb)
  INTO lines, problems FROM j;

  problems := problems || coalesce((SELECT jsonb_agg(jsonb_build_object('kind', 'extra', 'message', e->>'message'))
    FROM jsonb_array_elements(procure.bill_exceptions(p_tenant, b.id, b.line_items)) e WHERE e->>'kind' = 'extra'), '[]'::jsonb);

  RETURN jsonb_build_object('status', CASE WHEN jsonb_array_length(problems) > 0 THEN 'exceptions' ELSE 'matched' END,
    'lines', lines, 'exceptions', problems, 'tolerance_pct', pct, 'tolerance_amount', tol);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_bill_match(p_tenant uuid, p_bill uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN accounting.ap_match_result(p_tenant, p_bill);
END;
$function$;

-- ---------------------------------------------------------------- approval queue
CREATE OR REPLACE FUNCTION accounting.ap_matching_rule(p_tenant uuid, p_vendor uuid, p_amount numeric)
 RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT id FROM accounting.ap_approval_rules
  WHERE tenant_id = p_tenant AND is_active AND p_amount >= min_amount AND (vendor_id IS NULL OR vendor_id = p_vendor)
  ORDER BY (vendor_id IS NOT NULL) DESC, min_amount DESC LIMIT 1;
$function$;

-- Internal: create or refresh the approval row for a posted bill. Returns true when approval is needed.
CREATE OR REPLACE FUNCTION accounting.ap_queue_bill(p_tenant uuid, p_bill uuid, p_reset boolean DEFAULT false)
 RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  b accounting.bills;
  v_rule uuid;
  v_match jsonb;
  existing accounting.ap_bill_approvals;
  creator uuid;
BEGIN
  SELECT * INTO b FROM accounting.bills WHERE id = p_bill AND tenant_id = p_tenant;
  IF NOT FOUND OR b.status NOT IN ('open', 'partial') THEN RETURN false; END IF;
  v_rule := accounting.ap_matching_rule(p_tenant, b.vendor_id, b.base_amount);
  v_match := accounting.ap_match_result(p_tenant, p_bill);
  SELECT * INTO existing FROM accounting.ap_bill_approvals WHERE bill_id = p_bill;

  IF FOUND THEN
    UPDATE accounting.ap_bill_approvals SET rule_id = coalesce(v_rule, rule_id), amount = b.base_amount,
      match_status = v_match->>'status', match_exceptions = v_match->'exceptions'
      WHERE bill_id = p_bill;
    IF p_reset AND existing.status = 'approved' AND existing.amount <> b.base_amount THEN
      UPDATE accounting.ap_bill_approvals SET status = 'pending', decided_by = NULL, decided_at = NULL WHERE bill_id = p_bill;
      INSERT INTO accounting.ap_approval_log (tenant_id, bill_id, action, user_id, comment)
        VALUES (p_tenant, p_bill, 'reset', auth.uid(), 'Amount changed from ' || existing.amount || ' to ' || b.base_amount);
    END IF;
    RETURN true;
  END IF;

  IF v_rule IS NULL AND v_match->>'status' <> 'exceptions' THEN RETURN false; END IF;
  SELECT user_id INTO creator FROM accounting.audit_log
    WHERE tenant_id = p_tenant AND table_name = 'bills' AND row_id = p_bill::text AND action = 'insert'
    ORDER BY created_at LIMIT 1;
  INSERT INTO accounting.ap_bill_approvals (bill_id, tenant_id, rule_id, amount, created_by, match_status, match_exceptions)
    VALUES (p_bill, p_tenant, v_rule, b.base_amount, creator, v_match->>'status', v_match->'exceptions');
  INSERT INTO accounting.ap_approval_log (tenant_id, bill_id, action, user_id, comment)
    VALUES (p_tenant, p_bill, 'requested', auth.uid(),
      CASE WHEN v_rule IS NULL THEN 'Three-way match exceptions' ELSE 'Over the approval threshold' END);
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_on_bill_change()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status IN ('open', 'partial') AND (OLD.status = 'draft' OR NEW.base_amount <> OLD.base_amount
      OR NEW.line_items IS DISTINCT FROM OLD.line_items) THEN
    PERFORM accounting.ap_queue_bill(NEW.tenant_id, NEW.id, OLD.status <> 'draft');
  END IF;
  RETURN NULL;
END;
$function$;
CREATE TRIGGER zzz_ap_approval AFTER UPDATE ON accounting.bills FOR EACH ROW EXECUTE FUNCTION accounting.ap_on_bill_change();

CREATE OR REPLACE FUNCTION accounting.ap_payment_gate()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  st text;
BEGIN
  IF NEW.bill_id IS NULL OR NEW.is_write_off THEN RETURN NEW; END IF;
  SELECT status INTO st FROM accounting.ap_bill_approvals WHERE bill_id = NEW.bill_id;
  IF st IS NOT NULL AND st <> 'approved' THEN
    RAISE EXCEPTION '% cannot be paid until it is approved (approval is %)',
      (SELECT bill_number FROM accounting.bills WHERE id = NEW.bill_id), st;
  END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER ap_approval_gate BEFORE INSERT ON accounting.payments FOR EACH ROW EXECUTE FUNCTION accounting.ap_payment_gate();

-- ---------------------------------------------------------------- approval actions
CREATE OR REPLACE FUNCTION accounting.ap_save_settings(p_tenant uuid, p_tolerance_pct numeric, p_tolerance_amount numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(p_tolerance_pct, -1) < 0 OR p_tolerance_pct > 100 OR coalesce(p_tolerance_amount, -1) < 0 THEN
    RAISE EXCEPTION 'Tolerances must be zero or more (percent up to 100)';
  END IF;
  INSERT INTO accounting.ap_settings (tenant_id, match_tolerance_pct, match_tolerance_amount)
    VALUES (p_tenant, p_tolerance_pct, p_tolerance_amount)
    ON CONFLICT (tenant_id) DO UPDATE SET match_tolerance_pct = excluded.match_tolerance_pct,
      match_tolerance_amount = excluded.match_tolerance_amount, updated_at = now();
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_save_rule(p_tenant uuid, p_rule uuid, p_min_amount numeric, p_vendor uuid,
  p_approver_user uuid, p_approver_role text, p_active boolean DEFAULT true)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  new_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(p_min_amount, -1) < 0 THEN RAISE EXCEPTION 'Enter the amount from which approval is needed'; END IF;
  IF num_nonnulls(p_approver_user, nullif(p_approver_role, '')) <> 1 THEN
    RAISE EXCEPTION 'Choose either a person or a role to approve';
  END IF;
  IF p_vendor IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Vendor not found';
  END IF;
  IF p_approver_user IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_approver_user) THEN
    RAISE EXCEPTION 'The approver must be a member of this company';
  END IF;
  IF p_rule IS NULL THEN
    INSERT INTO accounting.ap_approval_rules (tenant_id, min_amount, vendor_id, approver_user, approver_role, is_active)
      VALUES (p_tenant, p_min_amount, p_vendor, p_approver_user, nullif(p_approver_role, ''), coalesce(p_active, true))
      RETURNING id INTO new_id;
  ELSE
    UPDATE accounting.ap_approval_rules SET min_amount = p_min_amount, vendor_id = p_vendor, approver_user = p_approver_user,
      approver_role = nullif(p_approver_role, ''), is_active = coalesce(p_active, true)
      WHERE id = p_rule AND tenant_id = p_tenant RETURNING id INTO new_id;
    IF new_id IS NULL THEN RAISE EXCEPTION 'Rule not found'; END IF;
  END IF;
  RETURN new_id;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_delete_rule(p_tenant uuid, p_rule uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.ap_approval_rules WHERE id = p_rule AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
END;
$function$;

-- Queue every posted, unpaid bill that the rules now catch (for bills posted before the rules existed).
CREATE OR REPLACE FUNCTION accounting.ap_refresh_approvals(p_tenant uuid)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  n integer := 0;
  b record;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOR b IN SELECT id FROM accounting.bills WHERE tenant_id = p_tenant AND status IN ('open', 'partial')
      AND NOT EXISTS (SELECT 1 FROM accounting.ap_bill_approvals a WHERE a.bill_id = bills.id) LOOP
    IF accounting.ap_queue_bill(p_tenant, b.id) THEN n := n + 1; END IF;
  END LOOP;
  RETURN n;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_can_approve(p_tenant uuid, p_rule uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM public.tenant_members m
    LEFT JOIN accounting.ap_approval_rules r ON r.id = p_rule
    WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND CASE
      WHEN r.id IS NULL THEN m.role IN ('owner', 'admin')
      WHEN r.approver_user IS NOT NULL THEN r.approver_user = m.user_id OR m.role = 'owner'
      WHEN r.approver_role = 'manager' THEN m.role IN ('owner', 'admin')
      WHEN r.approver_role = 'member' THEN true
      WHEN r.approver_role = 'admin' THEN m.role IN ('owner', 'admin')
      ELSE m.role = r.approver_role END);
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_decide_bill(p_tenant uuid, p_bill uuid, p_approve boolean, p_comment text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  a accounting.ap_bill_approvals;
  v_match jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO a FROM accounting.ap_bill_approvals WHERE bill_id = p_bill AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This bill does not need approval'; END IF;
  IF a.status = 'approved' THEN RAISE EXCEPTION 'This bill is already approved'; END IF;
  IF NOT accounting.ap_can_approve(p_tenant, a.rule_id) THEN
    RAISE EXCEPTION 'You are not an approver for this bill';
  END IF;
  IF a.created_by IS NOT NULL AND a.created_by = auth.uid() THEN
    RAISE EXCEPTION 'You created this bill, so someone else must approve it';
  END IF;
  IF length(coalesce(p_comment, '')) > 500 THEN RAISE EXCEPTION 'Keep the comment under 500 characters'; END IF;

  IF p_approve THEN
    v_match := accounting.ap_match_result(p_tenant, p_bill);
    UPDATE accounting.ap_bill_approvals SET match_status = v_match->>'status', match_exceptions = v_match->'exceptions' WHERE bill_id = p_bill;
    IF v_match->>'status' = 'exceptions' AND a.override_at IS NULL THEN
      RAISE EXCEPTION 'The bill does not match its order and receipts (%). An owner or admin must override the match first.',
        v_match->'exceptions'->0->>'message';
    END IF;
  ELSIF btrim(coalesce(p_comment, '')) = '' THEN
    RAISE EXCEPTION 'Say why you are rejecting this bill';
  END IF;

  UPDATE accounting.ap_bill_approvals SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    decided_by = auth.uid(), decided_at = now(), comment = nullif(btrim(coalesce(p_comment, '')), '')
    WHERE bill_id = p_bill;
  INSERT INTO accounting.ap_approval_log (tenant_id, bill_id, action, user_id, comment)
    VALUES (p_tenant, p_bill, CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, auth.uid(), nullif(btrim(coalesce(p_comment, '')), ''));
  RETURN CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_override_match(p_tenant uuid, p_bill uuid, p_reason text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_reason, '')) = '' THEN RAISE EXCEPTION 'Say why it is fine to approve this bill as it is'; END IF;
  IF length(p_reason) > 500 THEN RAISE EXCEPTION 'Keep the reason under 500 characters'; END IF;
  UPDATE accounting.ap_bill_approvals SET override_by = auth.uid(), override_reason = btrim(p_reason), override_at = now()
    WHERE bill_id = p_bill AND tenant_id = p_tenant AND status <> 'approved';
  IF NOT FOUND THEN RAISE EXCEPTION 'No open approval for this bill'; END IF;
  INSERT INTO accounting.ap_approval_log (tenant_id, bill_id, action, user_id, comment)
    VALUES (p_tenant, p_bill, 'override', auth.uid(), btrim(p_reason));
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_approvals_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'settings', coalesce((SELECT jsonb_build_object('tolerance_pct', match_tolerance_pct, 'tolerance_amount', match_tolerance_amount)
      FROM accounting.ap_settings WHERE tenant_id = p_tenant), jsonb_build_object('tolerance_pct', 2, 'tolerance_amount', 0)),
    'rules', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'min_amount', r.min_amount, 'vendor_id', r.vendor_id,
        'vendor', v.name, 'approver_user', r.approver_user, 'approver_name', procure.user_name(r.approver_user),
        'approver_role', r.approver_role, 'is_active', r.is_active) ORDER BY r.min_amount)
      FROM accounting.ap_approval_rules r LEFT JOIN accounting.vendors v ON v.id = r.vendor_id WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'approvals', coalesce((SELECT jsonb_agg(jsonb_build_object('bill_id', b.id, 'bill_number', b.bill_number, 'vendor', v.name,
        'bill_date', b.bill_date, 'due_date', b.due_date, 'amount', b.amount, 'balance', b.amount - b.amount_paid, 'bill_status', b.status,
        'status', a.status, 'match_status', a.match_status, 'exceptions', a.match_exceptions, 'po_id', b.po_id,
        'created_by', procure.user_name(a.created_by), 'mine', a.created_by = auth.uid(),
        'can_approve', accounting.ap_can_approve(p_tenant, a.rule_id) AND a.created_by IS DISTINCT FROM auth.uid(),
        'override_reason', a.override_reason, 'override_by', procure.user_name(a.override_by),
        'decided_by', procure.user_name(a.decided_by), 'decided_at', a.decided_at, 'comment', a.comment,
        'log', (SELECT coalesce(jsonb_agg(jsonb_build_object('action', l.action, 'user', procure.user_name(l.user_id),
            'comment', l.comment, 'at', l.created_at) ORDER BY l.created_at), '[]'::jsonb)
          FROM accounting.ap_approval_log l WHERE l.bill_id = b.id))
        ORDER BY (a.status = 'pending') DESC, b.bill_date DESC)
      FROM accounting.ap_bill_approvals a JOIN accounting.bills b ON b.id = a.bill_id
      JOIN accounting.vendors v ON v.id = b.vendor_id WHERE a.tenant_id = p_tenant), '[]'::jsonb),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name)
      FROM accounting.vendors WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb),
    'members', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', procure.user_name(m.user_id), 'role', m.role))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant), '[]'::jsonb),
    'is_manager', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'))
  );
END;
$function$;

-- ---------------------------------------------------------------- vendor terms
CREATE OR REPLACE FUNCTION accounting.ap_save_vendor_terms(p_tenant uuid, p_vendor uuid, p_data jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  pct numeric := coalesce(nullif(p_data->>'discount_pct', '')::numeric, 0);
  days integer := coalesce(nullif(p_data->>'discount_days', '')::integer, 0);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Vendor not found'; END IF;
  IF pct < 0 OR pct >= 100 OR days < 0 THEN RAISE EXCEPTION 'Enter a discount between 0 and 100 percent and zero or more days'; END IF;
  INSERT INTO accounting.ap_vendor_terms (vendor_id, tenant_id, discount_pct, discount_days, bank_name, account_name, account_number, routing_code, iban, swift)
    VALUES (p_vendor, p_tenant, pct, days, nullif(btrim(p_data->>'bank_name'), ''), nullif(btrim(p_data->>'account_name'), ''),
      nullif(btrim(p_data->>'account_number'), ''), nullif(btrim(p_data->>'routing_code'), ''), nullif(btrim(p_data->>'iban'), ''),
      nullif(btrim(p_data->>'swift'), ''))
    ON CONFLICT (vendor_id) DO UPDATE SET discount_pct = excluded.discount_pct, discount_days = excluded.discount_days,
      bank_name = excluded.bank_name, account_name = excluded.account_name, account_number = excluded.account_number,
      routing_code = excluded.routing_code, iban = excluded.iban, swift = excluded.swift, updated_at = now();
END;
$function$;

-- ---------------------------------------------------------------- payment runs
-- Bills that could go in a run paid on p_pay_date: approved (or not needing approval), base currency, open,
-- not already in a draft/approved run, and either due by p_due_by or still inside their discount window.
CREATE OR REPLACE FUNCTION accounting.ap_run_candidates(p_tenant uuid, p_due_by date, p_pay_date date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(x ORDER BY x->>'due_date', x->>'bill_number') FROM (
    SELECT jsonb_build_object('bill_id', b.id, 'bill_number', b.bill_number, 'vendor_id', b.vendor_id, 'vendor', v.name,
      'bill_date', b.bill_date, 'due_date', coalesce(b.due_date, b.bill_date), 'balance', b.amount - b.amount_paid,
      'discount_pct', coalesce(t.discount_pct, 0), 'discount_until', b.bill_date + coalesce(t.discount_days, 0),
      'discount', CASE WHEN coalesce(t.discount_pct, 0) > 0 AND p_pay_date <= b.bill_date + t.discount_days
        THEN round((b.amount - b.amount_paid) * t.discount_pct / 100, 2) ELSE 0 END,
      'approval', coalesce(a.status, 'not_needed'),
      'payable', coalesce(a.status, 'approved') = 'approved' AND b.currency = accounting.base_currency(p_tenant),
      'currency', b.currency) AS x
    FROM accounting.bills b
    JOIN accounting.vendors v ON v.id = b.vendor_id
    LEFT JOIN accounting.ap_vendor_terms t ON t.vendor_id = b.vendor_id
    LEFT JOIN accounting.ap_bill_approvals a ON a.bill_id = b.id
    WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND b.amount - b.amount_paid > 0
      AND (coalesce(b.due_date, b.bill_date) <= p_due_by
        OR (coalesce(t.discount_pct, 0) > 0 AND p_pay_date <= b.bill_date + t.discount_days))
      AND NOT EXISTS (SELECT 1 FROM accounting.ap_payment_run_lines l JOIN accounting.ap_payment_runs r ON r.id = l.run_id
        WHERE l.bill_id = b.id AND r.status IN ('draft', 'approved'))
  ) s), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_create_run(p_tenant uuid, p_pay_date date, p_due_by date, p_bank uuid, p_bills uuid[], p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_run uuid;
  next_number bigint;
  c jsonb;
  n integer := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_pay_date IS NULL OR p_due_by IS NULL THEN RAISE EXCEPTION 'Choose the payment date and the due-by date'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_bank AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose a cash or bank account';
  END IF;
  IF coalesce(array_length(p_bills, 1), 0) = 0 THEN RAISE EXCEPTION 'Choose at least one bill'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 98));
  SELECT coalesce(max(substring(run_number FROM '\d+$')::bigint), 0) + 1 INTO next_number
    FROM accounting.ap_payment_runs WHERE tenant_id = p_tenant;
  INSERT INTO accounting.ap_payment_runs (tenant_id, run_number, pay_date, due_by, bank_account_id, note, created_by)
    VALUES (p_tenant, 'PR-' || lpad(next_number::text, 4, '0'), p_pay_date, p_due_by, p_bank, nullif(btrim(coalesce(p_note, '')), ''), auth.uid())
    RETURNING id INTO v_run;

  FOR c IN SELECT e FROM jsonb_array_elements(accounting.ap_run_candidates(p_tenant, p_due_by, p_pay_date)) e
      WHERE (e->>'bill_id')::uuid = ANY (p_bills) LOOP
    IF NOT (c->>'payable')::boolean THEN
      RAISE EXCEPTION '% cannot be paid in a run yet (approval: %, currency %)', c->>'bill_number', c->>'approval', c->>'currency';
    END IF;
    INSERT INTO accounting.ap_payment_run_lines (tenant_id, run_id, bill_id, gross, discount, cash)
      VALUES (p_tenant, v_run, (c->>'bill_id')::uuid, (c->>'balance')::numeric, (c->>'discount')::numeric,
        (c->>'balance')::numeric - (c->>'discount')::numeric);
    n := n + 1;
  END LOOP;
  IF n <> (SELECT count(DISTINCT x) FROM unnest(p_bills) x) THEN
    RAISE EXCEPTION 'Some bills are not due by that date, already paid or already in another run';
  END IF;

  UPDATE accounting.ap_payment_runs r SET total_gross = s.g, total_discount = s.d, total_cash = s.c
    FROM (SELECT sum(gross) g, sum(discount) d, sum(cash) c FROM accounting.ap_payment_run_lines WHERE run_id = v_run) s
    WHERE r.id = v_run;
  RETURN v_run;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_set_run_status(p_tenant uuid, p_run uuid, p_status text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  r accounting.ap_payment_runs;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO r FROM accounting.ap_payment_runs WHERE id = p_run AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment run not found'; END IF;
  IF p_status = 'approved' AND r.status = 'draft' THEN
    UPDATE accounting.ap_payment_runs SET status = 'approved', approved_by = auth.uid(), approved_at = now() WHERE id = p_run;
  ELSIF p_status = 'draft' AND r.status = 'approved' THEN
    UPDATE accounting.ap_payment_runs SET status = 'draft', approved_by = NULL, approved_at = NULL WHERE id = p_run;
  ELSIF p_status = 'cancelled' AND r.status IN ('draft', 'approved') THEN
    UPDATE accounting.ap_payment_runs SET status = 'cancelled' WHERE id = p_run;
  ELSE
    RAISE EXCEPTION 'A % run cannot be moved to %', r.status, p_status;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_pay_run(p_tenant uuid, p_run uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  r accounting.ap_payment_runs;
  l accounting.ap_payment_run_lines;
  b accounting.bills;
  pay_id uuid;
  v_credit uuid;
  credit_base numeric;
  next_number bigint;
  number_text text;
  disc_account uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.ap_accounts(p_tenant);
  disc_account := accounting.account_by_code(p_tenant, '7300');
  SELECT * INTO r FROM accounting.ap_payment_runs WHERE id = p_run AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment run not found'; END IF;
  IF r.status <> 'approved' THEN RAISE EXCEPTION 'Approve the run before paying it'; END IF;

  FOR l IN SELECT * FROM accounting.ap_payment_run_lines WHERE run_id = p_run ORDER BY id LOOP
    SELECT * INTO b FROM accounting.bills WHERE id = l.bill_id FOR UPDATE;
    IF b.status NOT IN ('open', 'partial') OR b.amount - b.amount_paid <> l.gross THEN
      RAISE EXCEPTION '% has changed since the run was made (balance now %). Cancel the run and make a new one.',
        b.bill_number, b.amount - b.amount_paid;
    END IF;
    pay_id := accounting.record_payment(p_tenant, NULL, l.bill_id, r.bank_account_id, r.pay_date, l.cash,
      'Payment run ' || r.run_number, NULL);
    v_credit := NULL;
    IF l.discount > 0 THEN
      SELECT * INTO b FROM accounting.bills WHERE id = l.bill_id;
      credit_base := accounting.settle_amount(l.discount, b.amount - b.amount_paid, b.exchange_rate, b.base_amount - b.base_settled);
      PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 4));
      SELECT coalesce(max(substring(credit_number FROM '\d+$')::bigint), 0) + 1 INTO next_number
        FROM accounting.vendor_credits WHERE tenant_id = p_tenant;
      number_text := 'VC-' || lpad(next_number::text, 4, '0');
      INSERT INTO accounting.vendor_credits (tenant_id, bill_id, account_id, credit_number, credit_date, amount, reason, base_amount)
        VALUES (p_tenant, l.bill_id, disc_account, number_text, r.pay_date, l.discount,
          'Early-payment discount, payment run ' || r.run_number, credit_base)
        RETURNING id INTO v_credit;
      PERFORM accounting.insert_entry(p_tenant, r.pay_date,
        'Purchase discount ' || number_text || ' for ' || b.bill_number, 'vendor_credit', v_credit, NULL,
        jsonb_build_array(
          jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2000'), 'debit', credit_base),
          jsonb_build_object('account_id', disc_account, 'credit', credit_base)));
      UPDATE accounting.bills SET updated_at = now() WHERE id = l.bill_id;
    END IF;
    UPDATE accounting.ap_payment_run_lines SET payment_id = pay_id, credit_id = v_credit WHERE id = l.id;
  END LOOP;

  UPDATE accounting.ap_payment_runs SET status = 'paid', paid_by = auth.uid(), paid_at = now() WHERE id = p_run;
  RETURN jsonb_build_object('run', r.run_number, 'bills', (SELECT count(*) FROM accounting.ap_payment_run_lines WHERE run_id = p_run),
    'cash', r.total_cash, 'discount', r.total_discount);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.ap_runs_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'run_number', r.run_number, 'pay_date', r.pay_date,
        'due_by', r.due_by, 'bank', a.name, 'status', r.status, 'note', r.note, 'total_gross', r.total_gross,
        'total_discount', r.total_discount, 'total_cash', r.total_cash, 'created_by', procure.user_name(r.created_by),
        'approved_by', procure.user_name(r.approved_by), 'paid_at', r.paid_at,
        'lines', (SELECT coalesce(jsonb_agg(jsonb_build_object('bill_id', b.id, 'bill_number', b.bill_number, 'vendor', v.name,
            'vendor_ref', b.vendor_ref, 'gross', l.gross, 'discount', l.discount, 'cash', l.cash, 'paid', l.payment_id IS NOT NULL,
            'bank_name', t.bank_name, 'account_name', t.account_name, 'account_number', t.account_number,
            'routing_code', t.routing_code, 'iban', t.iban, 'swift', t.swift) ORDER BY v.name, b.bill_number), '[]'::jsonb)
          FROM accounting.ap_payment_run_lines l JOIN accounting.bills b ON b.id = l.bill_id
          JOIN accounting.vendors v ON v.id = b.vendor_id LEFT JOIN accounting.ap_vendor_terms t ON t.vendor_id = b.vendor_id
          WHERE l.run_id = r.id)) ORDER BY r.created_at DESC)
      FROM accounting.ap_payment_runs r JOIN accounting.accounts a ON a.id = r.bank_account_id WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'bank_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', code || ' ' || name) ORDER BY code)
      FROM accounting.accounts WHERE tenant_id = p_tenant AND is_cash AND is_active), '[]'::jsonb),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'discount_pct', coalesce(t.discount_pct, 0),
        'discount_days', coalesce(t.discount_days, 0), 'bank_name', t.bank_name, 'account_name', t.account_name,
        'account_number', t.account_number, 'routing_code', t.routing_code, 'iban', t.iban, 'swift', t.swift) ORDER BY v.name)
      FROM accounting.vendors v LEFT JOIN accounting.ap_vendor_terms t ON t.vendor_id = v.id
      WHERE v.tenant_id = p_tenant AND v.is_active), '[]'::jsonb),
    'is_manager', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'))
  );
END;
$function$;

-- ---------------------------------------------------------------- grants
REVOKE EXECUTE ON FUNCTION accounting.ap_accounts(uuid), accounting.ap_match_result(uuid, uuid),
  accounting.ap_matching_rule(uuid, uuid, numeric), accounting.ap_queue_bill(uuid, uuid, boolean),
  accounting.ap_on_bill_change(), accounting.ap_payment_gate(), accounting.ap_can_approve(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.ap_bill_match(uuid, uuid), accounting.ap_save_settings(uuid, numeric, numeric),
  accounting.ap_save_rule(uuid, uuid, numeric, uuid, uuid, text, boolean), accounting.ap_delete_rule(uuid, uuid),
  accounting.ap_refresh_approvals(uuid), accounting.ap_decide_bill(uuid, uuid, boolean, text),
  accounting.ap_override_match(uuid, uuid, text), accounting.ap_approvals_overview(uuid),
  accounting.ap_save_vendor_terms(uuid, uuid, jsonb), accounting.ap_run_candidates(uuid, date, date),
  accounting.ap_create_run(uuid, date, date, uuid, uuid[], text), accounting.ap_set_run_status(uuid, uuid, text),
  accounting.ap_pay_run(uuid, uuid), accounting.ap_runs_overview(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.ap_bill_match(uuid, uuid), accounting.ap_save_settings(uuid, numeric, numeric),
  accounting.ap_save_rule(uuid, uuid, numeric, uuid, uuid, text, boolean), accounting.ap_delete_rule(uuid, uuid),
  accounting.ap_refresh_approvals(uuid), accounting.ap_decide_bill(uuid, uuid, boolean, text),
  accounting.ap_override_match(uuid, uuid, text), accounting.ap_approvals_overview(uuid),
  accounting.ap_save_vendor_terms(uuid, uuid, jsonb), accounting.ap_run_candidates(uuid, date, date),
  accounting.ap_create_run(uuid, date, date, uuid, uuid[], text), accounting.ap_set_run_status(uuid, uuid, text),
  accounting.ap_pay_run(uuid, uuid), accounting.ap_runs_overview(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
