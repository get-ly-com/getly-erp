-- 199: Cash shortfall agent.
-- Reads the same 13-week cash forecast the Finance command centre shows (accounting.cash_forecast_13w) and,
-- if any week closes below zero, says when, how deep it goes and what drives it, then lists the ways to
-- close the gap:
--   shortfall  the first week the forecast goes below zero, its lowest point, and what goes out that week
--   at_risk    overdue customer invoices the forecast already counts on arriving this week; if they don't,
--              the low point gets deeper. Approving starts a Collections proposal to chase them.
--   delay      open supplier bills due on or before the shortfall week, with no early-payment discount to
--              lose. Approving records the delay in the forecast (moves each to the day after the shortfall
--              week as a forecast adjustment), so the forecast reflects the plan. Pay them after that date.
--   funding    what is still short after delaying those bills, and the date you need it by.
-- Not proposed again for 7 days for the same shortfall week.

CREATE OR REPLACE FUNCTION planning.cash_shortfall(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  fc JSONB := accounting.cash_forecast_13w(p_tenant);
  w JSONB; first_short JSONB; cur TEXT := fc->>'currency';
  low NUMERIC; low_week JSONB; neg_weeks INT := 0;
  items JSONB := '[]'::jsonb; risk NUMERIC := 0; delayable NUMERIC := 0; skey TEXT; driver TEXT;
BEGIN
  FOR w IN SELECT x FROM jsonb_array_elements(fc->'weeks') x ORDER BY (x->>'week')::int LOOP
    IF (w->>'closing')::numeric < 0 THEN
      neg_weeks := neg_weeks + 1;
      IF first_short IS NULL THEN first_short := w; END IF;
    END IF;
  END LOOP;
  IF first_short IS NULL THEN RETURN '[]'::jsonb; END IF;

  low := (fc->'lowest'->>'closing')::numeric;
  skey := 'cash:' || (first_short->>'start');
  IF EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
      WHERE ap.tenant_id = p_tenant AND ap.agent = 'cashwatch' AND ap.status = 'done' AND ap.executed_at >= now() - interval '7 days'
        AND x->>'key' = skey || ':shortfall') THEN
    RETURN '[]'::jsonb;
  END IF;

  -- What drives the shortfall week: its biggest outflow
  SELECT k INTO driver FROM (VALUES ('payroll'), ('payables'), ('leases')) v(k)
  ORDER BY (first_short->>k)::numeric LIMIT 1;

  items := items || jsonb_build_object('key', skey || ':shortfall', 'kind', 'shortfall', 'week_start', first_short->>'start',
    'week_end', first_short->>'end', 'closing', (first_short->>'closing')::numeric, 'lowest', low,
    'lowest_week', fc->'lowest'->>'start', 'neg_weeks', neg_weeks, 'opening_cash', (fc->>'opening_cash')::numeric, 'currency', cur,
    'amount', -low,
    'detail', 'Cash goes to ' || round((first_short->>'closing')::numeric, 2) || ' ' || cur || ' in the week of '
      || to_char((first_short->>'start')::date, 'FMDD FMMonth') || CASE WHEN driver IS NOT NULL AND (first_short->>driver)::numeric < 0
        THEN ', when ' || CASE driver WHEN 'payroll' THEN 'payroll' WHEN 'payables' THEN 'supplier bills' ELSE 'lease payments' END
          || ' of ' || round(-(first_short->>driver)::numeric, 2) || ' are due' ELSE '' END
      || '. It stays below zero for ' || neg_weeks || CASE WHEN neg_weeks = 1 THEN ' week' ELSE ' weeks' END
      || ' of the next 13 and bottoms out at ' || round(low, 2) || ' in the week of ' || to_char((fc->'lowest'->>'start')::date, 'FMDD FMMonth') || '.',
    'link', '/saas/finance');

  -- Overdue receivables the forecast assumes arrive this week
  SELECT coalesce(jsonb_agg(x ORDER BY (x->>'amount')::numeric DESC), '[]'::jsonb), coalesce(sum((x->>'amount')::numeric), 0) INTO w, risk
  FROM (
    SELECT jsonb_build_object('key', skey || ':risk:' || i.customer_id, 'kind', 'at_risk', 'customer_id', i.customer_id,
        'customer', max(coalesce(c.name, i.customer_name)), 'currency', cur,
        'amount', round(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)), 2),
        'invoices', jsonb_agg(i.invoice_number ORDER BY i.due_date), 'oldest_due', min(i.due_date),
        'detail', max(coalesce(c.name, i.customer_name)) || ' owes ' || round(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)), 2)
          || ' overdue since ' || to_char(min(i.due_date), 'FMDD Mon') || ' (' || string_agg(i.invoice_number, ', ' ORDER BY i.due_date)
          || '). The forecast counts on it arriving this week.',
        'link', '/saas/accounting/invoices') AS x
    FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date
      AND i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0 AND i.customer_id IS NOT NULL
    GROUP BY i.customer_id
    HAVING sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)) > 0
  ) s;
  IF risk > 0 THEN
    items := items || (SELECT jsonb_agg(x || jsonb_build_object('if_missing', round(low - risk, 2))) FROM jsonb_array_elements(w) x);
  END IF;

  -- Bills due on or before the shortfall week with no early-payment discount to lose
  SELECT coalesce(jsonb_agg(x ORDER BY x->>'due_date'), '[]'::jsonb), coalesce(sum((x->>'amount')::numeric), 0) INTO w, delayable
  FROM (
    SELECT jsonb_build_object('key', skey || ':delay:' || b.id, 'kind', 'delay', 'bill_id', b.id, 'bill_number', b.bill_number,
        'vendor', v.name, 'currency', cur, 'amount', round(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, 0), 2),
        'due_date', greatest(coalesce(b.due_date, b.bill_date), current_date), 'move_to', (first_short->>'end')::date + 1,
        'detail', b.bill_number || ' to ' || v.name || ', due ' || to_char(coalesce(b.due_date, b.bill_date), 'FMDD Mon')
          || ': paying it on ' || to_char((first_short->>'end')::date + 1, 'FMDD Mon') || ' instead keeps '
          || round(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, 0), 2) || ' in the bank through the shortfall',
        'link', '/saas/accounting/bills') AS x
    FROM accounting.bills b JOIN accounting.vendors v ON v.id = b.vendor_id
    LEFT JOIN accounting.ap_vendor_terms t ON t.vendor_id = b.vendor_id
    WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND b.amount - coalesce(b.amount_paid, 0) > 0
      AND coalesce(b.due_date, b.bill_date) <= (first_short->>'end')::date
      AND NOT (coalesce(t.discount_pct, 0) > 0 AND current_date <= b.bill_date + coalesce(t.discount_days, 0))
      AND NOT EXISTS (SELECT 1 FROM accounting.cash_forecast_adjustments a WHERE a.tenant_id = p_tenant AND a.description LIKE 'Delay ' || b.bill_number || ' %')
  ) s;
  items := items || w;

  IF -(first_short->>'closing')::numeric - delayable > 0 THEN
    items := items || jsonb_build_object('key', skey || ':funding', 'kind', 'funding', 'currency', cur,
      'amount', round(-(first_short->>'closing')::numeric - delayable, 2), 'need_by', first_short->>'start',
      'detail', 'Even with those bills moved, you are ' || round(-(first_short->>'closing')::numeric - delayable, 2) || ' ' || cur
        || ' short in the week of ' || to_char((first_short->>'start')::date, 'FMDD FMMonth')
        || CASE WHEN risk > 0 THEN ', or ' || round(-(first_short->>'closing')::numeric - delayable + risk, 2) || ' if the overdue invoices don''t arrive' ELSE '' END
        || '. Line up a short-term facility or move money in before then.',
      'link', '/saas/finance');
  END IF;
  RETURN items;
END $$;
REVOKE EXECUTE ON FUNCTION planning.cash_shortfall(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''payready''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''cashwatch'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''payready''::text, ''close''::text', '''payready''::text, ''cashwatch''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''markdown'', ''payready''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''cashwatch'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''markdown'', ''payready'')', '''markdown'', ''payready'', ''cashwatch'')');
    src := replace(src, '''markdown'', ''payready'']', '''markdown'', ''payready'', ''cashwatch'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'cashwatch' THEN
    items := planning.cash_shortfall(p_tenant);
    total := coalesce((SELECT (x->>'amount')::numeric FROM jsonb_array_elements(items) x WHERE x->>'kind' = 'shortfall'), 0);
    title := CASE WHEN jsonb_array_length(items) = 0 THEN 'Cash stays above zero for 13 weeks'
                  ELSE 'Cash runs short in the week of ' || to_char((SELECT (x->>'week_start')::date FROM jsonb_array_elements(items) x WHERE x->>'kind' = 'shortfall'), 'FMDD FMMonth') END;
    summary := 'From the 13-week cash forecast in the Finance command centre. Shows when cash goes below zero and why, overdue invoices the forecast is counting on, bills you could pay after the shortfall without losing a discount, and any gap left to fund. Approving starts chasing the overdue invoices and records the bill delays in the forecast.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'cashwatch' THEN
      DECLARE chase INT := 0; moved INT := 0; coll JSON;
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          IF it->>'kind' = 'delay' THEN
            IF EXISTS (SELECT 1 FROM accounting.bills b WHERE b.id = (it->>'bill_id')::uuid AND b.tenant_id = p_tenant
                  AND b.status IN ('open', 'partial') AND b.amount - coalesce(b.amount_paid, 0) > 0) THEN
              PERFORM accounting.add_cash_forecast_adjustment(p_tenant, (it->>'due_date')::date,
                'Delay ' || (it->>'bill_number') || ' (cash agent): not paid this week', (it->>'amount')::numeric);
              PERFORM accounting.add_cash_forecast_adjustment(p_tenant, (it->>'move_to')::date,
                'Delay ' || (it->>'bill_number') || ' (cash agent): paid ' || to_char((it->>'move_to')::date, 'FMDD Mon'), -(it->>'amount')::numeric);
              moved := moved + 1;
            ELSE
              queued := queued + 1;
            END IF;
          ELSIF it->>'kind' = 'at_risk' THEN
            chase := chase + 1;
          END IF;
          logged := logged + 1;
        END LOOP;
        IF chase > 0 THEN
          BEGIN coll := planning.run_agent(p_tenant, 'collections'); EXCEPTION WHEN OTHERS THEN coll := NULL; END;
        END IF;
        res := jsonb_build_object('delayed', moved, 'chased', chase, 'collections', coll, 'changed', queued,
          'message', CASE WHEN moved > 0 THEN moved || CASE WHEN moved = 1 THEN ' bill' ELSE ' bills' END || ' moved past the shortfall in the forecast (pay them after that date)' ELSE 'No bills moved' END
            || CASE WHEN chase > 0 THEN '; ' || CASE WHEN coll IS NOT NULL AND (coll->>'found')::int > 0 THEN 'reminders for ' || chase || CASE WHEN chase = 1 THEN ' customer' ELSE ' customers' END || ' are waiting in Collections'
                                                    ELSE 'Collections has nothing new to send (reminders went out in the last 4 days)' END ELSE '' END
            || CASE WHEN queued > 0 THEN '; ' || queued || ' bills were already paid' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'cashwatch' THEN
      -- Only chases are judged: worked if the overdue money came in within 14 days
      CONTINUE WHEN r.it->>'kind' <> 'at_risk' OR r.executed_at > now() - interval '14 days';
      ok := NOT EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.tenant_id = r.tenant_id AND i.customer_id = (r.it->>'customer_id')::uuid
               AND i.invoice_number IN (SELECT jsonb_array_elements_text(r.it->'invoices'))
               AND i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0);
    ELSIF r.agent = 'purchasing' THEN$b$);
    END IF;

    EXECUTE src;
  END LOOP;
END $mig$;

CREATE OR REPLACE FUNCTION planning.lesson_subject(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent
    WHEN 'collections' THEN coalesce(nullif(it->>'customer_id', ''), 'name:' || lower(it->>'customer'))
    WHEN 'purchasing' THEN it->>'item_id'
    WHEN 'close' THEN it->>'key'
    WHEN 'banking' THEN it->>'key'
    WHEN 'triage' THEN coalesce('cust:' || nullif(it->>'customer_email', ''), it->>'key')
    WHEN 'bills' THEN coalesce('vendor:' || nullif(it->>'vendor_id', ''), it->>'key')
    WHEN 'expenses' THEN coalesce('emp:' || nullif(it->>'employee_id', ''), it->>'key')
    WHEN 'payroll' THEN it->>'key'
    WHEN 'credit' THEN coalesce('cust:' || nullif(it->>'customer_id', ''), it->>'key')
    WHEN 'stock' THEN it->>'key'
    WHEN 'chase' THEN coalesce('vendor:' || nullif(it->>'vendor_id', ''), it->>'key')
    WHEN 'renewals' THEN 'contract:' || (it->>'contract_id')
    WHEN 'quotes' THEN coalesce('company:' || nullif(it->>'company_id', ''), 'contact:' || nullif(it->>'contact_id', ''), it->>'key')
    WHEN 'season' THEN 'item:' || (it->>'item_id')
    WHEN 'ship' THEN coalesce('cust:' || nullif(it->>'customer_id', ''), it->>'key')
    WHEN 'winback' THEN 'cust:' || (it->>'customer_id')
    WHEN 'margin' THEN it->>'key'
    WHEN 'billcheck' THEN 'vendor:' || (it->>'vendor_id') || ':' || coalesce(it->'flags'->>0, '')
    WHEN 'prepay' THEN 'cust:' || (it->>'customer_id')
    WHEN 'markdown' THEN 'item:' || (it->>'item_id')
    WHEN 'payready' THEN coalesce('emp:' || nullif(it->>'employee_id', '') || ':', '') || (it->>'kind')
    -- Learn which bills you won't delay, and which customers you won't chase this way
    WHEN 'cashwatch' THEN CASE it->>'kind' WHEN 'delay' THEN 'bill:' || (it->>'bill_number') WHEN 'at_risk' THEN 'cust:' || (it->>'customer_id') ELSE NULL END
    ELSE NULL END
$$;
CREATE OR REPLACE FUNCTION planning.lesson_label(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent
    WHEN 'collections' THEN it->>'customer'
    WHEN 'purchasing' THEN coalesce(it->>'name', it->>'sku')
    WHEN 'close' THEN coalesce(it->>'label', 'Item') || coalesce(': ' || nullif(it->>'detail', ''), '')
    WHEN 'banking' THEN coalesce(nullif(it->>'detail', ''), 'Bank line') || coalesce(' (' || (it->>'amount') || ')', '')
    WHEN 'triage' THEN coalesce(it->>'customer', 'Ticket #' || (it->>'number'))
    WHEN 'bills' THEN coalesce(it->>'vendor', 'Supplier')
    WHEN 'expenses' THEN coalesce(it->>'employee', 'Employee')
    WHEN 'payroll' THEN 'Pay run #' || coalesce(it->>'number', '?')
    WHEN 'credit' THEN coalesce(it->>'customer', 'Customer')
    WHEN 'stock' THEN coalesce(it->>'name', 'Item') || ' to ' || coalesce(it->>'to', 'location')
    WHEN 'chase' THEN coalesce(it->>'vendor', 'Supplier')
    WHEN 'renewals' THEN coalesce(it->>'title', 'Contract')
    WHEN 'quotes' THEN coalesce(it->>'company', it->>'contact', 'Quote ' || (it->>'number'))
    WHEN 'season' THEN coalesce(it->>'name', it->>'sku', 'Item')
    WHEN 'ship' THEN coalesce(it->>'customer', 'Order ' || (it->>'ref'))
    WHEN 'winback' THEN coalesce(it->>'customer', 'Customer')
    WHEN 'margin' THEN coalesce(it->>'name', 'Item') || coalesce(' for ' || (it->>'customer'), ' price')
    WHEN 'billcheck' THEN coalesce(it->>'vendor', 'Supplier') || ' (' || replace(coalesce(it->'flags'->>0, 'flag'), '_', ' ') || ')'
    WHEN 'prepay' THEN coalesce(it->>'customer', 'Customer')
    WHEN 'markdown' THEN coalesce(it->>'name', it->>'sku', 'Item')
    WHEN 'payready' THEN coalesce(it->>'employee' || ': ', '') || replace(coalesce(it->>'kind', 'issue'), '_', ' ')
    WHEN 'cashwatch' THEN CASE it->>'kind' WHEN 'delay' THEN 'Delaying ' || coalesce(it->>'bill_number', 'a bill') || coalesce(' (' || (it->>'vendor') || ')', '')
                                           WHEN 'at_risk' THEN 'Chasing ' || coalesce(it->>'customer', 'a customer') ELSE NULL END
    ELSE NULL END
$$;
