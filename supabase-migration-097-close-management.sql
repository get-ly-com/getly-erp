-- 097: Month-end close management (checklist, account reconciliations, flux analysis, sign-off).
-- A close period is one calendar month. Completing it needs every task reviewed, every
-- balance sheet reconciliation reviewed and every flagged flux line explained, then moves
-- the ledger lock date forward through accounting.set_lock_date (the same control as the
-- Lock date setting).

CREATE TABLE accounting.close_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  flux_pct NUMERIC(7, 4) NOT NULL DEFAULT 0.10 CHECK (flux_pct >= 0),
  flux_abs NUMERIC(18, 2) NOT NULL DEFAULT 1000 CHECK (flux_abs >= 0),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE TABLE accounting.close_task_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 200),
  sort INTEGER NOT NULL DEFAULT 0,
  due_day INTEGER NOT NULL DEFAULT 5 CHECK (due_day BETWEEN 1 AND 31),
  owner_id UUID,
  UNIQUE (tenant_id, title)
);

CREATE TABLE accounting.close_periods (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period_month DATE NOT NULL CHECK (period_month = date_trunc('month', period_month)::date),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  closed_by UUID,
  closed_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE (tenant_id, period_month)
);

CREATE TABLE accounting.close_tasks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period_id UUID NOT NULL REFERENCES accounting.close_periods(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  sort INTEGER NOT NULL DEFAULT 0,
  owner_id UUID,
  due_day INTEGER NOT NULL DEFAULT 5 CHECK (due_day BETWEEN 1 AND 31),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done', 'reviewed')),
  notes TEXT CHECK (length(notes) <= 2000),
  done_by UUID, done_at TIMESTAMP,
  reviewed_by UUID, reviewed_at TIMESTAMP
);
CREATE INDEX close_tasks_period ON accounting.close_tasks (period_id);

CREATE TABLE accounting.close_recs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period_id UUID NOT NULL REFERENCES accounting.close_periods(id) ON DELETE CASCADE,
  account_code TEXT NOT NULL,
  ledger_balance NUMERIC(18, 2) NOT NULL,
  supporting_balance NUMERIC(18, 2) NOT NULL,
  notes TEXT CHECK (length(notes) <= 2000),
  status TEXT NOT NULL DEFAULT 'prepared' CHECK (status IN ('prepared', 'reviewed')),
  prepared_by UUID, prepared_at TIMESTAMP DEFAULT now(),
  reviewed_by UUID, reviewed_at TIMESTAMP,
  UNIQUE (period_id, account_code)
);

CREATE TABLE accounting.close_flux_notes (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period_id UUID NOT NULL REFERENCES accounting.close_periods(id) ON DELETE CASCADE,
  account_code TEXT NOT NULL,
  explanation TEXT NOT NULL CHECK (length(explanation) BETWEEN 1 AND 2000),
  explained_by UUID,
  explained_at TIMESTAMP DEFAULT now(),
  PRIMARY KEY (period_id, account_code)
);

DO $rls$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['close_settings', 'close_task_templates', 'close_periods', 'close_tasks', 'close_recs', 'close_flux_notes'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON accounting.%I FOR SELECT TO authenticated
      USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('GRANT SELECT ON accounting.%I TO authenticated', t);
  END LOOP;
END;
$rls$;

-- Internal: the period row for a tenant, or an error.
CREATE FUNCTION accounting.close_period_row(p_tenant uuid, p_period uuid)
 RETURNS accounting.close_periods LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r accounting.close_periods;
BEGIN
  SELECT * INTO r FROM accounting.close_periods WHERE id = p_period AND tenant_id = p_tenant;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Close period not found'; END IF;
  RETURN r;
END;
$function$;

-- Internal: flux lines for a month (balance sheet = closing balance, P&L = movement in the month).
CREATE FUNCTION accounting.close_flux_lines(p_tenant uuid, p_month date)
 RETURNS TABLE (code text, name text, type text, section text, current_amt numeric, prior_month numeric, prior_year numeric,
                change_pm numeric, pct_pm numeric, change_py numeric, pct_py numeric, flagged boolean)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  WITH s AS (
    SELECT coalesce(cs.flux_pct, 0.10) pct, coalesce(cs.flux_abs, 1000) amt
    FROM (SELECT 1) one LEFT JOIN accounting.close_settings cs ON cs.tenant_id = p_tenant
  ), d AS (
    SELECT p_month m0, (p_month + interval '1 month')::date - 1 e0,
           (p_month - interval '1 month')::date m1, p_month - 1 e1,
           (p_month - interval '1 year')::date m2, ((p_month - interval '1 year') + interval '1 month')::date - 1 e2
  ), raw AS (
    SELECT a.code, a.name, a.type,
      CASE WHEN a.type IN ('asset', 'liability', 'equity') THEN 'balance_sheet' ELSE 'profit_and_loss' END section,
      CASE WHEN a.type IN ('asset', 'expense') THEN 1 ELSE -1 END sgn,
      coalesce(sum(l.debit - l.credit) FILTER (WHERE e.entry_date <= d.e0
        AND (a.type IN ('asset', 'liability', 'equity') OR e.entry_date >= d.m0)), 0) c0,
      coalesce(sum(l.debit - l.credit) FILTER (WHERE e.entry_date <= d.e1
        AND (a.type IN ('asset', 'liability', 'equity') OR e.entry_date >= d.m1)), 0) c1,
      coalesce(sum(l.debit - l.credit) FILTER (WHERE e.entry_date <= d.e2
        AND (a.type IN ('asset', 'liability', 'equity') OR e.entry_date >= d.m2)), 0) c2
    FROM accounting.accounts a CROSS JOIN d
    LEFT JOIN accounting.journal_lines l ON l.account_id = a.id AND l.tenant_id = p_tenant
    LEFT JOIN accounting.journal_entries e ON e.id = l.entry_id AND e.entry_date <= d.e0
    WHERE a.tenant_id = p_tenant
    GROUP BY a.code, a.name, a.type
  ), v AS (
    SELECT r.code, r.name, r.type, r.section, round(r.sgn * r.c0, 2) cur, round(r.sgn * r.c1, 2) pm, round(r.sgn * r.c2, 2) py
    FROM raw r WHERE r.c0 <> 0 OR r.c1 <> 0 OR r.c2 <> 0
  )
  SELECT v.code, v.name, v.type, v.section, v.cur, v.pm, v.py,
    v.cur - v.pm, CASE WHEN v.pm <> 0 THEN round((v.cur - v.pm) / abs(v.pm), 4) END,
    v.cur - v.py, CASE WHEN v.py <> 0 THEN round((v.cur - v.py) / abs(v.py), 4) END,
    (abs(v.cur - v.pm) >= s.amt AND (v.pm = 0 OR abs(v.cur - v.pm) / abs(v.pm) >= s.pct))
      OR (abs(v.cur - v.py) >= s.amt AND (v.py = 0 OR abs(v.cur - v.py) / abs(v.py) >= s.pct))
  FROM v CROSS JOIN s
  ORDER BY v.section, v.code;
$function$;

CREATE FUNCTION accounting.close_save_settings(p_tenant uuid, p_flux_pct numeric, p_flux_abs numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_flux_pct IS NULL OR p_flux_pct < 0 OR p_flux_abs IS NULL OR p_flux_abs < 0 THEN
    RAISE EXCEPTION 'Thresholds must be zero or more';
  END IF;
  INSERT INTO accounting.close_settings (tenant_id, flux_pct, flux_abs) VALUES (p_tenant, p_flux_pct, p_flux_abs)
  ON CONFLICT (tenant_id) DO UPDATE SET flux_pct = excluded.flux_pct, flux_abs = excluded.flux_abs, updated_at = now();
END;
$function$;

-- Start (or return) the close period for a month; tasks are copied from the tenant's templates,
-- which are seeded with the standard checklist the first time.
CREATE FUNCTION accounting.close_start_period(p_tenant uuid, p_month date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_month DATE := date_trunc('month', p_month)::date;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_month IS NULL THEN RAISE EXCEPTION 'Pick a month'; END IF;
  SELECT id INTO v_id FROM accounting.close_periods WHERE tenant_id = p_tenant AND period_month = v_month;
  IF v_id IS NOT NULL THEN RETURN v_id; END IF;

  IF NOT EXISTS (SELECT 1 FROM accounting.close_task_templates WHERE tenant_id = p_tenant) THEN
    INSERT INTO accounting.close_task_templates (tenant_id, title, sort, due_day)
    SELECT p_tenant, t.title, t.sort, t.due_day FROM (VALUES
      ('Reconcile bank accounts', 10, 3),
      ('Review accounts receivable and chase overdue items', 20, 3),
      ('Review accounts payable and unpaid bills', 30, 3),
      ('Post accruals and prepayments', 40, 4),
      ('Run depreciation and amortisation', 50, 4),
      ('Update expected credit loss allowance (IFRS 9)', 60, 5),
      ('Run foreign currency revaluation (IAS 21)', 70, 5),
      ('Post lease periods (IFRS 16)', 80, 5),
      ('Calculate and post tax', 90, 6),
      ('Review trial balance', 100, 7),
      ('Lock the period', 110, 8)) t(title, sort, due_day);
  END IF;

  INSERT INTO accounting.close_periods (tenant_id, period_month) VALUES (p_tenant, v_month) RETURNING id INTO v_id;
  INSERT INTO accounting.close_tasks (tenant_id, period_id, title, sort, owner_id, due_day)
  SELECT p_tenant, v_id, t.title, t.sort, t.owner_id, t.due_day
  FROM accounting.close_task_templates t WHERE t.tenant_id = p_tenant;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.close_add_task(p_tenant uuid, p_period uuid, p_title text, p_due_day integer, p_owner uuid)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r accounting.close_periods; v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  r := accounting.close_period_row(p_tenant, p_period);
  IF r.status = 'closed' THEN RAISE EXCEPTION 'This period is already closed'; END IF;
  IF coalesce(trim(p_title), '') = '' THEN RAISE EXCEPTION 'Give the task a name'; END IF;
  IF p_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_owner) THEN
    RAISE EXCEPTION 'The owner must be a member of this company';
  END IF;
  INSERT INTO accounting.close_tasks (tenant_id, period_id, title, sort, owner_id, due_day)
  VALUES (p_tenant, p_period, trim(p_title),
    (SELECT coalesce(max(sort), 0) + 10 FROM accounting.close_tasks WHERE period_id = p_period), p_owner, coalesce(p_due_day, 5))
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.close_assign_task(p_tenant uuid, p_task uuid, p_owner uuid, p_due_day integer)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_owner) THEN
    RAISE EXCEPTION 'The owner must be a member of this company';
  END IF;
  UPDATE accounting.close_tasks t SET owner_id = p_owner, due_day = coalesce(p_due_day, t.due_day)
  FROM accounting.close_periods p
  WHERE t.id = p_task AND t.tenant_id = p_tenant AND p.id = t.period_id AND p.status = 'open';
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found or period already closed'; END IF;
END;
$function$;

-- p_action: 'done' (preparer signs off), 'review' (reviewer signs off; cannot be the preparer), 'reopen'.
CREATE FUNCTION accounting.close_task_action(p_tenant uuid, p_task uuid, p_action text, p_notes text DEFAULT NULL)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t accounting.close_tasks; v_status TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO t FROM accounting.close_tasks WHERE id = p_task AND tenant_id = p_tenant FOR UPDATE;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Task not found'; END IF;
  SELECT status INTO v_status FROM accounting.close_periods WHERE id = t.period_id;
  IF v_status = 'closed' THEN RAISE EXCEPTION 'This period is already closed'; END IF;

  IF p_action = 'done' THEN
    IF t.status <> 'open' THEN RAISE EXCEPTION 'This task is already signed off'; END IF;
    UPDATE accounting.close_tasks SET status = 'done', done_by = auth.uid(), done_at = now(),
      notes = coalesce(nullif(trim(p_notes), ''), notes) WHERE id = p_task;
  ELSIF p_action = 'review' THEN
    IF t.status <> 'done' THEN RAISE EXCEPTION 'Only a task marked done can be reviewed'; END IF;
    IF t.done_by = auth.uid() THEN RAISE EXCEPTION 'You prepared this task, so someone else must review it'; END IF;
    UPDATE accounting.close_tasks SET status = 'reviewed', reviewed_by = auth.uid(), reviewed_at = now() WHERE id = p_task;
  ELSIF p_action = 'reopen' THEN
    UPDATE accounting.close_tasks SET status = 'open', done_by = NULL, done_at = NULL, reviewed_by = NULL, reviewed_at = NULL
    WHERE id = p_task;
  ELSE
    RAISE EXCEPTION 'Unknown action %', p_action;
  END IF;
END;
$function$;

-- Prepare (or re-prepare) a reconciliation: ledger balance is taken from the ledger at month end.
CREATE FUNCTION accounting.close_save_rec(p_tenant uuid, p_period uuid, p_code text, p_supporting numeric, p_notes text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r accounting.close_periods; v_ledger NUMERIC; v_type TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  r := accounting.close_period_row(p_tenant, p_period);
  IF r.status = 'closed' THEN RAISE EXCEPTION 'This period is already closed'; END IF;
  SELECT type INTO v_type FROM accounting.accounts WHERE tenant_id = p_tenant AND code = p_code;
  IF v_type IS NULL OR v_type NOT IN ('asset', 'liability', 'equity') THEN
    RAISE EXCEPTION 'Reconciliations are for balance sheet accounts';
  END IF;
  IF p_supporting IS NULL THEN RAISE EXCEPTION 'Enter the supporting balance'; END IF;
  v_ledger := accounting.account_balance_at(p_tenant, p_code, (r.period_month + interval '1 month')::date - 1);
  IF v_type <> 'asset' THEN v_ledger := -v_ledger; END IF;
  IF round(v_ledger - p_supporting, 2) <> 0 AND coalesce(trim(p_notes), '') = '' THEN
    RAISE EXCEPTION 'Explain the difference of % in the notes', round(v_ledger - p_supporting, 2);
  END IF;
  INSERT INTO accounting.close_recs (tenant_id, period_id, account_code, ledger_balance, supporting_balance, notes, prepared_by)
  VALUES (p_tenant, p_period, p_code, v_ledger, p_supporting, nullif(trim(p_notes), ''), auth.uid())
  ON CONFLICT (period_id, account_code) DO UPDATE SET ledger_balance = excluded.ledger_balance,
    supporting_balance = excluded.supporting_balance, notes = excluded.notes, status = 'prepared',
    prepared_by = excluded.prepared_by, prepared_at = now(), reviewed_by = NULL, reviewed_at = NULL;
  RETURN jsonb_build_object('ledger', v_ledger, 'supporting', p_supporting, 'difference', round(v_ledger - p_supporting, 2));
END;
$function$;

CREATE FUNCTION accounting.close_review_rec(p_tenant uuid, p_period uuid, p_code text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE c accounting.close_recs; r accounting.close_periods; v_now NUMERIC; v_type TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  r := accounting.close_period_row(p_tenant, p_period);
  IF r.status = 'closed' THEN RAISE EXCEPTION 'This period is already closed'; END IF;
  SELECT * INTO c FROM accounting.close_recs WHERE period_id = p_period AND account_code = p_code AND tenant_id = p_tenant FOR UPDATE;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Prepare the reconciliation first'; END IF;
  IF c.status = 'reviewed' THEN RETURN; END IF;
  IF c.prepared_by = auth.uid() THEN RAISE EXCEPTION 'You prepared this reconciliation, so someone else must review it'; END IF;
  SELECT type INTO v_type FROM accounting.accounts WHERE tenant_id = p_tenant AND code = p_code;
  v_now := accounting.account_balance_at(p_tenant, p_code, (r.period_month + interval '1 month')::date - 1);
  IF v_type <> 'asset' THEN v_now := -v_now; END IF;
  IF round(v_now, 2) <> c.ledger_balance THEN
    RAISE EXCEPTION 'The ledger balance has changed since this was prepared (now %). Prepare it again', round(v_now, 2);
  END IF;
  UPDATE accounting.close_recs SET status = 'reviewed', reviewed_by = auth.uid(), reviewed_at = now() WHERE id = c.id;
END;
$function$;

CREATE FUNCTION accounting.close_explain_flux(p_tenant uuid, p_period uuid, p_code text, p_explanation text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r accounting.close_periods;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  r := accounting.close_period_row(p_tenant, p_period);
  IF r.status = 'closed' THEN RAISE EXCEPTION 'This period is already closed'; END IF;
  IF coalesce(trim(p_explanation), '') = '' THEN
    DELETE FROM accounting.close_flux_notes WHERE period_id = p_period AND account_code = p_code;
    RETURN;
  END IF;
  INSERT INTO accounting.close_flux_notes (tenant_id, period_id, account_code, explanation, explained_by)
  VALUES (p_tenant, p_period, p_code, trim(p_explanation), auth.uid())
  ON CONFLICT (period_id, account_code) DO UPDATE SET explanation = excluded.explanation,
    explained_by = excluded.explained_by, explained_at = now();
END;
$function$;

-- Everything the close page needs for one month, including progress and the blockers to completion.
CREATE FUNCTION accounting.close_overview(p_tenant uuid, p_month date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_month DATE := date_trunc('month', coalesce(p_month, current_date))::date;
  v_end DATE := (date_trunc('month', coalesce(p_month, current_date)) + interval '1 month')::date - 1;
  p accounting.close_periods;
  v_tasks JSONB; v_recs JSONB; v_flux JSONB;
  n_tasks INT := 0; n_tasks_rev INT := 0; n_recs INT := 0; n_recs_rev INT := 0; n_flag INT := 0; n_flag_ok INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM accounting.close_periods WHERE tenant_id = p_tenant AND period_month = v_month;

  IF p.id IS NOT NULL THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title, 'owner_id', t.owner_id, 'due_day', t.due_day,
        'due_date', v_end + t.due_day, 'status', t.status, 'notes', t.notes,
        'done_by', t.done_by, 'done_at', t.done_at, 'reviewed_by', t.reviewed_by, 'reviewed_at', t.reviewed_at) ORDER BY t.sort, t.title), '[]'),
      count(*), count(*) FILTER (WHERE t.status = 'reviewed')
    INTO v_tasks, n_tasks, n_tasks_rev
    FROM accounting.close_tasks t WHERE t.period_id = p.id;
  END IF;

  -- Balance sheet accounts that need a reconciliation: active, or with a balance at month end.
  WITH bs AS (
    SELECT a.code, a.name, a.type,
      round(CASE WHEN a.type = 'asset' THEN 1 ELSE -1 END * accounting.account_balance_at(p_tenant, a.code, v_end), 2) bal
    FROM accounting.accounts a
    WHERE a.tenant_id = p_tenant AND a.type IN ('asset', 'liability', 'equity')
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('code', bs.code, 'name', bs.name, 'type', bs.type, 'ledger_balance', bs.bal,
      'prepared_ledger', c.ledger_balance, 'supporting_balance', c.supporting_balance,
      'difference', CASE WHEN c.id IS NOT NULL THEN c.ledger_balance - c.supporting_balance END,
      'stale', c.id IS NOT NULL AND c.ledger_balance <> bs.bal,
      'notes', c.notes, 'status', coalesce(c.status, 'not_started'),
      'prepared_by', c.prepared_by, 'reviewed_by', c.reviewed_by) ORDER BY bs.code), '[]'),
    count(*), count(*) FILTER (WHERE c.status = 'reviewed' AND c.ledger_balance = bs.bal)
  INTO v_recs, n_recs, n_recs_rev
  FROM bs LEFT JOIN accounting.close_recs c ON c.period_id = p.id AND c.account_code = bs.code
  WHERE bs.bal <> 0 OR c.id IS NOT NULL;

  SELECT coalesce(jsonb_agg(jsonb_build_object('code', f.code, 'name', f.name, 'type', f.type, 'section', f.section,
      'current', f.current_amt, 'prior_month', f.prior_month, 'prior_year', f.prior_year,
      'change_pm', f.change_pm, 'pct_pm', f.pct_pm, 'change_py', f.change_py, 'pct_py', f.pct_py,
      'flagged', f.flagged, 'explanation', n.explanation) ORDER BY f.section, f.code), '[]'),
    count(*) FILTER (WHERE f.flagged), count(*) FILTER (WHERE f.flagged AND n.explanation IS NOT NULL)
  INTO v_flux, n_flag, n_flag_ok
  FROM accounting.close_flux_lines(p_tenant, v_month) f
  LEFT JOIN accounting.close_flux_notes n ON n.period_id = p.id AND n.account_code = f.code;

  RETURN jsonb_build_object(
    'month', v_month, 'period_end', v_end, 'currency', accounting.base_currency(p_tenant),
    'lock_date', (SELECT lock_date FROM accounting.settings WHERE tenant_id = p_tenant),
    'period', CASE WHEN p.id IS NULL THEN NULL ELSE jsonb_build_object('id', p.id, 'status', p.status,
      'closed_by', p.closed_by, 'closed_at', p.closed_at) END,
    'settings', (SELECT jsonb_build_object('flux_pct', coalesce(cs.flux_pct, 0.10), 'flux_abs', coalesce(cs.flux_abs, 1000))
      FROM (SELECT 1) one LEFT JOIN accounting.close_settings cs ON cs.tenant_id = p_tenant),
    'members', (SELECT coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'role', m.role,
        'email', u.email) ORDER BY u.email), '[]')
      FROM public.tenant_members m LEFT JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant),
    'me', auth.uid(),
    'tasks', coalesce(v_tasks, '[]'), 'recs', v_recs, 'flux', v_flux,
    'counts', jsonb_build_object('tasks', n_tasks, 'tasks_reviewed', n_tasks_rev, 'recs', n_recs, 'recs_reviewed', n_recs_rev,
      'flagged', n_flag, 'flagged_explained', n_flag_ok),
    'progress', CASE WHEN p.status = 'closed' THEN 100
      WHEN n_tasks + n_recs + n_flag = 0 THEN 0
      ELSE round(100.0 * (n_tasks_rev + n_recs_rev + n_flag_ok) / (n_tasks + n_recs + n_flag)) END,
    'ready', p.id IS NOT NULL AND n_tasks_rev = n_tasks AND n_recs_rev = n_recs AND n_flag_ok = n_flag);
END;
$function$;

-- Complete the close: every task reviewed, every reconciliation reviewed and current, every
-- flagged flux line explained. Then the ledger lock date moves to the period end.
CREATE FUNCTION accounting.close_complete(p_tenant uuid, p_period uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  r accounting.close_periods;
  v_end DATE;
  v_lock DATE;
  o JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  r := accounting.close_period_row(p_tenant, p_period);
  IF r.status = 'closed' THEN RAISE EXCEPTION 'This period is already closed'; END IF;
  v_end := (r.period_month + interval '1 month')::date - 1;
  IF v_end >= current_date THEN RAISE EXCEPTION 'You can only close a month after it has ended'; END IF;

  o := accounting.close_overview(p_tenant, r.period_month);
  IF (o->'counts'->>'tasks_reviewed')::int < (o->'counts'->>'tasks')::int THEN
    RAISE EXCEPTION '% of % checklist tasks are not reviewed yet',
      (o->'counts'->>'tasks')::int - (o->'counts'->>'tasks_reviewed')::int, o->'counts'->>'tasks';
  END IF;
  IF (o->'counts'->>'recs_reviewed')::int < (o->'counts'->>'recs')::int THEN
    RAISE EXCEPTION '% of % account reconciliations are not reviewed (or the balance changed after review)',
      (o->'counts'->>'recs')::int - (o->'counts'->>'recs_reviewed')::int, o->'counts'->>'recs';
  END IF;
  IF (o->'counts'->>'flagged_explained')::int < (o->'counts'->>'flagged')::int THEN
    RAISE EXCEPTION '% flagged flux lines still need an explanation',
      (o->'counts'->>'flagged')::int - (o->'counts'->>'flagged_explained')::int;
  END IF;

  SELECT lock_date INTO v_lock FROM accounting.settings WHERE tenant_id = p_tenant;
  IF v_lock IS NULL OR v_lock < v_end THEN
    PERFORM accounting.set_lock_date(p_tenant, v_end);
  END IF;
  UPDATE accounting.close_periods SET status = 'closed', closed_by = auth.uid(), closed_at = now() WHERE id = p_period;
  RETURN jsonb_build_object('closed', true, 'lock_date', (SELECT lock_date FROM accounting.settings WHERE tenant_id = p_tenant));
END;
$function$;

-- Reopen a closed period (owner only, because it needs the lock date moved back on the Lock date page).
CREATE FUNCTION accounting.close_reopen(p_tenant uuid, p_period uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_role TEXT := accounting.require_manager(p_tenant); r accounting.close_periods;
BEGIN
  r := accounting.close_period_row(p_tenant, p_period);
  IF v_role <> 'owner' THEN RAISE EXCEPTION 'Only the owner can reopen a closed period'; END IF;
  UPDATE accounting.close_periods SET status = 'open', closed_by = NULL, closed_at = NULL WHERE id = p_period;
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.close_period_row(uuid, uuid), accounting.close_flux_lines(uuid, date)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.close_save_settings(uuid, numeric, numeric), accounting.close_start_period(uuid, date),
  accounting.close_add_task(uuid, uuid, text, integer, uuid), accounting.close_assign_task(uuid, uuid, uuid, integer),
  accounting.close_task_action(uuid, uuid, text, text), accounting.close_save_rec(uuid, uuid, text, numeric, text),
  accounting.close_review_rec(uuid, uuid, text), accounting.close_explain_flux(uuid, uuid, text, text),
  accounting.close_overview(uuid, date), accounting.close_complete(uuid, uuid), accounting.close_reopen(uuid, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.close_save_settings(uuid, numeric, numeric), accounting.close_start_period(uuid, date),
  accounting.close_add_task(uuid, uuid, text, integer, uuid), accounting.close_assign_task(uuid, uuid, uuid, integer),
  accounting.close_task_action(uuid, uuid, text, text), accounting.close_save_rec(uuid, uuid, text, numeric, text),
  accounting.close_review_rec(uuid, uuid, text), accounting.close_explain_flux(uuid, uuid, text, text),
  accounting.close_overview(uuid, date), accounting.close_complete(uuid, uuid), accounting.close_reopen(uuid, uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
