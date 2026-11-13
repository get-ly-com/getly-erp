-- Run after supabase-migration-055.
-- Risk: limits the company sets for itself, and a record of the alerts someone has looked at.
-- * The measures themselves (value at risk, stress tests, concentration, correlation) are worked
--   out in the app from treasury.portfolio, treasury.overview and live prices, so they always match
--   the Portfolio and Treasury screens. Only the limits and the "handled" notes are stored here.
-- * treasury.risk_limits: one row per company. A blank limit means "no limit".
-- * treasury.risk_acks: each time someone marks an alert as handled, with who, when, a note, and
--   how bad it was then. The app shows the alert again if it gets worse than that.
-- * treasury.risk_overview also returns average monthly cash going out, for the cash buffer limit.
-- Everyone in the company can read; viewers can't change anything (accounting.require_member).

CREATE TABLE treasury.risk_limits (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  -- 1-day value at risk (95%, historical) as a % of the investment portfolio
  max_var_pct NUMERIC(6, 3) CHECK (max_var_pct IS NULL OR (max_var_pct > 0 AND max_var_pct <= 100)),
  -- Largest single holding, not counting cash and T-bill funds, as a % of the portfolio
  max_holding_pct NUMERIC(5, 2) CHECK (max_holding_pct IS NULL OR (max_holding_pct > 0 AND max_holding_pct <= 100)),
  -- Largest asset class, not counting cash and T-bills, as a % of the portfolio
  max_class_pct NUMERIC(5, 2) CHECK (max_class_pct IS NULL OR (max_class_pct > 0 AND max_class_pct <= 100)),
  -- Cash in the bank should cover at least this many months of money going out
  min_cash_months NUMERIC(5, 2) CHECK (min_cash_months IS NULL OR (min_cash_months > 0 AND min_cash_months <= 120)),
  -- Floating-rate borrowing as a % of all borrowing
  max_floating_pct NUMERIC(5, 2) CHECK (max_floating_pct IS NULL OR (max_floating_pct >= 0 AND max_floating_pct <= 100)),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE treasury.risk_acks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  alert_key TEXT NOT NULL CHECK (alert_key IN ('var', 'holding', 'class', 'cash_months', 'floating')),
  severity TEXT NOT NULL CHECK (severity IN ('near', 'breach')),
  -- How much of the limit was used when it was marked handled, in %
  utilisation NUMERIC(10, 2) NOT NULL CHECK (utilisation >= 0),
  note TEXT CHECK (char_length(note) <= 300),
  acked_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  acked_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_treasury_risk_acks_tenant ON treasury.risk_acks (tenant_id, alert_key, acked_at DESC);

ALTER TABLE treasury.risk_limits ENABLE ROW LEVEL SECURITY;
ALTER TABLE treasury.risk_acks ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON treasury.risk_limits FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON treasury.risk_acks FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON treasury.risk_limits, treasury.risk_acks TO authenticated;

CREATE FUNCTION treasury.risk_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
  v_out NUMERIC;
  v_first DATE;
  v_months NUMERIC;
BEGIN
  PERFORM treasury.require_reader(p_tenant);

  -- Money going out of the bank over the last six months. Each journal entry is netted across the
  -- cash accounts, so moving money between two bank accounts doesn't count as spending.
  WITH moves AS (
    SELECT e.id, min(e.entry_date) AS entry_date, sum(l.credit - l.debit) AS net_out
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE a.tenant_id = p_tenant AND a.is_cash AND e.entry_date > current_date - 183
    GROUP BY e.id
  )
  SELECT coalesce(sum(net_out) FILTER (WHERE net_out > 0), 0), min(entry_date) INTO v_out, v_first FROM moves;
  -- Average over the months the books cover, up to six, and never less than one
  v_months := least(6, greatest(1, round((current_date - coalesce(v_first, current_date))::numeric / 30.44, 1)));

  SELECT json_build_object(
    'limits', (SELECT json_build_object(
        'max_var_pct', l.max_var_pct, 'max_holding_pct', l.max_holding_pct, 'max_class_pct', l.max_class_pct,
        'min_cash_months', l.min_cash_months, 'max_floating_pct', l.max_floating_pct,
        'updated_at', l.updated_at, 'updated_by', split_part(u.email, '@', 1))
      FROM treasury.risk_limits l LEFT JOIN auth.users u ON u.id = l.updated_by
      WHERE l.tenant_id = p_tenant),
    'spend', json_build_object('monthly_out', round(v_out / v_months, 2), 'months', v_months),
    'acks', coalesce((
      SELECT json_agg(x ORDER BY x.acked_at DESC)
      FROM (SELECT k.id, k.alert_key, k.severity, k.utilisation, k.note, k.acked_at, split_part(u.email, '@', 1) AS acked_by
            FROM treasury.risk_acks k LEFT JOIN auth.users u ON u.id = k.acked_by
            WHERE k.tenant_id = p_tenant ORDER BY k.acked_at DESC LIMIT 50) x
    ), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- p_data: {"max_var_pct": 1.5, "max_holding_pct": 30, ...}. A blank or missing value removes that limit.
CREATE FUNCTION treasury.risk_save_limits(p_tenant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_var NUMERIC; v_holding NUMERIC; v_class NUMERIC; v_cash NUMERIC; v_floating NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Enter the limits'; END IF;
  BEGIN
    v_var := nullif(btrim(coalesce(p_data->>'max_var_pct', '')), '')::numeric;
    v_holding := nullif(btrim(coalesce(p_data->>'max_holding_pct', '')), '')::numeric;
    v_class := nullif(btrim(coalesce(p_data->>'max_class_pct', '')), '')::numeric;
    v_cash := nullif(btrim(coalesce(p_data->>'min_cash_months', '')), '')::numeric;
    v_floating := nullif(btrim(coalesce(p_data->>'max_floating_pct', '')), '')::numeric;
  EXCEPTION WHEN invalid_text_representation THEN
    RAISE EXCEPTION 'Each limit needs to be a number, or left blank for no limit';
  END;
  IF v_var IS NOT NULL AND (v_var <= 0 OR v_var > 100) THEN RAISE EXCEPTION 'Set the value at risk limit between 0%% and 100%% of the portfolio'; END IF;
  IF v_holding IS NOT NULL AND (v_holding <= 0 OR v_holding > 100) THEN RAISE EXCEPTION 'Set the single holding limit between 0%% and 100%%'; END IF;
  IF v_class IS NOT NULL AND (v_class <= 0 OR v_class > 100) THEN RAISE EXCEPTION 'Set the asset class limit between 0%% and 100%%'; END IF;
  IF v_cash IS NOT NULL AND (v_cash <= 0 OR v_cash > 120) THEN RAISE EXCEPTION 'Set the cash buffer between 0 and 120 months'; END IF;
  IF v_floating IS NOT NULL AND (v_floating < 0 OR v_floating > 100) THEN RAISE EXCEPTION 'Set the floating-rate limit between 0%% and 100%% of borrowing'; END IF;

  INSERT INTO treasury.risk_limits (tenant_id, max_var_pct, max_holding_pct, max_class_pct, min_cash_months, max_floating_pct, updated_by, updated_at)
  VALUES (p_tenant, round(v_var, 3), round(v_holding, 2), round(v_class, 2), round(v_cash, 2), round(v_floating, 2), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET
    max_var_pct = excluded.max_var_pct, max_holding_pct = excluded.max_holding_pct, max_class_pct = excluded.max_class_pct,
    min_cash_months = excluded.min_cash_months, max_floating_pct = excluded.max_floating_pct,
    updated_by = excluded.updated_by, updated_at = excluded.updated_at;
END;
$$;

-- Marks an alert as handled. p_utilisation is how much of the limit is used right now (from the app),
-- so the alert can come back if it gets worse.
CREATE FUNCTION treasury.risk_ack(p_tenant UUID, p_key TEXT, p_severity TEXT, p_utilisation NUMERIC, p_note TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_key IS NULL OR p_key NOT IN ('var', 'holding', 'class', 'cash_months', 'floating') THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_severity IS NULL OR p_severity NOT IN ('near', 'breach') THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_utilisation IS NULL OR p_utilisation < 0 THEN RAISE EXCEPTION 'That alert can''t be marked handled right now'; END IF;
  IF char_length(coalesce(p_note, '')) > 300 THEN RAISE EXCEPTION 'Keep the note under 300 characters'; END IF;
  INSERT INTO treasury.risk_acks (tenant_id, alert_key, severity, utilisation, note, acked_by)
  VALUES (p_tenant, p_key, p_severity, round(least(p_utilisation, 99999999), 2), nullif(btrim(coalesce(p_note, '')), ''), auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

REVOKE ALL ON FUNCTION treasury.risk_overview(UUID), treasury.risk_save_limits(UUID, JSONB),
  treasury.risk_ack(UUID, TEXT, TEXT, NUMERIC, TEXT) FROM public, anon;
GRANT EXECUTE ON FUNCTION treasury.risk_overview(UUID), treasury.risk_save_limits(UUID, JSONB),
  treasury.risk_ack(UUID, TEXT, TEXT, NUMERIC, TEXT) TO authenticated;
NOTIFY pgrst, 'reload schema';
