-- 8686 Report builder (#5) and scheduled board packs (#6).
-- (5) Saved custom reports: rows are accounts or account groups (by type and code range),
--     columns are months, quarters or years, with optional budget and prior-year columns.
-- (6) Schedules: on a day each month, email a saved report or the board pack notice to the
--     addresses a manager typed in. Emails go through the existing tenant outbox (marketing.sends),
--     the same path the knowledge base digest uses (8471). No new provider, no new secret.
-- Note: budget columns use calendar months (budget fiscal_year + month), like the budget alerts.

-- ------------------------------------------------------------------ tables
CREATE TABLE IF NOT EXISTS accounting.custom_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  layout jsonb NOT NULL,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS custom_reports_tenant_idx ON accounting.custom_reports (tenant_id);

CREATE TABLE IF NOT EXISTS accounting.report_schedules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  what text NOT NULL CHECK (what IN ('report', 'board_pack')),
  report_id uuid REFERENCES accounting.custom_reports(id) ON DELETE CASCADE,
  day_of_month int NOT NULL CHECK (day_of_month BETWEEN 1 AND 28),
  recipients text[] NOT NULL,
  active boolean NOT NULL DEFAULT true,
  last_period text,
  last_run_at timestamptz,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (what <> 'report' OR report_id IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS report_schedules_tenant_idx ON accounting.report_schedules (tenant_id);

CREATE TABLE IF NOT EXISTS accounting.report_schedule_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  schedule_id uuid NOT NULL REFERENCES accounting.report_schedules(id) ON DELETE CASCADE,
  period text NOT NULL,
  status text NOT NULL CHECK (status IN ('queued', 'failed')),
  sent int NOT NULL DEFAULT 0,
  note text,
  manual boolean NOT NULL DEFAULT false,
  ran_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS report_schedule_runs_idx ON accounting.report_schedule_runs (schedule_id, ran_at DESC);

ALTER TABLE accounting.custom_reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.report_schedules ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.report_schedule_runs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.custom_reports, accounting.report_schedules, accounting.report_schedule_runs FROM PUBLIC, anon, authenticated;

-- ------------------------------------------------------------------ layout check
-- layout: { period: month|quarter|year, count: 1-24, end: 'YYYY-MM' (optional), budget_id: uuid|null,
--           prior: bool, rows: [{ label, kind: group|each, types: [..], code_from, code_to }] }
CREATE OR REPLACE FUNCTION accounting.cr_clean_layout(p_tenant uuid, p_layout jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_rows jsonb := '[]'::jsonb;
  r jsonb;
  v_types jsonb;
  v_budget uuid;
BEGIN
  IF jsonb_typeof(p_layout) <> 'object' THEN RAISE EXCEPTION 'The layout is not valid'; END IF;
  IF coalesce(p_layout->>'period', '') NOT IN ('month', 'quarter', 'year') THEN
    RAISE EXCEPTION 'Pick months, quarters or years for the columns';
  END IF;
  IF coalesce((p_layout->>'count')::int, 0) NOT BETWEEN 1 AND 24 THEN
    RAISE EXCEPTION 'Show between 1 and 24 columns';
  END IF;
  IF nullif(p_layout->>'end', '') IS NOT NULL AND p_layout->>'end' !~ '^\d{4}-\d{2}$' THEN
    RAISE EXCEPTION 'The last period must look like 2026-11';
  END IF;
  IF nullif(p_layout->>'budget_id', '') IS NOT NULL THEN
    SELECT b.id INTO v_budget FROM accounting.budgets b
     WHERE b.id = (p_layout->>'budget_id')::uuid AND b.tenant_id = p_tenant;
    IF v_budget IS NULL THEN RAISE EXCEPTION 'That budget was not found'; END IF;
  END IF;
  IF jsonb_typeof(p_layout->'rows') <> 'array' OR jsonb_array_length(p_layout->'rows') NOT BETWEEN 1 AND 30 THEN
    RAISE EXCEPTION 'Add between 1 and 30 rows';
  END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_layout->'rows') LOOP
    IF length(btrim(coalesce(r->>'label', ''))) NOT BETWEEN 1 AND 80 THEN
      RAISE EXCEPTION 'Every row needs a name (up to 80 letters)';
    END IF;
    SELECT coalesce(jsonb_agg(t), '[]'::jsonb) INTO v_types
      FROM jsonb_array_elements_text(coalesce(r->'types', '[]'::jsonb)) t
     WHERE t IN ('asset', 'liability', 'equity', 'revenue', 'expense');
    IF jsonb_array_length(v_types) = 0 AND nullif(btrim(coalesce(r->>'code_from', '')), '') IS NULL
       AND nullif(btrim(coalesce(r->>'code_to', '')), '') IS NULL THEN
      RAISE EXCEPTION 'Row "%" needs an account type or a code range', r->>'label';
    END IF;
    v_rows := v_rows || jsonb_build_object(
      'label', left(btrim(r->>'label'), 80),
      'kind', CASE WHEN r->>'kind' = 'each' THEN 'each' ELSE 'group' END,
      'types', v_types,
      'code_from', nullif(left(btrim(coalesce(r->>'code_from', '')), 20), ''),
      'code_to', nullif(left(btrim(coalesce(r->>'code_to', '')), 20), ''));
  END LOOP;
  RETURN jsonb_build_object('period', p_layout->>'period', 'count', (p_layout->>'count')::int,
    'end', nullif(p_layout->>'end', ''), 'budget_id', v_budget,
    'prior', coalesce((p_layout->>'prior')::boolean, false), 'rows', v_rows);
END $$;

-- ------------------------------------------------------------------ grid (no access check; callers check)
CREATE OR REPLACE FUNCTION accounting.cr_grid(p_tenant uuid, p_layout jsonb, p_end date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '15s' AS $$
DECLARE
  v_lay jsonb := accounting.cr_clean_layout(p_tenant, p_layout);
  v_unit text := v_lay->>'period';
  v_step interval;
  v_n int := (v_lay->>'count')::int;
  v_end date;
  v_cols jsonb;
  v_budget uuid := (v_lay->>'budget_id')::uuid;
  v_prior boolean := (v_lay->>'prior')::boolean;
  v_out jsonb := '[]'::jsonb;
  r jsonb;
  v_part jsonb;
  v_types text[];
BEGIN
  v_step := CASE v_unit WHEN 'month' THEN interval '1 month' WHEN 'quarter' THEN interval '3 months' ELSE interval '1 year' END;
  v_end := coalesce(p_end, to_date(v_lay->>'end', 'YYYY-MM'), (date_trunc('month', current_date) - interval '1 month')::date);
  v_end := date_trunc(v_unit, v_end)::date;

  SELECT jsonb_agg(jsonb_build_object('i', g.i, 'from', g.f, 'to', (g.f + v_step - interval '1 day')::date,
           'label', CASE v_unit WHEN 'month' THEN to_char(g.f, 'Mon YYYY')
                                WHEN 'quarter' THEN 'Q' || to_char(g.f, 'Q YYYY') ELSE to_char(g.f, 'YYYY') END)
         ORDER BY g.i)
    INTO v_cols
    FROM (SELECT i, (v_end - (v_n - 1 - i) * v_step)::date AS f FROM generate_series(0, v_n - 1) i) g;

  FOR r IN SELECT * FROM jsonb_array_elements(v_lay->'rows') LOOP
    SELECT coalesce(array_agg(t), '{}') INTO v_types FROM jsonb_array_elements_text(r->'types') t;
    WITH cols AS (
      SELECT (c->>'i')::int AS i, (c->>'from')::date AS f, (c->>'to')::date AS t FROM jsonb_array_elements(v_cols) c
    ), acc AS (
      SELECT a.id, a.code, a.name, CASE WHEN a.type IN ('asset', 'expense') THEN 1 ELSE -1 END AS sg,
             CASE WHEN r->>'kind' = 'each' THEN a.id::text ELSE 'g' END AS k
        FROM accounting.accounts a
       WHERE a.tenant_id = p_tenant
         AND (cardinality(v_types) = 0 OR a.type = ANY (v_types))
         AND (r->>'code_from' IS NULL OR a.code >= r->>'code_from')
         AND (r->>'code_to' IS NULL OR a.code <= r->>'code_to')
       ORDER BY a.code LIMIT 300
    ), act AS (
      SELECT acc.k, c.i, sum(acc.sg * (l.debit - l.credit)) AS v
        FROM accounting.journal_lines l
        JOIN accounting.journal_entries e ON e.id = l.entry_id
        JOIN acc ON acc.id = l.account_id
        JOIN cols c ON e.entry_date BETWEEN c.f AND c.t
       WHERE l.tenant_id = p_tenant AND coalesce(e.source_type, '') <> 'closing'
       GROUP BY 1, 2
    ), pri AS (
      SELECT acc.k, c.i, sum(acc.sg * (l.debit - l.credit)) AS v
        FROM accounting.journal_lines l
        JOIN accounting.journal_entries e ON e.id = l.entry_id
        JOIN acc ON acc.id = l.account_id
        JOIN cols c ON e.entry_date BETWEEN (c.f - interval '1 year')::date AND (c.t - interval '1 year')::date
       WHERE v_prior AND l.tenant_id = p_tenant AND coalesce(e.source_type, '') <> 'closing'
       GROUP BY 1, 2
    ), bud AS (
      SELECT acc.k, c.i, sum(bl.amount) AS v
        FROM accounting.budget_lines bl
        JOIN accounting.budgets b ON b.id = bl.budget_id AND b.tenant_id = p_tenant AND b.id = v_budget
        JOIN acc ON acc.id = bl.account_id
        JOIN cols c ON make_date(b.fiscal_year, bl.month, 1) BETWEEN c.f AND c.t
       WHERE v_budget IS NOT NULL
       GROUP BY 1, 2
    ), keys AS (
      SELECT k, min(code) AS code, min(name) AS name, count(*) AS n FROM acc GROUP BY k
    )
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'label', CASE WHEN r->>'kind' = 'each' THEN keys.code || ' ' || keys.name ELSE r->>'label' END,
             'group', r->>'label',
             'kind', r->>'kind',
             'accounts', keys.n,
             'actual', (SELECT jsonb_agg(round(coalesce((SELECT v FROM act WHERE act.k = keys.k AND act.i = c.i), 0), 2) ORDER BY c.i) FROM cols c),
             'budget', CASE WHEN v_budget IS NULL THEN NULL ELSE
                       (SELECT jsonb_agg(round(coalesce((SELECT v FROM bud WHERE bud.k = keys.k AND bud.i = c.i), 0), 2) ORDER BY c.i) FROM cols c) END,
             'prior', CASE WHEN NOT v_prior THEN NULL ELSE
                       (SELECT jsonb_agg(round(coalesce((SELECT v FROM pri WHERE pri.k = keys.k AND pri.i = c.i), 0), 2) ORDER BY c.i) FROM cols c) END)
           ORDER BY keys.code), '[]'::jsonb)
      INTO v_part FROM keys;
    IF jsonb_array_length(v_part) = 0 THEN
      v_part := jsonb_build_array(jsonb_build_object('label', r->>'label', 'group', r->>'label', 'kind', r->>'kind',
        'accounts', 0, 'actual', (SELECT jsonb_agg(0) FROM generate_series(1, v_n)),
        'budget', CASE WHEN v_budget IS NULL THEN NULL ELSE (SELECT jsonb_agg(0) FROM generate_series(1, v_n)) END,
        'prior', CASE WHEN NOT v_prior THEN NULL ELSE (SELECT jsonb_agg(0) FROM generate_series(1, v_n)) END));
    END IF;
    v_out := v_out || v_part;
  END LOOP;

  RETURN jsonb_build_object('layout', v_lay, 'columns', v_cols, 'rows', v_out,
    'has_budget', v_budget IS NOT NULL, 'has_prior', v_prior,
    'sign_rule', 'Sales, liabilities and equity show credits as positive. Costs and assets show debits as positive.');
END $$;

-- ------------------------------------------------------------------ report RPCs
CREATE OR REPLACE FUNCTION accounting.cr_list_reports(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'layout', c.layout, 'updated_at', c.updated_at)
                   ORDER BY c.name) FROM accounting.custom_reports c WHERE c.tenant_id = p_tenant), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION accounting.cr_save_report(p_tenant uuid, p_id uuid, p_name text, p_layout jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid; v_layout jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Give the report a name'; END IF;
  v_layout := accounting.cr_clean_layout(p_tenant, p_layout);
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM accounting.custom_reports WHERE tenant_id = p_tenant) >= 200 THEN
      RAISE EXCEPTION 'You can keep up to 200 saved reports';
    END IF;
    INSERT INTO accounting.custom_reports (tenant_id, name, layout, created_by)
    VALUES (p_tenant, btrim(p_name), v_layout, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.custom_reports SET name = btrim(p_name), layout = v_layout, updated_at = now()
     WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'That report was not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION accounting.cr_delete_report(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.custom_reports WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- Run a saved report (p_id) or an unsaved layout (p_layout). p_end ('YYYY-MM') moves the last column.
CREATE OR REPLACE FUNCTION accounting.cr_run_report(p_tenant uuid, p_id uuid DEFAULT NULL, p_layout jsonb DEFAULT NULL, p_end text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_layout jsonb := p_layout; v_name text := 'Custom report';
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT c.layout, c.name INTO v_layout, v_name FROM accounting.custom_reports c WHERE c.id = p_id AND c.tenant_id = p_tenant;
    IF v_layout IS NULL THEN RAISE EXCEPTION 'That report was not found'; END IF;
  END IF;
  IF v_layout IS NULL THEN RAISE EXCEPTION 'Pick a report or build a layout'; END IF;
  IF nullif(p_end, '') IS NOT NULL AND p_end !~ '^\d{4}-\d{2}$' THEN RAISE EXCEPTION 'The last period must look like 2026-11'; END IF;
  RETURN accounting.cr_grid(p_tenant, v_layout, CASE WHEN nullif(p_end, '') IS NULL THEN NULL ELSE to_date(p_end, 'YYYY-MM') END)
         || jsonb_build_object('name', v_name);
END $$;

-- ------------------------------------------------------------------ email body for a grid
CREATE OR REPLACE FUNCTION accounting.cr_grid_html(p_grid jsonb)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT '<table style="border-collapse:collapse;font-size:12px">'
    || '<tr><th style="text-align:left;padding:4px 8px;border-bottom:1px solid #d0d7de">Row</th>'
    || (SELECT string_agg('<th style="text-align:right;padding:4px 8px;border-bottom:1px solid #d0d7de">' || marketing.esc(c->>'label') || '</th>', '' ORDER BY (c->>'i')::int)
          FROM jsonb_array_elements(p_grid->'columns') c)
    || '</tr>'
    || coalesce((SELECT string_agg('<tr><td style="padding:4px 8px">' || marketing.esc(r->>'label') || '</td>'
         || (SELECT string_agg('<td style="text-align:right;padding:4px 8px">' || to_char(v::numeric, 'FM999,999,999,990.00')
                 || CASE WHEN r->'budget' IS NOT NULL AND jsonb_typeof(r->'budget') = 'array'
                         THEN '<br><span style="color:#59636e">budget ' || to_char((r->'budget'->>(o - 1)::int)::numeric, 'FM999,999,999,990') || '</span>' ELSE '' END
                 || '</td>', '' ORDER BY o)
               FROM jsonb_array_elements_text(r->'actual') WITH ORDINALITY x(v, o))
         || '</tr>', '' ORDER BY n)
       FROM jsonb_array_elements(p_grid->'rows') WITH ORDINALITY y(r, n)), '')
    || '</table>';
$$;

-- ------------------------------------------------------------------ schedules
CREATE OR REPLACE FUNCTION accounting.rs_save_schedule(p_tenant uuid, p_id uuid, p_name text, p_what text, p_report uuid,
  p_day int, p_recipients text[], p_active boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid; v_to text[]; v_bad text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Give the schedule a name'; END IF;
  IF p_what NOT IN ('report', 'board_pack') THEN RAISE EXCEPTION 'Pick a report or the board pack'; END IF;
  IF p_day IS NULL OR p_day NOT BETWEEN 1 AND 28 THEN RAISE EXCEPTION 'Pick a day from 1 to 28'; END IF;
  IF p_what = 'report' AND NOT EXISTS (SELECT 1 FROM accounting.custom_reports c WHERE c.id = p_report AND c.tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That report was not found';
  END IF;
  SELECT array_agg(DISTINCT lower(btrim(e))) INTO v_to FROM unnest(coalesce(p_recipients, '{}')) e WHERE btrim(e) <> '';
  IF v_to IS NULL OR cardinality(v_to) = 0 THEN RAISE EXCEPTION 'Add at least one email address'; END IF;
  IF cardinality(v_to) > 20 THEN RAISE EXCEPTION 'Up to 20 email addresses'; END IF;
  SELECT e INTO v_bad FROM unnest(v_to) e WHERE e !~ '^[^@\s<>,;"]+@[^@\s<>,;"]+\.[a-z]{2,}$' OR length(e) > 254 LIMIT 1;
  IF v_bad IS NOT NULL THEN RAISE EXCEPTION '"%" is not a valid email address', v_bad; END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM accounting.report_schedules WHERE tenant_id = p_tenant) >= 50 THEN
      RAISE EXCEPTION 'You can keep up to 50 schedules';
    END IF;
    INSERT INTO accounting.report_schedules (tenant_id, name, what, report_id, day_of_month, recipients, active, created_by)
    VALUES (p_tenant, btrim(p_name), p_what, CASE WHEN p_what = 'report' THEN p_report END, p_day, v_to, coalesce(p_active, true), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.report_schedules SET name = btrim(p_name), what = p_what,
      report_id = CASE WHEN p_what = 'report' THEN p_report END, day_of_month = p_day, recipients = v_to,
      active = coalesce(p_active, true)
     WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'That schedule was not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION accounting.rs_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN jsonb_build_object(
    'schedules', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'what', s.what, 'report_id', s.report_id,
        'report', c.name, 'day_of_month', s.day_of_month, 'recipients', s.recipients, 'active', s.active,
        'last_period', s.last_period, 'last_run_at', s.last_run_at) ORDER BY s.name)
      FROM accounting.report_schedules s LEFT JOIN accounting.custom_reports c ON c.id = s.report_id
      WHERE s.tenant_id = p_tenant), '[]'::jsonb),
    'runs', coalesce((SELECT jsonb_agg(x ORDER BY x->>'ran_at' DESC) FROM (
      SELECT jsonb_build_object('id', r.id, 'schedule', s.name, 'period', r.period, 'status', r.status, 'sent', r.sent,
             'note', r.note, 'manual', r.manual, 'ran_at', r.ran_at) x
        FROM accounting.report_schedule_runs r JOIN accounting.report_schedules s ON s.id = r.schedule_id
       WHERE r.tenant_id = p_tenant ORDER BY r.ran_at DESC LIMIT 50) q), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION accounting.rs_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.report_schedules WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- Queue one schedule's emails for the month before p_today. Only to the saved recipients.
CREATE OR REPLACE FUNCTION accounting.rs_send(p_schedule uuid, p_manual boolean DEFAULT false, p_today date DEFAULT current_date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  s accounting.report_schedules;
  v_month date := (date_trunc('month', p_today) - interval '1 month')::date;
  v_period text;
  v_company text;
  v_subject text;
  v_text text;
  v_html text;
  v_url text;
  v_grid jsonb;
  v_name text;
  v_layout jsonb;
  v_pack boolean;
  v_to text;
  v_n int := 0;
BEGIN
  SELECT * INTO s FROM accounting.report_schedules WHERE id = p_schedule;
  IF NOT FOUND THEN RETURN NULL; END IF;
  v_period := to_char(v_month, 'YYYY-MM');
  SELECT t.name INTO v_company FROM public.tenants t WHERE t.id = s.tenant_id;
  v_company := coalesce(v_company, 'Your company');
  BEGIN
    IF s.what = 'report' THEN
      SELECT c.layout, c.name INTO v_layout, v_name FROM accounting.custom_reports c WHERE c.id = s.report_id AND c.tenant_id = s.tenant_id;
      IF v_layout IS NULL THEN RAISE EXCEPTION 'The report was deleted'; END IF;
      v_grid := accounting.cr_grid(s.tenant_id, v_layout, v_month);
      v_url := 'https://app.erpjoy.com/dashboard/accounting/report-builder?report=' || s.report_id;
      v_subject := v_name || ' to ' || to_char(v_month, 'Mon YYYY') || ' · ' || v_company;
      v_text := v_name || ' for ' || v_company || ', up to ' || to_char(v_month, 'Mon YYYY') || '.' || E'\n\n'
        || 'Open it in ErpJoy: ' || v_url;
      v_html := '<div style="font-family:Arial,sans-serif;font-size:14px;color:#1f2328;line-height:1.5">'
        || '<p style="color:#59636e;margin:0 0 12px">' || marketing.esc(v_company) || ' · ' || marketing.esc(v_name) || '</p>'
        || accounting.cr_grid_html(v_grid)
        || '<p style="margin:16px 0"><a href="' || v_url || '" style="background:#1f2328;color:#fff;padding:8px 14px;border-radius:6px;text-decoration:none">Open the report</a></p>'
        || '<p style="color:#59636e;font-size:12px">A manager at ' || marketing.esc(v_company) || ' set up this monthly email. They can stop it on the Report builder page.</p></div>';
    ELSE
      SELECT EXISTS (SELECT 1 FROM accounting.board_packs bp WHERE bp.tenant_id = s.tenant_id AND left(bp.month::text, 7) = v_period) INTO v_pack;
      v_url := 'https://app.erpjoy.com/dashboard/accounting/board-pack';
      v_subject := 'Board pack for ' || to_char(v_month, 'Mon YYYY') || ' · ' || v_company;
      v_text := CASE WHEN v_pack THEN 'The board pack for ' || to_char(v_month, 'Mon YYYY') || ' is ready. Sign in to read it.'
                     ELSE 'It is time for the ' || to_char(v_month, 'Mon YYYY') || ' board pack. It has not been built yet. Sign in to build it in one click.' END
        || E'\n\n' || v_url;
      v_html := '<div style="font-family:Arial,sans-serif;font-size:14px;color:#1f2328;line-height:1.5">'
        || '<p style="color:#59636e;margin:0 0 12px">' || marketing.esc(v_company) || ' · Board pack</p>'
        || '<p>' || marketing.esc(split_part(v_text, E'\n', 1)) || '</p>'
        || '<p style="margin:16px 0"><a href="' || v_url || '" style="background:#1f2328;color:#fff;padding:8px 14px;border-radius:6px;text-decoration:none">Open the board pack</a></p>'
        || '<p style="color:#59636e;font-size:12px">A manager at ' || marketing.esc(v_company) || ' set up this monthly email. They can stop it on the Report builder page.</p></div>';
    END IF;
    FOREACH v_to IN ARRAY s.recipients LOOP
      INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
      VALUES (s.tenant_id, 'transactional', 'email', v_to, NULL, left(v_subject, 200), v_text, v_html, NULL);
      v_n := v_n + 1;
    END LOOP;
    INSERT INTO accounting.report_schedule_runs (tenant_id, schedule_id, period, status, sent, manual, note)
    VALUES (s.tenant_id, s.id, v_period, 'queued', v_n, p_manual,
      CASE WHEN s.what = 'board_pack' THEN CASE WHEN v_pack THEN 'Pack ready' ELSE 'Pack not built yet, reminder sent' END END);
    UPDATE accounting.report_schedules SET last_period = v_period, last_run_at = now() WHERE id = s.id;
    RETURN jsonb_build_object('status', 'queued', 'sent', v_n, 'period', v_period);
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO accounting.report_schedule_runs (tenant_id, schedule_id, period, status, sent, manual, note)
    VALUES (s.tenant_id, s.id, v_period, 'failed', 0, p_manual, left(SQLERRM, 300));
    UPDATE accounting.report_schedules SET last_period = v_period, last_run_at = now() WHERE id = s.id;
    RETURN jsonb_build_object('status', 'failed', 'note', SQLERRM, 'period', v_period);
  END;
END $$;

CREATE OR REPLACE FUNCTION accounting.rs_run_now(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.report_schedules WHERE id = p_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That schedule was not found';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.report_schedule_runs WHERE schedule_id = p_id AND manual AND ran_at > now() - interval '10 minutes') THEN
    RAISE EXCEPTION 'This was sent a few minutes ago. Try again later.';
  END IF;
  RETURN accounting.rs_send(p_id, true);
END $$;

-- Daily: send each active schedule once a month, on or after its day (catches up a missed day).
CREATE OR REPLACE FUNCTION accounting.rs_tick()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r record; v_n int := 0; v_period text := to_char(date_trunc('month', current_date) - interval '1 month', 'YYYY-MM');
BEGIN
  FOR r IN SELECT id FROM accounting.report_schedules
            WHERE active AND day_of_month <= extract(day FROM current_date)::int
              AND coalesce(last_period, '') <> v_period
            ORDER BY id LIMIT 500 LOOP
    PERFORM accounting.rs_send(r.id, false);
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END $$;

-- ------------------------------------------------------------------ grants
REVOKE ALL ON FUNCTION accounting.cr_clean_layout(uuid, jsonb), accounting.cr_grid(uuid, jsonb, date),
  accounting.cr_grid_html(jsonb), accounting.rs_send(uuid, boolean, date), accounting.rs_tick()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.cr_list_reports(uuid), accounting.cr_save_report(uuid, uuid, text, jsonb),
  accounting.cr_delete_report(uuid, uuid), accounting.cr_run_report(uuid, uuid, jsonb, text),
  accounting.rs_save_schedule(uuid, uuid, text, text, uuid, int, text[], boolean), accounting.rs_list(uuid),
  accounting.rs_delete(uuid, uuid), accounting.rs_run_now(uuid, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.cr_list_reports(uuid), accounting.cr_save_report(uuid, uuid, text, jsonb),
  accounting.cr_delete_report(uuid, uuid), accounting.cr_run_report(uuid, uuid, jsonb, text),
  accounting.rs_save_schedule(uuid, uuid, text, text, uuid, int, text[], boolean), accounting.rs_list(uuid),
  accounting.rs_delete(uuid, uuid), accounting.rs_run_now(uuid, uuid)
  TO authenticated;

-- ------------------------------------------------------------------ cron
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    IF NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'accounting-report-schedules') THEN
      PERFORM cron.schedule('accounting-report-schedules', '17 6 * * *', 'select accounting.rs_tick()');
    END IF;
  END IF;
END $$;
