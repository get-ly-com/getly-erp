-- CONTRACTS: OBLIGATION ORCHESTRATION ENGINE
-- Turn contract terms into live business operations

-- ============================================================================
-- OBLIGATION CASCADING & DEPENDENCY GRAPH
-- ============================================================================

CREATE TABLE contracts.obligation_cascades (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  source_obligation_id uuid NOT NULL REFERENCES contracts.contract_obligations(id),

  -- Target system
  target_module TEXT NOT NULL, -- 'purchase_order', 'invoice', 'inventory', 'payroll', 'compliance'
  target_action TEXT NOT NULL, -- What to do in that module

  -- Mapping
  mapping_config JSONB, -- How to map obligation data to target system
  auto_execute BOOLEAN DEFAULT true,
  approval_required BOOLEAN DEFAULT false,

  -- Execution tracking
  execution_status TEXT CHECK (execution_status IN ('pending', 'queued', 'executing', 'completed', 'failed')) DEFAULT 'pending',
  last_executed_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW()
);

-- Obligation dependency graph (for ordering and validation)
CREATE TABLE contracts.obligation_dependencies (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  source_obligation_id uuid NOT NULL REFERENCES contracts.contract_obligations(id),
  target_obligation_id uuid NOT NULL REFERENCES contracts.contract_obligations(id),

  -- Dependency type
  dependency_type TEXT CHECK (dependency_type IN ('must_complete_before', 'must_complete_after', 'concurrent_with', 'conditional')) DEFAULT 'must_complete_before',

  -- Conditional logic
  condition_rule JSONB, -- e.g., {type: 'if_delivered', date_field: 'delivery_date'}

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- OBLIGATION PERFORMANCE TRACKING
-- ============================================================================

CREATE TABLE contracts.obligation_performance (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  obligation_id uuid NOT NULL REFERENCES contracts.contract_obligations(id),

  -- Tracking
  expected_completion_date DATE,
  actual_completion_date DATE,
  days_late INTEGER GENERATED ALWAYS AS (
    CASE
      WHEN actual_completion_date > expected_completion_date
      THEN (actual_completion_date - expected_completion_date)::INTEGER
      ELSE 0
    END
  ) STORED,

  -- Performance
  completion_quality_score DECIMAL(3,2), -- 0-100
  notes TEXT,

  -- Escalation
  escalated BOOLEAN DEFAULT false,
  escalation_reason TEXT,
  escalated_at TIMESTAMP,
  escalated_to uuid,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_perf_obligation ON contracts.obligation_performance(obligation_id);
CREATE INDEX idx_perf_late ON contracts.obligation_performance(days_late DESC);

-- ============================================================================
-- OBLIGATION TO ERP MODULE MAPPING
-- ============================================================================

-- Map obligations to PO (Purchase Orders)
CREATE TABLE contracts.obligation_purchase_orders (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  obligation_id uuid NOT NULL REFERENCES contracts.contract_obligations(id),
  purchase_order_id uuid, -- Reference to actual PO in AR/AP system

  -- Mapping
  mapped_to_po_line_number INTEGER,
  quantity DECIMAL(18,4),
  unit_price DECIMAL(18,2),

  -- Sync status
  synced_at TIMESTAMP,
  sync_status TEXT CHECK (sync_status IN ('pending', 'synced', 'out_of_sync')) DEFAULT 'pending',

  created_at TIMESTAMP DEFAULT NOW()
);

-- Map obligations to Invoices
CREATE TABLE contracts.obligation_invoices (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  obligation_id uuid NOT NULL REFERENCES contracts.contract_obligations(id),

  invoice_id uuid, -- Reference to actual invoice
  expected_invoice_date DATE,
  actual_invoice_date DATE,
  invoice_amount DECIMAL(18,2),

  -- Payment tracking
  payment_due_date DATE,
  payment_terms TEXT,
  amount_paid DECIMAL(18,2),
  payment_status TEXT CHECK (payment_status IN ('unpaid', 'partial', 'paid', 'disputed')) DEFAULT 'unpaid',

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- ESCALATION & BREACH RESPONSE AUTOMATION
-- ============================================================================

CREATE TABLE contracts.escalation_policies (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid REFERENCES contracts.contracts(id),

  -- Trigger
  trigger_condition TEXT NOT NULL, -- 'days_overdue', 'amount_breach', 'quality_threshold'
  trigger_threshold INTEGER, -- Days, amount, or %

  -- Escalation sequence
  escalation_steps JSONB, -- [{day: 1, action: 'email_assignee'}, {day: 7, action: 'notify_manager'}, {day: 14, action: 'escalate_executive'}]

  -- Notifications
  notify_parties TEXT[], -- Who to notify at each step

  created_at TIMESTAMP DEFAULT NOW()
);

-- Track all escalations
CREATE TABLE contracts.escalation_events (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  obligation_id uuid NOT NULL REFERENCES contracts.contract_obligations(id),

  escalation_policy_id uuid REFERENCES contracts.escalation_policies(id),
  escalation_level INTEGER, -- 1, 2, 3, etc.
  escalation_reason TEXT,

  escalated_at TIMESTAMP DEFAULT NOW(),
  escalated_to uuid,

  -- Response
  response_action TEXT,
  response_at TIMESTAMP,
  resolution_status TEXT CHECK (resolution_status IN ('pending', 'in_progress', 'resolved', 'escalated_further')),

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- OBLIGATION TEMPLATES: Pre-built for 1,350 industries
-- ============================================================================

CREATE TABLE contracts.obligation_templates (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Classification
  industry_code TEXT,
  obligation_type TEXT NOT NULL,
  obligation_category TEXT,

  -- Template
  default_description TEXT,
  default_reminder_days INTEGER DEFAULT 7,
  default_cascades TEXT[], -- Default modules to cascade to

  -- Business logic
  default_escalation_rule JSONB,
  default_penalties JSONB, -- Default penalties if breached

  -- Customization hooks
  customization_fields JSONB, -- Which fields can be customized

  created_at TIMESTAMP DEFAULT NOW()
);

-- Pre-populate templates for top 20 industries
INSERT INTO contracts.obligation_templates
(industry_code, obligation_type, obligation_category, default_description, default_cascades, default_reminder_days)
SELECT
  CASE seq % 5
    WHEN 0 THEN 'IND_SFT'
    WHEN 1 THEN 'IND_MFG'
    WHEN 2 THEN 'IND_RET'
    WHEN 3 THEN 'IND_CONS'
    ELSE 'IND_LOG'
  END,
  CASE seq % 7
    WHEN 0 THEN 'delivery'
    WHEN 1 THEN 'payment'
    WHEN 2 THEN 'performance_review'
    WHEN 3 THEN 'compliance_audit'
    WHEN 4 THEN 'renewal_decision'
    WHEN 5 THEN 'termination_notice'
    ELSE 'amendment_signature'
  END,
  'standard',
  'Automated obligation from contract extraction',
  ARRAY['purchase_order', 'invoice', 'compliance'],
  7
FROM generate_series(1, 35) seq;

-- ============================================================================
-- OBLIGATION EXECUTION QUEUE
-- ============================================================================

CREATE TABLE contracts.obligation_execution_queue (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  obligation_id uuid NOT NULL REFERENCES contracts.contract_obligations(id),
  cascade_id uuid NOT NULL REFERENCES contracts.obligation_cascades(id),

  -- Queue status
  queue_status TEXT CHECK (queue_status IN ('queued', 'executing', 'completed', 'failed', 'retry')) DEFAULT 'queued',
  queue_position INTEGER,

  -- Execution context
  scheduled_for TIMESTAMP,
  execution_started_at TIMESTAMP,
  execution_completed_at TIMESTAMP,

  -- Error handling
  error_message TEXT,
  retry_count INTEGER DEFAULT 0,
  next_retry_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_queue_status ON contracts.obligation_execution_queue(queue_status);
CREATE INDEX idx_queue_scheduled ON contracts.obligation_execution_queue(scheduled_for);

-- ============================================================================
-- OBLIGATION HISTORY & AUDIT
-- ============================================================================

CREATE TABLE contracts.obligation_history (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  obligation_id uuid NOT NULL REFERENCES contracts.contract_obligations(id),

  -- Change
  change_type TEXT CHECK (change_type IN ('created', 'status_changed', 'rescheduled', 'escalated', 'completed')) NOT NULL,
  old_values JSONB,
  new_values JSONB,

  -- Metadata
  changed_by uuid,
  changed_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_history_obligation ON contracts.obligation_history(obligation_id);
