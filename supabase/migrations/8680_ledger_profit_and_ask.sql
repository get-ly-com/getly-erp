-- 8680 The ledger for owners: profit, income and costs the right way round, and the ask box knows the ledger and bills.
-- The "General ledger lines" dataset only offered debits minus credits, where income shows as negative.
-- This adds Profit (income minus costs), Income, Costs and Amount (always positive) measures, a Section group
-- (Income / Costs / Balance sheet) and a profit-and-loss filter, without touching existing measure keys.
-- analytics.ask_data now answers "profit by month", "what did we spend on rent", "what do we owe suppliers".

CREATE OR REPLACE FUNCTION analytics.report_def_ledger_plus(p_def jsonb)
 RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT p_def || jsonb_build_object(
    'measures', $j$[
      {"key": "amount", "label": "Amount (income and costs shown positive)", "expr": "CASE WHEN a.type IN ('revenue', 'income', 'liability', 'equity') THEN coalesce(x.credit, 0) - coalesce(x.debit, 0) ELSE coalesce(x.debit, 0) - coalesce(x.credit, 0) END", "agg": "sum", "money": true},
      {"key": "profit", "label": "Profit (income minus costs)", "expr": "CASE WHEN a.type IN ('revenue', 'income') THEN coalesce(x.credit, 0) - coalesce(x.debit, 0) WHEN a.type IN ('expense', 'cost_of_sales', 'cogs') THEN coalesce(x.credit, 0) - coalesce(x.debit, 0) ELSE 0 END", "agg": "sum", "money": true},
      {"key": "income", "label": "Income", "expr": "CASE WHEN a.type IN ('revenue', 'income') THEN coalesce(x.credit, 0) - coalesce(x.debit, 0) ELSE 0 END", "agg": "sum", "money": true},
      {"key": "costs", "label": "Costs", "expr": "CASE WHEN a.type IN ('expense', 'cost_of_sales', 'cogs') THEN coalesce(x.debit, 0) - coalesce(x.credit, 0) ELSE 0 END", "agg": "sum", "money": true}
    ]$j$::jsonb || (p_def->'measures'),
    'groups', (p_def->'groups') || $j$[
      {"key": "section", "label": "Section", "expr": "CASE WHEN a.type IN ('revenue', 'income') THEN 'Income' WHEN a.type IN ('expense', 'cost_of_sales', 'cogs') THEN 'Costs' ELSE 'Balance sheet' END"}
    ]$j$::jsonb,
    'filters', (p_def->'filters') || $j$[
      {"key": "pl", "label": "Profit and loss accounts only", "where": "a.type IN ('revenue', 'income', 'expense', 'cost_of_sales', 'cogs')"}
    ]$j$::jsonb);
$function$;

CREATE OR REPLACE FUNCTION analytics.report_def(p_dataset text)
 RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE WHEN p_dataset = 'ledger' THEN analytics.report_def_ledger_plus(analytics.report_def_more('ledger'))
  ELSE coalesce(
    analytics.report_def_original(p_dataset) || jsonb_build_object(
      'perm', CASE p_dataset WHEN 'invoices' THEN 'accounting.view' WHEN 'deals' THEN 'crm.view' WHEN 'leads' THEN 'crm.view'
        WHEN 'bookings' THEN 'scheduler.view' WHEN 'items' THEN 'inventory.view' WHEN 'chats' THEN 'chat.view' END,
      'module', CASE p_dataset WHEN 'invoices' THEN 'Accounting' WHEN 'deals' THEN 'CRM' WHEN 'leads' THEN 'CRM'
        WHEN 'bookings' THEN 'Scheduler' WHEN 'items' THEN 'Inventory' WHEN 'chats' THEN 'Chat' END),
    analytics.report_def_more(p_dataset)) END;
$function$;
REVOKE ALL ON FUNCTION analytics.report_def_ledger_plus(jsonb) FROM PUBLIC, anon, authenticated;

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
  examples JSONB := '["Unpaid invoices by customer this year", "How many deals did we win last quarter", "Bookings per month by service", "Stock value by item", "Profit by month this year", "Costs by account last quarter", "What do we owe suppliers"]'::jsonb;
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
      (6, 'ledger', '\m(profits?|loss|losses|margin|expenses?|costs?|overheads?|ledger|income|spend on|spent on|spending on|earn\w*|made)\M'),
      (7, 'bills', '\m(bills?|suppliers?|vendors?|payables?|we owe|owe)\M'),
      (8, 'invoices', '\m(invoices?|invoiced|billing|billed|sales|sold|revenue|turnover|receivables?|owed|owing|outstanding|unpaid|customers?|clients?|spend|spent|spending|bought|purchased|purchases)\M')
    ) v(ord, key, re) ORDER BY ord LOOP
    SELECT count(*) INTO best FROM regexp_matches(t, r.re, 'g');
    IF best > ds_score THEN ds_score := best; ds := r.key; END IF;
  END LOOP;
  IF ds IS NULL THEN
    RETURN jsonb_build_object('understood', false,
      'message', 'I couldn''t tell what to look at. Name invoices, bills, profit or costs, deals, leads, bookings, stock or chats.',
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
      (1, 'chats', 'messages', '\m(messages?)\M'),
      (1, 'ledger', 'profit', '\m(profits?|loss|losses|margin|made|earn\w*|bottom line)\M'),
      (2, 'ledger', 'costs', '\m(expenses?|costs?|overheads?|spend|spent|spending)\M'),
      (3, 'ledger', 'income', '\m(income|takings)\M'),
      (4, 'ledger', 'count', '\m(how many|number of|count)\M'),
      (1, 'bills', 'average', '\m(average|avg|typical)\M'),
      (2, 'bills', 'count', '\m(how many|number of|count)\M'),
      (3, 'bills', 'outstanding', '\m(owe|owed|owing|outstanding|still to pay|unpaid|due)\M'),
      (4, 'bills', 'total', '\m(how much|total|value|amount|spend|spent)\M')
    ) v(ord, d, m, re)
    WHERE v.d = ds AND t ~ v.re ORDER BY v.ord LIMIT 1;
  -- "top customers", "best services": rank by money where the data has it
  IF measure IS NULL AND t ~ '\m(top|best|biggest|largest|worst)\M' THEN
    measure := CASE ds WHEN 'invoices' THEN 'total' WHEN 'deals' THEN 'value' WHEN 'bookings' THEN 'value' WHEN 'items' THEN 'stock_value' WHEN 'ledger' THEN 'costs' WHEN 'bills' THEN 'total' END;
  END IF;
  measure := coalesce(measure, CASE ds WHEN 'ledger' THEN 'amount' WHEN 'bills' THEN 'total' ELSE 'count' END);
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
      (4, 'chats', 'status', '\m(status|state)\M'),
      (1, 'ledger', 'account', '\m(accounts?|categor\w*|lines?|heads?)\M'),
      (2, 'ledger', 'section', '\m(sections?|types?|income and costs)\M'),
      (3, 'ledger', 'source', '\m(sources?|came from)\M'),
      (1, 'bills', 'vendor', '\m(suppliers?|vendors?|who)\M'),
      (2, 'bills', 'status', '\m(status|state)\M'),
      (3, 'bills', 'currency', '\m(currenc\w*)\M')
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
      (2, 'chats', 'with_lead', '\m(became a lead|became leads|turned into leads|with a lead)\M'),
      (1, 'bills', 'overdue', '\m(overdue|late)\M'),
      (2, 'bills', 'unpaid', '\m(unpaid|not paid|owe|owed|owing|outstanding|still to pay)\M'),
      (3, 'bills', 'paid', '\mpaid\M')
    ) v(ord, d, f, re)
    WHERE v.d = ds AND t ~ v.re ORDER BY v.ord LIMIT 1;
  -- "outstanding" as the measure already means unpaid; keep the filter only when it adds something
  IF ds IN ('invoices', 'bills') AND measure = 'outstanding' AND filt = 'unpaid' THEN filt := NULL; END IF;
  -- A breakdown by status makes a status filter pointless
  IF grp = 'status' THEN filt := NULL; END IF;

  -- Which date
  date_field := def->'dates'->0->>'key';
  IF ds = 'deals' AND (filt IN ('won', 'lost') OR t ~ '\m(closed|close date)\M') AND t !~ '\mexpected\M' THEN date_field := 'closed_at';
  ELSIF ds = 'deals' AND t ~ '\m(expected|closing|due to close|set to close)\M' THEN date_field := 'expected_close';
  ELSIF ds = 'leads' AND filt = 'converted' THEN date_field := 'converted_at';
  ELSIF ds IN ('invoices', 'bills') AND t ~ '\m(due|falling due)\M' AND measure <> 'outstanding' THEN date_field := 'due_date';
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
      WHEN 'ledger' THEN ARRAY['account']
      WHEN 'bills' THEN ARRAY['vendor']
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
      -- Account names carry a code ("6100 Rent"); match the name alone too
      IF pg = 'account' THEN norm := btrim(regexp_replace(norm, '^[0-9]+ ', '')); END IF;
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

REVOKE ALL ON FUNCTION analytics.ask_data(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION analytics.ask_data(uuid, text) TO authenticated;
