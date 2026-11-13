-- Migration 161: the connected ERP.
-- 1. core.events: a business event log written by AFTER triggers on the key documents (additive triggers only).
-- 2. Two safe automatic steps, switchable per company in core.flow_settings (both create drafts only, never post money):
--    - a new sales order that needs more stock than is free -> a draft purchase request for the shortfall
--    - goods received against a purchase order with no bill yet -> a draft bill for what was accepted
--    Already in place before this migration, so not rebuilt: accepting a quote moves its deal to won
--    (crm.accept_quote / revenue.order_from_quote), and field.add_part takes parts out of stock when used.
-- 3. core.trace: the full chain of any document, from foreign keys plus core.events.

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS core.events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  event_type TEXT NOT NULL CHECK (event_type ~ '^[a-z_]+\.[a-z_]+$'),
  entity_table TEXT NOT NULL,
  entity_id UUID NOT NULL,
  version INT NOT NULL DEFAULT 1,
  payload JSONB NOT NULL DEFAULT '{}'::jsonb,
  correlation_id UUID NOT NULL,
  actor UUID,
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (entity_table, entity_id, event_type, version)
);
CREATE INDEX IF NOT EXISTS events_tenant_time ON core.events (tenant_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS events_correlation ON core.events (tenant_id, correlation_id);
CREATE INDEX IF NOT EXISTS events_entity ON core.events (entity_id);

CREATE TABLE IF NOT EXISTS core.flow_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_shortfall_request BOOLEAN NOT NULL DEFAULT true,
  receipt_draft_bill BOOLEAN NOT NULL DEFAULT true,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- One row per automatic step taken. The unique key is what stops the same event making two drafts,
-- even when two sessions race: the second insert waits for the first to commit, then does nothing.
CREATE TABLE IF NOT EXISTS core.flow_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule TEXT NOT NULL CHECK (rule IN ('order_shortfall_request', 'receipt_draft_bill')),
  source_table TEXT NOT NULL,
  source_id UUID NOT NULL,
  target_table TEXT,
  target_id UUID,
  outcome TEXT NOT NULL DEFAULT 'created' CHECK (outcome IN ('created', 'nothing_needed')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (rule, source_id)
);
CREATE INDEX IF NOT EXISTS flow_runs_target ON core.flow_runs (target_id);
CREATE INDEX IF NOT EXISTS flow_runs_tenant ON core.flow_runs (tenant_id, created_at DESC);

ALTER TABLE core.events ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.flow_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.flow_runs ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS events_read ON core.events;
CREATE POLICY events_read ON core.events FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = events.tenant_id AND m.user_id = auth.uid()));
DROP POLICY IF EXISTS flow_settings_read ON core.flow_settings;
CREATE POLICY flow_settings_read ON core.flow_settings FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = flow_settings.tenant_id AND m.user_id = auth.uid()));
DROP POLICY IF EXISTS flow_runs_read ON core.flow_runs;
CREATE POLICY flow_runs_read ON core.flow_runs FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = flow_runs.tenant_id AND m.user_id = auth.uid()));
REVOKE ALL ON core.events, core.flow_settings, core.flow_runs FROM PUBLIC, anon;
GRANT SELECT ON core.events, core.flow_settings, core.flow_runs TO authenticated;

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION core.flow_on(p_tenant UUID, p_rule TEXT)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE p_rule
    WHEN 'order_shortfall_request' THEN coalesce((SELECT order_shortfall_request FROM core.flow_settings WHERE tenant_id = p_tenant), true)
    WHEN 'receipt_draft_bill' THEN coalesce((SELECT receipt_draft_bill FROM core.flow_settings WHERE tenant_id = p_tenant), true)
    ELSE false END
$$;

-- The chain a document belongs to: the correlation of its first event, if it has one.
CREATE OR REPLACE FUNCTION core.corr_of(p_entity UUID)
RETURNS UUID LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT correlation_id FROM core.events WHERE entity_id = p_entity ORDER BY occurred_at, id LIMIT 1
$$;

-- Works out which chain a document belongs to from what it is linked to.
CREATE OR REPLACE FUNCTION core.chain_for(p_table TEXT, p_id UUID)
RETURNS UUID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  forced TEXT := nullif(current_setting('core.correlation', true), '');
  parent UUID;
BEGIN
  IF forced IS NOT NULL THEN RETURN forced::uuid; END IF;
  CASE p_table
    WHEN 'revenue.orders' THEN SELECT quote_id INTO parent FROM revenue.orders WHERE id = p_id;
    WHEN 'accounting.invoices' THEN
      SELECT coalesce(
        (SELECT o.id FROM revenue.orders o WHERE o.invoice_id = p_id LIMIT 1),
        (SELECT q.id FROM crm.quotes q WHERE q.invoice_id = p_id LIMIT 1),
        (SELECT j.id FROM field.jobs j WHERE j.invoice_id = p_id LIMIT 1)) INTO parent;
    WHEN 'accounting.payments' THEN SELECT coalesce(invoice_id, bill_id) INTO parent FROM accounting.payments WHERE id = p_id;
    WHEN 'procure.requests' THEN SELECT r.source_id INTO parent FROM core.flow_runs r WHERE r.target_id = p_id LIMIT 1;
    WHEN 'accounting.purchase_orders' THEN
      SELECT coalesce((SELECT r.id FROM procure.requests r WHERE r.po_id = p_id LIMIT 1),
        (SELECT x.request_id FROM procure.rfqs x WHERE x.po_id = p_id AND x.request_id IS NOT NULL LIMIT 1)) INTO parent;
    WHEN 'procure.receipts' THEN SELECT po_id INTO parent FROM procure.receipts WHERE id = p_id;
    WHEN 'accounting.bills' THEN SELECT po_id INTO parent FROM accounting.bills WHERE id = p_id;
    WHEN 'field.jobs' THEN SELECT deal_id INTO parent FROM field.jobs WHERE id = p_id;
    ELSE parent := NULL;
  END CASE;
  IF parent IS NULL THEN RETURN coalesce(core.corr_of(p_id), p_id); END IF;
  RETURN coalesce(core.corr_of(parent), core.chain_for_parent(parent), parent);
END;
$$;

-- Fallback when the parent has no events yet (documents made before the log existed): one more hop up.
CREATE OR REPLACE FUNCTION core.chain_for_parent(p_id UUID)
RETURNS UUID LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(
    (SELECT o.quote_id FROM revenue.orders o WHERE o.id = p_id),
    (SELECT p.po_id FROM procure.receipts p WHERE p.id = p_id),
    (SELECT core.corr_of(r.source_id) FROM core.flow_runs r WHERE r.target_id = p_id LIMIT 1))
$$;

-- Records one event. Idempotent: the same document, event and version is only ever written once.
-- Never lets a logging problem stop the business write that caused it.
CREATE OR REPLACE FUNCTION core.emit(p_tenant UUID, p_type TEXT, p_table TEXT, p_id UUID, p_payload JSONB,
  p_version INT DEFAULT 1, p_correlation UUID DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  saved UUID;
BEGIN
  INSERT INTO core.events (tenant_id, event_type, entity_table, entity_id, version, payload, correlation_id, actor)
  VALUES (p_tenant, p_type, p_table, p_id, coalesce(p_version, 1), coalesce(p_payload, '{}'::jsonb),
    coalesce(p_correlation, core.chain_for(p_table, p_id)), auth.uid())
  ON CONFLICT (entity_table, entity_id, event_type, version) DO NOTHING
  RETURNING id INTO saved;
  RETURN saved;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'core.emit skipped % for %: %', p_type, p_id, SQLERRM;
  RETURN NULL;
END;
$$;

-- Next version for an event that can happen more than once on the same document (paid, unpaid, paid again).
CREATE OR REPLACE FUNCTION core.next_version(p_id UUID, p_type TEXT)
RETURNS INT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(max(version), 0) + 1 FROM core.events WHERE entity_id = p_id AND event_type = p_type
$$;

-- ---------------------------------------------------------------- automatic step 1: order shortfall -> draft request
CREATE OR REPLACE FUNCTION core.flow_order_shortfall(p_order revenue.orders)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ref TEXT := 'SO-' || lpad(p_order.number::text, 4, '0');
  stock_account UUID := accounting.account_by_code(p_order.tenant_id, '1400');
  corr UUID := core.chain_for('revenue.orders', p_order.id);
  run UUID;
  saved UUID;
  next_number INT;
  short JSONB;
BEGIN
  IF NOT core.flow_on(p_order.tenant_id, 'order_shortfall_request') OR p_order.status <> 'open'
     OR jsonb_typeof(p_order.line_items) IS DISTINCT FROM 'array' THEN
    RETURN NULL;
  END IF;

  -- Claim the step first. A second run for the same order (a replay, or a race) stops here.
  INSERT INTO core.flow_runs (tenant_id, rule, source_table, source_id)
  VALUES (p_order.tenant_id, 'order_shortfall_request', 'revenue.orders', p_order.id)
  ON CONFLICT (rule, source_id) DO NOTHING RETURNING id INTO run;
  IF run IS NULL THEN RETURN NULL; END IF;

  -- Free stock = on hand minus what other open orders still need. Shortfall = this order's need beyond that.
  WITH wanted AS (
    SELECT (l->>'item_id')::uuid AS item_id, sum((l->>'quantity')::numeric) AS qty
    FROM jsonb_array_elements(p_order.line_items) l
    WHERE coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      AND coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
    GROUP BY 1
  ), others AS (
    SELECT (l->>'item_id')::uuid AS item_id, sum((l->>'quantity')::numeric) AS qty
    FROM revenue.orders o, jsonb_array_elements(o.line_items) l
    WHERE o.tenant_id = p_order.tenant_id AND o.status = 'open' AND o.id <> p_order.id
      AND l->>'item_id' IN (SELECT item_id::text FROM wanted)
      AND coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
    GROUP BY 1
  )
  SELECT jsonb_agg(jsonb_build_object('item_id', i.id, 'name', i.name, 'sku', i.sku,
      'quantity', ceil(w.qty - greatest(i.quantity - coalesce(x.qty, 0), 0)),
      'est_price', round(coalesce(i.avg_cost, 0), 4), 'vendor_id', i.vendor_id) ORDER BY i.name)
    INTO short
    FROM wanted w
    JOIN inventory.items i ON i.id = w.item_id AND i.tenant_id = p_order.tenant_id
    LEFT JOIN others x ON x.item_id = w.item_id
    WHERE w.qty > greatest(i.quantity - coalesce(x.qty, 0), 0);

  IF short IS NULL OR stock_account IS NULL THEN
    UPDATE core.flow_runs SET outcome = 'nothing_needed' WHERE id = run;
    RETURN NULL;
  END IF;

  PERFORM set_config('core.correlation', corr::text, true);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_order.tenant_id::text, 6901));
  SELECT coalesce(max(number), 0) + 1 INTO next_number FROM procure.requests WHERE tenant_id = p_order.tenant_id;
  INSERT INTO procure.requests (tenant_id, number, title, notes, status, source, requested_by)
  VALUES (p_order.tenant_id, next_number, 'Stock for ' || ref,
    'Made automatically: ' || ref || ' needs more than is free in stock. Check the quantities (goods already on order are not taken off), then send it for approval.',
    'draft', 'replenishment', auth.uid())
  RETURNING id INTO saved;
  INSERT INTO procure.request_lines (tenant_id, request_id, line_no, item_id, description, account_id, quantity, est_price, vendor_id)
  SELECT p_order.tenant_id, saved, n::int, (s->>'item_id')::uuid, left((s->>'name') || ' (' || (s->>'sku') || ')', 200), stock_account,
    (s->>'quantity')::numeric, (s->>'est_price')::numeric, nullif(s->>'vendor_id', '')::uuid
  FROM jsonb_array_elements(short) WITH ORDINALITY x(s, n);
  UPDATE procure.requests SET total = (SELECT coalesce(sum(round(quantity * est_price, 2)), 0) FROM procure.request_lines WHERE request_id = saved)
    WHERE id = saved;
  PERFORM set_config('core.correlation', '', true);

  UPDATE core.flow_runs SET target_table = 'procure.requests', target_id = saved WHERE id = run;
  PERFORM core.emit(p_order.tenant_id, 'flow.request_drafted', 'procure.requests', saved,
    jsonb_build_object('from', ref, 'request', procure.ref('PR', next_number), 'lines', short), 1, corr);
  RETURN saved;
END;
$$;

-- ---------------------------------------------------------------- automatic step 2: goods received -> draft bill
CREATE OR REPLACE FUNCTION core.flow_receipt_bill(p_receipt UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rc procure.receipts;
  po accounting.purchase_orders;
  corr UUID;
  run UUID;
  lines JSONB;
  saved UUID;
BEGIN
  SELECT * INTO rc FROM procure.receipts WHERE id = p_receipt;
  IF NOT FOUND OR rc.po_id IS NULL OR NOT core.flow_on(rc.tenant_id, 'receipt_draft_bill') THEN RETURN NULL; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = rc.po_id AND tenant_id = rc.tenant_id FOR UPDATE;
  IF NOT FOUND THEN RETURN NULL; END IF;
  -- A bill already exists (made by hand or by an earlier delivery): leave it alone.
  IF EXISTS (SELECT 1 FROM accounting.bills b WHERE b.po_id = po.id AND b.status <> 'void') THEN RETURN NULL; END IF;

  INSERT INTO core.flow_runs (tenant_id, rule, source_table, source_id)
  VALUES (rc.tenant_id, 'receipt_draft_bill', 'accounting.purchase_orders', po.id)
  ON CONFLICT (rule, source_id) DO NOTHING RETURNING id INTO run;
  IF run IS NULL THEN RETURN NULL; END IF;

  SELECT jsonb_agg(jsonb_build_object(
      'description', o->>'description',
      'account_id', o->>'account_id',
      'amount', round((rl.quantity - rl.rejected) * (o->>'unit_price')::numeric, 2),
      'tax_rate_id', nullif(o->>'tax_rate_id', ''),
      'cost_center_id', nullif(o->>'cost_center_id', ''))
    || CASE WHEN rl.item_id IS NOT NULL THEN jsonb_build_object('item_id', rl.item_id, 'quantity', (rl.quantity - rl.rejected)::int)
       ELSE '{}'::jsonb END
    ORDER BY rl.po_line)
    INTO lines
    FROM procure.receipt_lines rl
    CROSS JOIN LATERAL (SELECT po.line_items->(rl.po_line - 1) AS o) ol
    WHERE rl.receipt_id = rc.id AND rl.quantity - rl.rejected > 0
      AND round((rl.quantity - rl.rejected) * (o->>'unit_price')::numeric, 2) > 0;

  IF lines IS NULL THEN
    UPDATE core.flow_runs SET outcome = 'nothing_needed' WHERE id = run;
    RETURN NULL;
  END IF;

  corr := core.chain_for('procure.receipts', rc.id);
  PERFORM set_config('core.correlation', corr::text, true);
  -- prepare_bill always saves a new bill as a draft: nothing is posted, no stock or 2150 entry moves until someone approves it.
  INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, currency, exchange_rate, line_items, amount, notes, po_id)
  VALUES (rc.tenant_id, po.vendor_id, po.po_number, current_date, po.currency, po.exchange_rate, lines, 1,
    'Draft made automatically from ' || procure.ref('GR', rc.number) || ' for ' || po.po_number
      || '. Check it against the supplier''s bill, then approve it.', po.id)
  RETURNING id INTO saved;
  PERFORM set_config('core.correlation', '', true);
  -- Same as the Create bill button: the order is now billed, so the button can't make a second bill.
  UPDATE accounting.purchase_orders SET status = 'billed' WHERE id = po.id AND status = 'approved';

  UPDATE core.flow_runs SET target_table = 'accounting.bills', target_id = saved WHERE id = run;
  PERFORM core.emit(rc.tenant_id, 'flow.bill_drafted', 'accounting.bills', saved,
    jsonb_build_object('from', procure.ref('GR', rc.number), 'po', po.po_number), 1, corr);
  RETURN saved;
END;
$$;

-- ---------------------------------------------------------------- triggers (new, additive; existing ones untouched)
CREATE OR REPLACE FUNCTION core.ev_orders() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ref TEXT := 'SO-' || lpad(NEW.number::text, 4, '0');
BEGIN
  IF TG_OP = 'INSERT' THEN
    PERFORM core.emit(NEW.tenant_id, 'order.confirmed', 'revenue.orders', NEW.id,
      jsonb_build_object('number', ref, 'total', NEW.total, 'currency', NEW.currency));
    BEGIN
      PERFORM core.flow_order_shortfall(NEW);
    EXCEPTION WHEN OTHERS THEN
      PERFORM core.emit(NEW.tenant_id, 'flow.skipped', 'revenue.orders', NEW.id,
        jsonb_build_object('rule', 'order_shortfall_request', 'reason', SQLERRM));
    END;
  ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM core.emit(NEW.tenant_id, 'order.' || NEW.status, 'revenue.orders', NEW.id,
      jsonb_build_object('number', ref, 'invoice_id', NEW.invoice_id), core.next_version(NEW.id, 'order.' || NEW.status));
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION core.ev_quotes() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'INSERT' OR NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM core.emit(NEW.tenant_id, 'quote.' || NEW.status, 'crm.quotes', NEW.id,
      jsonb_build_object('number', NEW.quote_number, 'total', NEW.total), core.next_version(NEW.id, 'quote.' || NEW.status));
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION core.ev_invoices() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    PERFORM core.emit(NEW.tenant_id, 'invoice.created', 'accounting.invoices', NEW.id,
      jsonb_build_object('number', NEW.invoice_number, 'amount', NEW.amount, 'currency', NEW.currency, 'status', NEW.status));
  ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM core.emit(NEW.tenant_id, 'invoice.' || NEW.status, 'accounting.invoices', NEW.id,
      jsonb_build_object('number', NEW.invoice_number, 'amount', NEW.amount, 'paid', NEW.amount_paid, 'currency', NEW.currency),
      core.next_version(NEW.id, 'invoice.' || NEW.status));
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION core.ev_payments() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    PERFORM core.emit(NEW.tenant_id, CASE WHEN NEW.invoice_id IS NOT NULL THEN 'payment.received' ELSE 'payment.made' END,
      'accounting.payments', NEW.id, jsonb_build_object('amount', NEW.amount, 'date', NEW.payment_date, 'reference', NEW.reference,
        'invoice_id', NEW.invoice_id, 'bill_id', NEW.bill_id));
  ELSIF NEW.voided_at IS NOT NULL AND OLD.voided_at IS NULL THEN
    PERFORM core.emit(NEW.tenant_id, 'payment.voided', 'accounting.payments', NEW.id, jsonb_build_object('amount', NEW.amount));
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION core.ev_purchase_orders() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'INSERT' OR NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM core.emit(NEW.tenant_id, 'po.' || NEW.status, 'accounting.purchase_orders', NEW.id,
      jsonb_build_object('number', NEW.po_number, 'amount', NEW.amount, 'currency', NEW.currency), core.next_version(NEW.id, 'po.' || NEW.status));
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION core.ev_requests() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'INSERT' OR NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM core.emit(NEW.tenant_id, 'request.' || NEW.status, 'procure.requests', NEW.id,
      jsonb_build_object('number', procure.ref('PR', NEW.number), 'title', NEW.title, 'source', NEW.source), core.next_version(NEW.id, 'request.' || NEW.status));
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION core.ev_receipts() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core.emit(NEW.tenant_id, 'po.received', 'procure.receipts', NEW.id,
    jsonb_build_object('number', procure.ref('GR', NEW.number), 'po_id', NEW.po_id, 'received_on', NEW.received_on));
  RETURN NULL;
END;
$$;

-- Runs at commit, once every receipt line is in, whichever screen recorded the delivery.
CREATE OR REPLACE FUNCTION core.ev_receipts_flow() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  BEGIN
    PERFORM core.flow_receipt_bill(NEW.id);
  EXCEPTION WHEN OTHERS THEN
    PERFORM core.emit(NEW.tenant_id, 'flow.skipped', 'procure.receipts', NEW.id,
      jsonb_build_object('rule', 'receipt_draft_bill', 'reason', SQLERRM));
  END;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION core.ev_bills() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    PERFORM core.emit(NEW.tenant_id, 'bill.created', 'accounting.bills', NEW.id,
      jsonb_build_object('number', NEW.bill_number, 'amount', NEW.amount, 'currency', NEW.currency, 'po_id', NEW.po_id));
  ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM core.emit(NEW.tenant_id, 'bill.' || NEW.status, 'accounting.bills', NEW.id,
      jsonb_build_object('number', NEW.bill_number, 'amount', NEW.amount, 'paid', NEW.amount_paid), core.next_version(NEW.id, 'bill.' || NEW.status));
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION core.ev_jobs() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('completed', 'cancelled') THEN
    PERFORM core.emit(NEW.tenant_id, 'job.' || NEW.status, 'field.jobs', NEW.id,
      jsonb_build_object('number', field.label(NEW.number), 'title', NEW.title), core.next_version(NEW.id, 'job.' || NEW.status));
  END IF;
  IF NEW.invoice_id IS NOT NULL AND OLD.invoice_id IS NULL THEN
    PERFORM core.emit(NEW.tenant_id, 'job.invoiced', 'field.jobs', NEW.id,
      jsonb_build_object('number', field.label(NEW.number), 'invoice_id', NEW.invoice_id), core.next_version(NEW.id, 'job.invoiced'));
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION core.ev_items() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF coalesce(NEW.reorder_level, 0) > 0 AND OLD.quantity > NEW.reorder_level AND NEW.quantity <= NEW.reorder_level THEN
    PERFORM core.emit(NEW.tenant_id, 'stock.low', 'inventory.items', NEW.id,
      jsonb_build_object('sku', NEW.sku, 'name', NEW.name, 'quantity', NEW.quantity, 'reorder_level', NEW.reorder_level),
      core.next_version(NEW.id, 'stock.low'), NEW.id);
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS zzzz_core_events ON revenue.orders;
CREATE TRIGGER zzzz_core_events AFTER INSERT OR UPDATE OF status ON revenue.orders FOR EACH ROW EXECUTE FUNCTION core.ev_orders();
DROP TRIGGER IF EXISTS zzzz_core_events ON crm.quotes;
CREATE TRIGGER zzzz_core_events AFTER INSERT OR UPDATE OF status ON crm.quotes FOR EACH ROW EXECUTE FUNCTION core.ev_quotes();
DROP TRIGGER IF EXISTS zzzz_core_events ON accounting.invoices;
CREATE TRIGGER zzzz_core_events AFTER INSERT OR UPDATE OF status ON accounting.invoices FOR EACH ROW EXECUTE FUNCTION core.ev_invoices();
DROP TRIGGER IF EXISTS zzzz_core_events ON accounting.payments;
CREATE TRIGGER zzzz_core_events AFTER INSERT OR UPDATE OF voided_at ON accounting.payments FOR EACH ROW EXECUTE FUNCTION core.ev_payments();
DROP TRIGGER IF EXISTS zzzz_core_events ON accounting.purchase_orders;
CREATE TRIGGER zzzz_core_events AFTER INSERT OR UPDATE OF status ON accounting.purchase_orders FOR EACH ROW EXECUTE FUNCTION core.ev_purchase_orders();
DROP TRIGGER IF EXISTS zzzz_core_events ON procure.requests;
CREATE TRIGGER zzzz_core_events AFTER INSERT OR UPDATE OF status ON procure.requests FOR EACH ROW EXECUTE FUNCTION core.ev_requests();
DROP TRIGGER IF EXISTS zzzz_core_events ON procure.receipts;
CREATE TRIGGER zzzz_core_events AFTER INSERT ON procure.receipts FOR EACH ROW EXECUTE FUNCTION core.ev_receipts();
DROP TRIGGER IF EXISTS zzzz_core_receipt_bill ON procure.receipts;
CREATE CONSTRAINT TRIGGER zzzz_core_receipt_bill AFTER INSERT ON procure.receipts
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.ev_receipts_flow();
DROP TRIGGER IF EXISTS zzzz_core_events ON accounting.bills;
CREATE TRIGGER zzzz_core_events AFTER INSERT OR UPDATE OF status ON accounting.bills FOR EACH ROW EXECUTE FUNCTION core.ev_bills();
DROP TRIGGER IF EXISTS zzzz_core_events ON field.jobs;
CREATE TRIGGER zzzz_core_events AFTER UPDATE OF status, invoice_id ON field.jobs FOR EACH ROW EXECUTE FUNCTION core.ev_jobs();
DROP TRIGGER IF EXISTS zzzz_core_events ON inventory.items;
CREATE TRIGGER zzzz_core_events AFTER UPDATE OF quantity ON inventory.items FOR EACH ROW EXECUTE FUNCTION core.ev_items();

-- ---------------------------------------------------------------- trace
CREATE OR REPLACE FUNCTION core.trace_links(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS TABLE (kind TEXT, id UUID) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT 'deal'::text, q.deal_id FROM crm.quotes q WHERE p_kind = 'quote' AND q.id = p_id AND q.tenant_id = p_tenant AND q.deal_id IS NOT NULL
  UNION SELECT 'invoice', q.invoice_id FROM crm.quotes q WHERE p_kind = 'quote' AND q.id = p_id AND q.tenant_id = p_tenant AND q.invoice_id IS NOT NULL
  UNION SELECT 'order', o.id FROM revenue.orders o WHERE p_kind = 'quote' AND o.quote_id = p_id AND o.tenant_id = p_tenant
  UNION SELECT 'quote', q.id FROM crm.quotes q WHERE p_kind = 'deal' AND q.deal_id = p_id AND q.tenant_id = p_tenant
  UNION SELECT 'job', j.id FROM field.jobs j WHERE p_kind = 'deal' AND j.deal_id = p_id AND j.tenant_id = p_tenant
  UNION SELECT 'quote', o.quote_id FROM revenue.orders o WHERE p_kind = 'order' AND o.id = p_id AND o.tenant_id = p_tenant AND o.quote_id IS NOT NULL
  UNION SELECT 'invoice', o.invoice_id FROM revenue.orders o WHERE p_kind = 'order' AND o.id = p_id AND o.tenant_id = p_tenant AND o.invoice_id IS NOT NULL
  UNION SELECT 'request', r.target_id FROM core.flow_runs r WHERE p_kind = 'order' AND r.source_id = p_id AND r.tenant_id = p_tenant AND r.target_id IS NOT NULL
  UNION SELECT 'order', r.source_id FROM core.flow_runs r WHERE p_kind = 'request' AND r.target_id = p_id AND r.tenant_id = p_tenant AND r.source_table = 'revenue.orders'
  UNION SELECT 'quote', q.id FROM crm.quotes q WHERE p_kind = 'invoice' AND q.invoice_id = p_id AND q.tenant_id = p_tenant
  UNION SELECT 'order', o.id FROM revenue.orders o WHERE p_kind = 'invoice' AND o.invoice_id = p_id AND o.tenant_id = p_tenant
  UNION SELECT 'job', j.id FROM field.jobs j WHERE p_kind = 'invoice' AND j.invoice_id = p_id AND j.tenant_id = p_tenant
  UNION SELECT 'payment', p.id FROM accounting.payments p WHERE p_kind = 'invoice' AND p.invoice_id = p_id AND p.tenant_id = p_tenant
  UNION SELECT 'deal', j.deal_id FROM field.jobs j WHERE p_kind = 'job' AND j.id = p_id AND j.tenant_id = p_tenant AND j.deal_id IS NOT NULL
  UNION SELECT 'invoice', j.invoice_id FROM field.jobs j WHERE p_kind = 'job' AND j.id = p_id AND j.tenant_id = p_tenant AND j.invoice_id IS NOT NULL
  UNION SELECT CASE WHEN p.invoice_id IS NOT NULL THEN 'invoice' ELSE 'bill' END, coalesce(p.invoice_id, p.bill_id)
    FROM accounting.payments p WHERE p_kind = 'payment' AND p.id = p_id AND p.tenant_id = p_tenant AND coalesce(p.invoice_id, p.bill_id) IS NOT NULL
  UNION SELECT 'po', r.po_id FROM procure.requests r WHERE p_kind = 'request' AND r.id = p_id AND r.tenant_id = p_tenant AND r.po_id IS NOT NULL
  UNION SELECT 'rfq', x.id FROM procure.rfqs x WHERE p_kind = 'request' AND x.request_id = p_id AND x.tenant_id = p_tenant
  UNION SELECT 'request', x.request_id FROM procure.rfqs x WHERE p_kind = 'rfq' AND x.id = p_id AND x.tenant_id = p_tenant AND x.request_id IS NOT NULL
  UNION SELECT 'po', x.po_id FROM procure.rfqs x WHERE p_kind = 'rfq' AND x.id = p_id AND x.tenant_id = p_tenant AND x.po_id IS NOT NULL
  UNION SELECT 'request', r.id FROM procure.requests r WHERE p_kind = 'po' AND r.po_id = p_id AND r.tenant_id = p_tenant
  UNION SELECT 'rfq', x.id FROM procure.rfqs x WHERE p_kind = 'po' AND x.po_id = p_id AND x.tenant_id = p_tenant
  UNION SELECT 'receipt', rc.id FROM procure.receipts rc WHERE p_kind = 'po' AND rc.po_id = p_id AND rc.tenant_id = p_tenant
  UNION SELECT 'bill', b.id FROM accounting.bills b WHERE p_kind = 'po' AND b.po_id = p_id AND b.tenant_id = p_tenant
  UNION SELECT 'po', rc.po_id FROM procure.receipts rc WHERE p_kind = 'receipt' AND rc.id = p_id AND rc.tenant_id = p_tenant AND rc.po_id IS NOT NULL
  UNION SELECT 'po', b.po_id FROM accounting.bills b WHERE p_kind = 'bill' AND b.id = p_id AND b.tenant_id = p_tenant AND b.po_id IS NOT NULL
  UNION SELECT 'payment', p.id FROM accounting.payments p WHERE p_kind = 'bill' AND p.bill_id = p_id AND p.tenant_id = p_tenant
$$;

CREATE OR REPLACE FUNCTION core.trace_node(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE p_kind
    WHEN 'deal' THEN (SELECT jsonb_build_object('label', d.title, 'status', s.kind, 'amount', d.value, 'date', d.created_at::date,
        'href', '/saas/crm/deal/' || d.id) FROM crm.deals d LEFT JOIN crm.stages s ON s.id = d.stage_id WHERE d.id = p_id AND d.tenant_id = p_tenant)
    WHEN 'quote' THEN (SELECT jsonb_build_object('label', q.quote_number, 'status', q.status, 'amount', q.total, 'date', q.issue_date,
        'href', '/saas/crm/quote/' || q.id) FROM crm.quotes q WHERE q.id = p_id AND q.tenant_id = p_tenant)
    WHEN 'order' THEN (SELECT jsonb_build_object('label', 'SO-' || lpad(o.number::text, 4, '0'), 'status', o.status, 'amount', o.total,
        'currency', o.currency, 'date', o.order_date, 'href', '/saas/revenue/orders') FROM revenue.orders o WHERE o.id = p_id AND o.tenant_id = p_tenant)
    WHEN 'job' THEN (SELECT jsonb_build_object('label', field.label(j.number) || ' ' || j.title, 'status', j.status, 'date', coalesce(j.completed_at, j.created_at)::date,
        'href', '/saas/field/jobs/' || j.id) FROM field.jobs j WHERE j.id = p_id AND j.tenant_id = p_tenant)
    WHEN 'invoice' THEN (SELECT jsonb_build_object('label', i.invoice_number, 'status', i.status, 'amount', i.amount, 'currency', i.currency,
        'date', i.invoice_date, 'href', '/saas/accounting/invoice/' || i.id) FROM accounting.invoices i WHERE i.id = p_id AND i.tenant_id = p_tenant)
    WHEN 'payment' THEN (SELECT jsonb_build_object('label', CASE WHEN p.invoice_id IS NOT NULL THEN 'Payment in' ELSE 'Payment out' END
        || coalesce(' ' || nullif(p.reference, ''), ''), 'status', CASE WHEN p.voided_at IS NOT NULL THEN 'void' ELSE 'paid' END,
        'amount', p.amount, 'date', p.payment_date) FROM accounting.payments p WHERE p.id = p_id AND p.tenant_id = p_tenant)
    WHEN 'request' THEN (SELECT jsonb_build_object('label', procure.ref('PR', r.number) || ' ' || r.title, 'status', r.status, 'amount', r.total,
        'date', r.created_at::date, 'auto', EXISTS (SELECT 1 FROM core.flow_runs f WHERE f.target_id = r.id),
        'href', '/saas/inventory/requests?open=' || r.id) FROM procure.requests r WHERE r.id = p_id AND r.tenant_id = p_tenant)
    WHEN 'rfq' THEN (SELECT jsonb_build_object('label', procure.ref('RFQ', x.number) || ' ' || x.title, 'status', x.status, 'date', x.created_at::date,
        'href', '/saas/inventory/quotes') FROM procure.rfqs x WHERE x.id = p_id AND x.tenant_id = p_tenant)
    WHEN 'po' THEN (SELECT jsonb_build_object('label', po.po_number, 'status', po.status, 'amount', po.amount, 'currency', po.currency,
        'date', po.order_date, 'href', '/saas/accounting/purchase-orders') FROM accounting.purchase_orders po WHERE po.id = p_id AND po.tenant_id = p_tenant)
    WHEN 'receipt' THEN (SELECT jsonb_build_object('label', procure.ref('GR', rc.number), 'status', 'received', 'date', rc.received_on,
        'href', '/saas/inventory/receiving') FROM procure.receipts rc WHERE rc.id = p_id AND rc.tenant_id = p_tenant)
    WHEN 'bill' THEN (SELECT jsonb_build_object('label', b.bill_number, 'status', b.status, 'amount', b.amount, 'currency', b.currency,
        'date', b.bill_date, 'auto', EXISTS (SELECT 1 FROM core.flow_runs f WHERE f.target_id = b.id),
        'href', '/saas/accounting/bills') FROM accounting.bills b WHERE b.id = p_id AND b.tenant_id = p_tenant)
  END
$$;

-- The whole chain around one document: sales (deal, quote, order, job, invoice, payment) and buying
-- (request, RFQ, PO, receipt, bill, payment), joined where an order's shortfall became a request.
CREATE OR REPLACE FUNCTION core.trace(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  found_nodes JSONB := '[]'::jsonb;
  frontier JSONB;
  nxt JSONB;
  pass INT := 0;
  ids UUID[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_kind NOT IN ('deal', 'quote', 'order', 'job', 'invoice', 'payment', 'request', 'rfq', 'po', 'receipt', 'bill') THEN
    RAISE EXCEPTION 'That kind of document can''t be traced';
  END IF;
  IF core.trace_node(p_tenant, p_kind, p_id) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;

  frontier := jsonb_build_array(jsonb_build_object('kind', p_kind, 'id', p_id));
  found_nodes := frontier;
  WHILE jsonb_array_length(frontier) > 0 AND pass < 8 AND jsonb_array_length(found_nodes) < 60 LOOP
    pass := pass + 1;
    SELECT coalesce(jsonb_agg(DISTINCT jsonb_build_object('kind', l.kind, 'id', l.id)), '[]'::jsonb) INTO nxt
      FROM jsonb_array_elements(frontier) f
      CROSS JOIN LATERAL core.trace_links(p_tenant, f->>'kind', (f->>'id')::uuid) l
      WHERE NOT found_nodes @> jsonb_build_array(jsonb_build_object('kind', l.kind, 'id', l.id));
    found_nodes := found_nodes || nxt;
    frontier := nxt;
  END LOOP;

  SELECT array_agg((n->>'id')::uuid) INTO ids FROM jsonb_array_elements(found_nodes) n;

  RETURN json_build_object(
    'focus', jsonb_build_object('kind', p_kind, 'id', p_id),
    'nodes', (SELECT coalesce(jsonb_agg(d ORDER BY d->>'flow' DESC, (d->>'step')::int, d->>'date', d->>'label'), '[]'::jsonb) FROM (
      SELECT core.trace_node(p_tenant, n->>'kind', (n->>'id')::uuid) || jsonb_build_object('kind', n->>'kind', 'id', n->>'id',
        'flow', CASE WHEN n->>'kind' IN ('request', 'rfq', 'po', 'receipt', 'bill') OR (n->>'kind' = 'payment'
            AND EXISTS (SELECT 1 FROM accounting.payments p WHERE p.id = (n->>'id')::uuid AND p.bill_id IS NOT NULL)) THEN 'buy' ELSE 'sell' END,
        'step', CASE n->>'kind' WHEN 'deal' THEN 1 WHEN 'quote' THEN 2 WHEN 'order' THEN 3 WHEN 'job' THEN 3 WHEN 'invoice' THEN 4
          WHEN 'request' THEN 1 WHEN 'rfq' THEN 2 WHEN 'po' THEN 3 WHEN 'receipt' THEN 4 WHEN 'bill' THEN 5 ELSE 6 END) AS d
      FROM jsonb_array_elements(found_nodes) n) x WHERE d ? 'label'),
    'events', (SELECT coalesce(jsonb_agg(jsonb_build_object('type', e.event_type, 'entity_id', e.entity_id, 'payload', e.payload,
        'at', e.occurred_at, 'correlation_id', e.correlation_id) ORDER BY e.occurred_at, e.id), '[]'::jsonb)
      FROM (SELECT * FROM core.events WHERE tenant_id = p_tenant AND entity_id = ANY (ids) ORDER BY occurred_at DESC LIMIT 100) e)
  );
END;
$$;

-- ---------------------------------------------------------------- settings
CREATE OR REPLACE FUNCTION core.flow_settings_get(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'order_shortfall_request', core.flow_on(p_tenant, 'order_shortfall_request'),
    'receipt_draft_bill', core.flow_on(p_tenant, 'receipt_draft_bill'),
    'runs', (SELECT coalesce(json_agg(json_build_object('rule', rule, 'outcome', outcome, 'source_id', source_id, 'target_id', target_id,
        'at', created_at) ORDER BY created_at DESC), '[]'::json)
      FROM (SELECT * FROM core.flow_runs WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 20) r));
END;
$$;

CREATE OR REPLACE FUNCTION core.flow_settings_save(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only an owner or admin can change automatic steps';
  END IF;
  INSERT INTO core.flow_settings (tenant_id, order_shortfall_request, receipt_draft_bill, updated_by, updated_at)
  VALUES (p_tenant, coalesce((p_data->>'order_shortfall_request')::boolean, true), coalesce((p_data->>'receipt_draft_bill')::boolean, true), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET
    order_shortfall_request = coalesce((p_data->>'order_shortfall_request')::boolean, core.flow_settings.order_shortfall_request),
    receipt_draft_bill = coalesce((p_data->>'receipt_draft_bill')::boolean, core.flow_settings.receipt_draft_bill),
    updated_by = auth.uid(), updated_at = now();
  RETURN core.flow_settings_get(p_tenant);
END;
$$;

-- ---------------------------------------------------------------- grants
DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'core.flow_on(uuid,text)', 'core.corr_of(uuid)', 'core.chain_for(text,uuid)', 'core.chain_for_parent(uuid)',
    'core.emit(uuid,text,text,uuid,jsonb,integer,uuid)', 'core.next_version(uuid,text)',
    'core.flow_order_shortfall(revenue.orders)', 'core.flow_receipt_bill(uuid)',
    'core.ev_orders()', 'core.ev_quotes()', 'core.ev_invoices()', 'core.ev_payments()', 'core.ev_purchase_orders()',
    'core.ev_requests()', 'core.ev_receipts()', 'core.ev_receipts_flow()', 'core.ev_bills()', 'core.ev_jobs()', 'core.ev_items()',
    'core.trace_links(uuid,text,uuid)', 'core.trace_node(uuid,text,uuid)',
    'core.trace(uuid,text,uuid)', 'core.flow_settings_get(uuid)', 'core.flow_settings_save(uuid,jsonb)']
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION core.trace(uuid, text, uuid), core.flow_settings_get(uuid), core.flow_settings_save(uuid, jsonb) TO authenticated;

NOTIFY pgrst, 'reload schema';

-- 161a: events ordered by the moment they happened, not the transaction start
ALTER TABLE core.events ALTER COLUMN occurred_at SET DEFAULT clock_timestamp();
