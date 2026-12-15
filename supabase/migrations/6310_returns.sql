-- Returns management on top of the LIVE customer-return (RMA) tables (migration 6310).
-- NOT APPLIED. Live database apply needs the founder's yes.
--
-- Checked against the live database on 2026-12-15 (read-only):
--   * inventory.rmas and inventory.rma_lines already exist (RPC-written: authenticated has SELECT only, RLS
--     tenant_rows + access_view). Their life cycle is run by the existing SECURITY DEFINER functions
--     inventory.rma_create -> rma_decide (authorise / reject / cancel) -> rma_receive -> rma_dispose
--     (restock / refurbish move stock through inventory.adjust_stock; scrap / return_to_vendor do not) -> closed,
--     and read by inventory.rma_overview. This migration does NOT create, alter, re-grant or re-policy those tables
--     or functions. All stock still moves through inventory.rma_dispose: there is one stock path.
--   * None of the tables below existed.
--
-- New here (all additive):
--   inventory.rma_settings          return window per company
--   inventory.rma_disposition_rules condition x days since sale x category -> suggested disposition (live vocabulary)
--   inventory.rma_fee_rules         restocking fee % rules
--   inventory.rma_line_inspections  one inspection per live rma_lines row (grade, reason code, sale price, paid)
--                                   kept in its own table so the live rma_lines grants stay SELECT-only
--   inventory.rma_refund_proposals  computed refund a manager approves or rejects; no money moves here
-- Roles (public.tenant_members): owner, admin, accountant, viewer.

-- 1. Return window. Missing row = 30 days.
CREATE TABLE IF NOT EXISTS inventory.rma_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  return_window_days INTEGER NOT NULL DEFAULT 30 CHECK (return_window_days BETWEEN 0 AND 36500),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 2. Disposition suggestion rules. Dispositions are the values inventory.rma_dispose accepts.
CREATE TABLE IF NOT EXISTS inventory.rma_disposition_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  condition TEXT NOT NULL CHECK (condition IN ('new', 'opened', 'damaged', 'defective', 'missing_parts')),
  category_id UUID REFERENCES inventory.categories(id) ON DELETE CASCADE,
  min_days INTEGER NOT NULL DEFAULT 0 CHECK (min_days >= 0),
  max_days INTEGER CHECK (max_days IS NULL OR max_days >= min_days),
  disposition TEXT NOT NULL CHECK (disposition IN ('restock', 'scrap', 'refurbish', 'return_to_vendor')),
  priority INTEGER NOT NULL DEFAULT 100 CHECK (priority BETWEEN 0 AND 10000),
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 3. Restocking fee % by condition (blank = any) x days since sale x category. Defective / wrong item are always waived.
CREATE TABLE IF NOT EXISTS inventory.rma_fee_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  condition TEXT CHECK (condition IS NULL OR condition IN ('new', 'opened', 'damaged', 'defective', 'missing_parts')),
  category_id UUID REFERENCES inventory.categories(id) ON DELETE CASCADE,
  min_days INTEGER NOT NULL DEFAULT 0 CHECK (min_days >= 0),
  max_days INTEGER CHECK (max_days IS NULL OR max_days >= min_days),
  fee_pct NUMERIC(6,3) NOT NULL CHECK (fee_pct BETWEEN 0 AND 100),
  priority INTEGER NOT NULL DEFAULT 100 CHECK (priority BETWEEN 0 AND 10000),
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 4. Inspection of a received live RMA line
CREATE TABLE IF NOT EXISTS inventory.rma_line_inspections (
  line_id UUID PRIMARY KEY REFERENCES inventory.rma_lines(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rma_id UUID NOT NULL REFERENCES inventory.rmas(id) ON DELETE CASCADE,
  condition TEXT NOT NULL CHECK (condition IN ('new', 'opened', 'damaged', 'defective', 'missing_parts')),
  return_reason TEXT NOT NULL CHECK (return_reason IN ('defective', 'wrong_item', 'damaged_in_transit', 'not_as_described',
    'changed_mind', 'no_longer_needed', 'other')),
  sold_on DATE,
  unit_price NUMERIC(14,4) CHECK (unit_price IS NULL OR unit_price >= 0),
  amount_paid NUMERIC(14,2) CHECK (amount_paid IS NULL OR amount_paid >= 0),
  already_refunded NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (already_refunded >= 0),
  missing_parts_deduction NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (missing_parts_deduction >= 0),
  suggested_disposition TEXT NOT NULL CHECK (suggested_disposition IN ('restock', 'scrap', 'refurbish', 'return_to_vendor')),
  disposition_rule_id UUID REFERENCES inventory.rma_disposition_rules(id) ON DELETE SET NULL,
  notes TEXT CHECK (length(notes) <= 2000),
  inspected_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  inspected_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 5. Refund proposal. A manager approves or rejects it; approval records the decision only.
CREATE TABLE IF NOT EXISTS inventory.rma_refund_proposals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rma_id UUID NOT NULL REFERENCES inventory.rmas(id) ON DELETE CASCADE,
  lines JSONB NOT NULL CHECK (jsonb_typeof(lines) = 'array'),
  warnings JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(warnings) = 'array'),
  return_window_days INTEGER NOT NULL CHECK (return_window_days BETWEEN 0 AND 36500),
  total_gross NUMERIC(14,2) NOT NULL CHECK (total_gross >= 0),
  total_fees NUMERIC(14,2) NOT NULL CHECK (total_fees >= 0),
  total_deductions NUMERIC(14,2) NOT NULL CHECK (total_deductions >= 0),
  total_paid NUMERIC(14,2) NOT NULL CHECK (total_paid >= 0),
  total_refund NUMERIC(14,2) NOT NULL CHECK (total_refund >= 0 AND total_refund <= total_paid),
  status TEXT NOT NULL DEFAULT 'proposed' CHECK (status IN ('proposed', 'approved', 'rejected', 'superseded')),
  approved_total NUMERIC(14,2) CHECK (approved_total IS NULL OR (approved_total >= 0 AND approved_total <= total_paid)),
  decision_note TEXT CHECK (length(decision_note) <= 2000),
  decided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  decided_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- At most one open proposal per return
CREATE UNIQUE INDEX IF NOT EXISTS inventory_rma_refund_proposals_one_open ON inventory.rma_refund_proposals (rma_id)
  WHERE status = 'proposed';

CREATE INDEX IF NOT EXISTS inventory_rma_disposition_rules_tenant_idx ON inventory.rma_disposition_rules (tenant_id, condition);
CREATE INDEX IF NOT EXISTS inventory_rma_disposition_rules_category_idx ON inventory.rma_disposition_rules (category_id);
CREATE INDEX IF NOT EXISTS inventory_rma_disposition_rules_created_by_idx ON inventory.rma_disposition_rules (created_by);
CREATE INDEX IF NOT EXISTS inventory_rma_fee_rules_tenant_idx ON inventory.rma_fee_rules (tenant_id, condition);
CREATE INDEX IF NOT EXISTS inventory_rma_fee_rules_category_idx ON inventory.rma_fee_rules (category_id);
CREATE INDEX IF NOT EXISTS inventory_rma_fee_rules_created_by_idx ON inventory.rma_fee_rules (created_by);
CREATE INDEX IF NOT EXISTS inventory_rma_line_inspections_rma_idx ON inventory.rma_line_inspections (rma_id);
CREATE INDEX IF NOT EXISTS inventory_rma_line_inspections_tenant_idx ON inventory.rma_line_inspections (tenant_id, return_reason);
CREATE INDEX IF NOT EXISTS inventory_rma_line_inspections_rule_idx ON inventory.rma_line_inspections (disposition_rule_id);
CREATE INDEX IF NOT EXISTS inventory_rma_line_inspections_inspected_by_idx ON inventory.rma_line_inspections (inspected_by);
CREATE INDEX IF NOT EXISTS inventory_rma_refund_proposals_rma_idx ON inventory.rma_refund_proposals (rma_id, created_at DESC);
CREATE INDEX IF NOT EXISTS inventory_rma_refund_proposals_tenant_idx ON inventory.rma_refund_proposals (tenant_id, status);
CREATE INDEX IF NOT EXISTS inventory_rma_refund_proposals_decided_by_idx ON inventory.rma_refund_proposals (decided_by);
CREATE INDEX IF NOT EXISTS inventory_rma_refund_proposals_created_by_idx ON inventory.rma_refund_proposals (created_by);

-- 6. Guards. SECURITY DEFINER so they can read the live RMA rows whatever the caller's row access.

-- An inspection must belong to a live line of the same company and return, the goods must be received,
-- and a line already disposed of (inventory.rma_dispose) can no longer be re-graded. The inspector is the signed-in user.
CREATE OR REPLACE FUNCTION inventory.rma_line_inspection_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_line inventory.rma_lines;
  v_status TEXT;
BEGIN
  IF TG_OP = 'UPDATE' AND (NEW.line_id IS DISTINCT FROM OLD.line_id OR NEW.tenant_id IS DISTINCT FROM OLD.tenant_id
      OR NEW.rma_id IS DISTINCT FROM OLD.rma_id) THEN
    RAISE EXCEPTION 'An inspection cannot be moved to another line';
  END IF;
  SELECT * INTO v_line FROM inventory.rma_lines WHERE id = NEW.line_id;
  IF NOT FOUND OR v_line.tenant_id <> NEW.tenant_id OR v_line.rma_id <> NEW.rma_id THEN
    RAISE EXCEPTION 'Return line not found';
  END IF;
  SELECT status INTO v_status FROM inventory.rmas WHERE id = NEW.rma_id AND tenant_id = NEW.tenant_id;
  IF v_status IS DISTINCT FROM 'received' THEN RAISE EXCEPTION 'Receive the goods before inspecting them'; END IF;
  IF v_line.disposition IS NOT NULL THEN RAISE EXCEPTION 'This line has already been dealt with'; END IF;
  NEW.inspected_by := auth.uid();
  NEW.inspected_at := now();
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION inventory.rma_line_inspection_guard() FROM PUBLIC;

DROP TRIGGER IF EXISTS rma_line_inspections_guard ON inventory.rma_line_inspections;
CREATE TRIGGER rma_line_inspections_guard BEFORE INSERT OR UPDATE ON inventory.rma_line_inspections
  FOR EACH ROW EXECUTE FUNCTION inventory.rma_line_inspection_guard();

-- Proposals: only for a received or closed return of the same company. The figures are frozen once saved.
-- Only proposed -> approved / rejected / superseded; approving or rejecting needs an owner or admin.
CREATE OR REPLACE FUNCTION inventory.rma_refund_proposal_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_status TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT status INTO v_status FROM inventory.rmas WHERE id = NEW.rma_id AND tenant_id = NEW.tenant_id;
    IF v_status IS NULL THEN RAISE EXCEPTION 'Return not found'; END IF;
    IF v_status NOT IN ('received', 'closed') THEN RAISE EXCEPTION 'Receive the goods before proposing a refund'; END IF;
    NEW.status := 'proposed';
    NEW.approved_total := NULL;
    NEW.decision_note := NULL;
    NEW.decided_by := NULL;
    NEW.decided_at := NULL;
    NEW.created_by := auth.uid();
    NEW.created_at := now();
    RETURN NEW;
  END IF;

  IF NEW.tenant_id IS DISTINCT FROM OLD.tenant_id OR NEW.rma_id IS DISTINCT FROM OLD.rma_id OR NEW.lines IS DISTINCT FROM OLD.lines
     OR NEW.warnings IS DISTINCT FROM OLD.warnings OR NEW.return_window_days IS DISTINCT FROM OLD.return_window_days
     OR NEW.total_gross IS DISTINCT FROM OLD.total_gross OR NEW.total_fees IS DISTINCT FROM OLD.total_fees
     OR NEW.total_deductions IS DISTINCT FROM OLD.total_deductions OR NEW.total_paid IS DISTINCT FROM OLD.total_paid
     OR NEW.total_refund IS DISTINCT FROM OLD.total_refund OR NEW.created_by IS DISTINCT FROM OLD.created_by
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'A refund proposal cannot be edited; make a new one';
  END IF;
  IF NEW.status = OLD.status THEN
    IF NEW.approved_total IS DISTINCT FROM OLD.approved_total OR NEW.decision_note IS DISTINCT FROM OLD.decision_note
       OR NEW.decided_by IS DISTINCT FROM OLD.decided_by OR NEW.decided_at IS DISTINCT FROM OLD.decided_at THEN
      RAISE EXCEPTION 'A refund proposal cannot be edited; make a new one';
    END IF;
    RETURN NEW;
  END IF;
  IF OLD.status <> 'proposed' THEN RAISE EXCEPTION 'This proposal is already %', OLD.status; END IF;
  IF NEW.status IN ('approved', 'rejected') THEN
    IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = NEW.tenant_id AND m.user_id = auth.uid()
                   AND m.role IN ('owner', 'admin')) THEN
      RAISE EXCEPTION 'Only owners and admins can approve or reject a refund' USING ERRCODE = '42501';
    END IF;
    IF NEW.status = 'approved' THEN
      NEW.approved_total := coalesce(NEW.approved_total, OLD.total_refund);
    ELSE
      NEW.approved_total := NULL;
    END IF;
    NEW.decided_by := auth.uid();
    NEW.decided_at := now();
  ELSE
    -- superseded by a newer proposal
    NEW.approved_total := NULL;
    NEW.decided_by := NULL;
    NEW.decided_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION inventory.rma_refund_proposal_guard() FROM PUBLIC;

DROP TRIGGER IF EXISTS rma_refund_proposals_guard ON inventory.rma_refund_proposals;
CREATE TRIGGER rma_refund_proposals_guard BEFORE INSERT OR UPDATE ON inventory.rma_refund_proposals
  FOR EACH ROW EXECUTE FUNCTION inventory.rma_refund_proposal_guard();

-- 7. Row level security on the NEW tables only.
-- Read: any member. Settings and rules: owner / admin. Inspections and proposals: owner / admin / accountant
-- (approve / reject is further limited to owner / admin by the guard above).
DO $$
DECLARE
  t TEXT;
  read_roles CONSTANT TEXT := $r$tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant', 'viewer'))$r$;
  manage_roles CONSTANT TEXT := $r$tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin'))$r$;
  work_roles CONSTANT TEXT := $r$tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant'))$r$;
  writer TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['rma_settings', 'rma_disposition_rules', 'rma_fee_rules', 'rma_line_inspections', 'rma_refund_proposals'] LOOP
    writer := CASE WHEN t IN ('rma_line_inspections', 'rma_refund_proposals') THEN work_roles ELSE manage_roles END;
    EXECUTE format('ALTER TABLE inventory.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON inventory.%I', 'inventory_' || t || '_view', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON inventory.%I', 'inventory_' || t || '_insert', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON inventory.%I', 'inventory_' || t || '_update', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON inventory.%I', 'inventory_' || t || '_delete', t);
    EXECUTE format('CREATE POLICY %I ON inventory.%I FOR SELECT TO authenticated USING (%s)', 'inventory_' || t || '_view', t, read_roles);
    EXECUTE format('CREATE POLICY %I ON inventory.%I FOR INSERT TO authenticated WITH CHECK (%s)', 'inventory_' || t || '_insert', t, writer);
    EXECUTE format('CREATE POLICY %I ON inventory.%I FOR UPDATE TO authenticated USING (%s) WITH CHECK (%s)', 'inventory_' || t || '_update', t, writer, writer);
    IF t IN ('rma_disposition_rules', 'rma_fee_rules') THEN
      EXECUTE format('CREATE POLICY %I ON inventory.%I FOR DELETE TO authenticated USING (%s)', 'inventory_' || t || '_delete', t, writer);
    END IF;
  END LOOP;
END $$;

GRANT SELECT, INSERT, UPDATE ON inventory.rma_settings TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.rma_disposition_rules TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.rma_fee_rules TO authenticated;
GRANT SELECT, INSERT, UPDATE ON inventory.rma_line_inspections TO authenticated;
GRANT SELECT, INSERT, UPDATE ON inventory.rma_refund_proposals TO authenticated;
