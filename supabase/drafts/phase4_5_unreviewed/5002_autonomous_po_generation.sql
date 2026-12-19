-- 5002: Autonomous PO Generation & Submission
-- Automated purchase order creation, routing, and supplier submission

CREATE TABLE core_automation.purchase_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  po_number text NOT NULL,
  po_version integer DEFAULT 1, -- For amendments

  -- Supplier info
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE RESTRICT,

  -- Ordering info
  created_by_service text NOT NULL, -- AI service that created this
  created_reason text, -- 'reorder', 'emergency', 'seasonal', 'promotion'

  -- Key dates
  po_date date DEFAULT CURRENT_DATE,
  required_date date,
  delivery_date date,

  -- Terms
  payment_terms text, -- 'net_30', 'net_60', 'cod', 'prepaid'
  shipping_method text, -- 'ground', 'expedited', 'air', 'freight'

  -- Status and workflow
  status text DEFAULT 'draft', -- draft, approved, submitted, confirmed, partial, fulfilled, cancelled
  workflow_state text DEFAULT 'awaiting_submission',

  -- Approval tracking
  requires_approval boolean DEFAULT false,
  approval_level text, -- 'low_value', 'medium_value', 'high_value', 'escalated'
  approved_by text,
  approved_at timestamptz,

  -- Submission tracking
  submitted_to_supplier_at timestamptz,
  supplier_acknowledged_at timestamptz,
  supplier_reference text, -- Their order number

  -- Financial
  subtotal numeric(18, 2) NOT NULL DEFAULT 0,
  tax_amount numeric(18, 2) DEFAULT 0,
  shipping_cost numeric(18, 2) DEFAULT 0,
  discount_amount numeric(18, 2) DEFAULT 0,
  total_amount numeric(18, 2) GENERATED ALWAYS AS (subtotal + tax_amount + shipping_cost - discount_amount) STORED,
  currency text DEFAULT 'USD',

  -- Notes and attachments
  notes text,
  special_instructions jsonb,

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  submitted_at timestamptz,

  UNIQUE (tenant_id, po_number)
);

CREATE INDEX idx_purchase_orders_tenant ON core_automation.purchase_orders(tenant_id, status);
CREATE INDEX idx_purchase_orders_supplier ON core_automation.purchase_orders(supplier_id, status);
CREATE INDEX idx_purchase_orders_draft ON core_automation.purchase_orders(tenant_id) WHERE status = 'draft';
CREATE INDEX idx_purchase_orders_pending ON core_automation.purchase_orders(tenant_id)
  WHERE status IN ('approved', 'submitted') AND required_date >= CURRENT_DATE;

-- PO line items
CREATE TABLE core_automation.purchase_order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  po_id uuid NOT NULL REFERENCES core_automation.purchase_orders(id) ON DELETE CASCADE,

  line_number integer NOT NULL,

  sku text NOT NULL,
  product_name text,

  quantity integer NOT NULL,
  unit_cost numeric(18, 4) NOT NULL,
  line_total numeric(18, 2) GENERATED ALWAYS AS (quantity * unit_cost) STORED,

  -- Fulfillment tracking
  quantity_received integer DEFAULT 0,
  quantity_accepted integer DEFAULT 0,
  quantity_rejected integer DEFAULT 0,

  expected_delivery_date date,
  actual_delivery_date date,

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_po_items_po ON core_automation.purchase_order_items(po_id);
CREATE INDEX idx_po_items_sku ON core_automation.purchase_order_items(po_id, sku);

-- PO submission methods and templates
CREATE TABLE core_automation.po_submission_methods (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  method_type text NOT NULL, -- 'email', 'api', 'ftp', 'edi', 'manual'

  -- Contact/routing
  contact_email text,
  contact_name text,
  api_endpoint text,

  -- EDI info if applicable
  edi_format text, -- 'edi_850', 'json', 'xml'
  edi_sender_id text,

  -- Priority and failover
  priority integer DEFAULT 1, -- Lower = try first
  is_primary boolean DEFAULT false,
  failover_to_method uuid REFERENCES core_automation.po_submission_methods(id),

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_po_submission_supplier ON core_automation.po_submission_methods(supplier_id);

-- PO submission log
CREATE TABLE core_automation.po_submission_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  po_id uuid NOT NULL REFERENCES core_automation.purchase_orders(id) ON DELETE CASCADE,
  submission_method_id uuid REFERENCES core_automation.po_submission_methods(id) ON DELETE SET NULL,

  submission_attempt integer DEFAULT 1,
  status text DEFAULT 'pending', -- pending, sent, confirmed, failed, delivery_failed

  -- Request details
  sent_at timestamptz DEFAULT now(),
  sent_via text, -- The actual method used

  -- Response tracking
  confirmation_received_at timestamptz,
  supplier_reference text, -- Their order number

  -- Error handling
  error_message text,
  retry_count integer DEFAULT 0,
  next_retry_at timestamptz,

  -- Delivery confirmation
  delivery_confirmed_at timestamptz,
  acknowledgment_method text, -- 'email', 'api_callback', 'manual'

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_po_submission_log_po ON core_automation.po_submission_log(po_id, created_at);
CREATE INDEX idx_po_submission_log_pending ON core_automation.po_submission_log(po_id)
  WHERE status IN ('pending', 'failed');

-- PO approval workflow
CREATE TABLE core_automation.po_approvals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  po_id uuid NOT NULL REFERENCES core_automation.purchase_orders(id) ON DELETE CASCADE,

  approval_level text NOT NULL, -- 'low_value', 'medium_value', 'high_value', 'executive'
  approval_threshold numeric(18, 2),

  required_approvers integer,
  current_approvers integer DEFAULT 0,

  status text DEFAULT 'pending', -- pending, approved, rejected, escalated

  requester_name text,
  requester_role text,

  created_at timestamptz DEFAULT now(),
  completed_at timestamptz
);

CREATE INDEX idx_po_approvals_po ON core_automation.po_approvals(po_id, status);

-- PO approval audit trail
CREATE TABLE core_automation.po_approval_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  approval_id uuid NOT NULL REFERENCES core_automation.po_approvals(id) ON DELETE CASCADE,

  approver_name text NOT NULL,
  approver_role text,

  action text NOT NULL, -- 'approved', 'rejected', 'escalated', 'commented'

  comments text,

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_approval_history_approval ON core_automation.po_approval_history(approval_id);

-- PO amendment tracking
CREATE TABLE core_automation.po_amendments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  po_id uuid NOT NULL REFERENCES core_automation.purchase_orders(id) ON DELETE CASCADE,

  amendment_number integer,

  change_type text NOT NULL, -- 'quantity', 'delivery_date', 'unit_price', 'payment_terms', 'cancel'

  original_value jsonb,
  new_value jsonb,

  reason text,

  status text DEFAULT 'pending', -- pending, submitted, acknowledged, rejected

  submitted_at timestamptz,
  acknowledged_at timestamptz,

  created_by_service text,
  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_po_amendments_po ON core_automation.po_amendments(po_id);
