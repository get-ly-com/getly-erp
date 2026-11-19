-- Run after supabase-migration-101.
-- IFRS 10 / IFRS 3 / IAS 21 group consolidation worksheet.
--   Run from the parent company (accounting.group_parent). Any member of the parent can read it; owners and
--   admins of the parent can record acquisitions, impairment tests and consolidation adjustments.
--   Nothing is posted to any company's ledger. Group-level figures live in the tables below and in the
--   worksheet only (worksheet codes 1850 Goodwill and 3360 Foreign currency translation reserve).
--   Translation (IAS 21.39): assets and liabilities at the closing rate, profit and loss for the period at the
--   average rate, equity at the historical rate (rate at the later of the entry date and the acquisition
--   date), prior post-acquisition profits at the rate of their entry date. Each company's translation
--   difference goes to 3360. Rates come from accounting.group_rates (closing and average per currency).
--   Acquisitions (IFRS 3.32): goodwill = consideration + NCI - fair value of net assets acquired. NCI is
--   measured at its share of net assets (proportionate) or at fair value. A negative result is a bargain
--   purchase gain. Goodwill is held in the subsidiary's currency and translated at the closing rate
--   (IAS 21.47); it is not amortised, only reduced by recorded impairment tests (IAS 36).
--   Eliminations: the investment against the subsidiary's equity at acquisition, Due from / Due to group
--   companies (1300 / 2300) and intercompany charges (sales against purchases) for the period.
--   Fair value uplifts are not depreciated in the worksheet (enter a consolidation adjustment for that).

CREATE TABLE accounting.consolidation_acquisitions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subsidiary_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  acquisition_date DATE NOT NULL,
  consideration NUMERIC(16, 2) NOT NULL CHECK (consideration >= 0),       -- parent's currency
  fv_net_assets NUMERIC(16, 2) NOT NULL,                                   -- subsidiary's currency
  nci_method TEXT NOT NULL DEFAULT 'proportionate' CHECK (nci_method IN ('proportionate', 'fair_value')),
  nci_fair_value NUMERIC(16, 2) CHECK (nci_fair_value >= 0),               -- subsidiary's currency
  investment_code TEXT NOT NULL DEFAULT '1450',                            -- parent's account holding the investment
  fva_code TEXT NOT NULL DEFAULT '1500',                                   -- where the fair value uplift sits
  note TEXT CHECK (length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, subsidiary_id),
  CHECK (tenant_id <> subsidiary_id),
  CHECK (nci_method <> 'fair_value' OR nci_fair_value IS NOT NULL)
);

CREATE TABLE accounting.consolidation_impairments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  acquisition_id UUID NOT NULL REFERENCES accounting.consolidation_acquisitions(id) ON DELETE CASCADE,
  test_date DATE NOT NULL,
  cgu_carrying NUMERIC(16, 2) NOT NULL,        -- subsidiary's currency, before goodwill
  recoverable_amount NUMERIC(16, 2) NOT NULL CHECK (recoverable_amount >= 0),
  goodwill_before NUMERIC(16, 2) NOT NULL,
  impairment_loss NUMERIC(16, 2) NOT NULL CHECK (impairment_loss >= 0),
  note TEXT CHECK (length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE INDEX idx_consolidation_impairments_acq ON accounting.consolidation_impairments (acquisition_id, test_date);

-- Balanced worksheet-only adjustments: lines [{code, name, type, debit, credit}] in the group's currency
CREATE TABLE accounting.consolidation_adjustments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  adj_date DATE NOT NULL,
  memo TEXT NOT NULL CHECK (length(trim(memo)) BETWEEN 1 AND 500),
  lines JSONB NOT NULL,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE INDEX idx_consolidation_adjustments_tenant ON accounting.consolidation_adjustments (tenant_id, adj_date);

ALTER TABLE accounting.consolidation_acquisitions ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.consolidation_impairments ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.consolidation_adjustments ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.consolidation_acquisitions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.consolidation_impairments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.consolidation_adjustments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.consolidation_acquisitions, accounting.consolidation_impairments,
  accounting.consolidation_adjustments TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.consolidation_acquisitions
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.consolidation_impairments
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.consolidation_adjustments
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- The group, checked from the parent. Reading needs membership of the parent; writing needs owner or admin.
CREATE FUNCTION accounting.consolidation_group(p_tenant uuid, p_write boolean)
 RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  the_group UUID;
BEGIN
  IF p_write THEN
    PERFORM accounting.require_manager(p_tenant);
  ELSE
    PERFORM accounting.require_member(p_tenant);
  END IF;
  SELECT group_id INTO the_group FROM accounting.group_companies WHERE tenant_id = p_tenant;
  IF the_group IS NULL THEN
    RAISE EXCEPTION 'This company is not in a group';
  END IF;
  IF accounting.group_parent(the_group) <> p_tenant THEN
    RAISE EXCEPTION 'Open the consolidation from the parent company';
  END IF;
  RETURN the_group;
END;
$function$;

-- Closing rate on or before the date, otherwise the earliest one after it
CREATE FUNCTION accounting.consolidation_rate(p_group uuid, p_currency text, p_date date)
 RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  r NUMERIC;
BEGIN
  IF p_currency = (SELECT currency FROM accounting.company_groups WHERE id = p_group) THEN
    RETURN 1;
  END IF;
  SELECT closing_rate INTO r FROM accounting.group_rates
    WHERE group_id = p_group AND currency = p_currency AND rate_date <= p_date ORDER BY rate_date DESC LIMIT 1;
  IF r IS NULL THEN
    SELECT closing_rate INTO r FROM accounting.group_rates
      WHERE group_id = p_group AND currency = p_currency ORDER BY rate_date LIMIT 1;
  END IF;
  IF r IS NULL THEN
    RAISE EXCEPTION 'Add a % rate for the group', p_currency;
  END IF;
  RETURN r;
END;
$function$;

-- Goodwill figures for one acquisition, in the subsidiary's currency unless named _g (group currency)
CREATE FUNCTION accounting.acquisition_figures(p_group uuid, p_acq uuid, p_as_of date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  a accounting.consolidation_acquisitions;
  sub_cur TEXT;
  par_cur TEXT;
  rs_acq NUMERIC;
  rp_acq NUMERIC;
  s NUMERIC;
  book NUMERIC;
  nci NUMERIC;
  cons_sub NUMERIC;
  gw NUMERIC;
  bargain NUMERIC := 0;
  impaired NUMERIC;
BEGIN
  SELECT * INTO a FROM accounting.consolidation_acquisitions WHERE id = p_acq;
  sub_cur := accounting.base_currency(a.subsidiary_id);
  par_cur := accounting.base_currency(a.tenant_id);
  rs_acq := accounting.consolidation_rate(p_group, sub_cur, a.acquisition_date);
  rp_acq := accounting.consolidation_rate(p_group, par_cur, a.acquisition_date);
  s := accounting.group_share(p_group, a.subsidiary_id);
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO book
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts ac ON ac.id = l.account_id
    WHERE l.tenant_id = a.subsidiary_id AND ac.type IN ('asset', 'liability') AND e.entry_date <= a.acquisition_date;
  nci := CASE WHEN a.nci_method = 'fair_value' THEN a.nci_fair_value ELSE round((1 - s) * a.fv_net_assets, 2) END;
  cons_sub := round(a.consideration * rp_acq / rs_acq, 2);
  gw := cons_sub + nci - a.fv_net_assets;
  IF gw < 0 THEN
    bargain := -gw;
    gw := 0;
  END IF;
  SELECT coalesce(sum(impairment_loss), 0) INTO impaired
    FROM accounting.consolidation_impairments WHERE acquisition_id = a.id AND test_date <= p_as_of;
  RETURN jsonb_build_object(
    'id', a.id, 'subsidiary_id', a.subsidiary_id, 'acquisition_date', a.acquisition_date,
    'subsidiary_currency', sub_cur, 'parent_currency', par_cur, 'rate_at_acquisition', rs_acq,
    'parent_rate_at_acquisition', rp_acq, 'ownership', s,
    'consideration', a.consideration, 'consideration_in_sub_currency', cons_sub,
    'book_net_assets', book, 'fv_net_assets', a.fv_net_assets, 'fair_value_uplift', a.fv_net_assets - book,
    'nci_method', a.nci_method, 'nci_at_acquisition', nci,
    'goodwill', gw, 'bargain_purchase_gain', bargain, 'impaired', impaired, 'goodwill_carrying', gw - impaired,
    'investment_code', a.investment_code, 'fva_code', a.fva_code);
END;
$function$;

-- The worksheet core. Every amount is debit-positive in the group's currency.
CREATE FUNCTION accounting.consolidation_build(p_group uuid, p_from date, p_to date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  parent UUID := accounting.group_parent(p_group);
  g_cur TEXT := (SELECT currency FROM accounting.company_groups WHERE id = p_group);
  members JSONB;
  bs JSONB;
  pl JSONB;
  elims JSONB := '[]'::jsonb;
  pl_elims JSONB := '[]'::jsonb;
  pairs JSONB;
  charges JSONB := '[]'::jsonb;
  acqs JSONB := '[]'::jsonb;
  f JSONB;
  v_acq RECORD;
  ch RECORD;
  adj RECORD;
  v_ln RECORD;
  v_m RECORD;
  rs_close NUMERIC;
  rp_close NUMERIC;
  rs_acq NUMERIC;
  block NUMERIC;
  v NUMERIC;
  v2 NUMERIC;
  diff NUMERIC;
  imp_period NUMERIC;
  sub_na NUMERIC;
  earn NUMERIC;
  base NUMERIC;
  nci_post NUMERIC;
  nci_earn NUMERIC;
  nci_profit NUMERIC := 0;
  v_type TEXT;
  rev_code TEXT;
  exp_code TEXT;
BEGIN
  -- Members in the worksheet: everyone in the group except subsidiaries acquired after the date
  SELECT jsonb_agg(jsonb_build_object('id', c.tenant_id, 'name', tn.name, 'currency', accounting.base_currency(c.tenant_id),
      'is_parent', c.tenant_id = parent, 'ownership', accounting.group_share(p_group, c.tenant_id),
      'acquisition_date', a.acquisition_date,
      'closing_rate', accounting.group_rate(p_group, accounting.base_currency(c.tenant_id), p_to, false),
      'average_rate', accounting.group_rate(p_group, accounting.base_currency(c.tenant_id), p_to, true))
      ORDER BY c.tenant_id <> parent, tn.name)
    INTO members
    FROM accounting.group_companies c
    JOIN public.tenants tn ON tn.id = c.tenant_id
    LEFT JOIN accounting.consolidation_acquisitions a ON a.tenant_id = parent AND a.subsidiary_id = c.tenant_id
    WHERE c.group_id = p_group AND (a.acquisition_date IS NULL OR a.acquisition_date <= p_to);

  -- Translated balance sheet lines per company
  WITH mm AS (
    SELECT (x->>'id')::uuid AS tenant_id, x->>'currency' AS currency, (x->>'acquisition_date')::date AS acq,
      (x->>'closing_rate')::numeric AS rc, (x->>'average_rate')::numeric AS ra
    FROM jsonb_array_elements(members) x
  ), raw AS (
    SELECT mm.tenant_id, mm.currency, mm.acq, mm.rc, mm.ra, a.code, a.name, a.type, e.entry_date,
      sum(l.debit - l.credit) AS dr
    FROM mm
    JOIN accounting.journal_lines l ON l.tenant_id = mm.tenant_id
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE e.entry_date <= p_to
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9
  ), cls AS (
    SELECT tenant_id,
      CASE WHEN type IN ('asset', 'liability') THEN code
        WHEN acq IS NOT NULL AND entry_date <= acq THEN 'PREACQ'
        WHEN type = 'equity' THEN code
        WHEN entry_date >= p_from THEN 'PROFIT'
        ELSE '3100' END AS code,
      CASE WHEN type IN ('asset', 'liability') OR (type = 'equity' AND NOT (acq IS NOT NULL AND entry_date <= acq)) THEN name
        WHEN acq IS NOT NULL AND entry_date <= acq THEN 'Subsidiary equity at acquisition'
        WHEN entry_date >= p_from THEN 'Profit for the period'
        ELSE 'Retained Earnings' END AS name,
      CASE WHEN type IN ('asset', 'liability') THEN type ELSE 'equity' END AS type,
      CASE WHEN type IN ('asset', 'liability') THEN dr * rc
        WHEN acq IS NOT NULL AND entry_date <= acq THEN dr * accounting.consolidation_rate(p_group, currency, acq)
        WHEN type = 'equity' THEN dr * accounting.consolidation_rate(p_group, currency, entry_date)
        WHEN entry_date >= p_from THEN dr * ra
        ELSE dr * accounting.consolidation_rate(p_group, currency, entry_date) END AS amount
    FROM raw
  ), agg AS (
    SELECT tenant_id, code, min(name) AS name, min(type) AS type, round(sum(amount), 2) AS amount
    FROM cls GROUP BY tenant_id, code
  ), cta AS (
    SELECT mm.tenant_id, '3360' AS code, 'Foreign currency translation reserve' AS name, 'equity' AS type,
      -coalesce((SELECT sum(amount) FROM agg WHERE agg.tenant_id = mm.tenant_id), 0) AS amount
    FROM mm
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('entity', tenant_id, 'code', code, 'name', name, 'type', type, 'amount', amount)), '[]'::jsonb)
    INTO bs
    FROM (SELECT * FROM agg WHERE amount <> 0 UNION ALL SELECT * FROM cta WHERE amount <> 0) z;

  -- Profit and loss for the period at the average rate, post-acquisition only
  WITH mm AS (
    SELECT (x->>'id')::uuid AS tenant_id, (x->>'acquisition_date')::date AS acq, (x->>'average_rate')::numeric AS ra
    FROM jsonb_array_elements(members) x
  ), agg AS (
    SELECT mm.tenant_id, a.code, min(a.name) AS name, min(a.type) AS type, round(sum(l.debit - l.credit) * min(mm.ra), 2) AS amount
    FROM mm
    JOIN accounting.journal_lines l ON l.tenant_id = mm.tenant_id
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE a.type IN ('revenue', 'expense') AND e.entry_date BETWEEN p_from AND p_to AND (mm.acq IS NULL OR e.entry_date > mm.acq)
    GROUP BY mm.tenant_id, a.code
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('entity', tenant_id, 'code', code, 'name', name, 'type', type, 'amount', amount)), '[]'::jsonb)
    INTO pl FROM agg WHERE amount <> 0;

  -- 1. Due from / Due to group companies: remove the ledger balances, report what does not match
  SELECT coalesce(jsonb_agg(jsonb_build_object('kind', 'intercompany', 'description', 'Remove intercompany balance',
      'entity', x->>'entity', 'code', x->>'code', 'name', x->>'name', 'type', x->>'type', 'amount', -(x->>'amount')::numeric)), '[]'::jsonb),
    coalesce(sum((x->>'amount')::numeric), 0)
    INTO f, diff
    FROM jsonb_array_elements(bs) x WHERE x->>'code' IN ('1300', '2300');
  elims := elims || f;
  IF diff <> 0 THEN
    elims := elims || jsonb_build_array(jsonb_build_object('kind', 'intercompany', 'description', 'Due from and Due to do not match',
      'code', 'ICDIFF', 'name', 'Unmatched intercompany balances', 'type', 'equity', 'amount', diff));
  END IF;

  -- Matched pairs from the intercompany register, translated at the closing rate
  WITH ie AS (
    SELECT i.from_tenant, i.to_tenant,
      sum(CASE WHEN i.kind = 'repayment' THEN -i.from_amount ELSE i.from_amount END) AS owed_from,
      sum(CASE WHEN i.kind = 'repayment' THEN -i.to_amount ELSE i.to_amount END) AS owed_to
    FROM accounting.intercompany_entries i
    WHERE i.group_id = p_group AND i.voided_at IS NULL AND i.entry_date <= p_to
    GROUP BY 1, 2
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('from', ie.from_tenant, 'to', ie.to_tenant,
      'receivable', round(ie.owed_from * accounting.group_rate(p_group, accounting.base_currency(ie.from_tenant), p_to, false), 2),
      'payable', round(ie.owed_to * accounting.group_rate(p_group, accounting.base_currency(ie.to_tenant), p_to, false), 2),
      'difference', round(ie.owed_from * accounting.group_rate(p_group, accounting.base_currency(ie.from_tenant), p_to, false), 2)
        - round(ie.owed_to * accounting.group_rate(p_group, accounting.base_currency(ie.to_tenant), p_to, false), 2))), '[]'::jsonb)
    INTO pairs FROM ie WHERE ie.owed_from <> 0 OR ie.owed_to <> 0;

  -- 2. Intercompany charges in the period: the seller's income against the buyer's cost
  FOR ch IN
    SELECT i.* FROM accounting.intercompany_entries i
    WHERE i.group_id = p_group AND i.voided_at IS NULL AND i.kind = 'charge' AND i.entry_date BETWEEN p_from AND p_to
      AND EXISTS (SELECT 1 FROM jsonb_array_elements(members) x WHERE (x->>'id')::uuid = i.from_tenant
        AND (x->>'acquisition_date' IS NULL OR i.entry_date > (x->>'acquisition_date')::date))
      AND EXISTS (SELECT 1 FROM jsonb_array_elements(members) x WHERE (x->>'id')::uuid = i.to_tenant
        AND (x->>'acquisition_date' IS NULL OR i.entry_date > (x->>'acquisition_date')::date))
  LOOP
    SELECT a.code INTO rev_code FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
      WHERE l.entry_id = ch.from_entry AND a.type = 'revenue' LIMIT 1;
    SELECT a.code INTO exp_code FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
      WHERE l.entry_id = ch.to_entry AND a.type = 'expense' LIMIT 1;
    v := round(ch.from_amount * accounting.group_rate(p_group, accounting.base_currency(ch.from_tenant), p_to, true), 2);
    v2 := round(ch.to_amount * accounting.group_rate(p_group, accounting.base_currency(ch.to_tenant), p_to, true), 2);
    pl_elims := pl_elims || jsonb_build_array(
      jsonb_build_object('kind', 'intercompany', 'description', 'Remove intercompany sale: ' || ch.memo, 'entity', ch.from_tenant,
        'code', coalesce(rev_code, '4000'), 'type', 'revenue', 'amount', v),
      jsonb_build_object('kind', 'intercompany', 'description', 'Remove intercompany purchase: ' || ch.memo, 'entity', ch.to_tenant,
        'code', coalesce(exp_code, '6000'), 'type', 'expense', 'amount', -v2));
    IF v <> v2 THEN
      pl_elims := pl_elims || jsonb_build_array(jsonb_build_object('kind', 'intercompany',
        'description', 'Exchange difference on intercompany charge', 'code', '7100', 'name', 'Exchange Gain or Loss',
        'type', 'expense', 'amount', v2 - v));
    END IF;
    charges := charges || jsonb_build_array(jsonb_build_object('id', ch.id, 'date', ch.entry_date, 'memo', ch.memo,
      'from', ch.from_tenant, 'to', ch.to_tenant, 'sale', v, 'purchase', v2, 'difference', v - v2,
      'matched', rev_code IS NOT NULL AND exp_code IS NOT NULL));
  END LOOP;

  -- 3. Acquisitions: investment against equity at acquisition, goodwill, NCI at acquisition
  FOR v_acq IN
    SELECT a.id, a.subsidiary_id, a.acquisition_date FROM accounting.consolidation_acquisitions a
    JOIN accounting.group_companies c ON c.tenant_id = a.subsidiary_id AND c.group_id = p_group
    WHERE a.tenant_id = parent AND a.acquisition_date <= p_to
  LOOP
    f := accounting.acquisition_figures(p_group, v_acq.id, p_to);
    rs_acq := (f->>'rate_at_acquisition')::numeric;
    rs_close := accounting.group_rate(p_group, f->>'subsidiary_currency', p_to, false);
    rp_close := accounting.group_rate(p_group, f->>'parent_currency', p_to, false);
    SELECT coalesce(sum(impairment_loss), 0) INTO imp_period FROM accounting.consolidation_impairments
      WHERE acquisition_id = v_acq.id AND test_date BETWEEN p_from AND p_to;
    SELECT coalesce(min(a.type), 'asset') INTO v_type FROM accounting.accounts a WHERE a.tenant_id = parent AND a.code = f->>'investment_code';

    WITH b(description, entity, code, name, type, amount) AS (VALUES
      ('Remove subsidiary equity at acquisition', v_acq.subsidiary_id::text, 'PREACQ', 'Subsidiary equity at acquisition', 'equity',
        round((f->>'book_net_assets')::numeric * rs_acq, 2)),
      ('Remove investment in subsidiary', parent::text, f->>'investment_code', 'Investment in subsidiary', v_type,
        -round((f->>'consideration')::numeric * rp_close, 2)),
      ('Fair value uplift on net assets acquired', v_acq.subsidiary_id::text, f->>'fva_code', 'Fair value adjustments', 'asset',
        round((f->>'fair_value_uplift')::numeric * rs_close, 2)),
      ('Goodwill (IFRS 3)', NULL, '1850', 'Goodwill', 'asset',
        round((f->>'goodwill_carrying')::numeric * rs_close, 2)),
      ('Non-controlling interest at acquisition', v_acq.subsidiary_id::text, 'NCI', 'Non-controlling interests', 'equity',
        -round((f->>'nci_at_acquisition')::numeric * rs_acq, 2)),
      ('Bargain purchase gain', NULL, CASE WHEN v_acq.acquisition_date >= p_from THEN 'PROFIT' ELSE '3100' END,
        CASE WHEN v_acq.acquisition_date >= p_from THEN 'Profit for the period' ELSE 'Retained Earnings' END, 'equity',
        -round((f->>'bargain_purchase_gain')::numeric * rs_acq, 2)),
      ('Goodwill impairment in earlier periods', NULL, '3100', 'Retained Earnings', 'equity',
        round(((f->>'impaired')::numeric - imp_period) * rs_close, 2)),
      ('Goodwill impairment this period', NULL, 'PROFIT', 'Profit for the period', 'equity', round(imp_period * rs_close, 2))
    )
    SELECT coalesce(jsonb_agg(jsonb_build_object('kind', 'acquisition', 'description', description, 'entity', entity,
        'code', code, 'name', name, 'type', type, 'amount', amount)), '[]'::jsonb), coalesce(sum(amount), 0)
      INTO f, block FROM b WHERE amount <> 0;
    elims := elims || f;
    IF block <> 0 THEN
      elims := elims || jsonb_build_array(jsonb_build_object('kind', 'acquisition', 'description', 'Exchange difference on acquisition figures',
        'code', '3360', 'name', 'Foreign currency translation reserve', 'type', 'equity', 'amount', -block));
    END IF;

    f := accounting.acquisition_figures(p_group, v_acq.id, p_to);
    IF v_acq.acquisition_date >= p_from AND (f->>'bargain_purchase_gain')::numeric > 0 THEN
      pl_elims := pl_elims || jsonb_build_array(jsonb_build_object('kind', 'acquisition', 'description', 'Bargain purchase gain',
        'code', 'BPG', 'name', 'Gain on bargain purchase', 'type', 'revenue',
        'amount', -round((f->>'bargain_purchase_gain')::numeric * rs_acq, 2)));
    END IF;
    IF imp_period > 0 THEN
      pl_elims := pl_elims || jsonb_build_array(jsonb_build_object('kind', 'acquisition', 'description', 'Goodwill impairment',
        'code', '6950', 'name', 'Goodwill impairment', 'type', 'expense', 'amount', round(imp_period * rs_close, 2)));
    END IF;
    acqs := acqs || jsonb_build_array(f || jsonb_build_object('closing_rate', rs_close,
      'goodwill_group_currency', round((f->>'goodwill_carrying')::numeric * rs_close, 2),
      'impaired_this_period', imp_period));
  END LOOP;

  -- 4. Non-controlling interests' share of post-acquisition equity and of profit for the period
  FOR v_m IN
    SELECT (x->>'id')::uuid AS id, (x->>'ownership')::numeric AS s, (x->>'acquisition_date')::date AS acq
    FROM jsonb_array_elements(members) x WHERE (x->>'id')::uuid <> parent AND (x->>'ownership')::numeric < 1
  LOOP
    SELECT coalesce(sum((x->>'amount')::numeric) FILTER (WHERE x->>'type' IN ('asset', 'liability')), 0),
      -coalesce(sum((x->>'amount')::numeric) FILTER (WHERE x->>'code' IN ('3100', 'PROFIT')), 0),
      -coalesce(sum((x->>'amount')::numeric) FILTER (WHERE x->>'code' = 'PROFIT'), 0)
      INTO sub_na, earn, v
      FROM jsonb_array_elements(bs) x WHERE (x->>'entity')::uuid = v_m.id;
    base := 0;
    IF v_m.acq IS NOT NULL THEN
      SELECT round((f2->>'book_net_assets')::numeric * (f2->>'rate_at_acquisition')::numeric, 2) INTO base
        FROM (SELECT accounting.acquisition_figures(p_group, a.id, p_to) AS f2
              FROM accounting.consolidation_acquisitions a WHERE a.tenant_id = parent AND a.subsidiary_id = v_m.id) q;
    END IF;
    nci_post := round((1 - v_m.s) * (sub_na - base), 2);
    nci_earn := round((1 - v_m.s) * earn, 2);
    nci_profit := nci_profit + round((1 - v_m.s) * v, 2);
    IF nci_post <> 0 THEN
      elims := elims || jsonb_build_array(
        jsonb_build_object('kind', 'nci', 'description', 'Non-controlling share of post-acquisition profits', 'entity', v_m.id,
          'code', '3100', 'name', 'Retained Earnings', 'type', 'equity', 'amount', nci_earn),
        jsonb_build_object('kind', 'nci', 'description', CASE WHEN v_m.acq IS NULL THEN 'Non-controlling share of capital'
            ELSE 'Non-controlling share of other post-acquisition reserves' END, 'entity', v_m.id,
          'code', CASE WHEN v_m.acq IS NULL THEN '3000' ELSE '3360' END,
          'name', CASE WHEN v_m.acq IS NULL THEN 'Owner''s Equity' ELSE 'Foreign currency translation reserve' END,
          'type', 'equity', 'amount', nci_post - nci_earn),
        jsonb_build_object('kind', 'nci', 'description', 'Non-controlling interests in post-acquisition net assets', 'entity', v_m.id,
          'code', 'NCI', 'name', 'Non-controlling interests', 'type', 'equity', 'amount', -nci_post));
    END IF;
  END LOOP;

  -- 5. Manual consolidation adjustments
  FOR adj IN SELECT * FROM accounting.consolidation_adjustments WHERE tenant_id = parent AND adj_date <= p_to ORDER BY adj_date, created_at LOOP
    FOR v_ln IN SELECT x->>'code' AS code, x->>'name' AS name, x->>'type' AS type,
        coalesce((x->>'debit')::numeric, 0) - coalesce((x->>'credit')::numeric, 0) AS amount
      FROM jsonb_array_elements(adj.lines) x LOOP
      IF v_ln.type IN ('revenue', 'expense') THEN
        IF adj.adj_date >= p_from THEN
          pl_elims := pl_elims || jsonb_build_array(jsonb_build_object('kind', 'adjustment', 'description', adj.memo,
            'code', v_ln.code, 'name', v_ln.name, 'type', v_ln.type, 'amount', v_ln.amount));
        END IF;
        elims := elims || jsonb_build_array(jsonb_build_object('kind', 'adjustment', 'description', adj.memo,
          'code', CASE WHEN adj.adj_date >= p_from THEN 'PROFIT' ELSE '3100' END,
          'name', CASE WHEN adj.adj_date >= p_from THEN 'Profit for the period' ELSE 'Retained Earnings' END,
          'type', 'equity', 'amount', v_ln.amount));
      ELSE
        elims := elims || jsonb_build_array(jsonb_build_object('kind', 'adjustment', 'description', adj.memo,
          'code', v_ln.code, 'name', v_ln.name, 'type', v_ln.type, 'amount', v_ln.amount));
      END IF;
    END LOOP;
  END LOOP;

  RETURN jsonb_build_object('currency', g_cur, 'parent', parent, 'members', coalesce(members, '[]'::jsonb),
    'bs', bs, 'pl', pl, 'elims', elims, 'pl_elims', pl_elims, 'pairs', pairs, 'charges', charges,
    'acquisitions', acqs, 'nci_profit', nci_profit);
END;
$function$;

-- Group rows: per company, eliminations, consolidated. Natural sign: assets and expenses debit, others credit.
CREATE FUNCTION accounting.consolidation_rows(p_lines jsonb, p_elims jsonb)
 RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  WITH x AS (
    SELECT l->>'entity' AS entity, l->>'code' AS code, l->>'name' AS name, l->>'type' AS type,
      (l->>'amount')::numeric AS amount, false AS elim
    FROM jsonb_array_elements(p_lines) l
    UNION ALL
    SELECT NULL, e->>'code', e->>'name', e->>'type', (e->>'amount')::numeric, true FROM jsonb_array_elements(p_elims) e
  ), named AS (
    SELECT code, min(name) FILTER (WHERE name IS NOT NULL) AS name, min(type) AS type FROM x GROUP BY code
  ), r AS (
    SELECT n.code, coalesce(n.name, n.code) AS name, n.type,
      CASE WHEN n.type IN ('asset', 'expense') THEN 1 ELSE -1 END AS sgn
    FROM named n
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'code', r.code, 'name', r.name, 'type', r.type,
      'amounts', coalesce((SELECT jsonb_object_agg(entity, total) FROM (SELECT entity, r.sgn * sum(amount) AS total FROM x
          WHERE x.code = r.code AND NOT x.elim GROUP BY entity) q), '{}'::jsonb),
      'elimination', r.sgn * coalesce((SELECT sum(amount) FROM x WHERE x.code = r.code AND x.elim), 0),
      'consolidated', r.sgn * coalesce((SELECT sum(amount) FROM x WHERE x.code = r.code), 0),
      'dr', coalesce((SELECT sum(amount) FROM x WHERE x.code = r.code), 0))
    ORDER BY CASE r.type WHEN 'asset' THEN 1 WHEN 'liability' THEN 2 WHEN 'equity' THEN 3 WHEN 'revenue' THEN 4 ELSE 5 END,
      CASE WHEN r.code ~ '^[0-9]' THEN r.code ELSE '9' || r.code END), '[]'::jsonb)
  FROM r;
$function$;

CREATE FUNCTION accounting.consolidation_worksheet(p_tenant uuid, p_from date, p_to date)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  the_group UUID := accounting.consolidation_group(p_tenant, false);
  w JSONB;
  bs JSONB;
  pl JSONB;
  assets NUMERIC;
  liabilities NUMERIC;
  equity NUMERIC;
  nci_equity NUMERIC;
  profit NUMERIC;
  revenue NUMERIC;
  expenses NUMERIC;
  cta_close NUMERIC;
  cta_open NUMERIC := 0;
  opening JSONB;
  tb JSONB;
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Choose a period whose start is on or before its end';
  END IF;
  w := accounting.consolidation_build(the_group, p_from, p_to);
  bs := accounting.consolidation_rows(w->'bs', w->'elims');
  pl := accounting.consolidation_rows(w->'pl', w->'pl_elims');

  SELECT coalesce(sum((r->>'dr')::numeric) FILTER (WHERE r->>'type' = 'asset'), 0),
    -coalesce(sum((r->>'dr')::numeric) FILTER (WHERE r->>'type' = 'liability'), 0),
    -coalesce(sum((r->>'dr')::numeric) FILTER (WHERE r->>'type' = 'equity'), 0),
    -coalesce(sum((r->>'dr')::numeric) FILTER (WHERE r->>'code' = 'NCI'), 0),
    -coalesce(sum((r->>'dr')::numeric) FILTER (WHERE r->>'code' = '3360'), 0)
    INTO assets, liabilities, equity, nci_equity, cta_close FROM jsonb_array_elements(bs) r;
  SELECT -coalesce(sum((r->>'dr')::numeric), 0),
    -coalesce(sum((r->>'dr')::numeric) FILTER (WHERE r->>'type' = 'revenue'), 0),
    coalesce(sum((r->>'dr')::numeric) FILTER (WHERE r->>'type' = 'expense'), 0)
    INTO profit, revenue, expenses FROM jsonb_array_elements(pl) r;

  BEGIN
    opening := accounting.consolidation_build(the_group, p_from - 1, p_from - 1);
    SELECT -coalesce(sum((r->>'dr')::numeric) FILTER (WHERE r->>'code' = '3360'), 0) INTO cta_open
      FROM jsonb_array_elements(accounting.consolidation_rows(opening->'bs', opening->'elims')) r;
  EXCEPTION WHEN OTHERS THEN
    cta_open := 0;
  END;

  SELECT coalesce(jsonb_agg(jsonb_build_object('code', r->>'code', 'name', r->>'name', 'type', r->>'type',
      'debit', greatest((r->>'dr')::numeric, 0), 'credit', greatest(-(r->>'dr')::numeric, 0))), '[]'::jsonb)
    INTO tb
    FROM (SELECT r FROM jsonb_array_elements(bs) r WHERE r->>'code' <> 'PROFIT'
          UNION ALL SELECT r FROM jsonb_array_elements(pl) r) q
    WHERE (r->>'dr')::numeric <> 0;

  RETURN json_build_object(
    'currency', w->'currency', 'from', p_from, 'to', p_to,
    'companies', w->'members',
    'balance_sheet', bs,
    'profit_and_loss', pl,
    'trial_balance', tb,
    'eliminations', w->'elims',
    'pl_eliminations', w->'pl_elims',
    'intercompany_pairs', w->'pairs',
    'intercompany_charges', w->'charges',
    'acquisitions', w->'acquisitions',
    'totals', json_build_object(
      'assets', assets, 'liabilities', liabilities, 'equity', equity,
      'equity_owners', equity - nci_equity, 'nci', nci_equity,
      'revenue', revenue, 'expenses', expenses, 'profit', profit,
      'profit_nci', (w->>'nci_profit')::numeric, 'profit_owners', profit - (w->>'nci_profit')::numeric,
      'oci_translation', cta_close - cta_open, 'translation_reserve', cta_close,
      'total_comprehensive_income', profit + cta_close - cta_open,
      'goodwill', coalesce((SELECT sum((a->>'goodwill_group_currency')::numeric) FROM jsonb_array_elements(w->'acquisitions') a), 0),
      'tb_debit', coalesce((SELECT sum((t->>'debit')::numeric) FROM jsonb_array_elements(tb) t), 0),
      'tb_credit', coalesce((SELECT sum((t->>'credit')::numeric) FROM jsonb_array_elements(tb) t), 0)),
    'check_difference', assets - liabilities - equity,
    'balanced', assets - liabilities - equity = 0
  );
END;
$function$;

CREATE FUNCTION accounting.consolidation_overview(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  the_group UUID;
  parent UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT group_id INTO the_group FROM accounting.group_companies WHERE tenant_id = p_tenant;
  IF the_group IS NULL THEN
    RETURN json_build_object('group', NULL);
  END IF;
  parent := accounting.group_parent(the_group);
  IF parent <> p_tenant THEN
    RETURN json_build_object('group', json_build_object('name', (SELECT name FROM accounting.company_groups WHERE id = the_group)),
      'is_parent', false, 'parent_name', (SELECT name FROM public.tenants WHERE id = parent));
  END IF;
  RETURN json_build_object(
    'is_parent', true,
    'can_edit', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'group', (SELECT json_build_object('id', g.id, 'name', g.name, 'currency', g.currency) FROM accounting.company_groups g WHERE g.id = the_group),
    'companies', (SELECT json_agg(json_build_object('id', t.id, 'name', t.name, 'currency', accounting.base_currency(t.id),
        'is_parent', t.id = parent, 'ownership_pct', round(accounting.group_share(the_group, t.id) * 100, 4)) ORDER BY t.id <> parent, t.name)
      FROM accounting.group_companies c JOIN public.tenants t ON t.id = c.tenant_id WHERE c.group_id = the_group),
    'acquisitions', (SELECT coalesce(json_agg(json_build_object('id', a.id, 'subsidiary_id', a.subsidiary_id,
        'subsidiary', t.name, 'acquisition_date', a.acquisition_date, 'consideration', a.consideration,
        'fv_net_assets', a.fv_net_assets, 'nci_method', a.nci_method, 'nci_fair_value', a.nci_fair_value,
        'investment_code', a.investment_code, 'fva_code', a.fva_code, 'note', a.note,
        'figures', accounting.acquisition_figures(the_group, a.id, current_date)) ORDER BY a.acquisition_date), '[]'::json)
      FROM accounting.consolidation_acquisitions a JOIN public.tenants t ON t.id = a.subsidiary_id
      JOIN accounting.group_companies c ON c.tenant_id = a.subsidiary_id AND c.group_id = the_group
      WHERE a.tenant_id = p_tenant),
    'impairments', (SELECT coalesce(json_agg(json_build_object('id', i.id, 'acquisition_id', i.acquisition_id, 'subsidiary', t.name,
        'test_date', i.test_date, 'cgu_carrying', i.cgu_carrying, 'recoverable_amount', i.recoverable_amount,
        'goodwill_before', i.goodwill_before, 'impairment_loss', i.impairment_loss, 'note', i.note) ORDER BY i.test_date DESC), '[]'::json)
      FROM accounting.consolidation_impairments i JOIN accounting.consolidation_acquisitions a ON a.id = i.acquisition_id
      JOIN public.tenants t ON t.id = a.subsidiary_id WHERE i.tenant_id = p_tenant),
    'adjustments', (SELECT coalesce(json_agg(json_build_object('id', id, 'date', adj_date, 'memo', memo, 'lines', lines)
        ORDER BY adj_date DESC, created_at DESC), '[]'::json) FROM accounting.consolidation_adjustments WHERE tenant_id = p_tenant),
    'rates', (SELECT coalesce(json_agg(json_build_object('currency', currency, 'date', rate_date, 'closing', closing_rate, 'average', average_rate)
        ORDER BY currency, rate_date DESC), '[]'::json) FROM accounting.group_rates WHERE group_id = the_group)
  );
END;
$function$;

CREATE FUNCTION accounting.save_acquisition(p_tenant uuid, p_subsidiary uuid, p_date date, p_consideration numeric,
  p_fv_net_assets numeric, p_nci_method text, p_nci_fair_value numeric, p_investment_code text, p_fva_code text, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  the_group UUID := accounting.consolidation_group(p_tenant, true);
  new_id UUID;
BEGIN
  IF p_subsidiary = p_tenant OR NOT EXISTS (SELECT 1 FROM accounting.group_companies WHERE tenant_id = p_subsidiary AND group_id = the_group) THEN
    RAISE EXCEPTION 'Choose a subsidiary in this group';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Enter an acquisition date that is not in the future';
  END IF;
  IF p_consideration IS NULL OR p_consideration < 0 THEN
    RAISE EXCEPTION 'Enter the consideration paid';
  END IF;
  IF p_fv_net_assets IS NULL THEN
    RAISE EXCEPTION 'Enter the fair value of net assets acquired';
  END IF;
  IF coalesce(p_nci_method, '') NOT IN ('proportionate', 'fair_value') THEN
    RAISE EXCEPTION 'Choose how to measure non-controlling interests';
  END IF;
  IF p_nci_method = 'fair_value' AND (p_nci_fair_value IS NULL OR p_nci_fair_value < 0) THEN
    RAISE EXCEPTION 'Enter the fair value of the non-controlling interest';
  END IF;
  IF coalesce(trim(p_investment_code), '') = '' OR coalesce(trim(p_fva_code), '') = '' THEN
    RAISE EXCEPTION 'Enter the account codes';
  END IF;
  INSERT INTO accounting.consolidation_acquisitions (tenant_id, subsidiary_id, acquisition_date, consideration, fv_net_assets,
      nci_method, nci_fair_value, investment_code, fva_code, note, created_by)
    VALUES (p_tenant, p_subsidiary, p_date, round(p_consideration, 2), round(p_fv_net_assets, 2), p_nci_method,
      CASE WHEN p_nci_method = 'fair_value' THEN round(p_nci_fair_value, 2) END, trim(p_investment_code), trim(p_fva_code),
      nullif(trim(coalesce(p_note, '')), ''), auth.uid())
    ON CONFLICT (tenant_id, subsidiary_id) DO UPDATE SET acquisition_date = excluded.acquisition_date,
      consideration = excluded.consideration, fv_net_assets = excluded.fv_net_assets, nci_method = excluded.nci_method,
      nci_fair_value = excluded.nci_fair_value, investment_code = excluded.investment_code, fva_code = excluded.fva_code,
      note = excluded.note
    RETURNING id INTO new_id;
  RETURN new_id;
END;
$function$;

CREATE FUNCTION accounting.delete_acquisition(p_tenant uuid, p_acquisition uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.consolidation_group(p_tenant, true);
  DELETE FROM accounting.consolidation_acquisitions WHERE id = p_acquisition AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$function$;

-- IAS 36: loss = carrying amount of the unit including goodwill less recoverable amount, capped at goodwill
CREATE FUNCTION accounting.record_goodwill_impairment(p_tenant uuid, p_acquisition uuid, p_date date,
  p_cgu_carrying numeric, p_recoverable numeric, p_note text)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  the_group UUID := accounting.consolidation_group(p_tenant, true);
  f JSONB;
  gw NUMERIC;
  loss NUMERIC;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM accounting.consolidation_acquisitions WHERE id = p_acquisition AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF p_date IS NULL OR p_cgu_carrying IS NULL OR p_recoverable IS NULL OR p_recoverable < 0 THEN
    RAISE EXCEPTION 'Enter the test date, the carrying amount and the recoverable amount';
  END IF;
  f := accounting.acquisition_figures(the_group, p_acquisition, p_date);
  IF p_date < (f->>'acquisition_date')::date THEN
    RAISE EXCEPTION 'The test date is before the acquisition';
  END IF;
  gw := (f->>'goodwill_carrying')::numeric;
  loss := least(gw, greatest(0, round(p_cgu_carrying + gw - p_recoverable, 2)));
  INSERT INTO accounting.consolidation_impairments (tenant_id, acquisition_id, test_date, cgu_carrying, recoverable_amount,
      goodwill_before, impairment_loss, note, created_by)
    VALUES (p_tenant, p_acquisition, p_date, round(p_cgu_carrying, 2), round(p_recoverable, 2), gw, loss,
      nullif(trim(coalesce(p_note, '')), ''), auth.uid());
  RETURN json_build_object('goodwill_before', gw, 'impairment_loss', loss, 'goodwill_after', gw - loss);
END;
$function$;

CREATE FUNCTION accounting.delete_goodwill_impairment(p_tenant uuid, p_impairment uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.consolidation_group(p_tenant, true);
  DELETE FROM accounting.consolidation_impairments WHERE id = p_impairment AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$function$;

CREATE FUNCTION accounting.add_consolidation_adjustment(p_tenant uuid, p_date date, p_memo text, p_lines jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  clean JSONB;
  dr NUMERIC;
  cr NUMERIC;
  new_id UUID;
BEGIN
  PERFORM accounting.consolidation_group(p_tenant, true);
  IF p_date IS NULL THEN
    RAISE EXCEPTION 'Enter a date';
  END IF;
  IF length(trim(coalesce(p_memo, ''))) = 0 THEN
    RAISE EXCEPTION 'Enter a description';
  END IF;
  IF jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) < 2 THEN
    RAISE EXCEPTION 'Enter at least two lines';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_lines) x
    WHERE coalesce(trim(x->>'code'), '') = '' OR coalesce(x->>'type', '') NOT IN ('asset', 'liability', 'equity', 'revenue', 'expense')
      OR coalesce((x->>'debit')::numeric, 0) < 0 OR coalesce((x->>'credit')::numeric, 0) < 0
      OR (coalesce((x->>'debit')::numeric, 0) = 0) = (coalesce((x->>'credit')::numeric, 0) = 0)) THEN
    RAISE EXCEPTION 'Each line needs a code, a type and either a debit or a credit';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('code', trim(x->>'code'), 'name', coalesce(nullif(trim(x->>'name'), ''), trim(x->>'code')),
      'type', x->>'type', 'debit', round(coalesce((x->>'debit')::numeric, 0), 2), 'credit', round(coalesce((x->>'credit')::numeric, 0), 2))),
    sum(round(coalesce((x->>'debit')::numeric, 0), 2)), sum(round(coalesce((x->>'credit')::numeric, 0), 2))
    INTO clean, dr, cr FROM jsonb_array_elements(p_lines) x;
  IF dr <> cr THEN
    RAISE EXCEPTION 'Debits and credits must be equal';
  END IF;
  INSERT INTO accounting.consolidation_adjustments (tenant_id, adj_date, memo, lines, created_by)
    VALUES (p_tenant, p_date, trim(p_memo), clean, auth.uid()) RETURNING id INTO new_id;
  RETURN new_id;
END;
$function$;

CREATE FUNCTION accounting.delete_consolidation_adjustment(p_tenant uuid, p_adjustment uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.consolidation_group(p_tenant, true);
  DELETE FROM accounting.consolidation_adjustments WHERE id = p_adjustment AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.consolidation_group(uuid, boolean), accounting.consolidation_rate(uuid, text, date),
  accounting.acquisition_figures(uuid, uuid, date), accounting.consolidation_build(uuid, date, date),
  accounting.consolidation_rows(jsonb, jsonb)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.consolidation_worksheet(uuid, date, date), accounting.consolidation_overview(uuid),
  accounting.save_acquisition(uuid, uuid, date, numeric, numeric, text, numeric, text, text, text),
  accounting.delete_acquisition(uuid, uuid),
  accounting.record_goodwill_impairment(uuid, uuid, date, numeric, numeric, text),
  accounting.delete_goodwill_impairment(uuid, uuid),
  accounting.add_consolidation_adjustment(uuid, date, text, jsonb),
  accounting.delete_consolidation_adjustment(uuid, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.consolidation_worksheet(uuid, date, date), accounting.consolidation_overview(uuid),
  accounting.save_acquisition(uuid, uuid, date, numeric, numeric, text, numeric, text, text, text),
  accounting.delete_acquisition(uuid, uuid),
  accounting.record_goodwill_impairment(uuid, uuid, date, numeric, numeric, text),
  accounting.delete_goodwill_impairment(uuid, uuid),
  accounting.add_consolidation_adjustment(uuid, date, text, jsonb),
  accounting.delete_consolidation_adjustment(uuid, uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
