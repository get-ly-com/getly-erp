-- Payroll tax filing management and status tracking
-- Migration 455: Create payroll.tax_filings table for jurisdiction filing status
-- Track filing deadlines, status, and evidence for all jurisdictions
-- Applied: 2026-11-23

CREATE SCHEMA IF NOT EXISTS payroll;
GRANT USAGE ON SCHEMA payroll TO authenticated;

-- Tax filing tracking by jurisdiction
CREATE TABLE IF NOT EXISTS payroll.tax_filings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  jurisdiction TEXT NOT NULL,
  period TEXT NOT NULL,
  tax_type TEXT NOT NULL CHECK (tax_type IN ('income', 'social_security', 'unemployment', 'sales', 'custom')),
  status TEXT NOT NULL CHECK (status IN ('draft', 'ready', 'submitted', 'accepted', 'paid', 'amended', 'overdue')) DEFAULT 'draft',
  filing_date DATE,
  due_date DATE,
  paid_date DATE,
  amount_due NUMERIC(12, 2),
  amount_paid NUMERIC(12, 2),
  evidence_url TEXT,
  filing_reference TEXT,
  confirmation_number TEXT,
  notes TEXT,
  submitted_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  submitted_by_name TEXT,
  submitted_at TIMESTAMP,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, jurisdiction, period, tax_type)
);

-- Filing checklist items for each filing
CREATE TABLE IF NOT EXISTS payroll.filing_checklist (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  filing_id UUID NOT NULL REFERENCES payroll.tax_filings(id) ON DELETE CASCADE,
  item_name TEXT NOT NULL,
  item_description TEXT,
  is_required BOOLEAN DEFAULT TRUE,
  is_completed BOOLEAN DEFAULT FALSE,
  completed_at TIMESTAMP,
  completed_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Filing calendar with upcoming deadlines
CREATE TABLE IF NOT EXISTS payroll.filing_calendar (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  jurisdiction TEXT NOT NULL,
  tax_type TEXT NOT NULL,
  frequency TEXT NOT NULL CHECK (frequency IN ('monthly', 'quarterly', 'annually', 'semi-annual')),
  next_period_start DATE,
  next_period_end DATE,
  next_due_date DATE,
  reminder_days_before INT DEFAULT 7,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, jurisdiction, tax_type)
);

-- RLS Policies for tax filings
ALTER TABLE payroll.tax_filings ENABLE ROW LEVEL SECURITY;
CREATE POLICY tax_filings_view ON payroll.tax_filings FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')));
CREATE POLICY tax_filings_insert ON payroll.tax_filings FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')));
CREATE POLICY tax_filings_update ON payroll.tax_filings FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')));
CREATE POLICY tax_filings_delete ON payroll.tax_filings FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- RLS Policies for filing checklist
ALTER TABLE payroll.filing_checklist ENABLE ROW LEVEL SECURITY;
CREATE POLICY filing_checklist_view ON payroll.filing_checklist FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')));
CREATE POLICY filing_checklist_insert ON payroll.filing_checklist FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')));
CREATE POLICY filing_checklist_update ON payroll.filing_checklist FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')));

-- RLS Policies for filing calendar
ALTER TABLE payroll.filing_calendar ENABLE ROW LEVEL SECURITY;
CREATE POLICY filing_calendar_view ON payroll.filing_calendar FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')));
CREATE POLICY filing_calendar_insert ON payroll.filing_calendar FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')));
CREATE POLICY filing_calendar_update ON payroll.filing_calendar FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'payroll')));

-- Function to get tax filing status for a period
CREATE OR REPLACE FUNCTION payroll.get_filing_status(
  p_tenant UUID,
  p_jurisdiction TEXT,
  p_period TEXT
)
  RETURNS TABLE(
    id UUID,
    tax_type TEXT,
    status TEXT,
    due_date DATE,
    amount_due NUMERIC,
    filing_date DATE,
    confirmation_number TEXT,
    checklist_items INT,
    checklist_complete INT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  RETURN QUERY
  SELECT
    tf.id,
    tf.tax_type,
    tf.status,
    tf.due_date,
    tf.amount_due,
    tf.filing_date,
    tf.confirmation_number,
    COUNT(fc.id)::INT,
    COUNT(CASE WHEN fc.is_completed THEN 1 END)::INT
  FROM payroll.tax_filings tf
  LEFT JOIN payroll.filing_checklist fc ON fc.filing_id = tf.id
  WHERE tf.tenant_id = p_tenant
    AND tf.jurisdiction = p_jurisdiction
    AND tf.period = p_period
  GROUP BY tf.id;
END;
$function$;

-- Function to prepare a filing
CREATE OR REPLACE FUNCTION payroll.prepare_filing(
  p_tenant UUID,
  p_jurisdiction TEXT,
  p_period TEXT,
  p_tax_type TEXT,
  p_due_date DATE
)
  RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_filing_id UUID;
BEGIN
  INSERT INTO payroll.tax_filings (
    tenant_id, jurisdiction, period, tax_type, status, due_date
  ) VALUES (
    p_tenant, p_jurisdiction, p_period, p_tax_type, 'draft', p_due_date
  )
  ON CONFLICT (tenant_id, jurisdiction, period, tax_type) DO NOTHING
  RETURNING id INTO v_filing_id;

  IF v_filing_id IS NULL THEN
    SELECT id INTO v_filing_id FROM payroll.tax_filings
      WHERE tenant_id = p_tenant AND jurisdiction = p_jurisdiction
        AND period = p_period AND tax_type = p_tax_type;
  END IF;

  RETURN v_filing_id;
END;
$function$;

-- Function to submit a filing
CREATE OR REPLACE FUNCTION payroll.submit_filing(
  p_tenant UUID,
  p_filing_id UUID,
  p_filing_reference TEXT,
  p_evidence_url TEXT DEFAULT NULL,
  p_notes TEXT DEFAULT NULL
)
  RETURNS TABLE(
    id UUID,
    status TEXT,
    filing_date DATE,
    filing_reference TEXT,
    confirmation_number TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_filing payroll.tax_filings;
BEGIN
  SELECT * INTO v_filing FROM payroll.tax_filings
    WHERE id = p_filing_id AND tenant_id = p_tenant;

  IF v_filing.id IS NULL THEN
    RAISE EXCEPTION 'Filing not found';
  END IF;

  IF v_filing.status NOT IN ('draft', 'ready') THEN
    RAISE EXCEPTION 'Only draft or ready filings can be submitted';
  END IF;

  UPDATE payroll.tax_filings
  SET
    status = 'submitted',
    filing_date = CURRENT_DATE,
    filing_reference = p_filing_reference,
    evidence_url = COALESCE(p_evidence_url, evidence_url),
    notes = COALESCE(p_notes, notes),
    submitted_by_user_id = auth.uid(),
    submitted_by_name = (SELECT email FROM auth.users WHERE id = auth.uid()),
    submitted_at = NOW(),
    updated_at = NOW()
  WHERE id = p_filing_id
  RETURNING id, status, filing_date, filing_reference, confirmation_number INTO v_filing;

  RETURN QUERY SELECT v_filing.id, v_filing.status, v_filing.filing_date, v_filing.filing_reference, v_filing.confirmation_number;
END;
$function$;

-- Function to get upcoming filing deadlines
CREATE OR REPLACE FUNCTION payroll.get_upcoming_filings(p_tenant UUID DEFAULT NULL)
  RETURNS TABLE(
    id UUID,
    jurisdiction TEXT,
    tax_type TEXT,
    period TEXT,
    status TEXT,
    due_date DATE,
    days_until_due INT,
    is_overdue BOOLEAN,
    amount_due NUMERIC
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_tenant UUID;
BEGIN
  IF p_tenant IS NULL THEN
    SELECT current_setting('request.jwt.claims')::jsonb->>'sub'::uuid INTO v_tenant;
  ELSE
    v_tenant := p_tenant;
  END IF;

  RETURN QUERY
  SELECT
    tf.id,
    tf.jurisdiction,
    tf.tax_type,
    tf.period,
    tf.status,
    tf.due_date,
    (tf.due_date - CURRENT_DATE)::INT,
    tf.due_date < CURRENT_DATE AND tf.status NOT IN ('submitted', 'paid', 'accepted'),
    tf.amount_due
  FROM payroll.tax_filings tf
  WHERE tf.tenant_id = v_tenant
    AND tf.status NOT IN ('paid', 'accepted')
    AND tf.due_date >= (CURRENT_DATE - INTERVAL '30 days')
  ORDER BY tf.due_date ASC;
END;
$function$;

-- Function to record checklist item completion
CREATE OR REPLACE FUNCTION payroll.complete_checklist_item(
  p_tenant UUID,
  p_checklist_id UUID
)
  RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  UPDATE payroll.filing_checklist
  SET
    is_completed = TRUE,
    completed_at = NOW(),
    completed_by_user_id = auth.uid()
  WHERE id = p_checklist_id AND tenant_id = p_tenant;

  RETURN FOUND;
END;
$function$;

-- Indexes for better query performance
CREATE INDEX idx_tax_filings_tenant ON payroll.tax_filings(tenant_id);
CREATE INDEX idx_tax_filings_jurisdiction ON payroll.tax_filings(jurisdiction);
CREATE INDEX idx_tax_filings_due_date ON payroll.tax_filings(due_date);
CREATE INDEX idx_tax_filings_status ON payroll.tax_filings(status);
CREATE INDEX idx_filing_checklist_filing ON payroll.filing_checklist(filing_id);
CREATE INDEX idx_filing_calendar_tenant ON payroll.filing_calendar(tenant_id);
CREATE INDEX idx_filing_calendar_jurisdiction ON payroll.filing_calendar(jurisdiction);

GRANT SELECT, INSERT, UPDATE, DELETE ON payroll.tax_filings TO authenticated;
GRANT SELECT, INSERT, UPDATE ON payroll.filing_checklist TO authenticated;
GRANT SELECT, INSERT, UPDATE ON payroll.filing_calendar TO authenticated;
GRANT EXECUTE ON FUNCTION payroll.get_filing_status TO authenticated;
GRANT EXECUTE ON FUNCTION payroll.prepare_filing TO authenticated;
GRANT EXECUTE ON FUNCTION payroll.submit_filing TO authenticated;
GRANT EXECUTE ON FUNCTION payroll.get_upcoming_filings TO authenticated;
GRANT EXECUTE ON FUNCTION payroll.complete_checklist_item TO authenticated;
