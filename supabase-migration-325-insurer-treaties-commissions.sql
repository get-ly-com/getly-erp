-- 325: Insurers (pack insurer): reinsurance treaties with bordereaux, and broker/agent commission statements. Run after 192b.
-- Treaties cover policies that have no reinsurance share of their own (policy share 0), whose cover starts inside the
-- treaty period and whose product line the treaty covers (empty list = all lines).
--   quota share   ceded share = treaty share %
--   surplus       ceded share = min(max(sum insured - retention, 0), lines x retention) / sum insured
--   excess of loss  premium = treaty rate % of gross premium; each paid claim recovers min(max(paid - retention, 0), limit)
-- A bordereau for a period lists the premium instalments invoiced and the claims paid in it (each item once per treaty):
--   ceded premium   Dr 5311 Reinsurance Premium Ceded / Cr 2391 Due to Reinsurers
--   commission      Dr 2391 / Cr 4311 Reinsurance Commission Income
--   recoveries      Dr 1241 Reinsurance Recoverable / Cr 5301 Claims Expense
-- Settling nets it all through the bank (Dr 2391, Cr 1241, the difference to or from the bank).
-- Commissions: a broker or agent is set on a policy with a rate. A statement for a period lists the premium instalments
-- invoiced in it (each once): Dr 5321 Commission Expense / Cr 2392 Commission Payable; paying it Dr 2392 / Cr bank.

CREATE TABLE accounting.ins_treaties (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  reinsurer text NOT NULL CHECK (length(btrim(reinsurer)) BETWEEN 1 AND 160),
  kind text NOT NULL CHECK (kind IN ('quota_share', 'surplus', 'xol')),
  share numeric NOT NULL DEFAULT 0 CHECK (share BETWEEN 0 AND 100),          -- QS share, or XoL rate on premium
  retention numeric NOT NULL DEFAULT 0 CHECK (retention >= 0),
  lines numeric NOT NULL DEFAULT 0 CHECK (lines >= 0),                      -- surplus capacity in lines of retention
  limit_amount numeric CHECK (limit_amount >= 0),                           -- XoL limit per claim
  commission_pct numeric NOT NULL DEFAULT 0 CHECK (commission_pct BETWEEN 0 AND 100),
  starts_on date NOT NULL,
  ends_on date NOT NULL,
  product_lines text[] NOT NULL DEFAULT '{}',
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on)
);

CREATE TABLE accounting.ins_bordereaux (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  treaty_id uuid NOT NULL REFERENCES accounting.ins_treaties(id),
  period_from date NOT NULL,
  period_to date NOT NULL,
  premium numeric NOT NULL, commission numeric NOT NULL, claims numeric NOT NULL, balance numeric NOT NULL,
  lines jsonb NOT NULL,
  status text NOT NULL DEFAULT 'posted' CHECK (status IN ('posted', 'settled')),
  entry_id uuid REFERENCES accounting.journal_entries(id),
  settle_entry_id uuid REFERENCES accounting.journal_entries(id),
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.ins_bordereau_items (
  bordereau_id uuid NOT NULL REFERENCES accounting.ins_bordereaux(id) ON DELETE CASCADE,
  treaty_id uuid NOT NULL,
  kind text NOT NULL CHECK (kind IN ('premium', 'claim')),
  ref text NOT NULL,
  PRIMARY KEY (treaty_id, kind, ref)
);

CREATE TABLE accounting.ins_intermediaries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 160),
  kind text NOT NULL DEFAULT 'broker' CHECK (kind IN ('broker', 'agent')),
  email text CHECK (email IS NULL OR email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  licence text CHECK (length(licence) <= 80),
  default_rate numeric NOT NULL DEFAULT 10 CHECK (default_rate BETWEEN 0 AND 100),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

ALTER TABLE accounting.ins_policies ADD COLUMN IF NOT EXISTS intermediary_id uuid REFERENCES accounting.ins_intermediaries(id);
ALTER TABLE accounting.ins_policies ADD COLUMN IF NOT EXISTS commission_rate numeric CHECK (commission_rate BETWEEN 0 AND 100);

CREATE TABLE accounting.ins_commission_statements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  intermediary_id uuid NOT NULL REFERENCES accounting.ins_intermediaries(id),
  period_from date NOT NULL,
  period_to date NOT NULL,
  lines jsonb NOT NULL,
  total numeric NOT NULL,
  status text NOT NULL DEFAULT 'posted' CHECK (status IN ('posted', 'paid')),
  entry_id uuid REFERENCES accounting.journal_entries(id),
  pay_entry_id uuid REFERENCES accounting.journal_entries(id),
  paid_on date,
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.ins_commission_items (
  statement_id uuid NOT NULL REFERENCES accounting.ins_commission_statements(id) ON DELETE CASCADE,
  policy_id uuid NOT NULL,
  n int NOT NULL,
  PRIMARY KEY (policy_id, n)
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['ins_treaties', 'ins_bordereaux', 'ins_intermediaries', 'ins_commission_statements'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
  FOREACH t IN ARRAY ARRAY['ins_bordereau_items', 'ins_commission_items'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- Treaties ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.save_treaty(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid; v_kind text := p_data->>'kind';
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'name', '')) = '' OR btrim(coalesce(p_data->>'reinsurer', '')) = '' THEN RAISE EXCEPTION 'Enter the treaty name and the reinsurer'; END IF;
  IF coalesce(v_kind, '') NOT IN ('quota_share', 'surplus', 'xol') THEN RAISE EXCEPTION 'Choose quota share, surplus or excess of loss'; END IF;
  IF nullif(p_data->>'starts_on', '') IS NULL OR nullif(p_data->>'ends_on', '') IS NULL THEN RAISE EXCEPTION 'Enter the treaty period'; END IF;
  IF v_kind = 'quota_share' AND coalesce(nullif(p_data->>'share', '')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Enter the share ceded'; END IF;
  IF v_kind = 'surplus' AND (coalesce(nullif(p_data->>'retention', '')::numeric, 0) <= 0 OR coalesce(nullif(p_data->>'lines', '')::numeric, 0) <= 0) THEN
    RAISE EXCEPTION 'Enter the retention and the number of lines';
  END IF;
  IF v_kind = 'xol' AND coalesce(nullif(p_data->>'retention', '')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Enter the retention (the part of each claim you keep)'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.ins_treaties (tenant_id, name, reinsurer, kind, share, retention, lines, limit_amount, commission_pct, starts_on, ends_on, product_lines)
    VALUES (p_tenant, btrim(left(p_data->>'name', 120)), btrim(left(p_data->>'reinsurer', 160)), v_kind, coalesce(nullif(p_data->>'share', '')::numeric, 0),
      coalesce(nullif(p_data->>'retention', '')::numeric, 0), coalesce(nullif(p_data->>'lines', '')::numeric, 0), nullif(p_data->>'limit_amount', '')::numeric,
      coalesce(nullif(p_data->>'commission_pct', '')::numeric, 0), (p_data->>'starts_on')::date, (p_data->>'ends_on')::date,
      coalesce((SELECT array_agg(btrim(x)) FROM jsonb_array_elements_text(coalesce(p_data->'product_lines', '[]')) x WHERE btrim(x) <> ''), '{}'))
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.ins_treaties SET name = btrim(left(p_data->>'name', 120)), reinsurer = btrim(left(p_data->>'reinsurer', 160)),
      commission_pct = coalesce(nullif(p_data->>'commission_pct', '')::numeric, commission_pct), ends_on = (p_data->>'ends_on')::date,
      active = coalesce((p_data->>'active')::boolean, active)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Treaty not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- Works out (and with p_post, posts) the bordereau for one treaty and period
CREATE OR REPLACE FUNCTION accounting.treaty_bordereau(p_tenant uuid, p_treaty uuid, p_from date, p_to date, p_post boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE t accounting.ins_treaties; prem jsonb; clm jsonb; v_prem numeric; v_comm numeric; v_clm numeric; v_id uuid; v_entry uuid; lines jsonb := '[]';
BEGIN
  IF p_post THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF;
  SELECT * INTO t FROM accounting.ins_treaties WHERE id = p_treaty AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Treaty not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose the bordereau period'; END IF;
  IF p_post AND p_to > current_date THEN RAISE EXCEPTION 'The period cannot end in the future'; END IF;
  IF p_post THEN PERFORM pg_advisory_xact_lock(hashtextextended(p_treaty::text, 32501)); END IF;
  WITH pol AS (
    SELECT p.*, pr.line,
      CASE t.kind WHEN 'quota_share' THEN t.share / 100
                  WHEN 'surplus' THEN least(greatest(p.sum_insured - t.retention, 0), t.lines * t.retention) / p.sum_insured
                  ELSE t.share / 100 END AS ceded_share
    FROM accounting.ins_policies p JOIN accounting.ins_products pr ON pr.id = p.product_id
    WHERE p.tenant_id = p_tenant AND p.reinsurance_share = 0 AND p.start_date BETWEEN t.starts_on AND t.ends_on
      AND (cardinality(t.product_lines) = 0 OR pr.line = ANY (t.product_lines)))
  SELECT coalesce(jsonb_agg(jsonb_build_object('ref', s.policy_id || ':' || s.n, 'policy', pol.number, 'line', pol.line, 'instalment', s.n, 'invoice', i.invoice_number,
      'invoice_date', i.invoice_date, 'sum_insured', pol.sum_insured, 'gross', s.amount, 'share', round(pol.ceded_share * 100, 4),
      'ceded', round(s.amount * pol.ceded_share, 2)) ORDER BY i.invoice_date, pol.number, s.n), '[]')
    INTO prem
    FROM accounting.ins_premium_schedule s JOIN pol ON pol.id = s.policy_id JOIN accounting.invoices i ON i.id = s.invoice_id
    WHERE NOT s.cancelled AND i.invoice_date BETWEEN p_from AND p_to AND pol.ceded_share > 0
      AND NOT EXISTS (SELECT 1 FROM accounting.ins_bordereau_items b WHERE b.treaty_id = t.id AND b.kind = 'premium' AND b.ref = s.policy_id || ':' || s.n);
  WITH pol AS (
    SELECT p.*, CASE t.kind WHEN 'quota_share' THEN t.share / 100
                  WHEN 'surplus' THEN least(greatest(p.sum_insured - t.retention, 0), t.lines * t.retention) / p.sum_insured ELSE NULL END AS ceded_share
    FROM accounting.ins_policies p JOIN accounting.ins_products pr ON pr.id = p.product_id
    WHERE p.tenant_id = p_tenant AND p.reinsurance_share = 0 AND p.start_date BETWEEN t.starts_on AND t.ends_on
      AND (cardinality(t.product_lines) = 0 OR pr.line = ANY (t.product_lines)))
  SELECT coalesce(jsonb_agg(z ORDER BY z->>'paid_on'), '[]') INTO clm FROM (
    SELECT jsonb_build_object('ref', k.id::text, 'claim', k.number, 'policy', pol.number, 'paid_on', k.paid_on, 'paid', k.paid_amount,
      'recovery', CASE WHEN t.kind = 'xol' THEN round(least(greatest(k.paid_amount - t.retention, 0), coalesce(t.limit_amount, k.paid_amount)), 2)
                       ELSE round(k.paid_amount * pol.ceded_share, 2) END) z
    FROM accounting.ins_claims k JOIN pol ON pol.id = k.policy_id
    WHERE k.status = 'paid' AND k.paid_on BETWEEN p_from AND p_to
      AND NOT EXISTS (SELECT 1 FROM accounting.ins_bordereau_items b WHERE b.treaty_id = t.id AND b.kind = 'claim' AND b.ref = k.id::text)) q
  WHERE (z->>'recovery')::numeric > 0;
  SELECT coalesce(sum((x->>'ceded')::numeric), 0) INTO v_prem FROM jsonb_array_elements(prem) x;
  SELECT coalesce(sum((x->>'recovery')::numeric), 0) INTO v_clm FROM jsonb_array_elements(clm) x;
  v_comm := round(v_prem * t.commission_pct / 100, 2);
  IF NOT p_post THEN
    RETURN jsonb_build_object('treaty', t.name, 'reinsurer', t.reinsurer, 'kind', t.kind, 'period_from', p_from, 'period_to', p_to,
      'premium_lines', prem, 'claim_lines', clm, 'premium', v_prem, 'commission', v_comm, 'claims', v_clm, 'balance', v_prem - v_comm - v_clm);
  END IF;
  IF v_prem = 0 AND v_clm = 0 THEN RAISE EXCEPTION 'Nothing to cede in that period'; END IF;
  INSERT INTO accounting.ins_bordereaux (tenant_id, treaty_id, period_from, period_to, premium, commission, claims, balance, lines)
    VALUES (p_tenant, t.id, p_from, p_to, v_prem, v_comm, v_clm, v_prem - v_comm - v_clm, jsonb_build_object('premium', prem, 'claims', clm)) RETURNING id INTO v_id;
  INSERT INTO accounting.ins_bordereau_items (bordereau_id, treaty_id, kind, ref)
    SELECT v_id, t.id, 'premium', x->>'ref' FROM jsonb_array_elements(prem) x UNION ALL SELECT v_id, t.id, 'claim', x->>'ref' FROM jsonb_array_elements(clm) x;
  IF v_prem > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('account_id', accounting.fin_account(p_tenant, '5311'), 'debit', v_prem),
    jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2391'), 'credit', v_prem)); END IF;
  IF v_comm > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2391'), 'debit', v_comm),
    jsonb_build_object('account_id', accounting.ind_account(p_tenant, '4311', 'Reinsurance Commission Income', 'revenue'), 'credit', v_comm)); END IF;
  IF v_clm > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('account_id', accounting.fin_account(p_tenant, '1241'), 'debit', v_clm),
    jsonb_build_object('account_id', accounting.fin_account(p_tenant, '5301'), 'credit', v_clm)); END IF;
  v_entry := accounting.insert_entry(p_tenant, p_to, left('Bordereau ' || t.name || ' ' || to_char(p_from, 'DD Mon YYYY') || ' to ' || to_char(p_to, 'DD Mon YYYY'), 300), 'manual', NULL, NULL, lines);
  UPDATE accounting.ins_bordereaux SET entry_id = v_entry WHERE id = v_id;
  RETURN jsonb_build_object('id', v_id, 'premium', v_prem, 'commission', v_comm, 'claims', v_clm, 'balance', v_prem - v_comm - v_clm);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.settle_bordereau(p_tenant uuid, p_id uuid, p_bank uuid, p_date date)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE b accounting.ins_bordereaux; t accounting.ins_treaties; lines jsonb := '[]'; v_due numeric; v_entry uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.check_cash_account(p_tenant, p_bank);
  SELECT * INTO b FROM accounting.ins_bordereaux WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR b.status <> 'posted' THEN RAISE EXCEPTION 'Only open bordereaux can be settled'; END IF;
  SELECT * INTO t FROM accounting.ins_treaties WHERE id = b.treaty_id;
  v_due := b.premium - b.commission;
  IF v_due > 0 THEN lines := lines || jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2391'), 'debit', v_due); END IF;
  IF b.claims > 0 THEN lines := lines || jsonb_build_object('account_id', accounting.fin_account(p_tenant, '1241'), 'credit', b.claims); END IF;
  IF b.balance > 0 THEN lines := lines || jsonb_build_object('account_id', p_bank, 'credit', b.balance);
  ELSIF b.balance < 0 THEN lines := lines || jsonb_build_object('account_id', p_bank, 'debit', -b.balance); END IF;
  v_entry := accounting.insert_entry(p_tenant, coalesce(p_date, current_date), left('Settled bordereau with ' || t.reinsurer, 300), 'manual', NULL, NULL, lines);
  UPDATE accounting.ins_bordereaux SET status = 'settled', settle_entry_id = v_entry WHERE id = b.id;
END;
$$;

-- Commissions ------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.save_intermediary(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Enter the broker or agent name'; END IF;
  IF coalesce(nullif(p_data->>'default_rate', '')::numeric, 0) NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'The commission rate must be 0 to 100 percent'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.ins_intermediaries (tenant_id, name, kind, email, licence, default_rate)
      VALUES (p_tenant, btrim(left(p_data->>'name', 160)), coalesce(nullif(p_data->>'kind', ''), 'broker'), nullif(lower(btrim(p_data->>'email')), ''),
        nullif(btrim(left(p_data->>'licence', 80)), ''), coalesce(nullif(p_data->>'default_rate', '')::numeric, 10)) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.ins_intermediaries SET name = btrim(left(p_data->>'name', 160)), kind = coalesce(nullif(p_data->>'kind', ''), kind),
      email = nullif(lower(btrim(p_data->>'email')), ''), licence = nullif(btrim(left(p_data->>'licence', 80)), ''),
      default_rate = coalesce(nullif(p_data->>'default_rate', '')::numeric, default_rate), active = coalesce((p_data->>'active')::boolean, active)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.set_policy_intermediary(p_tenant uuid, p_policy uuid, p_intermediary uuid, p_rate numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_rate numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_intermediary IS NOT NULL THEN
    SELECT coalesce(p_rate, default_rate) INTO v_rate FROM accounting.ins_intermediaries WHERE id = p_intermediary AND tenant_id = p_tenant;
    IF v_rate IS NULL THEN RAISE EXCEPTION 'Broker or agent not found'; END IF;
    IF v_rate < 0 OR v_rate > 100 THEN RAISE EXCEPTION 'The commission rate must be 0 to 100 percent'; END IF;
  END IF;
  UPDATE accounting.ins_policies SET intermediary_id = p_intermediary, commission_rate = v_rate WHERE id = p_policy AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Policy not found'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.commission_statement(p_tenant uuid, p_intermediary uuid, p_from date, p_to date, p_post boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE m accounting.ins_intermediaries; lines jsonb; v_total numeric; v_id uuid; v_entry uuid;
BEGIN
  IF p_post THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF;
  SELECT * INTO m FROM accounting.ins_intermediaries WHERE id = p_intermediary AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Broker or agent not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose the statement period'; END IF;
  IF p_post THEN PERFORM pg_advisory_xact_lock(hashtextextended(p_intermediary::text, 32502)); END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('policy_id', p.id, 'policy', p.number, 'insured', c.name, 'n', s.n, 'invoice', i.invoice_number, 'invoice_date', i.invoice_date,
      'premium', s.amount, 'rate', p.commission_rate, 'commission', round(s.amount * p.commission_rate / 100, 2)) ORDER BY i.invoice_date, p.number, s.n), '[]')
    INTO lines
    FROM accounting.ins_premium_schedule s JOIN accounting.ins_policies p ON p.id = s.policy_id JOIN accounting.invoices i ON i.id = s.invoice_id
    JOIN crm.contacts c ON c.id = p.contact_id
    WHERE p.tenant_id = p_tenant AND p.intermediary_id = m.id AND NOT s.cancelled AND i.invoice_date BETWEEN p_from AND p_to
      AND NOT EXISTS (SELECT 1 FROM accounting.ins_commission_items x WHERE x.policy_id = s.policy_id AND x.n = s.n);
  SELECT coalesce(sum((x->>'commission')::numeric), 0) INTO v_total FROM jsonb_array_elements(lines) x;
  IF NOT p_post THEN
    RETURN jsonb_build_object('intermediary', m.name, 'kind', m.kind, 'email', m.email, 'period_from', p_from, 'period_to', p_to, 'lines', lines, 'total', v_total);
  END IF;
  IF v_total <= 0 THEN RAISE EXCEPTION 'No commission earned in that period'; END IF;
  INSERT INTO accounting.ins_commission_statements (tenant_id, intermediary_id, period_from, period_to, lines, total)
    VALUES (p_tenant, m.id, p_from, p_to, lines, v_total) RETURNING id INTO v_id;
  INSERT INTO accounting.ins_commission_items (statement_id, policy_id, n) SELECT v_id, (x->>'policy_id')::uuid, (x->>'n')::int FROM jsonb_array_elements(lines) x;
  v_entry := accounting.insert_entry(p_tenant, p_to, left('Commission statement ' || m.name || ' ' || to_char(p_from, 'DD Mon YYYY') || ' to ' || to_char(p_to, 'DD Mon YYYY'), 300),
    'manual', NULL, NULL, jsonb_build_array(
      jsonb_build_object('account_id', accounting.ind_account(p_tenant, '5321', 'Commission Expense', 'expense'), 'debit', v_total),
      jsonb_build_object('account_id', accounting.ind_account(p_tenant, '2392', 'Commission Payable', 'liability'), 'credit', v_total)));
  UPDATE accounting.ins_commission_statements SET entry_id = v_entry WHERE id = v_id;
  RETURN jsonb_build_object('id', v_id, 'total', v_total, 'lines', jsonb_array_length(lines));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.pay_commission_statement(p_tenant uuid, p_id uuid, p_bank uuid, p_date date)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.ins_commission_statements; v_entry uuid; v_name text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.check_cash_account(p_tenant, p_bank);
  SELECT * INTO s FROM accounting.ins_commission_statements WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR s.status <> 'posted' THEN RAISE EXCEPTION 'Only unpaid statements can be paid'; END IF;
  SELECT name INTO v_name FROM accounting.ins_intermediaries WHERE id = s.intermediary_id;
  v_entry := accounting.insert_entry(p_tenant, coalesce(p_date, current_date), left('Commission paid to ' || v_name, 300), 'manual', NULL, NULL, jsonb_build_array(
    jsonb_build_object('account_id', accounting.ind_account(p_tenant, '2392', 'Commission Payable', 'liability'), 'debit', s.total),
    jsonb_build_object('account_id', p_bank, 'credit', s.total)));
  UPDATE accounting.ins_commission_statements SET status = 'paid', pay_entry_id = v_entry, paid_on = coalesce(p_date, current_date) WHERE id = s.id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.reinsurance_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'is_manager', accounting.fin_is_manager(p_tenant),
    'lines', coalesce((SELECT jsonb_agg(DISTINCT line) FROM accounting.ins_products WHERE tenant_id = p_tenant), '[]'),
    'banks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code) FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'treaties', coalesce((SELECT jsonb_agg(to_jsonb(t) - 'tenant_id' ORDER BY t.starts_on DESC, t.name) FROM accounting.ins_treaties t WHERE t.tenant_id = p_tenant), '[]'),
    'bordereaux', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'treaty', t.name, 'reinsurer', t.reinsurer, 'period_from', b.period_from, 'period_to', b.period_to,
        'premium', b.premium, 'commission', b.commission, 'claims', b.claims, 'balance', b.balance, 'status', b.status, 'lines', b.lines) ORDER BY b.created_at DESC)
      FROM accounting.ins_bordereaux b JOIN accounting.ins_treaties t ON t.id = b.treaty_id WHERE b.tenant_id = p_tenant), '[]'),
    'intermediaries', coalesce((SELECT jsonb_agg(to_jsonb(m) - 'tenant_id' ORDER BY m.name) FROM accounting.ins_intermediaries m WHERE m.tenant_id = p_tenant), '[]'),
    'policies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'number', p.number, 'insured', c.name, 'intermediary_id', p.intermediary_id, 'commission_rate', p.commission_rate) ORDER BY p.number DESC)
      FROM accounting.ins_policies p JOIN crm.contacts c ON c.id = p.contact_id WHERE p.tenant_id = p_tenant AND p.status = 'active'), '[]'),
    'statements', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'intermediary', m.name, 'email', m.email, 'period_from', s.period_from, 'period_to', s.period_to,
        'total', s.total, 'status', s.status, 'paid_on', s.paid_on, 'lines', s.lines) ORDER BY s.created_at DESC)
      FROM accounting.ins_commission_statements s JOIN accounting.ins_intermediaries m ON m.id = s.intermediary_id WHERE s.tenant_id = p_tenant), '[]'));
END;
$$;

DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['save_treaty(uuid,uuid,jsonb)', 'treaty_bordereau(uuid,uuid,date,date,boolean)', 'settle_bordereau(uuid,uuid,uuid,date)',
    'save_intermediary(uuid,uuid,jsonb)', 'set_policy_intermediary(uuid,uuid,uuid,numeric)', 'commission_statement(uuid,uuid,date,date,boolean)',
    'pay_commission_statement(uuid,uuid,uuid,date)', 'reinsurance_overview(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
