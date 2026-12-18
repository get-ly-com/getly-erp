-- 8682: books check, every company, every night.
-- core.integrity_report (12 checks per company) already existed but nothing ran it across the
-- platform or kept history. This adds:
--   core.books_extra(tenant)   3 more checks: trial balance totals zero, every posted invoice
--                              and bill has its journal, no negative or two-sided journal lines.
--   core.books_check_runs / core.books_check_findings   history of each run.
--   core.books_check_all()     runs both for every company, stores what fails, and marks a
--                              finding "new" when that company did not fail that check last run.
--   core.books_check_latest()  platform admins: the latest run with company names.
--   nightly cron at 02:40 UTC.

CREATE TABLE IF NOT EXISTS core.books_check_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  ran_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at TIMESTAMPTZ,
  companies INT NOT NULL DEFAULT 0,
  failing_companies INT NOT NULL DEFAULT 0,
  critical INT NOT NULL DEFAULT 0,
  warnings INT NOT NULL DEFAULT 0,
  new_critical INT NOT NULL DEFAULT 0,
  errors INT NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS core.books_check_findings (
  id BIGSERIAL PRIMARY KEY,
  run_id UUID NOT NULL REFERENCES core.books_check_runs(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,
  check_key TEXT NOT NULL,
  severity TEXT NOT NULL,
  count NUMERIC NOT NULL,
  sample JSONB,
  is_new BOOLEAN NOT NULL DEFAULT false
);
CREATE INDEX IF NOT EXISTS books_check_findings_run_idx ON core.books_check_findings (run_id);
ALTER TABLE core.books_check_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.books_check_findings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON core.books_check_runs, core.books_check_findings FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION core.books_extra(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_out JSONB := '[]'; v_n NUMERIC; v_sample JSONB;
BEGIN
  -- Trial balance: all debits less all credits must be zero
  SELECT round(coalesce(sum(debit - credit), 0), 2) INTO v_n FROM accounting.journal_lines WHERE tenant_id = p_tenant;
  v_out := v_out || jsonb_build_object('check', 'trial_balance_off', 'severity', 'critical',
    'count', CASE WHEN abs(v_n) > 0.005 THEN 1 ELSE 0 END, 'sample', jsonb_build_array(jsonb_build_object('difference', v_n)));

  -- Posted documents with no journal
  SELECT count(*), coalesce(jsonb_agg(x) FILTER (WHERE rn <= 5), '[]') INTO v_n, v_sample FROM (
    SELECT jsonb_build_object('type', 'invoice', 'number', i.invoice_number, 'status', i.status) x,
           row_number() OVER (ORDER BY i.created_at DESC) rn
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid')
      AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries e WHERE e.tenant_id = p_tenant AND e.source_type = 'invoice' AND e.source_id = i.id)
    UNION ALL
    SELECT jsonb_build_object('type', 'bill', 'number', b.bill_number, 'status', b.status),
           row_number() OVER (ORDER BY b.created_at DESC)
    FROM accounting.bills b
    WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial', 'paid')
      AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries e WHERE e.tenant_id = p_tenant AND e.source_type = 'bill' AND e.source_id = b.id)
  ) s;
  v_out := v_out || jsonb_build_object('check', 'posting_missing', 'severity', 'critical', 'count', v_n, 'sample', v_sample);

  -- Journal lines that are negative or carry both a debit and a credit
  SELECT count(*) INTO v_n FROM accounting.journal_lines
   WHERE tenant_id = p_tenant AND (debit < 0 OR credit < 0 OR (debit > 0 AND credit > 0));
  v_out := v_out || jsonb_build_object('check', 'bad_line_amounts', 'severity', 'critical', 'count', v_n, 'sample', '[]'::jsonb);

  RETURN v_out;
END $function$;

CREATE OR REPLACE FUNCTION core.books_check_all()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_run UUID; v_prev UUID; t RECORD; f JSONB; v_findings JSONB;
  v_companies INT := 0; v_errors INT := 0;
BEGIN
  IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'This runs on the nightly schedule only'; END IF;
  SELECT id INTO v_prev FROM core.books_check_runs WHERE finished_at IS NOT NULL ORDER BY ran_at DESC LIMIT 1;
  INSERT INTO core.books_check_runs DEFAULT VALUES RETURNING id INTO v_run;

  FOR t IN SELECT id FROM public.tenants LOOP
    v_companies := v_companies + 1;
    BEGIN
      v_findings := coalesce(core.integrity_report(t.id)->'findings', '[]'::jsonb) || core.books_extra(t.id);
      FOR f IN SELECT * FROM jsonb_array_elements(v_findings) LOOP
        IF coalesce((f->>'count')::numeric, 0) > 0 THEN
          INSERT INTO core.books_check_findings (run_id, tenant_id, check_key, severity, count, sample, is_new)
          VALUES (v_run, t.id, f->>'check', coalesce(f->>'severity', 'warning'), (f->>'count')::numeric, f->'sample',
                  v_prev IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.books_check_findings p
                    WHERE p.run_id = v_prev AND p.tenant_id = t.id AND p.check_key = f->>'check'));
        END IF;
      END LOOP;
    EXCEPTION WHEN OTHERS THEN
      v_errors := v_errors + 1;
      INSERT INTO core.books_check_findings (run_id, tenant_id, check_key, severity, count, sample, is_new)
      VALUES (v_run, t.id, 'check_failed', 'critical', 1, jsonb_build_array(jsonb_build_object('error', left(SQLERRM, 300))), false);
    END;
  END LOOP;

  UPDATE core.books_check_runs r SET finished_at = clock_timestamp(), companies = v_companies, errors = v_errors,
    failing_companies = (SELECT count(DISTINCT tenant_id) FROM core.books_check_findings WHERE run_id = v_run),
    critical = (SELECT count(*) FROM core.books_check_findings WHERE run_id = v_run AND severity = 'critical'),
    warnings = (SELECT count(*) FROM core.books_check_findings WHERE run_id = v_run AND severity <> 'critical'),
    new_critical = (SELECT count(*) FROM core.books_check_findings WHERE run_id = v_run AND severity = 'critical' AND is_new)
  WHERE r.id = v_run;

  -- Keep 90 days of history
  DELETE FROM core.books_check_runs WHERE ran_at < now() - interval '90 days';

  RETURN (SELECT to_jsonb(r) FROM core.books_check_runs r WHERE r.id = v_run);
END $function$;

CREATE OR REPLACE FUNCTION core.books_check_latest()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_run UUID;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Platform admins only';
  END IF;
  SELECT id INTO v_run FROM core.books_check_runs WHERE finished_at IS NOT NULL ORDER BY ran_at DESC LIMIT 1;
  RETURN jsonb_build_object(
    'run', (SELECT to_jsonb(r) FROM core.books_check_runs r WHERE r.id = v_run),
    'history', coalesce((SELECT jsonb_agg(jsonb_build_object('ran_at', ran_at, 'critical', critical, 'warnings', warnings,
        'new_critical', new_critical, 'failing_companies', failing_companies) ORDER BY ran_at DESC)
      FROM (SELECT * FROM core.books_check_runs WHERE finished_at IS NOT NULL ORDER BY ran_at DESC LIMIT 30) h), '[]'::jsonb),
    'findings', coalesce((SELECT jsonb_agg(jsonb_build_object('tenant_id', f.tenant_id, 'company', t.name, 'check', f.check_key,
        'severity', f.severity, 'count', f.count, 'sample', f.sample, 'is_new', f.is_new)
        ORDER BY (f.severity = 'critical') DESC, f.is_new DESC, f.check_key, t.name)
      FROM core.books_check_findings f LEFT JOIN public.tenants t ON t.id = f.tenant_id WHERE f.run_id = v_run), '[]'::jsonb));
END $function$;

REVOKE ALL ON FUNCTION core.books_extra(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.books_check_all() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.books_check_latest() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.books_check_latest() TO authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule('books-check-nightly') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'books-check-nightly');
  PERFORM cron.schedule('books-check-nightly', '40 2 * * *', 'SELECT core.books_check_all()');
END $$;
