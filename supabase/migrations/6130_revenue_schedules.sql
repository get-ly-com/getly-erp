-- Straight-line deferred revenue schedules (IFRS 15 / ASC 606)
-- Migration 6130: revenue.straight_line_schedules. One row per contract schedule. The months are stored
-- as a JSONB array of lines, so a schedule is written in one insert. The database refuses any schedule
-- whose lines do not reconcile to the contract value (recognised plus deferred = contract value on
-- every line, and the recognised amounts add up to the whole value).
-- Schedules are not edited: a correction is a new schedule.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE SCHEMA IF NOT EXISTS revenue;
GRANT USAGE ON SCHEMA revenue TO authenticated;

-- True when the lines reconcile to the contract value. Every line must be numbered in order, its
-- cumulative amount must be the running total of recognised amounts, cumulative plus deferred must
-- equal the contract value, and the recognised amounts must sum to the whole value.
CREATE OR REPLACE FUNCTION revenue.straight_line_balances_ok(p_value NUMERIC, p_lines JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  item JSONB;
  idx INT := 0;
  running NUMERIC := 0;
  rec NUMERIC;
  cum NUMERIC;
  def NUMERIC;
BEGIN
  IF p_value IS NULL OR p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' THEN
    RETURN false;
  END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
    idx := idx + 1;
    rec := (item->>'recognised')::numeric;
    cum := (item->>'cumulative')::numeric;
    def := (item->>'deferred')::numeric;
    IF rec IS NULL OR rec <= 0 THEN
      RETURN false;
    END IF;
    running := running + rec;
    IF (item->>'period_index')::int IS DISTINCT FROM idx
       OR cum IS DISTINCT FROM running
       OR cum + def IS DISTINCT FROM p_value THEN
      RETURN false;
    END IF;
  END LOOP;
  RETURN idx > 0 AND coalesce(running = p_value, false);
END;
$$;

CREATE TABLE IF NOT EXISTS revenue.straight_line_schedules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  contract_value NUMERIC(14,2) NOT NULL CHECK (contract_value > 0),
  start_month DATE NOT NULL CHECK (extract(day FROM start_month) = 1),
  periods INT NOT NULL CHECK (periods BETWEEN 1 AND 600),
  lines JSONB NOT NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (jsonb_array_length(lines) = periods),
  CHECK (revenue.straight_line_balances_ok(contract_value, lines))
);

CREATE INDEX IF NOT EXISTS revenue_straight_line_tenant_idx ON revenue.straight_line_schedules (tenant_id, created_at DESC);

ALTER TABLE revenue.straight_line_schedules ENABLE ROW LEVEL SECURITY;

CREATE POLICY revenue_straight_line_view ON revenue.straight_line_schedules FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant', 'auditor')));

CREATE POLICY revenue_straight_line_insert ON revenue.straight_line_schedules FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'accountant')));

-- No UPDATE or DELETE policy: with RLS on, those are refused for everyone but the service role.

GRANT SELECT, INSERT ON revenue.straight_line_schedules TO authenticated;
