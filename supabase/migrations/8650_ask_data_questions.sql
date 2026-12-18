-- 8650 Ask your data in plain words (Power BI Q&A gap), rules first, no AI.
-- analytics.ask_data(tenant, text) reads a typed question such as
--   "unpaid invoices by customer last quarter", "how many deals did Sara win this year",
--   "bookings per month for Deep tissue massage", "stock value by item"
-- into a report spec (dataset, measure, group, by month, filter, date field, period, picks),
-- runs it through analytics.run_report (membership and permission checks stay there) and
-- returns the answer plus "I read this as" chips so the person can see exactly what was asked.
-- Saved reports may now keep picks, so a pinned answer stays narrowed ("for Hannah Brooks").

-- 1. Period words -> {period, from, to, label}. period is a key run_source understands, or 'custom'.
CREATE OR REPLACE FUNCTION analytics.ask_period(p_text text, p_today date DEFAULT current_date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE
  t TEXT := ' ' || coalesce(p_text, '') || ' ';
  m TEXT[];
  n INT;
  f DATE; e DATE;
  mon INT; yr INT;
  months TEXT[] := ARRAY['january','february','march','april','may','june','july','august','september','october','november','december'];
  short TEXT[] := ARRAY['jan','feb','mar','apr','may','jun','jul','aug','sep','oct','nov','dec'];
BEGIN
  IF t ~ '\m(this year|year to date|ytd|so far this year)\M' THEN
    RETURN jsonb_build_object('period', 'year', 'from', date_trunc('year', p_today)::date, 'to', (date_trunc('year', p_today) + interval '1 year - 1 day')::date, 'label', 'this year');
  ELSIF t ~ '\m(last|past) 12 months\M|\mpast year\M' THEN
    RETURN jsonb_build_object('period', '12', 'from', (date_trunc('month', p_today) - interval '11 months')::date, 'to', (date_trunc('month', p_today) + interval '1 month - 1 day')::date, 'label', 'the last 12 months');
  ELSIF t ~ '\m(last|previous) year\M' THEN
    f := (date_trunc('year', p_today) - interval '1 year')::date;
    RETURN jsonb_build_object('period', 'custom', 'from', f, 'to', (date_trunc('year', p_today) - interval '1 day')::date, 'label', 'last year (' || extract(year FROM f) || ')');
  ELSIF t ~ '\mthis quarter\M|\mquarter to date\M' THEN
    RETURN jsonb_build_object('period', 'quarter', 'from', date_trunc('quarter', p_today)::date, 'to', (date_trunc('quarter', p_today) + interval '3 months - 1 day')::date, 'label', 'this quarter');
  ELSIF t ~ '\m(last|previous) quarter\M' THEN
    f := (date_trunc('quarter', p_today) - interval '3 months')::date;
    RETURN jsonb_build_object('period', 'custom', 'from', f, 'to', (date_trunc('quarter', p_today) - interval '1 day')::date, 'label', 'last quarter');
  ELSIF t ~ '\m(this month|month to date|mtd)\M' THEN
    RETURN jsonb_build_object('period', 'month', 'from', date_trunc('month', p_today)::date, 'to', (date_trunc('month', p_today) + interval '1 month - 1 day')::date, 'label', 'this month');
  ELSIF t ~ '\m(last|previous) month\M' THEN
    RETURN jsonb_build_object('period', 'last_month', 'from', (date_trunc('month', p_today) - interval '1 month')::date, 'to', (date_trunc('month', p_today) - interval '1 day')::date, 'label', 'last month');
  ELSIF t ~ '\mnext month\M' THEN
    f := (date_trunc('month', p_today) + interval '1 month')::date;
    RETURN jsonb_build_object('period', 'custom', 'from', f, 'to', (f + interval '1 month - 1 day')::date, 'label', 'next month');
  ELSIF t ~ '\mnext quarter\M' THEN
    f := (date_trunc('quarter', p_today) + interval '3 months')::date;
    RETURN jsonb_build_object('period', 'custom', 'from', f, 'to', (f + interval '3 months - 1 day')::date, 'label', 'next quarter');
  ELSIF t ~ '\mnext year\M' THEN
    f := (date_trunc('year', p_today) + interval '1 year')::date;
    RETURN jsonb_build_object('period', 'custom', 'from', f, 'to', (f + interval '1 year - 1 day')::date, 'label', 'next year');
  ELSIF t ~ '\mnext week\M' THEN
    f := (date_trunc('week', p_today) + interval '7 days')::date;
    RETURN jsonb_build_object('period', 'custom', 'from', f, 'to', f + 6, 'label', 'next week');
  ELSIF t ~ '\mthis week\M' THEN
    RETURN jsonb_build_object('period', 'custom', 'from', date_trunc('week', p_today)::date, 'to', p_today, 'label', 'this week');
  ELSIF t ~ '\m(last|previous) week\M' THEN
    f := (date_trunc('week', p_today) - interval '7 days')::date;
    RETURN jsonb_build_object('period', 'custom', 'from', f, 'to', f + 6, 'label', 'last week');
  ELSIF t ~ '\mtoday\M' THEN
    RETURN jsonb_build_object('period', 'custom', 'from', p_today, 'to', p_today, 'label', 'today');
  ELSIF t ~ '\myesterday\M' THEN
    RETURN jsonb_build_object('period', 'custom', 'from', p_today - 1, 'to', p_today - 1, 'label', 'yesterday');
  END IF;

  m := regexp_match(t, '\m(last|past) (\d{1,3}) (day|days|week|weeks|month|months)\M');
  IF m IS NOT NULL THEN
    n := least(greatest(m[2]::int, 1), CASE WHEN m[3] LIKE 'day%' THEN 3650 WHEN m[3] LIKE 'week%' THEN 520 ELSE 120 END);
    f := CASE WHEN m[3] LIKE 'day%' THEN p_today - (n - 1)
              WHEN m[3] LIKE 'week%' THEN p_today - (n * 7 - 1)
              ELSE (p_today - make_interval(months => n))::date + 1 END;
    RETURN jsonb_build_object('period', 'custom', 'from', f, 'to', p_today, 'label', 'the last ' || n || ' ' || CASE WHEN n = 1 THEN rtrim(m[3], 's') ELSE rtrim(m[3], 's') || 's' END);
  END IF;

  m := regexp_match(t, '\m(?:next|coming) (\d{1,3}) (day|days|week|weeks|month|months)\M');
  IF m IS NOT NULL THEN
    n := least(greatest(m[1]::int, 1), CASE WHEN m[2] LIKE 'day%' THEN 3650 WHEN m[2] LIKE 'week%' THEN 520 ELSE 120 END);
    e := CASE WHEN m[2] LIKE 'day%' THEN p_today + (n - 1)
              WHEN m[2] LIKE 'week%' THEN p_today + (n * 7 - 1)
              ELSE (p_today + make_interval(months => n))::date - 1 END;
    RETURN jsonb_build_object('period', 'custom', 'from', p_today, 'to', e, 'label', 'the next ' || n || ' ' || CASE WHEN n = 1 THEN rtrim(m[2], 's') ELSE rtrim(m[2], 's') || 's' END);
  END IF;

  m := regexp_match(t, '\mq([1-4])(?: (20\d\d))?\M');
  IF m IS NOT NULL THEN
    yr := coalesce(m[2]::int, extract(year FROM p_today)::int);
    f := make_date(yr, (m[1]::int - 1) * 3 + 1, 1);
    RETURN jsonb_build_object('period', 'custom', 'from', f, 'to', (f + interval '3 months - 1 day')::date, 'label', 'Q' || m[1] || ' ' || yr);
  END IF;

  FOR i IN 1..12 LOOP
    m := regexp_match(t, '\m(' || months[i] || '|' || short[i] || ')(?: (20\d\d))?\M');
    -- "may" alone is too often a verb ("may I see"), so it needs a year or "in"
    IF m IS NOT NULL AND (i <> 5 OR m[2] IS NOT NULL OR t ~ '\min may\M') THEN
      mon := i;
      yr := coalesce(m[2]::int, CASE WHEN i > extract(month FROM p_today) THEN extract(year FROM p_today)::int - 1 ELSE extract(year FROM p_today)::int END);
      f := make_date(yr, mon, 1);
      RETURN jsonb_build_object('period', 'custom', 'from', f, 'to', (f + interval '1 month - 1 day')::date, 'label', initcap(months[i]) || ' ' || yr);
    END IF;
  END LOOP;

  m := regexp_match(t, '\m(?:in|for|during) (20\d\d)\M|^ (20\d\d) | (20\d\d) $');
  IF m IS NOT NULL THEN
    yr := coalesce(m[1], m[2], m[3])::int;
    RETURN jsonb_build_object('period', 'custom', 'from', make_date(yr, 1, 1), 'to', make_date(yr, 12, 31), 'label', yr::text);
  END IF;

  RETURN NULL;
END;
$function$;

-- 2. The reader. Returns {understood, spec, read_as, period_label, result} or {understood:false, message, examples}.
CREATE OR REPLACE FUNCTION analytics.ask_data(p_tenant uuid, p_text text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '20s'
AS $function$
DECLARE
  raw TEXT := btrim(coalesce(p_text, ''));
  t TEXT;
  ds TEXT; ds_score INT := 0; best INT;
  def JSONB;
  measure TEXT; grp TEXT := 'none'; filt TEXT; date_field TEXT;
  by_month BOOLEAN := false;
  by_phrase TEXT; which_phrase TEXT;
  per JSONB;
  spec JSONB;
  picks JSONB := '[]'::jsonb;
  read_as JSONB := '[]'::jsonb;
  probe JSONB; lab TEXT; norm TEXT; hit TEXT;
  pg TEXT;
  r RECORD;
  examples JSONB := '["Unpaid invoices by customer this year", "How many deals did we win last quarter", "Bookings per month by service", "Stock value by item", "Leads by source in the last 30 days"]'::jsonb;
BEGIN
  IF raw = '' THEN RAISE EXCEPTION 'Type a question first'; END IF;
  IF length(raw) > 300 THEN RAISE EXCEPTION 'Keep your question under 300 characters'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  t := ' ' || regexp_replace(lower(raw), '[^a-z0-9]+', ' ', 'g') || ' ';

  -- Which data: the set whose words appear most; ties go to the earlier, more specific set
  FOR r IN SELECT * FROM (VALUES
      (1, 'deals', '\m(deals?|pipeline|opportunit\w*|won|win|wins|lost|lose)\M'),
      (2, 'leads', '\m(leads?|prospects?|enquir\w*|inquir\w*|sign ?ups?)\M'),
      (3, 'bookings', '\m(bookings?|appointments?|reservations?|booked|visits?|sessions?|no shows?)\M'),
      (4, 'items', '\m(stock|inventory|items?|products?|skus?|warehouse|on hand)\M'),
      (5, 'chats', '\m(chats?|conversations?|visitors?|messages?)\M'),
      (6, 'invoices', '\m(invoices?|invoiced|billing|billed|sales|sold|revenue|turnover|receivables?|owed|owing|outstanding|unpaid|customers?|clients?|spend|spent|spending|bought|purchased|purchases)\M')
    ) v(ord, key, re) ORDER BY ord LOOP
    SELECT count(*) INTO best FROM regexp_matches(t, r.re, 'g');
    IF best > ds_score THEN ds_score := best; ds := r.key; END IF;
  END LOOP;
  IF ds IS NULL THEN
    RETURN jsonb_build_object('understood', false,
      'message', 'I couldn''t tell what to look at. Name invoices, deals, leads, bookings, stock or chats.',
      'examples', examples);
  END IF;
  def := analytics.report_def(ds);

  -- Phrases that name a breakdown: "by X", "per X", "for each X", "which X", "top 5 X"
  -- One word after each marker; "per month by service" gives month (handled below) and service
  SELECT m[1] INTO by_phrase FROM regexp_matches(t, '\m(?:by|per|each|across) ([a-z]+)', 'g') m
    WHERE m[1] !~ '^(month|months|monthly|the|a|an)$' LIMIT 1;
  which_phrase := (regexp_match(t, '\m(?:which|top(?: \d{1,2})?|best|biggest|largest|most|worst) ([a-z]+)'))[1];

  -- Measure
  SELECT v.m INTO measure FROM (VALUES
      (1, 'invoices', 'average', '\m(average|avg|typical|mean)\M'),
      (2, 'invoices', 'count', '\m(how many|number of|count|no of)\M'),
      (3, 'invoices', 'outstanding', '\m(outstanding|owed|owing|to collect|still due|receivables?)\M'),
      (4, 'invoices', 'invoiced', '\m(before tax|excluding tax|ex tax|net of tax|pre tax)\M'),
      (5, 'invoices', 'total', '\m(how much|total|value|amount|sales|sold|revenue|turnover|worth|billed|invoiced|money|spend|spent|spending|bought|purchased)\M'),
      (1, 'deals', 'average', '\m(average|avg|typical|mean)\M'),
      (2, 'deals', 'count', '\m(how many|number of|count|no of)\M'),
      (3, 'deals', 'value', '\m(how much|value|worth|amount|total|money|revenue)\M'),
      (1, 'leads', 'score', '\m(score|scores|scoring|quality)\M'),
      (1, 'bookings', 'count', '\m(how many|number of|count|no of)\M'),
      (2, 'bookings', 'value', '\m(how much|value|worth|amount|revenue|sales|money|takings)\M'),
      (1, 'items', 'sale_value', '\m(sale value|selling value|retail value|at sale price|sale price)\M'),
      (2, 'items', 'stock_value', '\m(stock value|value|worth|at cost|cost|money)\M'),
      (3, 'items', 'quantity', '\m(quantity|quantities|units|pieces|on hand|in stock)\M'),
      (1, 'chats', 'messages', '\m(messages?)\M')
    ) v(ord, d, m, re)
    WHERE v.d = ds AND t ~ v.re ORDER BY v.ord LIMIT 1;
  -- "top customers", "best services": rank by money where the data has it
  IF measure IS NULL AND t ~ '\m(top|best|biggest|largest|worst)\M' THEN
    measure := CASE ds WHEN 'invoices' THEN 'total' WHEN 'deals' THEN 'value' WHEN 'bookings' THEN 'value' WHEN 'items' THEN 'stock_value' END;
  END IF;
  measure := coalesce(measure, 'count');
  -- "how many units/in stock" is quantity, not a count of items
  IF ds = 'items' AND measure = 'quantity' AND t ~ '\mhow many (items|products)\M' AND t !~ '\m(units|quantity|pieces)\M' THEN measure := 'count'; END IF;

  -- Breakdown
  IF t ~ '\m(by month|per month|monthly|each month|month by month|over time|trend|trending)\M' THEN by_month := true; END IF;
  SELECT v.g INTO grp FROM (VALUES
      (1, 'invoices', 'customer', '\m(customers?|clients?|accounts?|buyers?|who)\M'),
      (2, 'invoices', 'status', '\m(status|state)\M'),
      (3, 'invoices', 'currency', '\m(currenc\w*)\M'),
      (1, 'deals', 'stage', '\m(stages?)\M'),
      (2, 'deals', 'owner', '\m(owners?|reps?|salespe\w*|sales ?people|sellers?|people|person|users?|who)\M'),
      (3, 'deals', 'source', '\m(sources?|channels?|origins?)\M'),
      (4, 'deals', 'forecast', '\m(forecasts?)\M'),
      (5, 'deals', 'status', '\m(status|outcomes?)\M'),
      (1, 'leads', 'source', '\m(sources?|channels?|origins?)\M'),
      (2, 'leads', 'campaign', '\m(campaigns?)\M'),
      (3, 'leads', 'owner', '\m(owners?|reps?|salespe\w*|people|person|who)\M'),
      (4, 'leads', 'from_form', '\m(forms?|came from)\M'),
      (5, 'leads', 'status', '\m(status|state)\M'),
      (1, 'bookings', 'service', '\m(services?|treatments?|classes|class)\M'),
      (2, 'bookings', 'staff', '\m(staff|employees?|stylists?|therapists?|team|people|person|who)\M'),
      (3, 'bookings', 'source', '\m(booked by|channels?|sources?)\M'),
      (4, 'bookings', 'campaign', '\m(campaigns?)\M'),
      (5, 'bookings', 'status', '\m(status|state)\M'),
      (1, 'items', 'item', '\m(items?|products?|skus?)\M'),
      (2, 'items', 'level', '\m(levels?|stock levels?|status)\M'),
      (1, 'chats', 'page', '\m(pages?|urls?)\M'),
      (2, 'chats', 'campaign', '\m(campaigns?)\M'),
      (3, 'chats', 'assigned', '\m(assigned|agents?|people|person|who)\M'),
      (4, 'chats', 'status', '\m(status|state)\M')
    ) v(ord, d, g, re)
    WHERE v.d = ds AND (
      (by_phrase IS NOT NULL AND ' ' || by_phrase || ' ' ~ v.re AND by_phrase !~ '^\s*(month|months|monthly)\M')
      OR (which_phrase IS NOT NULL AND ' ' || which_phrase || ' ' ~ v.re))
    ORDER BY (by_phrase IS NOT NULL AND ' ' || by_phrase || ' ' ~ v.re) DESC, v.ord LIMIT 1;
  grp := coalesce(grp, 'none');

  -- Filter
  SELECT v.f INTO filt FROM (VALUES
      (1, 'invoices', 'unpaid', '\m(unpaid|not paid|outstanding|overdue|owed|owing|open|still due)\M'),
      (2, 'invoices', 'draft', '\m(drafts?|not sent)\M'),
      (3, 'invoices', 'paid', '\mpaid\M'),
      (4, 'invoices', 'billed', '\m(sent|billed|issued)\M'),
      (1, 'deals', 'won', '\m(won|win|wins|closed won)\M'),
      (2, 'deals', 'lost', '\m(lost|lose|closed lost)\M'),
      (3, 'deals', 'open', '\m(open|active|in progress|pipeline)\M'),
      (1, 'leads', 'converted', '\m(converted|convert\w*|became customers?)\M'),
      (2, 'leads', 'disqualified', '\m(disqualified|rejected|junk|bad)\M'),
      (3, 'leads', 'open', '\m(open|new|working|being worked)\M'),
      (1, 'bookings', 'cancelled', '\m(cancel\w*|no shows?)\M'),
      (2, 'bookings', 'booked', '\m(upcoming|still on|confirmed)\M'),
      (1, 'items', 'low', '\m(low|running out|run out|out of stock|reorder|short)\M'),
      (1, 'chats', 'wants_person', '\m(asked for a person|wanted a person|human|real person)\M'),
      (2, 'chats', 'with_lead', '\m(became a lead|became leads|turned into leads|with a lead)\M')
    ) v(ord, d, f, re)
    WHERE v.d = ds AND t ~ v.re ORDER BY v.ord LIMIT 1;
  -- "outstanding" as the measure already means unpaid; keep the filter only when it adds something
  IF ds = 'invoices' AND measure = 'outstanding' AND filt = 'unpaid' THEN filt := NULL; END IF;
  -- A breakdown by status makes a status filter pointless
  IF grp = 'status' THEN filt := NULL; END IF;

  -- Which date
  date_field := def->'dates'->0->>'key';
  IF ds = 'deals' AND (filt IN ('won', 'lost') OR t ~ '\m(closed|close date)\M') AND t !~ '\mexpected\M' THEN date_field := 'closed_at';
  ELSIF ds = 'deals' AND t ~ '\m(expected|closing|due to close|set to close)\M' THEN date_field := 'expected_close';
  ELSIF ds = 'leads' AND filt = 'converted' THEN date_field := 'converted_at';
  ELSIF ds = 'invoices' AND t ~ '\m(due|falling due)\M' THEN date_field := 'due_date';
  ELSIF ds = 'bookings' AND t ~ '\m(made|booked on|created|taken)\M' THEN date_field := 'created_at';
  END IF;

  -- When
  per := analytics.ask_period(t);
  IF per IS NULL THEN
    per := jsonb_build_object('period', 'year', 'from', date_trunc('year', current_date)::date,
      'to', (date_trunc('year', current_date) + interval '1 year - 1 day')::date, 'label', 'this year', 'assumed', true);
  END IF;

  spec := jsonb_strip_nulls(jsonb_build_object('dataset', ds, 'group', grp, 'measure', measure, 'date_field', date_field,
    'filter', filt, 'by_month', by_month, 'period', per->>'period', 'from', per->>'from', 'to', per->>'to'));

  -- Names found in the data: "for Hannah Brooks", "Sara's deals", "the Deep tissue service"
  FOR pg IN SELECT unnest(CASE ds
      WHEN 'invoices' THEN ARRAY['customer']
      WHEN 'deals' THEN ARRAY['owner', 'source']
      WHEN 'leads' THEN ARRAY['source', 'campaign', 'owner']
      WHEN 'bookings' THEN ARRAY['service', 'staff', 'campaign']
      WHEN 'items' THEN ARRAY['item']
      WHEN 'chats' THEN ARRAY['assigned', 'campaign']
      ELSE ARRAY[]::text[] END) LOOP
    CONTINUE WHEN pg = grp OR jsonb_array_length(picks) >= 3;
    BEGIN
      probe := analytics.run_report(p_tenant, (spec - 'pick' - 'filter') || jsonb_build_object('group', pg, 'measure', 'count', 'by_month', false))::jsonb;
    EXCEPTION WHEN OTHERS THEN
      probe := NULL;
    END;
    CONTINUE WHEN probe IS NULL;
    hit := NULL;
    FOR lab IN SELECT g->>'label' FROM jsonb_array_elements(coalesce(probe->'result'->'groups', '[]'::jsonb)) g LOOP
      CONTINUE WHEN lab IS NULL OR lab IN ('Everything else', '(blank)');
      norm := btrim(regexp_replace(lower(lab), '[^a-z0-9]+', ' ', 'g'));
      CONTINUE WHEN length(norm) < 3;
      IF position(' ' || norm || ' ' IN t) > 0 AND (hit IS NULL OR length(lab) > length(hit)) THEN hit := lab; END IF;
    END LOOP;
    IF hit IS NOT NULL THEN
      picks := picks || jsonb_build_array(jsonb_build_object('group', pg, 'value', hit));
    END IF;
  END LOOP;
  IF jsonb_array_length(picks) > 0 THEN spec := spec || jsonb_build_object('pick', picks); END IF;

  -- What it understood, in the words the reports use
  read_as := jsonb_build_array(jsonb_build_object('kind', 'data', 'text', def->>'label'));
  read_as := read_as || jsonb_build_array(jsonb_build_object('kind', 'measure',
    'text', (SELECT e->>'label' FROM jsonb_array_elements(def->'measures') e WHERE e->>'key' = measure)));
  IF grp <> 'none' THEN
    read_as := read_as || jsonb_build_array(jsonb_build_object('kind', 'group',
      'text', 'by ' || lower((SELECT e->>'label' FROM jsonb_array_elements(def->'groups') e WHERE e->>'key' = grp))));
  END IF;
  IF by_month THEN read_as := read_as || jsonb_build_array(jsonb_build_object('kind', 'group', 'text', 'month by month')); END IF;
  IF filt IS NOT NULL THEN
    read_as := read_as || jsonb_build_array(jsonb_build_object('kind', 'filter',
      'text', (SELECT e->>'label' FROM jsonb_array_elements(def->'filters') e WHERE e->>'key' = filt)));
  END IF;
  FOR r IN SELECT e FROM jsonb_array_elements(picks) e LOOP
    read_as := read_as || jsonb_build_array(jsonb_build_object('kind', 'pick',
      'text', (SELECT g->>'label' FROM jsonb_array_elements(def->'groups') g WHERE g->>'key' = r.e->>'group') || ': ' || (r.e->>'value')));
  END LOOP;
  IF date_field IS NOT NULL AND date_field <> 'none' THEN
    read_as := read_as || jsonb_build_array(jsonb_build_object('kind', 'period',
      'text', per->>'label' || CASE WHEN date_field <> def->'dates'->0->>'key'
        THEN ', by ' || lower((SELECT e->>'label' FROM jsonb_array_elements(def->'dates') e WHERE e->>'key' = date_field)) ELSE '' END,
      'assumed', coalesce((per->>'assumed')::boolean, false)));
  END IF;

  RETURN jsonb_build_object('understood', true, 'spec', spec, 'read_as', read_as,
    'title', left(raw, 80), 'result', analytics.run_report(p_tenant, spec)::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION analytics.ask_period(text, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.ask_data(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION analytics.ask_period(text, date) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.ask_data(uuid, text) TO authenticated;

-- 3. Saved reports keep up to 5 picks, so a pinned answer stays narrowed
CREATE OR REPLACE FUNCTION analytics.save_report(p_tenant uuid, p_report uuid, p_name text, p_spec jsonb)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  member_role TEXT;
  clean JSONB;
  clean_pick JSONB;
  new_id UUID;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('analytics.save_report', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  SELECT m.role INTO member_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid();
  IF member_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF member_role = 'viewer' THEN
    RAISE EXCEPTION 'Viewers can run reports but not save them';
  END IF;
  IF length(btrim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 80 THEN
    RAISE EXCEPTION 'Enter a name of up to 80 characters';
  END IF;
  PERFORM analytics.report_parts(p_spec);
  IF jsonb_typeof(p_spec->'pick') = 'array' THEN
    SELECT jsonb_agg(jsonb_build_object('group', left(e->>'group', 40), 'value', left(e->>'value', 300)))
      INTO clean_pick
      FROM (SELECT e FROM jsonb_array_elements(p_spec->'pick') e
            WHERE jsonb_typeof(e) = 'object' AND e->>'group' IS NOT NULL AND e->>'value' IS NOT NULL LIMIT 5) s;
  END IF;
  -- Only the known choices are kept
  clean := jsonb_strip_nulls(jsonb_build_object(
    'dataset', p_spec->>'dataset', 'group', p_spec->>'group', 'measure', p_spec->>'measure',
    'date_field', p_spec->>'date_field', 'filter', nullif(p_spec->>'filter', ''),
    'by_month', coalesce((p_spec->>'by_month')::boolean, false),
    'period', left(p_spec->>'period', 20),
    'from', CASE WHEN p_spec->>'from' ~ '^\d{4}-\d{2}-\d{2}$' THEN p_spec->>'from' END,
    'to', CASE WHEN p_spec->>'to' ~ '^\d{4}-\d{2}-\d{2}$' THEN p_spec->>'to' END,
    'chart', CASE WHEN p_spec->>'chart' IN ('bar', 'table') THEN p_spec->>'chart' END,
    'pick', clean_pick));

  IF p_report IS NOT NULL THEN
    BEGIN
      UPDATE analytics.reports SET name = btrim(p_name), spec = clean, updated_at = now()
        WHERE id = p_report AND tenant_id = p_tenant
          AND (member_role IN ('owner', 'admin') OR created_by = auth.uid());
    EXCEPTION WHEN unique_violation THEN
      RAISE EXCEPTION 'There is already a report called %', btrim(p_name);
    END;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Report not found, or it was made by someone else';
    END IF;
    RETURN json_build_object('id', p_report);
  END IF;

  IF (SELECT count(*) FROM analytics.reports r WHERE r.tenant_id = p_tenant) >= 50 THEN
    RAISE EXCEPTION 'A company can save up to 50 reports. Delete one you no longer use.';
  END IF;
  BEGIN
    INSERT INTO analytics.reports (tenant_id, name, spec, created_by)
      VALUES (p_tenant, btrim(p_name), clean, auth.uid()) RETURNING id INTO new_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'There is already a report called %', btrim(p_name);
  END;
  RETURN json_build_object('id', new_id);
END;
$function$;

-- 4. Tiles: a report's own picks stay, page picks are added on top (a page pick on the same field wins)
CREATE OR REPLACE FUNCTION analytics.run_source(p_tenant uuid, p_source text, p_report uuid, p_question text, p_params jsonb,
  p_period text DEFAULT NULL, p_pick jsonb DEFAULT NULL, p_records boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_params JSONB := analytics.clean_tile_params(p_params);
  v_period TEXT := coalesce(nullif(p_period, 'saved'), v_params->>'period');
  v_spec JSONB;
  v_dates DATE[];
  v_page JSONB := CASE WHEN jsonb_typeof(p_pick) = 'array' THEN p_pick ELSE '[]'::jsonb END;
  v_own JSONB;
BEGIN
  IF p_period IS NOT NULL AND p_period NOT IN ('saved', 'month', 'last_month', 'quarter', 'year', '12') THEN
    RAISE EXCEPTION 'Choose a period from the list';
  END IF;
  IF p_source = 'report' THEN
    SELECT r.spec INTO v_spec FROM analytics.reports r WHERE r.id = p_report AND r.tenant_id = p_tenant;
    IF v_spec IS NULL THEN RAISE EXCEPTION 'The saved report for this tile was deleted'; END IF;
    v_period := coalesce(nullif(v_period, 'saved'), v_spec->>'period', 'year');
    IF v_period = 'custom' AND v_spec->>'from' IS NOT NULL THEN
      v_dates := ARRAY[(v_spec->>'from')::date, (v_spec->>'to')::date];
    ELSE
      v_dates := analytics.period_dates(CASE WHEN v_period = 'custom' THEN 'year' ELSE v_period END);
    END IF;
    v_spec := v_spec || jsonb_build_object('from', v_dates[1], 'to', v_dates[2]);
    v_own := CASE WHEN jsonb_typeof(v_spec->'pick') = 'array' THEN v_spec->'pick' ELSE '[]'::jsonb END;
    IF jsonb_array_length(v_page) > 0 OR jsonb_array_length(v_own) > 0 THEN
      v_spec := v_spec || jsonb_build_object('pick', v_page || coalesce((
        SELECT jsonb_agg(o) FROM jsonb_array_elements(v_own) o
        WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_page) q WHERE q->>'group' = o->>'group')), '[]'::jsonb));
    END IF;
    IF p_records THEN
      RETURN jsonb_build_object('type', 'records', 'data', analytics.report_records(p_tenant, v_spec));
    END IF;
    RETURN jsonb_build_object('type', 'report', 'data', analytics.run_report(p_tenant, v_spec)::jsonb);
  ELSIF p_source = 'question' THEN
    IF p_records THEN RAISE EXCEPTION 'This tile answers a question, so it has no records to list'; END IF;
    IF p_question IS NULL OR p_question !~ '^[a-z_]{1,40}$' THEN RAISE EXCEPTION 'Choose a question'; END IF;
    IF v_period IS NOT NULL AND v_period <> 'saved' THEN
      v_dates := analytics.period_dates(v_period);
      v_params := v_params || jsonb_build_object('from', v_dates[1], 'to', v_dates[2]);
    END IF;
    RETURN jsonb_build_object('type', 'question', 'data', planning.ask(p_tenant, p_question, v_params - 'period')::jsonb);
  END IF;
  RAISE EXCEPTION 'Choose what this tile shows';
END;
$function$;
REVOKE ALL ON FUNCTION analytics.run_source(uuid, text, uuid, text, jsonb, text, jsonb, boolean) FROM PUBLIC, anon, authenticated;
