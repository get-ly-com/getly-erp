-- Run after supabase-migration-092.
-- IFRS 9 hedge accounting.
--   Designation: hedge type (cash flow or fair value), hedged item, hedging instrument (optionally a
--   treasury.hedges contract, read only), hedge ratio, risk management objective and designation date.
--   Remeasurement: the user enters the instrument's fair value and the cumulative change in the fair
--   value of the hedged item since designation. Each remeasurement posts the change since the last one.
--   The derivative is carried at fair value: 1950 Derivative Assets when positive, 2950 Derivative
--   Liabilities when negative.
--     Cash flow hedge: the reserve target is the lower, in absolute terms, of the cumulative instrument
--     change and the cumulative hedged item change, with the instrument's sign. The movement in that
--     target goes to 3350 Cash Flow Hedge Reserve (OCI); the rest of the instrument change goes to 7150.
--     Fair value hedge: the instrument change goes to 7150 and the hedged item change is posted to a
--     chosen balance-sheet account against 7150, so 7150 nets to the ineffectiveness.
--   Reclassification: moves part or all of the cash flow hedge reserve to a chosen P&L account.
--   Discontinuation: stops remeasurement; a cash flow hedge's reserve may be reclassified at once
--   (transaction no longer expected) or left until the transaction affects profit.
-- Owners and admins only. Everything posts through accounting.insert_entry with source type 'hedge'.

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, a.code, a.name, a.type, true, false FROM public.tenants t
CROSS JOIN (VALUES ('1950', 'Derivative Assets', 'asset'), ('2950', 'Derivative Liabilities', 'liability'),
  ('3350', 'Cash Flow Hedge Reserve', 'equity'),
  ('7150', 'Hedge Ineffectiveness and Fair Value Gains/Losses on Derivatives', 'expense')) a(code, name, type)
ON CONFLICT (tenant_id, code) DO NOTHING;

CREATE OR REPLACE FUNCTION accounting.hedge_accounts(p_tenant uuid)
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a.code, a.name, a.type, true, false FROM (VALUES
    ('1950', 'Derivative Assets', 'asset'), ('2950', 'Derivative Liabilities', 'liability'),
    ('3350', 'Cash Flow Hedge Reserve', 'equity'),
    ('7150', 'Hedge Ineffectiveness and Fair Value Gains/Losses on Derivatives', 'expense')
  ) a(code, name, type)
  ON CONFLICT (tenant_id, code) DO NOTHING;
$function$;

CREATE TABLE accounting.hedge_relationships (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  hedge_type TEXT NOT NULL CHECK (hedge_type IN ('cash_flow', 'fair_value')),
  hedged_item TEXT NOT NULL CHECK (length(trim(hedged_item)) BETWEEN 1 AND 500),
  instrument TEXT NOT NULL CHECK (length(trim(instrument)) BETWEEN 1 AND 500),
  treasury_hedge_id UUID,                      -- optional link to treasury.hedges (no FK: treasury is left untouched)
  hedge_ratio NUMERIC(10, 4) NOT NULL CHECK (hedge_ratio > 0),
  risk_objective TEXT NOT NULL CHECK (length(trim(risk_objective)) BETWEEN 1 AND 1000),
  designation_date DATE NOT NULL,
  hedged_item_account_id UUID REFERENCES accounting.accounts(id),   -- fair value hedges: where the item's change is posted
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'discontinued')),
  discontinued_on DATE,
  discontinue_reason TEXT CHECK (length(discontinue_reason) <= 500),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  CHECK (hedge_type = 'cash_flow' OR hedged_item_account_id IS NOT NULL)
);
CREATE INDEX idx_hedge_relationships_tenant ON accounting.hedge_relationships (tenant_id);

-- The effectiveness log: every remeasurement, reclassification and discontinuation.
CREATE TABLE accounting.hedge_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  relationship_id UUID NOT NULL REFERENCES accounting.hedge_relationships(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('remeasure', 'reclassify', 'discontinue')),
  event_date DATE NOT NULL,
  instrument_fv NUMERIC(16, 2),        -- remeasure: the instrument's fair value (cumulative since designation)
  hedged_change NUMERIC(16, 2),        -- remeasure: cumulative change in the hedged item's fair value
  instrument_delta NUMERIC(16, 2) NOT NULL DEFAULT 0,
  hedged_delta NUMERIC(16, 2) NOT NULL DEFAULT 0,
  oci_delta NUMERIC(16, 2) NOT NULL DEFAULT 0,          -- credit to 3350 (+) or debit (-); reclassify: negative of amount moved
  ineffective_delta NUMERIC(16, 2) NOT NULL DEFAULT 0,  -- net credit to 7150 (gain +, loss -)
  offset_ratio NUMERIC(12, 4),         -- |instrument change| / |hedged item change|, cumulative
  pl_account_id UUID REFERENCES accounting.accounts(id),
  note TEXT CHECK (length(note) <= 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_hedge_events ON accounting.hedge_events (relationship_id, event_date);

ALTER TABLE accounting.hedge_relationships ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.hedge_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.hedge_relationships FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.hedge_events FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.hedge_relationships, accounting.hedge_events TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.hedge_relationships
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- Running state of a relationship: last instrument FV, last hedged change, cumulative effective (OCI)
-- recognised by remeasurements, and the reserve still in OCI after reclassifications.
CREATE FUNCTION accounting.hedge_state(p_relationship uuid,
  OUT instrument_fv numeric, OUT hedged_change numeric, OUT effective numeric, OUT reserve numeric, OUT ineffective numeric,
  OUT last_date date)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(sum(instrument_delta), 0), coalesce(sum(hedged_delta), 0),
    coalesce(sum(oci_delta) FILTER (WHERE kind = 'remeasure'), 0), coalesce(sum(oci_delta), 0),
    coalesce(sum(ineffective_delta), 0), max(event_date)
  FROM accounting.hedge_events WHERE relationship_id = p_relationship;
$function$;

-- Builds journal lines from (account, signed amount: + debit, - credit), skipping zeros.
CREATE FUNCTION accounting.hedge_lines(p_pairs jsonb)
 RETURNS jsonb LANGUAGE sql IMMUTABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(jsonb_agg(CASE WHEN (p->>'amt')::numeric > 0
      THEN jsonb_build_object('account_id', p->>'acct', 'debit', (p->>'amt')::numeric)
      ELSE jsonb_build_object('account_id', p->>'acct', 'credit', -(p->>'amt')::numeric) END), '[]')
  FROM jsonb_array_elements(p_pairs) p WHERE round((p->>'amt')::numeric, 2) <> 0;
$function$;

CREATE FUNCTION accounting.designate_hedge(p_tenant uuid, p_name text, p_hedge_type text, p_hedged_item text,
  p_instrument text, p_treasury_hedge uuid, p_hedge_ratio numeric, p_risk_objective text, p_designation_date date,
  p_hedged_item_account uuid)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.hedge_accounts(p_tenant);
  IF nullif(trim(p_name), '') IS NULL THEN RAISE EXCEPTION 'Give the hedge relationship a name'; END IF;
  IF p_hedge_type NOT IN ('cash_flow', 'fair_value') THEN RAISE EXCEPTION 'Choose cash flow or fair value hedge'; END IF;
  IF nullif(trim(p_hedged_item), '') IS NULL THEN RAISE EXCEPTION 'Describe the hedged item'; END IF;
  IF nullif(trim(p_instrument), '') IS NULL THEN RAISE EXCEPTION 'Describe the hedging instrument'; END IF;
  IF nullif(trim(p_risk_objective), '') IS NULL THEN RAISE EXCEPTION 'State the risk management objective and strategy'; END IF;
  IF p_hedge_ratio IS NULL OR p_hedge_ratio <= 0 THEN RAISE EXCEPTION 'Enter a hedge ratio above zero'; END IF;
  IF p_designation_date IS NULL OR p_designation_date > current_date THEN
    RAISE EXCEPTION 'Choose a designation date that is not in the future';
  END IF;
  IF p_treasury_hedge IS NOT NULL AND NOT EXISTS (SELECT 1 FROM treasury.hedges WHERE id = p_treasury_hedge AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That treasury hedge was not found';
  END IF;
  IF p_hedge_type = 'fair_value' AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_hedged_item_account
      AND tenant_id = p_tenant AND type IN ('asset', 'liability') AND is_active AND code NOT IN ('1950', '2950')) THEN
    RAISE EXCEPTION 'Choose the balance-sheet account that holds the hedged item';
  END IF;
  INSERT INTO accounting.hedge_relationships (tenant_id, name, hedge_type, hedged_item, instrument, treasury_hedge_id,
      hedge_ratio, risk_objective, designation_date, hedged_item_account_id, created_by)
    VALUES (p_tenant, trim(p_name), p_hedge_type, trim(p_hedged_item), trim(p_instrument), p_treasury_hedge,
      p_hedge_ratio, trim(p_risk_objective), p_designation_date,
      CASE WHEN p_hedge_type = 'fair_value' THEN p_hedged_item_account END, auth.uid())
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.remeasure_hedge(p_tenant uuid, p_relationship uuid, p_date date,
  p_instrument_fv numeric, p_hedged_change numeric, p_note text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  h accounting.hedge_relationships;
  s RECORD;
  v_f NUMERIC := round(p_instrument_fv, 2);
  v_h NUMERIC := round(p_hedged_change, 2);
  v_df NUMERIC; v_dh NUMERIC; v_target NUMERIC; v_doci NUMERIC := 0; v_ineff NUMERIC; v_ratio NUMERIC;
  v_pairs JSONB; v_lines JSONB; v_entry UUID;
  v_asset UUID; v_liab UUID; v_res UUID; v_pl UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO h FROM accounting.hedge_relationships WHERE id = p_relationship AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR h.status <> 'active' THEN RAISE EXCEPTION 'Active hedge relationship not found'; END IF;
  IF v_f IS NULL OR v_h IS NULL THEN
    RAISE EXCEPTION 'Enter the instrument''s fair value and the cumulative change in the hedged item';
  END IF;
  SELECT * INTO s FROM accounting.hedge_state(p_relationship);
  IF p_date IS NULL OR p_date > current_date OR p_date < h.designation_date OR p_date < s.last_date THEN
    RAISE EXCEPTION 'Choose a date on or after the designation date and the last measurement, and not in the future';
  END IF;
  PERFORM accounting.hedge_accounts(p_tenant);
  v_asset := accounting.account_by_code(p_tenant, '1950');
  v_liab := accounting.account_by_code(p_tenant, '2950');
  v_res := accounting.account_by_code(p_tenant, '3350');
  v_pl := accounting.account_by_code(p_tenant, '7150');

  v_df := v_f - s.instrument_fv;
  v_dh := v_h - s.hedged_change;
  IF v_df = 0 AND v_dh = 0 THEN RAISE EXCEPTION 'Nothing has changed since the last measurement'; END IF;
  v_ratio := CASE WHEN v_h <> 0 THEN round(abs(v_f) / abs(v_h), 4) END;

  -- Derivative carrying amount: split between 1950 (asset) and 2950 (liability).
  v_pairs := jsonb_build_array(
    jsonb_build_object('acct', v_asset, 'amt', greatest(v_f, 0) - greatest(s.instrument_fv, 0)),
    jsonb_build_object('acct', v_liab, 'amt', -(greatest(-v_f, 0) - greatest(-s.instrument_fv, 0))));
  IF h.hedge_type = 'cash_flow' THEN
    v_target := sign(v_f) * least(abs(v_f), abs(v_h));
    v_doci := v_target - s.effective;
    v_ineff := v_df - v_doci;
    v_pairs := v_pairs || jsonb_build_array(
      jsonb_build_object('acct', v_res, 'amt', -v_doci),
      jsonb_build_object('acct', v_pl, 'amt', -v_ineff));
  ELSE
    v_ineff := v_df + v_dh;
    v_pairs := v_pairs || jsonb_build_array(
      jsonb_build_object('acct', v_pl, 'amt', -v_df),
      jsonb_build_object('acct', h.hedged_item_account_id, 'amt', v_dh),
      jsonb_build_object('acct', v_pl, 'amt', -v_dh));
  END IF;

  v_lines := accounting.hedge_lines(v_pairs);
  IF jsonb_array_length(v_lines) > 0 THEN
    v_entry := accounting.insert_entry(p_tenant, p_date,
      'Hedge remeasurement: ' || h.name || coalesce(' - ' || nullif(trim(p_note), ''), ''), 'hedge', p_relationship, NULL, v_lines);
  END IF;
  INSERT INTO accounting.hedge_events (tenant_id, relationship_id, kind, event_date, instrument_fv, hedged_change,
      instrument_delta, hedged_delta, oci_delta, ineffective_delta, offset_ratio, note, entry_id, created_by)
    VALUES (p_tenant, p_relationship, 'remeasure', p_date, v_f, v_h, v_df, v_dh, v_doci, v_ineff, v_ratio,
      nullif(trim(p_note), ''), v_entry, auth.uid());
  RETURN jsonb_build_object('instrument_change', v_df, 'hedged_change', v_dh, 'oci', v_doci, 'ineffective', v_ineff,
    'offset_ratio', v_ratio, 'entry_id', v_entry);
END;
$function$;

CREATE FUNCTION accounting.reclassify_hedge_reserve(p_tenant uuid, p_relationship uuid, p_amount numeric, p_date date,
  p_pl_account uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  h accounting.hedge_relationships;
  s RECORD;
  v_amt NUMERIC := round(p_amount, 2);
  v_signed NUMERIC;
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO h FROM accounting.hedge_relationships WHERE id = p_relationship AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Hedge relationship not found'; END IF;
  IF h.hedge_type <> 'cash_flow' THEN RAISE EXCEPTION 'Only a cash flow hedge has a reserve to reclassify'; END IF;
  SELECT * INTO s FROM accounting.hedge_state(p_relationship);
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF v_amt > abs(s.reserve) THEN RAISE EXCEPTION 'Only % is left in the cash flow hedge reserve', abs(s.reserve); END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < h.designation_date THEN
    RAISE EXCEPTION 'Choose a date on or after the designation date and not in the future';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_pl_account AND tenant_id = p_tenant
      AND type IN ('revenue', 'expense') AND is_active) THEN
    RAISE EXCEPTION 'Choose the profit and loss account the hedged transaction affects';
  END IF;
  v_signed := sign(s.reserve) * v_amt;   -- + : a gain leaves the reserve (Dr 3350 / Cr P&L)
  v_entry := accounting.insert_entry(p_tenant, p_date,
    'Hedge reserve reclassified: ' || h.name || coalesce(' - ' || nullif(trim(p_note), ''), ''), 'hedge', p_relationship, NULL,
    accounting.hedge_lines(jsonb_build_array(
      jsonb_build_object('acct', accounting.account_by_code(p_tenant, '3350'), 'amt', v_signed),
      jsonb_build_object('acct', p_pl_account, 'amt', -v_signed))));
  INSERT INTO accounting.hedge_events (tenant_id, relationship_id, kind, event_date, oci_delta, pl_account_id, note, entry_id, created_by)
    VALUES (p_tenant, p_relationship, 'reclassify', p_date, -v_signed, p_pl_account, nullif(trim(p_note), ''), v_entry, auth.uid());
  RETURN v_entry;
END;
$function$;

CREATE FUNCTION accounting.discontinue_hedge(p_tenant uuid, p_relationship uuid, p_date date, p_reason text,
  p_reclassify_now boolean, p_pl_account uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  h accounting.hedge_relationships;
  s RECORD;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO h FROM accounting.hedge_relationships WHERE id = p_relationship AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR h.status <> 'active' THEN RAISE EXCEPTION 'Active hedge relationship not found'; END IF;
  IF nullif(trim(p_reason), '') IS NULL THEN RAISE EXCEPTION 'Give the reason the hedge is discontinued'; END IF;
  SELECT * INTO s FROM accounting.hedge_state(p_relationship);
  IF p_date IS NULL OR p_date > current_date OR p_date < h.designation_date OR p_date < s.last_date THEN
    RAISE EXCEPTION 'Choose a date on or after the last measurement and not in the future';
  END IF;
  IF coalesce(p_reclassify_now, false) THEN
    IF h.hedge_type <> 'cash_flow' THEN RAISE EXCEPTION 'Only a cash flow hedge has a reserve to reclassify'; END IF;
    IF s.reserve <> 0 THEN
      PERFORM accounting.reclassify_hedge_reserve(p_tenant, p_relationship, abs(s.reserve), p_date, p_pl_account,
        'Transaction no longer expected');
    END IF;
  END IF;
  UPDATE accounting.hedge_relationships SET status = 'discontinued', discontinued_on = p_date,
    discontinue_reason = trim(p_reason) WHERE id = p_relationship;
  INSERT INTO accounting.hedge_events (tenant_id, relationship_id, kind, event_date, note, created_by)
    VALUES (p_tenant, p_relationship, 'discontinue', p_date, trim(p_reason), auth.uid());
END;
$function$;

CREATE FUNCTION accounting.hedges_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'relationships', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', r.id, 'name', r.name, 'hedge_type', r.hedge_type, 'hedged_item', r.hedged_item, 'instrument', r.instrument,
        'treasury_hedge_id', r.treasury_hedge_id,
        'treasury_hedge', (SELECT th.side || ' ' || th.notional || ' ' || th.currency || ' @ ' || th.contract_rate || ', ' || th.value_date
          FROM treasury.hedges th WHERE th.id = r.treasury_hedge_id AND th.tenant_id = p_tenant),
        'hedge_ratio', r.hedge_ratio, 'risk_objective', r.risk_objective, 'designation_date', r.designation_date,
        'hedged_item_account', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = r.hedged_item_account_id),
        'status', r.status, 'discontinued_on', r.discontinued_on, 'discontinue_reason', r.discontinue_reason,
        'instrument_fv', s.instrument_fv, 'hedged_change', s.hedged_change, 'reserve', s.reserve,
        'ineffective', s.ineffective, 'last_date', s.last_date,
        'events', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', e.kind, 'date', e.event_date,
            'instrument_fv', e.instrument_fv, 'hedged_change', e.hedged_change, 'instrument_delta', e.instrument_delta,
            'hedged_delta', e.hedged_delta, 'oci', e.oci_delta, 'ineffective', e.ineffective_delta,
            'offset_ratio', e.offset_ratio, 'note', e.note) ORDER BY e.event_date, e.created_at)
          FROM accounting.hedge_events e WHERE e.relationship_id = r.id), '[]')
      ) ORDER BY r.status, r.created_at DESC)
      FROM accounting.hedge_relationships r CROSS JOIN LATERAL accounting.hedge_state(r.id) s
      WHERE r.tenant_id = p_tenant), '[]'),
    'treasury_hedges', coalesce((SELECT jsonb_agg(jsonb_build_object('id', th.id,
        'name', th.side || ' ' || th.notional || ' ' || th.currency || ' @ ' || th.contract_rate || ', ' || th.value_date
          || coalesce(' (' || th.counterparty || ')', '')) ORDER BY th.value_date)
      FROM treasury.hedges th WHERE th.tenant_id = p_tenant), '[]'),
    'balance_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.type IN ('asset', 'liability') AND a.is_active
        AND a.code NOT IN ('1950', '2950')), '[]'),
    'pl_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.type IN ('revenue', 'expense') AND a.is_active), '[]'),
    -- credit-positive for liabilities, the reserve (gain) and 7150 (net gain)
    'totals', jsonb_build_object(
      'derivative_assets', coalesce(accounting.account_balance_at(p_tenant, '1950', current_date), 0),
      'derivative_liabilities', -coalesce(accounting.account_balance_at(p_tenant, '2950', current_date), 0),
      'reserve', -coalesce(accounting.account_balance_at(p_tenant, '3350', current_date), 0),
      'net_gain', -coalesce(accounting.account_balance_at(p_tenant, '7150', current_date), 0))
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.hedge_accounts(uuid), accounting.hedge_state(uuid), accounting.hedge_lines(jsonb)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.designate_hedge(uuid, text, text, text, text, uuid, numeric, text, date, uuid),
  accounting.remeasure_hedge(uuid, uuid, date, numeric, numeric, text),
  accounting.reclassify_hedge_reserve(uuid, uuid, numeric, date, uuid, text),
  accounting.discontinue_hedge(uuid, uuid, date, text, boolean, uuid), accounting.hedges_overview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.designate_hedge(uuid, text, text, text, text, uuid, numeric, text, date, uuid),
  accounting.remeasure_hedge(uuid, uuid, date, numeric, numeric, text),
  accounting.reclassify_hedge_reserve(uuid, uuid, numeric, date, uuid, text),
  accounting.discontinue_hedge(uuid, uuid, date, text, boolean, uuid), accounting.hedges_overview(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
