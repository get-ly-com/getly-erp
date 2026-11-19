-- 112: Finance anomaly and fraud detection.
-- Deterministic, explainable SQL detectors. Each finding has a score 0-100, a plain-English reason and links
-- to the records involved. No ledger postings.
--
-- Detectors (anomaly_findings.detector):
--   duplicate       duplicate bills (same vendor + same vendor reference; or same vendor, amount within 0.5%,
--                   within 7 days) and duplicate payments (same bill + amount; same vendor + amount within 3 days)
--   manual_journal  manual journals posted on weekends/holidays, outside 06:00-22:00 (server time, UTC),
--                   round amounts, by rare posters, to rarely used account pairs, just below bill approval
--                   thresholds (098 ap_approval_rules), or after the period was closed (or closed and reopened)
--   outlier         journal line amount z-score > 3 vs the account's 12-month history; bill vs vendor history
--   benford         first-digit test per account / vendor (chi-square + MAD, Nigrini thresholds)
--   vendor_risk     vendor bank = employee bank (hr.payroll_profiles), vendors sharing bank details,
--                   vendor created and paid the same day, bank details changed shortly before a payment
--   sequence        duplicates and gaps in invoice and bill number sequences
--
-- run_anomaly_scan is idempotent per finding_key: re-scans refresh score/reason but never change status, so
-- dismissed findings stay dismissed and are never recreated.

CREATE TABLE accounting.anomaly_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period_from date NOT NULL,
  period_to date NOT NULL,
  found integer NOT NULL DEFAULT 0,
  new_findings integer NOT NULL DEFAULT 0,
  benford jsonb,
  started_by uuid,
  started_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz
);
CREATE INDEX idx_anomaly_runs_tenant ON accounting.anomaly_runs (tenant_id, started_at DESC);

CREATE TABLE accounting.anomaly_findings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  finding_key text NOT NULL,
  detector text NOT NULL CHECK (detector IN ('duplicate', 'manual_journal', 'outlier', 'benford', 'vendor_risk', 'sequence')),
  severity text NOT NULL CHECK (severity IN ('low', 'medium', 'high')),
  score integer NOT NULL CHECK (score BETWEEN 0 AND 100),
  title text NOT NULL,
  reason text NOT NULL,
  record_type text,
  record_id uuid,
  record_date date,
  amount numeric,
  links jsonb NOT NULL DEFAULT '[]'::jsonb,
  status text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'reviewing', 'dismissed', 'confirmed')),
  reviewer uuid,
  reviewed_at timestamptz,
  note text CHECK (length(note) <= 2000),
  first_run_id uuid REFERENCES accounting.anomaly_runs(id) ON DELETE SET NULL,
  last_run_id uuid REFERENCES accounting.anomaly_runs(id) ON DELETE SET NULL,
  first_seen_at timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, finding_key)
);
CREATE INDEX idx_anomaly_findings_tenant ON accounting.anomaly_findings (tenant_id, status, score DESC);
CREATE INDEX idx_anomaly_findings_first_run ON accounting.anomaly_findings (first_run_id);
CREATE INDEX idx_anomaly_findings_last_run ON accounting.anomaly_findings (last_run_id);

ALTER TABLE accounting.anomaly_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.anomaly_findings ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.anomaly_runs FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.anomaly_findings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.anomaly_runs TO authenticated;
GRANT SELECT ON accounting.anomaly_findings TO authenticated;

-- ---------------------------------------------------------------------------
-- Benford first-digit statistics for a set of amounts (amounts below 10 are ignored).
-- MAD thresholds (Nigrini, first digit): <0.006 close, <0.012 acceptable, <0.015 marginal, else nonconformity.
-- Chi-square critical value, 8 degrees of freedom, 5%: 15.507.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.benford_stats(p_amounts numeric[])
RETURNS jsonb
LANGUAGE sql
IMMUTABLE
SECURITY DEFINER
SET search_path TO ''
AS $$
  WITH d AS (
    SELECT left(floor(abs(a))::bigint::text, 1)::int AS dg FROM unnest(p_amounts) a WHERE abs(a) >= 10
  ), n AS (
    SELECT count(*)::numeric AS n FROM d
  ), t AS (
    SELECT g AS dg, (SELECT count(*) FROM d WHERE d.dg = g)::numeric AS obs, log(1 + 1.0 / g) AS p
    FROM generate_series(1, 9) g
  ), s AS (
    SELECT n.n,
      jsonb_agg(jsonb_build_object('digit', t.dg, 'observed', t.obs,
        'observed_pct', CASE WHEN n.n > 0 THEN round(t.obs / n.n, 4) ELSE 0 END,
        'expected_pct', round(t.p, 4)) ORDER BY t.dg) AS digits,
      CASE WHEN n.n > 0 THEN round(sum((t.obs - n.n * t.p) ^ 2 / (n.n * t.p)), 2) END AS chi,
      CASE WHEN n.n > 0 THEN round(avg(abs(t.obs / n.n - t.p)), 4) END AS mad
    FROM t, n GROUP BY n.n
  )
  SELECT jsonb_build_object('n', s.n, 'digits', s.digits, 'chi_square', s.chi, 'mad', s.mad,
    'chi_square_passes', s.chi IS NOT NULL AND s.chi <= 15.507,
    'verdict', CASE WHEN s.n < 50 THEN 'too_few'
                    WHEN s.mad < 0.006 THEN 'close'
                    WHEN s.mad < 0.012 THEN 'acceptable'
                    WHEN s.mad < 0.015 THEN 'marginal'
                    ELSE 'nonconformity' END)
  FROM s;
$$;
REVOKE ALL ON FUNCTION accounting.benford_stats(numeric[]) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Scan
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.run_anomaly_scan(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_from date := coalesce(p_from, current_date - 90);
  v_to date := coalesce(p_to, current_date);
  v_hist date;
  v_run uuid;
  v_found integer;
  v_new integer;
  v_manual_total integer;
  v_entry_total integer;
  v_entities jsonb := '[]'::jsonb;
  v_overall jsonb;
  r record;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_from > v_to THEN
    RAISE EXCEPTION 'The start date must be on or before the end date';
  END IF;
  IF v_to - v_from > 1830 THEN
    RAISE EXCEPTION 'Scan at most five years at a time';
  END IF;
  v_hist := v_to - 365;
  PERFORM pg_advisory_xact_lock(hashtext('anomaly_scan:' || p_tenant::text));

  INSERT INTO accounting.anomaly_runs (tenant_id, period_from, period_to, started_by)
    VALUES (p_tenant, v_from, v_to, auth.uid()) RETURNING id INTO v_run;

  DROP TABLE IF EXISTS pg_temp.anom_candidates;
  CREATE TEMP TABLE anom_candidates (
    finding_key text, detector text, score integer, title text, reason text,
    record_type text, record_id uuid, record_date date, amount numeric, links jsonb
  ) ON COMMIT DROP;

  -- 1a. Duplicate bills: same vendor + same vendor reference
  INSERT INTO pg_temp.anom_candidates
  SELECT 'dup_bill_ref:' || b2.id, 'duplicate', 90, 'Possible duplicate bill',
    format('Bill %s from %s uses vendor reference "%s", the same as bill %s dated %s.',
      b2.bill_number, coalesce(v.name, 'a vendor'), b2.vendor_ref, b1.bill_number, to_char(b1.bill_date, 'DD Mon YYYY')),
    'bill', b2.id, b2.bill_date, b2.amount,
    jsonb_build_array(jsonb_build_object('type', 'bill', 'id', b2.id, 'label', b2.bill_number),
                      jsonb_build_object('type', 'bill', 'id', b1.id, 'label', b1.bill_number))
  FROM accounting.bills b2
  JOIN accounting.bills b1 ON b1.tenant_id = b2.tenant_id AND b1.vendor_id = b2.vendor_id AND b1.id <> b2.id
    AND lower(trim(b1.vendor_ref)) = lower(trim(b2.vendor_ref)) AND b1.status <> 'void'
    AND (b1.created_at, b1.id) < (b2.created_at, b2.id)
  LEFT JOIN accounting.vendors v ON v.id = b2.vendor_id
  WHERE b2.tenant_id = p_tenant AND b2.status <> 'void' AND nullif(trim(b2.vendor_ref), '') IS NOT NULL
    AND b2.bill_date BETWEEN v_from AND v_to;

  -- 1b. Duplicate bills: same vendor, amount within 0.5%, within 7 days
  INSERT INTO pg_temp.anom_candidates
  SELECT 'dup_bill_amt:' || b2.id, 'duplicate',
    60 + CASE WHEN b1.amount = b2.amount THEN 15 ELSE 0 END + CASE WHEN b1.bill_date = b2.bill_date THEN 10 ELSE 0 END,
    'Possible duplicate bill',
    format('Bill %s from %s for %s is within 0.5%% of bill %s (%s), %s day(s) apart.',
      b2.bill_number, coalesce(v.name, 'a vendor'), b2.amount, b1.bill_number, b1.amount, abs(b2.bill_date - b1.bill_date)),
    'bill', b2.id, b2.bill_date, b2.amount,
    jsonb_build_array(jsonb_build_object('type', 'bill', 'id', b2.id, 'label', b2.bill_number),
                      jsonb_build_object('type', 'bill', 'id', b1.id, 'label', b1.bill_number))
  FROM accounting.bills b2
  JOIN accounting.bills b1 ON b1.tenant_id = b2.tenant_id AND b1.vendor_id = b2.vendor_id AND b1.id <> b2.id
    AND b1.status <> 'void' AND (b1.created_at, b1.id) < (b2.created_at, b2.id)
    AND abs(b1.amount - b2.amount) <= 0.005 * greatest(b1.amount, b2.amount)
    AND abs(b2.bill_date - b1.bill_date) <= 7
    AND lower(trim(coalesce(b1.vendor_ref, ''))) IS DISTINCT FROM lower(trim(coalesce(b2.vendor_ref, '-')))
  LEFT JOIN accounting.vendors v ON v.id = b2.vendor_id
  WHERE b2.tenant_id = p_tenant AND b2.status <> 'void' AND b2.bill_date BETWEEN v_from AND v_to;

  -- 1c. Duplicate payments: same bill and amount
  INSERT INTO pg_temp.anom_candidates
  SELECT 'dup_pay:' || p2.id, 'duplicate',
    CASE WHEN paid.total > b.amount + 0.01 THEN 95 ELSE 60 END,
    'Bill paid twice?',
    format('Payment of %s on %s repeats an earlier payment of the same amount on %s for bill %s.%s',
      p2.amount, to_char(p2.payment_date, 'DD Mon YYYY'), to_char(p1.payment_date, 'DD Mon YYYY'), b.bill_number,
      CASE WHEN paid.total > b.amount + 0.01 THEN format(' Total paid (%s) is more than the bill (%s).', paid.total, b.amount) ELSE '' END),
    'payment', p2.id, p2.payment_date, p2.amount,
    jsonb_build_array(jsonb_build_object('type', 'bill', 'id', b.id, 'label', b.bill_number),
                      jsonb_build_object('type', 'payment', 'id', p2.id, 'label', 'Payment ' || to_char(p2.payment_date, 'DD Mon')),
                      jsonb_build_object('type', 'payment', 'id', p1.id, 'label', 'Payment ' || to_char(p1.payment_date, 'DD Mon')))
  FROM accounting.payments p2
  JOIN accounting.payments p1 ON p1.tenant_id = p2.tenant_id AND p1.bill_id = p2.bill_id AND p1.id <> p2.id
    AND p1.amount = p2.amount AND p1.voided_at IS NULL AND NOT coalesce(p1.is_write_off, false)
    AND (p1.created_at, p1.id) < (p2.created_at, p2.id)
  JOIN accounting.bills b ON b.id = p2.bill_id
  CROSS JOIN LATERAL (SELECT coalesce(sum(x.amount), 0) AS total FROM accounting.payments x
    WHERE x.bill_id = b.id AND x.voided_at IS NULL AND NOT coalesce(x.is_write_off, false)) paid
  WHERE p2.tenant_id = p_tenant AND p2.voided_at IS NULL AND NOT coalesce(p2.is_write_off, false)
    AND p2.payment_date BETWEEN v_from AND v_to;

  -- 1d. Same vendor paid the same amount on different bills within 3 days
  INSERT INTO pg_temp.anom_candidates
  SELECT 'dup_pay_vendor:' || p2.id, 'duplicate', 50, 'Same amount paid to a vendor twice',
    format('%s was paid %s on %s and again %s day(s) earlier for a different bill (%s vs %s).',
      coalesce(v.name, 'A vendor'), p2.amount, to_char(p2.payment_date, 'DD Mon YYYY'), abs(p2.payment_date - p1.payment_date),
      b2.bill_number, b1.bill_number),
    'payment', p2.id, p2.payment_date, p2.amount,
    jsonb_build_array(jsonb_build_object('type', 'bill', 'id', b2.id, 'label', b2.bill_number),
                      jsonb_build_object('type', 'bill', 'id', b1.id, 'label', b1.bill_number))
  FROM accounting.payments p2
  JOIN accounting.bills b2 ON b2.id = p2.bill_id
  JOIN accounting.bills b1 ON b1.tenant_id = b2.tenant_id AND b1.vendor_id = b2.vendor_id AND b1.id <> b2.id
  JOIN accounting.payments p1 ON p1.bill_id = b1.id AND p1.amount = p2.amount AND p1.voided_at IS NULL
    AND NOT coalesce(p1.is_write_off, false) AND abs(p2.payment_date - p1.payment_date) <= 3
    AND (p1.created_at, p1.id) < (p2.created_at, p2.id)
  LEFT JOIN accounting.vendors v ON v.id = b2.vendor_id
  WHERE p2.tenant_id = p_tenant AND p2.voided_at IS NULL AND NOT coalesce(p2.is_write_off, false)
    AND p2.payment_date BETWEEN v_from AND v_to;

  -- 2. Unusual manual journals
  SELECT count(*) INTO v_manual_total FROM accounting.journal_entries
    WHERE tenant_id = p_tenant AND source_type = 'manual' AND entry_date BETWEEN v_hist AND v_to;
  SELECT count(*) INTO v_entry_total FROM accounting.journal_entries
    WHERE tenant_id = p_tenant AND entry_date BETWEEN v_hist AND v_to;

  INSERT INTO pg_temp.anom_candidates
  SELECT 'manual_je:' || f.id, 'manual_journal', least(100, f.score), 'Unusual manual journal',
    format('Journal #%s (%s): %s.', f.entry_number, f.total, array_to_string(f.reasons, '; ')),
    'journal', f.id, f.entry_date, f.total,
    jsonb_build_array(jsonb_build_object('type', 'journal', 'id', f.id, 'label', 'Journal #' || f.entry_number))
  FROM (
    SELECT j.*,
      array_remove(ARRAY[
        CASE WHEN j.weekend THEN 'posted on a weekend' END,
        CASE WHEN j.holiday IS NOT NULL THEN 'dated on a public holiday (' || j.holiday || ')' END,
        CASE WHEN j.odd_hour THEN 'entered at ' || to_char(j.created_at, 'HH24:MI') || ', outside 06:00-22:00' END,
        CASE WHEN j.round_amt THEN 'round amount' END,
        CASE WHEN j.rare_poster THEN 'posted by someone who rarely posts manual journals' END,
        CASE WHEN j.rare_pair THEN 'uses an account pair that is rarely used together' END,
        CASE WHEN j.threshold IS NOT NULL THEN 'just below the ' || j.threshold || ' approval threshold' END,
        CASE WHEN j.close_state = 'closed' THEN 'entered after the period was closed'
             WHEN j.close_state = 'reopened' THEN 'entered after the period was closed and reopened' END
      ], NULL) AS reasons,
      (CASE WHEN j.weekend OR j.holiday IS NOT NULL THEN 25 ELSE 0 END
       + CASE WHEN j.odd_hour THEN 20 ELSE 0 END
       + CASE WHEN j.round_amt THEN 20 ELSE 0 END
       + CASE WHEN j.rare_poster THEN 15 ELSE 0 END
       + CASE WHEN j.rare_pair THEN 15 ELSE 0 END
       + CASE WHEN j.threshold IS NOT NULL THEN 25 ELSE 0 END
       + CASE WHEN j.close_state IS NOT NULL THEN 30 ELSE 0 END) AS score
    FROM (
      SELECT e.id, e.entry_number, e.entry_date, e.created_at, t.total,
        extract(isodow FROM e.entry_date) IN (6, 7) AS weekend,
        (SELECT h.name FROM hr.holidays h WHERE h.tenant_id = p_tenant AND h.holiday_date = e.entry_date LIMIT 1) AS holiday,
        (e.created_at::time < time '06:00' OR e.created_at::time >= time '22:00') AS odd_hour,
        (t.total >= 1000 AND mod(t.total, 1000) = 0) AS round_amt,
        (v_manual_total >= 20 AND po.user_id IS NOT NULL AND (
          SELECT count(*) FROM accounting.journal_entries e2
          JOIN accounting.audit_log a2 ON a2.tenant_id = p_tenant AND a2.table_name = 'journal_entries'
            AND a2.action = 'insert' AND a2.row_id = e2.id::text AND a2.user_id = po.user_id
          WHERE e2.tenant_id = p_tenant AND e2.source_type = 'manual' AND e2.entry_date BETWEEN v_hist AND v_to
        ) <= greatest(2, 0.05 * v_manual_total)) AS rare_poster,
        (v_entry_total >= 50 AND EXISTS (
          SELECT 1 FROM accounting.journal_lines d
          JOIN accounting.journal_lines c ON c.entry_id = d.entry_id AND c.credit > 0
          WHERE d.entry_id = e.id AND d.debit > 0
            AND (SELECT count(DISTINCT d2.entry_id) FROM accounting.journal_lines d2
                 JOIN accounting.journal_lines c2 ON c2.entry_id = d2.entry_id AND c2.account_id = c.account_id AND c2.credit > 0
                 JOIN accounting.journal_entries e2 ON e2.id = d2.entry_id AND e2.entry_date BETWEEN v_hist AND v_to
                 WHERE d2.tenant_id = p_tenant AND d2.account_id = d.account_id AND d2.debit > 0) <= 1)) AS rare_pair,
        (SELECT min(ar.min_amount) FROM accounting.ap_approval_rules ar
          WHERE ar.tenant_id = p_tenant AND ar.is_active AND ar.min_amount > 0
            AND t.total >= 0.9 * ar.min_amount AND t.total < ar.min_amount) AS threshold,
        (SELECT CASE WHEN cp.status = 'closed' THEN 'closed' ELSE 'reopened' END
          FROM accounting.close_periods cp
          WHERE cp.tenant_id = p_tenant AND cp.period_month = date_trunc('month', e.entry_date)::date
            AND cp.closed_at IS NOT NULL AND e.created_at > cp.closed_at LIMIT 1) AS close_state
      FROM accounting.journal_entries e
      CROSS JOIN LATERAL (SELECT coalesce(sum(l.debit), 0) AS total FROM accounting.journal_lines l WHERE l.entry_id = e.id) t
      LEFT JOIN LATERAL (SELECT a.user_id FROM accounting.audit_log a WHERE a.tenant_id = p_tenant
        AND a.table_name = 'journal_entries' AND a.action = 'insert' AND a.row_id = e.id::text
        ORDER BY a.created_at LIMIT 1) po ON true
      WHERE e.tenant_id = p_tenant AND e.source_type = 'manual' AND e.entry_date BETWEEN v_from AND v_to
    ) j
  ) f
  WHERE cardinality(f.reasons) > 0;

  -- 3a. Statistical outliers: journal lines vs the account's 12-month history
  INSERT INTO pg_temp.anom_candidates
  SELECT 'z_line:' || x.id, 'outlier', least(100, 50 + round(((x.amt - s.mu) / s.sd - 3) * 10))::int,
    'Unusually large amount',
    format('%s on %s in account %s %s is %s standard deviations above its 12-month average of %s (%s postings).',
      x.amt, to_char(x.entry_date, 'DD Mon YYYY'), ac.code, ac.name, round((x.amt - s.mu) / s.sd, 1), round(s.mu, 2), s.n),
    'journal', x.entry_id, x.entry_date, x.amt,
    jsonb_build_array(jsonb_build_object('type', 'journal', 'id', x.entry_id, 'label', 'Journal #' || x.entry_number))
  FROM (
    SELECT l.id, l.entry_id, l.account_id, greatest(l.debit, l.credit) AS amt, e.entry_date, e.entry_number
    FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
    WHERE l.tenant_id = p_tenant AND e.entry_date BETWEEN v_from AND v_to AND greatest(l.debit, l.credit) > 0
  ) x
  JOIN (
    SELECT l.account_id, avg(greatest(l.debit, l.credit)) AS mu, stddev_samp(greatest(l.debit, l.credit)) AS sd, count(*) AS n
    FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
    WHERE l.tenant_id = p_tenant AND e.entry_date BETWEEN v_hist AND v_to AND greatest(l.debit, l.credit) > 0
    GROUP BY l.account_id
  ) s ON s.account_id = x.account_id
  JOIN accounting.accounts ac ON ac.id = x.account_id
  WHERE s.n >= 10 AND s.sd > 0 AND (x.amt - s.mu) / s.sd > 3;

  -- 3b. Statistical outliers: bills vs the vendor's 12-month history
  INSERT INTO pg_temp.anom_candidates
  SELECT 'z_bill:' || b.id, 'outlier', least(100, 50 + round(((b.amt - s.mu) / s.sd - 3) * 10))::int,
    'Unusually large bill',
    format('Bill %s from %s for %s is %s standard deviations above this vendor''s 12-month average of %s (%s bills).',
      b.bill_number, coalesce(v.name, 'a vendor'), b.amt, round((b.amt - s.mu) / s.sd, 1), round(s.mu, 2), s.n),
    'bill', b.id, b.bill_date, b.amt,
    jsonb_build_array(jsonb_build_object('type', 'bill', 'id', b.id, 'label', b.bill_number))
  FROM (SELECT id, vendor_id, bill_number, bill_date, coalesce(base_amount, amount) AS amt FROM accounting.bills
        WHERE tenant_id = p_tenant AND status <> 'void' AND bill_date BETWEEN v_from AND v_to) b
  JOIN (SELECT vendor_id, avg(coalesce(base_amount, amount)) AS mu, stddev_samp(coalesce(base_amount, amount)) AS sd, count(*) AS n
        FROM accounting.bills WHERE tenant_id = p_tenant AND status <> 'void' AND bill_date BETWEEN v_hist AND v_to
        GROUP BY vendor_id) s ON s.vendor_id = b.vendor_id
  LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
  WHERE s.n >= 6 AND s.sd > 0 AND (b.amt - s.mu) / s.sd > 3;

  -- 4. Benford's law per account and per vendor (scan period)
  SELECT accounting.benford_stats(array_agg(greatest(l.debit, l.credit))) INTO v_overall
  FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
  WHERE l.tenant_id = p_tenant AND e.entry_date BETWEEN v_from AND v_to;

  FOR r IN
    SELECT 'account' AS kind, ac.id, ac.code || ' ' || ac.name AS name,
      accounting.benford_stats(array_agg(greatest(l.debit, l.credit))) AS st
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts ac ON ac.id = l.account_id
    WHERE l.tenant_id = p_tenant AND e.entry_date BETWEEN v_from AND v_to AND greatest(l.debit, l.credit) >= 10
    GROUP BY ac.id, ac.code, ac.name HAVING count(*) >= 50
    UNION ALL
    SELECT 'vendor', v.id, v.name, accounting.benford_stats(array_agg(b.amount))
    FROM accounting.bills b JOIN accounting.vendors v ON v.id = b.vendor_id
    WHERE b.tenant_id = p_tenant AND b.status <> 'void' AND b.bill_date BETWEEN v_from AND v_to AND b.amount >= 10
    GROUP BY v.id, v.name HAVING count(*) >= 50
  LOOP
    v_entities := v_entities || jsonb_build_array(jsonb_build_object('kind', r.kind, 'id', r.id, 'name', r.name,
      'n', r.st->'n', 'mad', r.st->'mad', 'chi_square', r.st->'chi_square', 'verdict', r.st->>'verdict'));
    IF r.st->>'verdict' = 'nonconformity' THEN
      INSERT INTO pg_temp.anom_candidates VALUES (
        'benford:' || r.kind || ':' || r.id, 'benford',
        least(100, 50 + round(((r.st->>'mad')::numeric - 0.015) * 2000))::int,
        'Amounts do not follow Benford''s law',
        format('First digits of %s amounts for %s %s do not match the expected pattern (MAD %s, nonconformity above 0.015; chi-square %s vs 15.51). Look for made-up or split amounts.',
          r.st->>'n', r.kind, r.name, r.st->>'mad', r.st->>'chi_square'),
        r.kind, r.id, NULL, NULL,
        jsonb_build_array(jsonb_build_object('type', r.kind, 'id', r.id, 'label', r.name)));
    END IF;
  END LOOP;

  -- 5a. Vendor bank details match an employee's bank details
  INSERT INTO pg_temp.anom_candidates
  SELECT 'vendor_emp_bank:' || t.vendor_id || ':' || pp.employee_id, 'vendor_risk', 95, 'Vendor shares an employee''s bank account',
    format('Vendor %s has the same IBAN as employee %s %s.', coalesce(v.name, '?'), em.first_name, em.last_name),
    'vendor', t.vendor_id, NULL, NULL,
    jsonb_build_array(jsonb_build_object('type', 'vendor', 'id', t.vendor_id, 'label', v.name),
                      jsonb_build_object('type', 'employee', 'id', pp.employee_id, 'label', em.first_name || ' ' || em.last_name))
  FROM accounting.ap_vendor_terms t
  JOIN hr.payroll_profiles pp ON pp.tenant_id = t.tenant_id
    AND upper(regexp_replace(pp.iban, '[^A-Za-z0-9]', '', 'g')) = upper(regexp_replace(t.iban, '[^A-Za-z0-9]', '', 'g'))
  LEFT JOIN hr.employees em ON em.id = pp.employee_id
  LEFT JOIN accounting.vendors v ON v.id = t.vendor_id
  WHERE t.tenant_id = p_tenant AND length(regexp_replace(coalesce(t.iban, ''), '[^A-Za-z0-9]', '', 'g')) >= 8;

  -- 5b. Vendors sharing bank details with each other
  INSERT INTO pg_temp.anom_candidates
  SELECT 'vendor_shared_bank:' || t1.vendor_id || ':' || t2.vendor_id, 'vendor_risk', 80, 'Two vendors share a bank account',
    format('Vendors %s and %s have the same bank account details.', coalesce(v1.name, '?'), coalesce(v2.name, '?')),
    'vendor', t2.vendor_id, NULL, NULL,
    jsonb_build_array(jsonb_build_object('type', 'vendor', 'id', t1.vendor_id, 'label', v1.name),
                      jsonb_build_object('type', 'vendor', 'id', t2.vendor_id, 'label', v2.name))
  FROM accounting.ap_vendor_terms t1
  JOIN accounting.ap_vendor_terms t2 ON t2.tenant_id = t1.tenant_id AND t1.vendor_id < t2.vendor_id AND (
    (length(regexp_replace(coalesce(t1.iban, ''), '[^A-Za-z0-9]', '', 'g')) >= 8
      AND upper(regexp_replace(t1.iban, '[^A-Za-z0-9]', '', 'g')) = upper(regexp_replace(t2.iban, '[^A-Za-z0-9]', '', 'g')))
    OR (length(regexp_replace(coalesce(t1.account_number, ''), '[^A-Za-z0-9]', '', 'g')) >= 4
      AND upper(regexp_replace(t1.account_number, '[^A-Za-z0-9]', '', 'g')) = upper(regexp_replace(t2.account_number, '[^A-Za-z0-9]', '', 'g'))
      AND upper(regexp_replace(coalesce(t1.routing_code, ''), '[^A-Za-z0-9]', '', 'g')) = upper(regexp_replace(coalesce(t2.routing_code, ''), '[^A-Za-z0-9]', '', 'g'))))
  LEFT JOIN accounting.vendors v1 ON v1.id = t1.vendor_id
  LEFT JOIN accounting.vendors v2 ON v2.id = t2.vendor_id
  WHERE t1.tenant_id = p_tenant;

  -- 5c. Vendor created and paid the same day
  INSERT INTO pg_temp.anom_candidates
  SELECT 'vendor_new_paid:' || p.id, 'vendor_risk', 60, 'New vendor paid the same day',
    format('%s was created on %s and paid %s the same day.', coalesce(v.name, 'A vendor'), to_char(v.created_at, 'DD Mon YYYY'), p.amount),
    'payment', p.id, p.payment_date, p.amount,
    jsonb_build_array(jsonb_build_object('type', 'vendor', 'id', v.id, 'label', v.name),
                      jsonb_build_object('type', 'bill', 'id', b.id, 'label', b.bill_number))
  FROM accounting.payments p
  JOIN accounting.bills b ON b.id = p.bill_id
  JOIN accounting.vendors v ON v.id = b.vendor_id
  WHERE p.tenant_id = p_tenant AND p.voided_at IS NULL AND p.payment_date BETWEEN v_from AND v_to
    AND p.payment_date = v.created_at::date;

  -- 5d. Vendor bank details changed shortly (14 days) before a payment
  INSERT INTO pg_temp.anom_candidates
  SELECT 'bank_change_pay:' || p.id, 'vendor_risk', 75, 'Bank details changed just before payment',
    format('Payment details for %s were changed on %s, %s day(s) before a payment of %s.',
      coalesce(v.name, 'a vendor'), to_char(ch.changed_at, 'DD Mon YYYY HH24:MI'),
      (p.created_at::date - ch.changed_at::date), p.amount),
    'payment', p.id, p.payment_date, p.amount,
    jsonb_build_array(jsonb_build_object('type', 'vendor', 'id', v.id, 'label', v.name),
                      jsonb_build_object('type', 'bill', 'id', b.id, 'label', b.bill_number))
  FROM accounting.payments p
  JOIN accounting.bills b ON b.id = p.bill_id
  JOIN accounting.vendors v ON v.id = b.vendor_id
  CROSS JOIN LATERAL (
    SELECT max(c.at) AS changed_at FROM (
      SELECT (t.updated_at AT TIME ZONE 'UTC') AS at FROM accounting.ap_vendor_terms t
        WHERE t.vendor_id = v.id AND t.tenant_id = p_tenant
          AND coalesce(t.iban, t.account_number) IS NOT NULL
          AND t.updated_at > (v.created_at AT TIME ZONE 'UTC') + interval '1 day'
      UNION ALL
      SELECT a.created_at FROM accounting.audit_log a
        WHERE a.tenant_id = p_tenant AND a.table_name IN ('vendors', 'ap_vendor_terms') AND a.action = 'update'
          AND a.row_id = v.id::text AND a.changes::text ~* '(iban|account_number|routing|swift|bank)'
    ) c WHERE c.at <= p.created_at AND c.at >= p.created_at - interval '14 days'
  ) ch
  WHERE p.tenant_id = p_tenant AND p.voided_at IS NULL AND p.payment_date BETWEEN v_from AND v_to
    AND ch.changed_at IS NOT NULL;

  -- 6. Number sequences: duplicates and gaps
  INSERT INTO pg_temp.anom_candidates
  SELECT 'seq_dup:' || s.kind || ':' || upper(s.num), 'sequence', 70, 'Duplicate document number',
    format('%s %s is used by %s documents.', initcap(s.kind), min(s.num), count(*)),
    s.kind, (array_agg(s.id ORDER BY s.created_at DESC))[1], max(s.d), NULL,
    jsonb_agg(jsonb_build_object('type', s.kind, 'id', s.id, 'label', s.num))
  FROM (
    SELECT 'invoice' AS kind, id, invoice_number AS num, invoice_date AS d, created_at FROM accounting.invoices
      WHERE tenant_id = p_tenant AND nullif(trim(invoice_number), '') IS NOT NULL
    UNION ALL
    SELECT 'bill', id, bill_number, bill_date, created_at FROM accounting.bills
      WHERE tenant_id = p_tenant AND nullif(trim(bill_number), '') IS NOT NULL
  ) s
  GROUP BY s.kind, upper(s.num)
  HAVING count(*) > 1 AND max(s.d) BETWEEN v_from AND v_to;

  INSERT INTO pg_temp.anom_candidates
  SELECT 'seq_gap:' || g.kind || ':' || g.prefix || ':' || g.n || '-' || g.next_n, 'sequence',
    least(65, 35 + (g.next_n - g.n - 1) * 5)::int, 'Gap in document numbers',
    format('%s numbers between %s and %s are missing (%s number(s)).', initcap(g.kind), g.num, g.next_num, g.next_n - g.n - 1),
    g.kind, g.id, g.d, NULL,
    jsonb_build_array(jsonb_build_object('type', g.kind, 'id', g.id, 'label', g.num),
                      jsonb_build_object('type', g.kind, 'id', g.next_id, 'label', g.next_num))
  FROM (
    SELECT q.*, lead(q.n) OVER w AS next_n, lead(q.num) OVER w AS next_num, lead(q.id) OVER w AS next_id
    FROM (
      SELECT kind, id, num, d, substring(num FROM '^(.*?)[0-9]+$') AS prefix, substring(num FROM '([0-9]+)$')::bigint AS n
      FROM (
        SELECT 'invoice' AS kind, id, invoice_number AS num, invoice_date AS d FROM accounting.invoices
          WHERE tenant_id = p_tenant AND invoice_number ~ '[0-9]{1,15}$'
        UNION ALL
        SELECT 'bill', id, bill_number, bill_date FROM accounting.bills
          WHERE tenant_id = p_tenant AND bill_number ~ '[0-9]{1,15}$'
      ) raw
      WHERE length(substring(num FROM '([0-9]+)$')) <= 15
    ) q
    WINDOW w AS (PARTITION BY q.kind, q.prefix ORDER BY q.n, q.id)
  ) g
  WHERE g.next_n - g.n > 1 AND g.next_n - g.n <= 1000 AND g.d BETWEEN v_from AND v_to;

  -- Upsert. Status, reviewer and note are never touched by a scan.
  WITH up AS (
    INSERT INTO accounting.anomaly_findings AS f (tenant_id, finding_key, detector, severity, score, title, reason,
      record_type, record_id, record_date, amount, links, first_run_id, last_run_id)
    SELECT DISTINCT ON (c.finding_key) p_tenant, c.finding_key, c.detector,
      CASE WHEN c.score >= 75 THEN 'high' WHEN c.score >= 50 THEN 'medium' ELSE 'low' END,
      greatest(0, least(100, c.score)), c.title, left(c.reason, 2000), c.record_type, c.record_id, c.record_date,
      round(c.amount, 2), coalesce(c.links, '[]'::jsonb), v_run, v_run
    FROM pg_temp.anom_candidates c
    ORDER BY c.finding_key, c.score DESC
    ON CONFLICT (tenant_id, finding_key) DO UPDATE SET
      severity = EXCLUDED.severity, score = EXCLUDED.score, title = EXCLUDED.title, reason = EXCLUDED.reason,
      record_type = EXCLUDED.record_type, record_id = EXCLUDED.record_id, record_date = EXCLUDED.record_date,
      amount = EXCLUDED.amount, links = EXCLUDED.links, last_run_id = EXCLUDED.last_run_id, last_seen_at = now()
    RETURNING (xmax = 0) AS inserted
  )
  SELECT count(*), count(*) FILTER (WHERE inserted) INTO v_found, v_new FROM up;

  UPDATE accounting.anomaly_runs SET found = v_found, new_findings = v_new, finished_at = now(),
    benford = jsonb_build_object('overall', v_overall, 'entities', v_entities)
  WHERE id = v_run;

  DROP TABLE IF EXISTS pg_temp.anom_candidates;
  RETURN jsonb_build_object('run_id', v_run, 'found', v_found, 'new', v_new, 'from', v_from, 'to', v_to);
END;
$$;

-- ---------------------------------------------------------------------------
-- Review a finding
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.review_anomaly(p_tenant uuid, p_finding uuid, p_status text, p_note text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_status NOT IN ('new', 'reviewing', 'dismissed', 'confirmed') THEN
    RAISE EXCEPTION 'Unknown status';
  END IF;
  IF p_status IN ('dismissed', 'confirmed') AND nullif(trim(p_note), '') IS NULL THEN
    RAISE EXCEPTION 'Add a note explaining your decision';
  END IF;
  IF length(p_note) > 2000 THEN
    RAISE EXCEPTION 'Keep the note under 2000 characters';
  END IF;
  UPDATE accounting.anomaly_findings
     SET status = p_status, note = coalesce(nullif(trim(p_note), ''), note), reviewer = auth.uid(), reviewed_at = now()
   WHERE id = p_finding AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Finding not found';
  END IF;
END;
$$;

-- ---------------------------------------------------------------------------
-- Overview: counts, latest run, findings, Benford summary
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.anomaly_overview(p_tenant uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_run accounting.anomaly_runs;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_run FROM accounting.anomaly_runs WHERE tenant_id = p_tenant AND finished_at IS NOT NULL
    ORDER BY started_at DESC LIMIT 1;
  RETURN jsonb_build_object(
    'last_run', CASE WHEN v_run.id IS NULL THEN NULL ELSE jsonb_build_object('id', v_run.id, 'from', v_run.period_from,
      'to', v_run.period_to, 'found', v_run.found, 'new', v_run.new_findings, 'at', v_run.finished_at) END,
    'benford', v_run.benford,
    'by_detector', coalesce((SELECT jsonb_object_agg(detector, jsonb_build_object('open', o, 'total', t, 'high', h)) FROM (
        SELECT detector, count(*) FILTER (WHERE status IN ('new', 'reviewing')) o, count(*) t,
          count(*) FILTER (WHERE severity = 'high' AND status IN ('new', 'reviewing')) h
        FROM accounting.anomaly_findings WHERE tenant_id = p_tenant GROUP BY detector) x), '{}'::jsonb),
    'by_severity', coalesce((SELECT jsonb_object_agg(severity, n) FROM (
        SELECT severity, count(*) n FROM accounting.anomaly_findings
        WHERE tenant_id = p_tenant AND status IN ('new', 'reviewing') GROUP BY severity) x), '{}'::jsonb),
    'by_status', coalesce((SELECT jsonb_object_agg(status, n) FROM (
        SELECT status, count(*) n FROM accounting.anomaly_findings WHERE tenant_id = p_tenant GROUP BY status) x), '{}'::jsonb),
    'findings', coalesce((SELECT jsonb_agg(to_jsonb(f) - 'tenant_id' ORDER BY
        CASE f.status WHEN 'new' THEN 0 WHEN 'reviewing' THEN 1 WHEN 'confirmed' THEN 2 ELSE 3 END, f.score DESC, f.last_seen_at DESC)
      FROM (SELECT * FROM accounting.anomaly_findings WHERE tenant_id = p_tenant
            ORDER BY CASE status WHEN 'new' THEN 0 WHEN 'reviewing' THEN 1 WHEN 'confirmed' THEN 2 ELSE 3 END, score DESC
            LIMIT 1000) f), '[]'::jsonb)
  );
END;
$$;

-- Benford digits for the chart: all journal lines, one account, or one vendor's bills.
CREATE OR REPLACE FUNCTION accounting.anomaly_benford(p_tenant uuid, p_from date, p_to date, p_kind text, p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_from date := coalesce(p_from, current_date - 365);
  v_to date := coalesce(p_to, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_kind = 'vendor' THEN
    RETURN (SELECT accounting.benford_stats(array_agg(b.amount)) FROM accounting.bills b
      WHERE b.tenant_id = p_tenant AND b.vendor_id = p_id AND b.status <> 'void' AND b.bill_date BETWEEN v_from AND v_to);
  END IF;
  RETURN (SELECT accounting.benford_stats(array_agg(greatest(l.debit, l.credit)))
    FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
    WHERE l.tenant_id = p_tenant AND e.entry_date BETWEEN v_from AND v_to
      AND (p_kind IS DISTINCT FROM 'account' OR l.account_id = p_id));
END;
$$;

REVOKE ALL ON FUNCTION accounting.run_anomaly_scan(uuid, date, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.review_anomaly(uuid, uuid, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.anomaly_overview(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.anomaly_benford(uuid, date, date, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.run_anomaly_scan(uuid, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.review_anomaly(uuid, uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.anomaly_overview(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.anomaly_benford(uuid, date, date, text, uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
