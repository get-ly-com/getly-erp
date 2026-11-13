-- Run after supabase-migration-086.
-- IAS 38 intangible assets.
--   Acquisition: Dr 1800 Intangible Assets / Cr bank (or a chosen account).
--   Development costs (IAS 38.57): capitalised only when all six criteria are met, otherwise
--   expensed Dr 6190 Research Expense.
--   Amortisation (run_amortisation): monthly straight-line, Dr 6180 / Cr 1890. Indefinite-life assets
--   are not amortised but must be tested for impairment every year.
--   Impairment: Dr 6160 Impairment Losses / Cr 1890. Disposal: gain or loss to 7000.
-- Separate from accounting.fixed_assets. Everything posts through accounting.insert_entry.

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, a.code, a.name, a.type, true, false FROM public.tenants t
CROSS JOIN (VALUES
  ('1800', 'Intangible Assets', 'asset'),
  ('1890', 'Accumulated Amortisation', 'asset'),
  ('6180', 'Amortisation Expense', 'expense'),
  ('6190', 'Research Expense', 'expense'),
  ('6160', 'Impairment Losses', 'expense'),
  ('7000', 'Gain or Loss on Disposal', 'expense')
) a(code, name, type)
ON CONFLICT (tenant_id, code) DO NOTHING;

CREATE OR REPLACE FUNCTION accounting.intangible_accounts(p_tenant uuid)
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a.code, a.name, a.type, true, false FROM (VALUES
    ('1800', 'Intangible Assets', 'asset'),
    ('1890', 'Accumulated Amortisation', 'asset'),
    ('6180', 'Amortisation Expense', 'expense'),
    ('6190', 'Research Expense', 'expense'),
    ('6160', 'Impairment Losses', 'expense'),
    ('7000', 'Gain or Loss on Disposal', 'expense')
  ) a(code, name, type)
  ON CONFLICT (tenant_id, code) DO NOTHING;
$function$;

CREATE TABLE accounting.intangibles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  kind TEXT NOT NULL CHECK (kind IN ('software', 'licence', 'patent', 'trademark', 'development', 'customer_list', 'other')),
  cost NUMERIC(14, 2) NOT NULL CHECK (cost > 0 AND cost < 1e12),
  residual NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (residual >= 0),
  life_months INTEGER CHECK (life_months BETWEEN 1 AND 1200),   -- NULL = indefinite life, not amortised
  start_date DATE NOT NULL,
  method TEXT NOT NULL DEFAULT 'straight_line' CHECK (method = 'straight_line'),
  credit_account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  criteria JSONB,                                                -- IAS 38.57 checklist for development costs
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'expensed', 'disposed')),
  last_tested DATE,
  disposed_on DATE,
  proceeds NUMERIC(14, 2),
  note TEXT CHECK (length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  CHECK (residual < cost)
);
CREATE INDEX idx_intangibles_tenant ON accounting.intangibles (tenant_id);

CREATE TABLE accounting.intangible_amortisation (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  intangible_id UUID NOT NULL REFERENCES accounting.intangibles(id) ON DELETE CASCADE,
  period_no INTEGER NOT NULL,
  period_end DATE NOT NULL,
  amount NUMERIC(14, 2) NOT NULL,
  entry_id UUID REFERENCES accounting.journal_entries(id),
  UNIQUE (intangible_id, period_no)
);

CREATE TABLE accounting.intangible_impairments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  intangible_id UUID NOT NULL REFERENCES accounting.intangibles(id) ON DELETE CASCADE,
  test_date DATE NOT NULL,
  carrying NUMERIC(14, 2) NOT NULL,
  recoverable NUMERIC(14, 2) NOT NULL,
  loss NUMERIC(14, 2) NOT NULL,
  note TEXT CHECK (length(note) <= 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_at TIMESTAMP DEFAULT now()
);

ALTER TABLE accounting.intangibles ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.intangible_amortisation ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.intangible_impairments ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.intangibles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.intangible_amortisation FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.intangible_impairments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.intangibles, accounting.intangible_amortisation, accounting.intangible_impairments TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.intangibles
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- Accumulated amortisation and impairment for one asset
CREATE FUNCTION accounting.intangible_written_down(p_id uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce((SELECT sum(amount) FROM accounting.intangible_amortisation WHERE intangible_id = p_id AND entry_id IS NOT NULL), 0)
       + coalesce((SELECT sum(loss) FROM accounting.intangible_impairments WHERE intangible_id = p_id), 0);
$function$;

CREATE FUNCTION accounting.create_intangible(p_tenant uuid, p_name text, p_kind text, p_cost numeric, p_residual numeric,
  p_life_months integer, p_start date, p_credit_account uuid, p_criteria jsonb, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  v_capitalise BOOLEAN := true;
  v_cost NUMERIC := round(coalesce(p_cost, 0), 2);
  k TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_name IS NULL OR length(trim(p_name)) = 0 THEN
    RAISE EXCEPTION 'Give the intangible asset a name';
  END IF;
  IF p_kind IS NULL OR p_kind NOT IN ('software', 'licence', 'patent', 'trademark', 'development', 'customer_list', 'other') THEN
    RAISE EXCEPTION 'Choose what kind of intangible this is';
  END IF;
  IF v_cost <= 0 THEN
    RAISE EXCEPTION 'The cost must be more than zero';
  END IF;
  IF coalesce(p_residual, 0) < 0 OR coalesce(p_residual, 0) >= v_cost THEN
    RAISE EXCEPTION 'The residual value must be at least zero and less than the cost';
  END IF;
  IF p_life_months IS NOT NULL AND (p_life_months < 1 OR p_life_months > 1200) THEN
    RAISE EXCEPTION 'The useful life must be between 1 and 1200 months, or indefinite';
  END IF;
  IF p_start IS NULL THEN
    RAISE EXCEPTION 'Choose the date it was acquired or became available for use';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_credit_account AND tenant_id = p_tenant AND is_active
      AND code NOT IN ('1800', '1890')) THEN
    RAISE EXCEPTION 'Choose the account it was paid from';
  END IF;
  PERFORM accounting.intangible_accounts(p_tenant);

  IF p_kind = 'development' THEN
    FOREACH k IN ARRAY ARRAY['technical_feasibility', 'intention', 'ability', 'future_benefits', 'resources', 'measurement'] LOOP
      IF coalesce((p_criteria->>k)::boolean, false) IS NOT TRUE THEN
        v_capitalise := false;
      END IF;
    END LOOP;
  END IF;

  INSERT INTO accounting.intangibles (tenant_id, name, kind, cost, residual, life_months, start_date, credit_account_id,
      criteria, status, note, created_by)
    VALUES (p_tenant, trim(p_name), p_kind, v_cost, round(coalesce(p_residual, 0), 2), p_life_months, p_start, p_credit_account,
      CASE WHEN p_kind = 'development' THEN p_criteria END, CASE WHEN v_capitalise THEN 'active' ELSE 'expensed' END,
      nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;

  IF v_capitalise THEN
    PERFORM accounting.insert_entry(p_tenant, p_start, 'Intangible acquired: ' || trim(p_name), 'intangible', v_id, NULL,
      jsonb_build_array(
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1800'), 'debit', v_cost),
        jsonb_build_object('account_id', p_credit_account, 'credit', v_cost)));
  ELSE
    PERFORM accounting.insert_entry(p_tenant, p_start, 'Development costs expensed (IAS 38.57 not met): ' || trim(p_name),
      'intangible', v_id, NULL,
      jsonb_build_array(
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6190'), 'debit', v_cost),
        jsonb_build_object('account_id', p_credit_account, 'credit', v_cost)));
  END IF;
  RETURN v_id;
END;
$function$;

-- Posts every unposted month of one asset ending on or before p_through. Straight-line on what is left
-- (cost - residual - amortisation - impairment) over the months left, so the final month takes the rounding.
CREATE FUNCTION accounting.amortise_intangible(p_tenant uuid, p_id uuid, p_through date)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  a RECORD;
  v_no INTEGER;
  v_end DATE;
  v_left NUMERIC;
  v_amt NUMERIC;
  v_entry UUID;
  n INTEGER := 0;
BEGIN
  SELECT * INTO a FROM accounting.intangibles WHERE id = p_id AND tenant_id = p_tenant AND status = 'active' FOR UPDATE;
  IF NOT FOUND OR a.life_months IS NULL THEN
    RETURN 0;
  END IF;
  LOOP
    SELECT coalesce(max(period_no), 0) + 1 INTO v_no FROM accounting.intangible_amortisation WHERE intangible_id = p_id;
    EXIT WHEN v_no > a.life_months;
    v_end := ((a.start_date + make_interval(months => v_no))::date - 1);
    EXIT WHEN v_end > p_through;
    v_left := a.cost - a.residual - accounting.intangible_written_down(p_id);
    v_amt := CASE WHEN v_no = a.life_months THEN v_left
      ELSE greatest(trunc(v_left / (a.life_months - v_no + 1), 2), 0) END;   -- truncate so the final month takes the rounding
    v_entry := NULL;
    IF v_amt > 0 THEN
      v_entry := accounting.insert_entry(p_tenant, v_end, 'Amortisation ' || to_char(v_end, 'Mon YYYY') || ': ' || a.name,
        'amortisation', p_id, NULL, jsonb_build_array(
          jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6180'), 'debit', v_amt),
          jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1890'), 'credit', v_amt)));
      n := n + 1;
    END IF;
    INSERT INTO accounting.intangible_amortisation (tenant_id, intangible_id, period_no, period_end, amount, entry_id)
      VALUES (p_tenant, p_id, v_no, v_end, greatest(v_amt, 0), v_entry);   -- a zero month (fully impaired) has no entry
  END LOOP;
  RETURN n;
END;
$function$;

CREATE FUNCTION accounting.run_amortisation(p_tenant uuid, p_through date)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  r RECORD;
  n INTEGER := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_through IS NULL OR p_through > current_date THEN
    RAISE EXCEPTION 'Choose a date up to today';
  END IF;
  PERFORM accounting.intangible_accounts(p_tenant);
  FOR r IN SELECT id FROM accounting.intangibles WHERE tenant_id = p_tenant AND status = 'active' AND life_months IS NOT NULL
      ORDER BY start_date LOOP
    n := n + accounting.amortise_intangible(p_tenant, r.id, p_through);
  END LOOP;
  RETURN n;
END;
$function$;

-- IAS 36 test for an intangible: loss = carrying amount - recoverable amount, if positive.
CREATE FUNCTION accounting.test_intangible(p_tenant uuid, p_id uuid, p_date date, p_recoverable numeric, p_note text)
 RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  a RECORD;
  v_carrying NUMERIC;
  v_loss NUMERIC;
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO a FROM accounting.intangibles WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Intangible asset not found';
  END IF;
  IF a.status <> 'active' THEN
    RAISE EXCEPTION 'Only intangibles still held can be tested for impairment';
  END IF;
  IF p_date IS NULL OR p_date < a.start_date OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a test date between the acquisition date and today';
  END IF;
  IF p_recoverable IS NULL OR p_recoverable < 0 THEN
    RAISE EXCEPTION 'Enter the recoverable amount (the higher of fair value less costs of disposal and value in use)';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.intangible_amortisation WHERE intangible_id = p_id AND period_end > p_date AND entry_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Amortisation is already posted after this date; test at a later date';
  END IF;
  PERFORM accounting.amortise_intangible(p_tenant, p_id, p_date);
  v_carrying := a.cost - accounting.intangible_written_down(p_id);
  v_loss := greatest(v_carrying - round(p_recoverable, 2), 0);
  IF v_loss > 0 THEN
    PERFORM accounting.intangible_accounts(p_tenant);
    v_entry := accounting.insert_entry(p_tenant, p_date, 'Impairment: ' || a.name, 'impairment', p_id, NULL, jsonb_build_array(
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6160'), 'debit', v_loss),
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1890'), 'credit', v_loss)));
  END IF;
  INSERT INTO accounting.intangible_impairments (tenant_id, intangible_id, test_date, carrying, recoverable, loss, note, entry_id)
    VALUES (p_tenant, p_id, p_date, v_carrying, round(p_recoverable, 2), v_loss, nullif(trim(p_note), ''), v_entry);
  UPDATE accounting.intangibles SET last_tested = greatest(coalesce(last_tested, p_date), p_date) WHERE id = p_id;
  RETURN v_loss;
END;
$function$;

-- Disposal: amortise up to the date, then derecognise; gain or loss to 7000.
CREATE FUNCTION accounting.dispose_intangible(p_tenant uuid, p_id uuid, p_date date, p_proceeds numeric, p_cash_account uuid)
 RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  a RECORD;
  v_down NUMERIC;
  v_proceeds NUMERIC := round(coalesce(p_proceeds, 0), 2);
  v_gain NUMERIC;
  v_lines JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO a FROM accounting.intangibles WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Intangible asset not found';
  END IF;
  IF a.status <> 'active' THEN
    RAISE EXCEPTION 'This intangible is not held any more';
  END IF;
  IF p_date IS NULL OR p_date < a.start_date OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a disposal date between the acquisition date and today';
  END IF;
  IF v_proceeds < 0 THEN
    RAISE EXCEPTION 'Proceeds can''t be negative';
  END IF;
  IF v_proceeds > 0 AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_cash_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank account the proceeds went to';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.intangible_amortisation WHERE intangible_id = p_id AND period_end > p_date AND entry_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Amortisation is already posted after this date; choose a later disposal date';
  END IF;
  PERFORM accounting.intangible_accounts(p_tenant);
  PERFORM accounting.amortise_intangible(p_tenant, p_id, p_date);
  v_down := accounting.intangible_written_down(p_id);
  v_gain := v_proceeds - (a.cost - v_down);

  v_lines := jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1800'), 'credit', a.cost));
  IF v_down > 0 THEN
    v_lines := v_lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1890'), 'debit', v_down);
  END IF;
  IF v_proceeds > 0 THEN
    v_lines := v_lines || jsonb_build_object('account_id', p_cash_account, 'debit', v_proceeds);
  END IF;
  IF v_gain > 0 THEN
    v_lines := v_lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7000'), 'credit', v_gain);
  ELSIF v_gain < 0 THEN
    v_lines := v_lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7000'), 'debit', -v_gain);
  END IF;
  PERFORM accounting.insert_entry(p_tenant, p_date, 'Intangible disposed: ' || a.name, 'intangible', p_id, NULL, v_lines);
  UPDATE accounting.intangibles SET status = 'disposed', disposed_on = p_date, proceeds = v_proceeds WHERE id = p_id;
  RETURN v_gain;
END;
$function$;

-- An intangible entered by mistake can be removed until anything else is posted against it.
CREATE FUNCTION accounting.delete_intangible(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.intangibles WHERE id = p_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Intangible asset not found';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.intangible_amortisation WHERE intangible_id = p_id AND entry_id IS NOT NULL)
     OR EXISTS (SELECT 1 FROM accounting.intangible_impairments WHERE intangible_id = p_id)
     OR EXISTS (SELECT 1 FROM accounting.intangibles WHERE id = p_id AND status = 'disposed') THEN
    RAISE EXCEPTION 'This intangible already has amortisation, impairment or a disposal posted, so it can''t be deleted';
  END IF;
  PERFORM accounting.sync_entry(p_tenant, 'intangible', p_id, current_date, NULL, NULL);
  DELETE FROM accounting.intangibles WHERE id = p_id AND tenant_id = p_tenant;
END;
$function$;

CREATE FUNCTION accounting.intangibles_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'intangibles', coalesce((SELECT jsonb_agg(x ORDER BY x->>'status', x->>'start_date' DESC) FROM (
      SELECT jsonb_build_object(
        'id', i.id, 'name', i.name, 'kind', i.kind, 'cost', i.cost, 'residual', i.residual, 'life_months', i.life_months,
        'start_date', i.start_date, 'method', i.method, 'status', i.status, 'criteria', i.criteria, 'note', i.note,
        'last_tested', i.last_tested, 'disposed_on', i.disposed_on, 'proceeds', i.proceeds,
        'end_date', CASE WHEN i.life_months IS NOT NULL THEN ((i.start_date + make_interval(months => i.life_months))::date - 1) END,
        'amortised', coalesce((SELECT sum(m.amount) FROM accounting.intangible_amortisation m WHERE m.intangible_id = i.id AND m.entry_id IS NOT NULL), 0),
        'impaired', coalesce((SELECT sum(g.loss) FROM accounting.intangible_impairments g WHERE g.intangible_id = i.id), 0),
        'carrying', CASE WHEN i.status = 'active' THEN i.cost - accounting.intangible_written_down(i.id) ELSE 0 END,
        'months_posted', (SELECT count(*) FROM accounting.intangible_amortisation m WHERE m.intangible_id = i.id),
        'months_due', CASE WHEN i.status = 'active' AND i.life_months IS NOT NULL THEN greatest(0, least(i.life_months,
            (SELECT count(*) FROM generate_series(1, i.life_months) s
              WHERE ((i.start_date + make_interval(months => s))::date - 1) <= current_date))
          - (SELECT count(*) FROM accounting.intangible_amortisation m WHERE m.intangible_id = i.id)) ELSE 0 END,
        'test_due', i.status = 'active' AND i.life_months IS NULL
          AND (i.last_tested IS NULL OR i.last_tested <= (current_date - interval '1 year')::date),
        'tests', coalesce((SELECT jsonb_agg(jsonb_build_object('date', g.test_date, 'carrying', g.carrying,
            'recoverable', g.recoverable, 'loss', g.loss) ORDER BY g.test_date) FROM accounting.intangible_impairments g
            WHERE g.intangible_id = i.id), '[]')
      ) x FROM accounting.intangibles i WHERE i.tenant_id = p_tenant) q), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'credit_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY NOT a.is_cash, a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_active AND a.code NOT IN ('1800', '1890')
        AND (a.is_cash OR a.type IN ('liability', 'equity'))), '[]')
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.intangible_accounts(uuid), accounting.intangible_written_down(uuid),
  accounting.amortise_intangible(uuid, uuid, date)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.create_intangible(uuid, text, text, numeric, numeric, integer, date, uuid, jsonb, text),
  accounting.run_amortisation(uuid, date), accounting.test_intangible(uuid, uuid, date, numeric, text),
  accounting.dispose_intangible(uuid, uuid, date, numeric, uuid), accounting.delete_intangible(uuid, uuid),
  accounting.intangibles_overview(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.create_intangible(uuid, text, text, numeric, numeric, integer, date, uuid, jsonb, text),
  accounting.run_amortisation(uuid, date), accounting.test_intangible(uuid, uuid, date, numeric, text),
  accounting.dispose_intangible(uuid, uuid, date, numeric, uuid), accounting.delete_intangible(uuid, uuid),
  accounting.intangibles_overview(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
