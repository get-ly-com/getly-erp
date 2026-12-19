-- 8685 Fast reports at scale: per-account monthly balance cache.
--
-- Today trial_balance / balance_sheet / profit_and_loss sum every journal line of a tenant
-- (join lines -> entries on entry_date). That grows linearly with history. This migration
-- adds accounting.account_month_balances, one row per (tenant, account, month, is_closing),
-- kept exactly in sync with accounting.journal_lines, plus two helpers that answer any date
-- range from whole cached months + raw lines only for the partial edge months.
--
-- The existing report functions are NOT changed here. Switch them over in a later migration
-- once the verification query at the bottom has returned zero rows on live.
--
-- Sync rules
--   * journal_lines are insert-only (accounting.protect_journal). AFTER INSERT statement trigger
--     with a transition table adds amounts, month taken from journal_entries.entry_date.
--   * protect_journal's only UPDATE exception changes cost_center_id / dims. The cache has no
--     cost centre column, so those updates cannot change it. No UPDATE trigger on lines needed.
--   * DELETE of lines only happens when the tenant row is already gone (protect_journal lets it
--     through). The cache rows go with the tenant via ON DELETE CASCADE; an AFTER DELETE
--     statement trigger also subtracts, for safety (no-op when the rows are already gone).
--   * If a journal_entries.entry_date or source_type ever changes (should be blocked by
--     protect_journal, but cheap to cover), the entry's amounts are moved between cache rows.
--   * is_closing = (source_type = 'closing') so P&L (which excludes closing entries) can use it.


CREATE TABLE IF NOT EXISTS accounting.account_month_balances (
  tenant_id  UUID    NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id UUID    NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  month      DATE    NOT NULL CHECK (month = date_trunc('month', month)::date),
  is_closing BOOLEAN NOT NULL DEFAULT false,
  debit      NUMERIC NOT NULL DEFAULT 0,
  credit     NUMERIC NOT NULL DEFAULT 0,
  line_count BIGINT  NOT NULL DEFAULT 0,
  PRIMARY KEY (tenant_id, month, account_id, is_closing)
);
CREATE INDEX IF NOT EXISTS account_month_balances_account_idx
  ON accounting.account_month_balances (tenant_id, account_id, month);

ALTER TABLE accounting.account_month_balances ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.account_month_balances FROM PUBLIC, anon, authenticated;
GRANT SELECT ON accounting.account_month_balances TO authenticated;
DROP POLICY IF EXISTS tenant_rows ON accounting.account_month_balances;
CREATE POLICY tenant_rows ON accounting.account_month_balances FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));

-- Helps the raw edge-month scans and the existing reports (lines by entry, entries by date).
CREATE INDEX IF NOT EXISTS journal_entries_tenant_date_idx
  ON accounting.journal_entries (tenant_id, entry_date) INCLUDE (id, source_type);

-- ---------------------------------------------------------------- triggers
CREATE OR REPLACE FUNCTION accounting.amb_lines_ins()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  INSERT INTO accounting.account_month_balances AS b
    (tenant_id, account_id, month, is_closing, debit, credit, line_count)
  SELECT n.tenant_id, n.account_id, date_trunc('month', e.entry_date)::date,
         (e.source_type = 'closing'), sum(n.debit), sum(n.credit), count(*)
  FROM new_lines n
  JOIN accounting.journal_entries e ON e.id = n.entry_id AND e.tenant_id = n.tenant_id
  GROUP BY 1, 2, 3, 4
  ORDER BY 1, 3, 2, 4            -- fixed lock order: avoids deadlocks between batches
  ON CONFLICT (tenant_id, month, account_id, is_closing) DO UPDATE
    SET debit = b.debit + EXCLUDED.debit,
        credit = b.credit + EXCLUDED.credit,
        line_count = b.line_count + EXCLUDED.line_count;
  RETURN NULL;
END $function$;

CREATE OR REPLACE FUNCTION accounting.amb_lines_del()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  -- Entry rows may already be gone (cascade). Fall back: nothing to subtract when the tenant
  -- is gone, because the cache rows cascade with the tenant too.
  UPDATE accounting.account_month_balances b
     SET debit = b.debit - d.debit, credit = b.credit - d.credit, line_count = b.line_count - d.cnt
    FROM (SELECT o.tenant_id, o.account_id, date_trunc('month', e.entry_date)::date AS month,
                 (e.source_type = 'closing') AS is_closing,
                 sum(o.debit) AS debit, sum(o.credit) AS credit, count(*) AS cnt
            FROM old_lines o
            JOIN accounting.journal_entries e ON e.id = o.entry_id AND e.tenant_id = o.tenant_id
           GROUP BY 1, 2, 3, 4) d
   WHERE b.tenant_id = d.tenant_id AND b.account_id = d.account_id
     AND b.month = d.month AND b.is_closing = d.is_closing;
  RETURN NULL;
END $function$;

CREATE OR REPLACE FUNCTION accounting.amb_entry_move()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_old_m DATE := date_trunc('month', OLD.entry_date)::date;
  v_new_m DATE := date_trunc('month', NEW.entry_date)::date;
  v_old_c BOOLEAN := (OLD.source_type = 'closing');
  v_new_c BOOLEAN := (NEW.source_type = 'closing');
BEGIN
  IF v_old_m = v_new_m AND v_old_c = v_new_c THEN RETURN NULL; END IF;

  UPDATE accounting.account_month_balances b
     SET debit = b.debit - s.debit, credit = b.credit - s.credit, line_count = b.line_count - s.cnt
    FROM (SELECT l.account_id, sum(l.debit) AS debit, sum(l.credit) AS credit, count(*) AS cnt
            FROM accounting.journal_lines l
           WHERE l.entry_id = NEW.id AND l.tenant_id = NEW.tenant_id GROUP BY 1) s
   WHERE b.tenant_id = NEW.tenant_id AND b.account_id = s.account_id
     AND b.month = v_old_m AND b.is_closing = v_old_c;

  INSERT INTO accounting.account_month_balances AS b
    (tenant_id, account_id, month, is_closing, debit, credit, line_count)
  SELECT NEW.tenant_id, l.account_id, v_new_m, v_new_c, sum(l.debit), sum(l.credit), count(*)
    FROM accounting.journal_lines l
   WHERE l.entry_id = NEW.id AND l.tenant_id = NEW.tenant_id
   GROUP BY l.account_id
   ORDER BY l.account_id
  ON CONFLICT (tenant_id, month, account_id, is_closing) DO UPDATE
    SET debit = b.debit + EXCLUDED.debit,
        credit = b.credit + EXCLUDED.credit,
        line_count = b.line_count + EXCLUDED.line_count;
  RETURN NULL;
END $function$;

REVOKE ALL ON FUNCTION accounting.amb_lines_ins()  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.amb_lines_del()  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.amb_entry_move() FROM PUBLIC, anon, authenticated;

-- Block writers while the trigger is installed and the backfill runs, so no line is
-- counted twice or missed. Reads continue. Held only until COMMIT.
LOCK TABLE accounting.journal_lines IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE accounting.journal_entries IN SHARE ROW EXCLUSIVE MODE;

DROP TRIGGER IF EXISTS z_amb_lines_ins ON accounting.journal_lines;
CREATE TRIGGER z_amb_lines_ins
  AFTER INSERT ON accounting.journal_lines
  REFERENCING NEW TABLE AS new_lines
  FOR EACH STATEMENT EXECUTE FUNCTION accounting.amb_lines_ins();

DROP TRIGGER IF EXISTS z_amb_lines_del ON accounting.journal_lines;
CREATE TRIGGER z_amb_lines_del
  AFTER DELETE ON accounting.journal_lines
  REFERENCING OLD TABLE AS old_lines
  FOR EACH STATEMENT EXECUTE FUNCTION accounting.amb_lines_del();

DROP TRIGGER IF EXISTS z_amb_entry_move ON accounting.journal_entries;
CREATE TRIGGER z_amb_entry_move
  AFTER UPDATE OF entry_date, source_type ON accounting.journal_entries
  FOR EACH ROW EXECUTE FUNCTION accounting.amb_entry_move();

-- ---------------------------------------------------------------- one-time backfill
TRUNCATE accounting.account_month_balances;
INSERT INTO accounting.account_month_balances
  (tenant_id, account_id, month, is_closing, debit, credit, line_count)
SELECT l.tenant_id, l.account_id, date_trunc('month', e.entry_date)::date,
       (e.source_type = 'closing'), sum(l.debit), sum(l.credit), count(*)
FROM accounting.journal_lines l
JOIN accounting.journal_entries e ON e.id = l.entry_id AND e.tenant_id = l.tenant_id
GROUP BY 1, 2, 3, 4;

-- ---------------------------------------------------------------- read helpers
-- Sums per account for entry_date in [p_from, p_to]. p_from NULL = from the beginning.
-- Whole months come from the cache; partial edge months from raw lines.
-- SECURITY INVOKER (like the existing report functions): RLS on the cache and on
-- journal_lines/entries limits callers to their own tenants; service_role sees all.
CREATE OR REPLACE FUNCTION accounting.balances_between(
  p_tenant UUID, p_from DATE, p_to DATE, p_include_closing BOOLEAN DEFAULT true)
RETURNS TABLE (account_id UUID, debit NUMERIC, credit NUMERIC)
LANGUAGE sql
STABLE
SET search_path TO ''
AS $function$
  WITH r AS (
    SELECT
      -- first whole month: month of p_from if p_from is its 1st day, else the next one
      CASE WHEN p_from IS NULL THEN '-infinity'::date
           WHEN p_from = date_trunc('month', p_from)::date THEN p_from
           ELSE (date_trunc('month', p_from) + interval '1 month')::date END AS fw,
      -- end (exclusive) of last whole month: first day of the month containing p_to + 1
      date_trunc('month', p_to + 1)::date AS lw_end
  ), parts AS (
    -- whole months from the cache
    SELECT b.account_id, b.debit, b.credit
      FROM accounting.account_month_balances b, r
     WHERE b.tenant_id = p_tenant AND r.fw < r.lw_end
       AND b.month >= r.fw AND b.month < r.lw_end
       AND (p_include_closing OR NOT b.is_closing)
    UNION ALL
    -- raw lines outside the whole-month window (or everything when there is no whole month)
    SELECT l.account_id, l.debit, l.credit
      FROM r, accounting.journal_entries e
      JOIN accounting.journal_lines l ON l.entry_id = e.id AND l.tenant_id = e.tenant_id
     WHERE e.tenant_id = p_tenant
       AND (p_from IS NULL OR e.entry_date >= p_from) AND e.entry_date <= p_to
       AND (r.fw >= r.lw_end OR e.entry_date < r.fw OR e.entry_date >= r.lw_end)
       AND (p_include_closing OR e.source_type <> 'closing')
  )
  SELECT account_id, sum(debit), sum(credit) FROM parts GROUP BY account_id;
$function$;

CREATE OR REPLACE FUNCTION accounting.balance_as_of(
  p_tenant UUID, p_as_of DATE, p_include_closing BOOLEAN DEFAULT true)
RETURNS TABLE (account_id UUID, debit NUMERIC, credit NUMERIC)
LANGUAGE sql
STABLE
SET search_path TO ''
AS $function$
  SELECT * FROM accounting.balances_between(p_tenant, NULL, p_as_of, p_include_closing);
$function$;

REVOKE ALL ON FUNCTION accounting.balances_between(UUID, DATE, DATE, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.balance_as_of(UUID, DATE, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.balances_between(UUID, DATE, DATE, BOOLEAN) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION accounting.balance_as_of(UUID, DATE, BOOLEAN) TO authenticated, service_role;


-- ---------------------------------------------------------------- verification (run as service role)
-- 1) Cache == raw, every tenant/account/month/closing bucket. Must return 0 rows.
-- WITH raw AS (
--   SELECT l.tenant_id, l.account_id, date_trunc('month', e.entry_date)::date AS month,
--          (e.source_type = 'closing') AS is_closing,
--          sum(l.debit) AS debit, sum(l.credit) AS credit, count(*) AS line_count
--   FROM accounting.journal_lines l
--   JOIN accounting.journal_entries e ON e.id = l.entry_id AND e.tenant_id = l.tenant_id
--   GROUP BY 1, 2, 3, 4)
-- SELECT coalesce(r.tenant_id, c.tenant_id) AS tenant_id, coalesce(r.account_id, c.account_id) AS account_id,
--        coalesce(r.month, c.month) AS month, r.debit AS raw_dr, c.debit AS cache_dr,
--        r.credit AS raw_cr, c.credit AS cache_cr
-- FROM raw r
-- FULL JOIN accounting.account_month_balances c
--   ON c.tenant_id = r.tenant_id AND c.account_id = r.account_id
--  AND c.month = r.month AND c.is_closing = r.is_closing
-- WHERE coalesce(r.debit, 0) <> coalesce(c.debit, 0)
--    OR coalesce(r.credit, 0) <> coalesce(c.credit, 0)
--    OR coalesce(r.line_count, 0) <> coalesce(c.line_count, 0);
--
-- 2) Helper == trial_balance for every tenant at a mid-month date. Must return 0 rows.
-- SELECT t.id, tb.account_id
-- FROM public.tenants t
-- CROSS JOIN LATERAL accounting.trial_balance(t.id, DATE '2026-12-17') tb
-- LEFT JOIN LATERAL accounting.balance_as_of(t.id, DATE '2026-12-17') h ON h.account_id = tb.account_id
-- WHERE tb.debit <> coalesce(h.debit, 0) OR tb.credit <> coalesce(h.credit, 0);
--
-- 3) Speed: EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM accounting.balance_as_of('<tenant>', current_date);
--    vs     EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM accounting.trial_balance('<tenant>', current_date);
