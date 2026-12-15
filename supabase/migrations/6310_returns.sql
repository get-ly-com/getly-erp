-- Returns management: inspection, disposition rules, refund proposals and return-reason analytics.
-- Migration 6310: inventory.rma_settings, inventory.rma_disposition_rules, inventory.rma_fee_rules,
-- inventory.rmas, inventory.rma_lines and inventory.rma_refund_proposals.
-- The rules live in backend/services/inventory-service/returns-calc.js; routes in returns.js.
--
-- What already exists and is left as it is:
--  * revenue.returns / revenue.return_lines (700-703): sales-order RMAs, RPC-only (no grants), condition resell/damaged,
--    restock and credit note done by their own RPCs.
--  * commerce.return_requests (1510) and commerce.refunds (064): the shop's returns desk, refunded by commerce.refund_order.
--  * accounting.credit_notes (005) and inventory.supplier_returns (700): credit notes and returns to supplier.
-- These tables add the inspection grade, rule-based disposition and an approvable refund proposal on top. An RMA here
-- can point at one of the records above through source_type + source_id; nothing here moves stock or money by itself.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE SCHEMA IF NOT EXISTS inventory;
GRANT USAGE ON SCHEMA inventory TO authenticated;

-- One row per company: return window. Missing row = 30 days.
CREATE TABLE IF NOT EXISTS inventory.rma_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  return_window_days INTEGER NOT NULL DEFAULT 30 CHECK (return_window_days BETWEEN 0 AND 36500),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Condition x days since sale x item category -> disposition. The most specific matching rule wins.
CREATE TABLE IF NOT EXISTS inventory.rma_disposition_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  condition TEXT NOT NULL CHECK (condition IN ('new', 'opened', 'damaged', 'defective', 'missing_parts')),
  category_id UUID REFERENCES inventory.categories(id) ON DELETE CASCADE,
  min_days INTEGER NOT NULL DEFAULT 0 CHECK (min_days >= 0),
  max_days INTEGER CHECK (max_days IS NULL OR max_days >= min_days),
  disposition TEXT NOT NULL CHECK (disposition IN ('restock_new', 'restock_open_box', 'refurbish', 'return_to_vendor', 'scrap')),
  priority INTEGER NOT NULL DEFAULT 100 CHECK (priority BETWEEN 0 AND 10000),
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Restocking fee % by condition (blank = any) x days since sale x category. Defective / wrong item are always waived.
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

CREATE TABLE IF NOT EXISTS inventory.rmas (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number TEXT NOT NULL CHECK (length(trim(number)) > 0),
  source_type TEXT NOT NULL DEFAULT 'manual' CHECK (source_type IN ('manual', 'sales_return', 'shop_request', 'invoice')),
  source_id UUID,
  customer_id UUID,
  customer_name TEXT,
  sold_on DATE NOT NULL,
  received_on DATE NOT NULL DEFAULT current_date,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'inspected', 'proposed', 'approved', 'cancelled')),
  notes TEXT,
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (received_on >= sold_on),
  CHECK (source_type = 'manual' OR source_id IS NOT NULL),
  UNIQUE (tenant_id, number)
);

CREATE TABLE IF NOT EXISTS inventory.rma_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rma_id UUID NOT NULL REFERENCES inventory.rmas(id) ON DELETE CASCADE,
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  description TEXT NOT NULL CHECK (length(trim(description)) > 0),
  reason TEXT NOT NULL CHECK (reason IN ('defective', 'wrong_item', 'damaged_in_transit', 'not_as_described',
    'changed_mind', 'no_longer_needed', 'other')),
  qty_sold INTEGER NOT NULL CHECK (qty_sold > 0),
  qty_returned INTEGER NOT NULL CHECK (qty_returned > 0),
  already_returned_qty INTEGER NOT NULL DEFAULT 0 CHECK (already_returned_qty >= 0),
  unit_price NUMERIC(14,4) NOT NULL CHECK (unit_price >= 0),
  amount_paid NUMERIC(14,2) NOT NULL CHECK (amount_paid >= 0),
  already_refunded NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (already_refunded >= 0),
  -- Inspection
  condition TEXT CHECK (condition IS NULL OR condition IN ('new', 'opened', 'damaged', 'defective', 'missing_parts')),
  missing_parts_deduction NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (missing_parts_deduction >= 0),
  disposition TEXT CHECK (disposition IS NULL OR disposition IN ('restock_new', 'restock_open_box', 'refurbish', 'return_to_vendor', 'scrap')),
  disposition_rule_id UUID REFERENCES inventory.rma_disposition_rules(id) ON DELETE SET NULL,
  disposition_overridden BOOLEAN NOT NULL DEFAULT false,
  inspection_notes TEXT,
  inspected_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  inspected_at TIMESTAMPTZ,
  -- Set once, when a person applies a restock disposition through inventory.adjust_stock.
  applied_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  applied_at TIMESTAMPTZ,
  applied_location_id UUID REFERENCES inventory.locations(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (qty_returned + already_returned_qty <= qty_sold),
  CHECK ((condition IS NULL) = (disposition IS NULL))
);

-- A computed refund. A person approves or rejects it; approval records the decision only, no money moves here.
CREATE TABLE IF NOT EXISTS inventory.rma_refund_proposals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rma_id UUID NOT NULL REFERENCES inventory.rmas(id) ON DELETE CASCADE,
  lines JSONB NOT NULL CHECK (jsonb_typeof(lines) = 'array'),
  warnings JSONB NOT NULL DEFAULT '[]'::jsonb,
  total_gross NUMERIC(14,2) NOT NULL CHECK (total_gross >= 0),
  total_fees NUMERIC(14,2) NOT NULL CHECK (total_fees >= 0),
  total_deductions NUMERIC(14,2) NOT NULL CHECK (total_deductions >= 0),
  total_paid NUMERIC(14,2) NOT NULL CHECK (total_paid >= 0),
  total_refund NUMERIC(14,2) NOT NULL CHECK (total_refund >= 0 AND total_refund <= total_paid),
  status TEXT NOT NULL DEFAULT 'proposed' CHECK (status IN ('proposed', 'approved', 'rejected', 'superseded')),
  approved_total NUMERIC(14,2) CHECK (approved_total IS NULL OR (approved_total >= 0 AND approved_total <= total_paid)),
  decision_note TEXT,
  decided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  decided_at TIMESTAMPTZ,
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS inventory_rma_disposition_rules_tenant_idx ON inventory.rma_disposition_rules (tenant_id, condition);
CREATE INDEX IF NOT EXISTS inventory_rma_disposition_rules_category_idx ON inventory.rma_disposition_rules (category_id);
CREATE INDEX IF NOT EXISTS inventory_rma_disposition_rules_created_by_idx ON inventory.rma_disposition_rules (created_by);
CREATE INDEX IF NOT EXISTS inventory_rma_fee_rules_tenant_idx ON inventory.rma_fee_rules (tenant_id, condition);
CREATE INDEX IF NOT EXISTS inventory_rma_fee_rules_category_idx ON inventory.rma_fee_rules (category_id);
CREATE INDEX IF NOT EXISTS inventory_rma_fee_rules_created_by_idx ON inventory.rma_fee_rules (created_by);
CREATE INDEX IF NOT EXISTS inventory_rmas_tenant_idx ON inventory.rmas (tenant_id, received_on DESC);
CREATE INDEX IF NOT EXISTS inventory_rmas_source_idx ON inventory.rmas (tenant_id, source_type, source_id);
CREATE INDEX IF NOT EXISTS inventory_rmas_created_by_idx ON inventory.rmas (created_by);
CREATE INDEX IF NOT EXISTS inventory_rma_lines_rma_idx ON inventory.rma_lines (rma_id);
CREATE INDEX IF NOT EXISTS inventory_rma_lines_tenant_item_idx ON inventory.rma_lines (tenant_id, item_id);
CREATE INDEX IF NOT EXISTS inventory_rma_lines_item_idx ON inventory.rma_lines (item_id);
CREATE INDEX IF NOT EXISTS inventory_rma_lines_rule_idx ON inventory.rma_lines (disposition_rule_id);
CREATE INDEX IF NOT EXISTS inventory_rma_lines_location_idx ON inventory.rma_lines (applied_location_id);
CREATE INDEX IF NOT EXISTS inventory_rma_lines_inspected_by_idx ON inventory.rma_lines (inspected_by);
CREATE INDEX IF NOT EXISTS inventory_rma_lines_applied_by_idx ON inventory.rma_lines (applied_by);
CREATE INDEX IF NOT EXISTS inventory_rma_refund_proposals_rma_idx ON inventory.rma_refund_proposals (rma_id, created_at DESC);
CREATE INDEX IF NOT EXISTS inventory_rma_refund_proposals_tenant_idx ON inventory.rma_refund_proposals (tenant_id, status);
CREATE INDEX IF NOT EXISTS inventory_rma_refund_proposals_decided_by_idx ON inventory.rma_refund_proposals (decided_by);
CREATE INDEX IF NOT EXISTS inventory_rma_refund_proposals_created_by_idx ON inventory.rma_refund_proposals (created_by);

-- Who inspected / applied / decided is always the signed-in user, never a value sent by the client.
CREATE OR REPLACE FUNCTION inventory.rma_stamp_actor()
RETURNS trigger
LANGUAGE plpgsql SET search_path = ''
AS $$
BEGIN
  IF TG_TABLE_NAME = 'rma_lines' THEN
    IF NEW.inspected_at IS DISTINCT FROM OLD.inspected_at THEN
      NEW.inspected_by := CASE WHEN NEW.inspected_at IS NULL THEN NULL ELSE auth.uid() END;
    ELSE
      NEW.inspected_by := OLD.inspected_by;
    END IF;
    IF NEW.applied_at IS DISTINCT FROM OLD.applied_at THEN
      NEW.applied_by := CASE WHEN NEW.applied_at IS NULL THEN NULL ELSE auth.uid() END;
    ELSE
      NEW.applied_by := OLD.applied_by;
    END IF;
  ELSIF TG_TABLE_NAME = 'rma_refund_proposals' THEN
    IF NEW.decided_at IS DISTINCT FROM OLD.decided_at THEN
      NEW.decided_by := CASE WHEN NEW.decided_at IS NULL THEN NULL ELSE auth.uid() END;
    ELSE
      NEW.decided_by := OLD.decided_by;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION inventory.rma_stamp_actor() FROM PUBLIC, anon;

DROP TRIGGER IF EXISTS rma_lines_stamp_actor ON inventory.rma_lines;
CREATE TRIGGER rma_lines_stamp_actor BEFORE UPDATE ON inventory.rma_lines
  FOR EACH ROW EXECUTE FUNCTION inventory.rma_stamp_actor();
DROP TRIGGER IF EXISTS rma_refund_proposals_stamp_actor ON inventory.rma_refund_proposals;
CREATE TRIGGER rma_refund_proposals_stamp_actor BEFORE UPDATE ON inventory.rma_refund_proposals
  FOR EACH ROW EXECUTE FUNCTION inventory.rma_stamp_actor();

-- Row level security: read for owner/admin/accountant/viewer, write for owner/admin/accountant.
DO $$
DECLARE
  t TEXT;
  read_roles CONSTANT TEXT := $r$tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer'))$r$;
  write_roles CONSTANT TEXT := $r$tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant'))$r$;
BEGIN
  FOREACH t IN ARRAY ARRAY['rma_settings', 'rma_disposition_rules', 'rma_fee_rules', 'rmas', 'rma_lines', 'rma_refund_proposals'] LOOP
    EXECUTE format('ALTER TABLE inventory.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON inventory.%I', 'inventory_' || t || '_view', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON inventory.%I', 'inventory_' || t || '_insert', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON inventory.%I', 'inventory_' || t || '_update', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON inventory.%I', 'inventory_' || t || '_delete', t);
    EXECUTE format('CREATE POLICY %I ON inventory.%I FOR SELECT USING (%s)', 'inventory_' || t || '_view', t, read_roles);
    EXECUTE format('CREATE POLICY %I ON inventory.%I FOR INSERT WITH CHECK (%s)', 'inventory_' || t || '_insert', t, write_roles);
    EXECUTE format('CREATE POLICY %I ON inventory.%I FOR UPDATE USING (%s) WITH CHECK (%s)', 'inventory_' || t || '_update', t, write_roles, write_roles);
    EXECUTE format('CREATE POLICY %I ON inventory.%I FOR DELETE USING (%s)', 'inventory_' || t || '_delete', t, write_roles);
  END LOOP;
END $$;

GRANT SELECT, INSERT, UPDATE ON inventory.rma_settings TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.rma_disposition_rules TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.rma_fee_rules TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.rmas TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.rma_lines TO authenticated;
GRANT SELECT, INSERT, UPDATE ON inventory.rma_refund_proposals TO authenticated;
