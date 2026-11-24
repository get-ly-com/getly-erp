-- 1101: Collections workspace, part 2: the daily chase list, one-click actions, promise follow-up, settings.
-- Reuses: accounting.doc_email_build/doc_email_queue (910) for email, the WhatsApp send queue (139/230),
-- accounting.followup_notes (041) as the log, accounting.invoice_disputes (841) to leave disputed money out.
-- Ranking is a plain rule, shown to the user: money overdue x days late, weighted by how this customer
-- usually pays and how many promises they broke. No AI.

-- Pay-all link for a customer's statement (the public page is /pay/statement/<token>, migration 1102)
CREATE TABLE IF NOT EXISTS accounting.statement_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL UNIQUE REFERENCES accounting.customers(id) ON DELETE CASCADE,
  token TEXT NOT NULL UNIQUE CHECK (token ~ '^[0-9a-f]{64}$'),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_statement_links_tenant ON accounting.statement_links (tenant_id);
ALTER TABLE accounting.statement_links ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.statement_links FROM PUBLIC, anon, authenticated;   -- tokens are read only through functions

CREATE OR REPLACE FUNCTION accounting.statement_pay_token(p_tenant UUID, p_customer UUID)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE t TEXT;
BEGIN
  SELECT token INTO t FROM accounting.statement_links WHERE customer_id = p_customer AND tenant_id = p_tenant;
  IF t IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
    INSERT INTO accounting.statement_links (tenant_id, customer_id, token, created_by)
      VALUES (p_tenant, p_customer, encode(extensions.gen_random_bytes(32), 'hex'), auth.uid())
      ON CONFLICT (customer_id) DO NOTHING;
    SELECT token INTO t FROM accounting.statement_links WHERE customer_id = p_customer;
  END IF;
  RETURN t;
END $$;

-- The link for the Statements page and the chase list (NULL when online payments are not set up)
CREATE OR REPLACE FUNCTION accounting.statement_pay_link(p_tenant UUID, p_customer UUID)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT accounting.online_payments_on(p_tenant) THEN
    RETURN jsonb_build_object('url', NULL, 'reason', 'Turn on online payments (Shop settings > Card payments, and a bank account for online payments) to add a pay-all link.');
  END IF;
  RETURN jsonb_build_object('url', accounting.app_url() || '/pay/statement/' || accounting.statement_pay_token(p_tenant, p_customer));
END $$;

-- Open invoices, one row each, with what is still owed in the company's own currency ----------------
CREATE OR REPLACE FUNCTION accounting.coll_open_items(p_tenant UUID)
RETURNS TABLE (invoice_id UUID, customer_id UUID, invoice_number TEXT, invoice_date DATE, due_date DATE, currency TEXT,
  balance NUMERIC, base_balance NUMERIC, days INT, disputed BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT i.id, i.customer_id, i.invoice_number, i.invoice_date, coalesce(i.due_date, i.invoice_date), i.currency,
    i.amount - i.amount_paid - i.amount_credited, i.base_amount - i.base_settled,
    current_date - coalesce(i.due_date, i.invoice_date),
    EXISTS (SELECT 1 FROM accounting.invoice_disputes d WHERE d.invoice_id = i.id AND d.status IN ('open', 'investigating'))
  FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.customer_id IS NOT NULL
    AND i.base_amount - i.base_settled > 0.004
$$;

-- Promises: mark kept once enough money came in since the promise, broken once the date (plus grace) passed.
-- A broken promise brings the customer back to the top of today's list and (if the company chose) emails them.
CREATE OR REPLACE FUNCTION accounting.coll_check_promises(p_tenant UUID)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  pr RECORD;
  v_grace INT := coalesce((SELECT promise_grace_days FROM accounting.collection_settings WHERE tenant_id = p_tenant), 1);
  v_email BOOLEAN := coalesce((SELECT promise_email FROM accounting.collection_settings WHERE tenant_id = p_tenant), false);
  v_got NUMERIC;
  v_changed INT := 0;
  d jsonb;
  v_to TEXT;
  v_cur TEXT := accounting.base_currency(p_tenant);
BEGIN
  FOR pr IN SELECT p.*, c.name AS customer_name, c.email AS customer_email FROM accounting.payment_promises p
            JOIN accounting.customers c ON c.id = p.customer_id
            WHERE p.tenant_id = p_tenant AND p.status = 'open' FOR UPDATE OF p LOOP
    SELECT coalesce(sum(pm.control_amount), 0) INTO v_got
    FROM accounting.payments pm JOIN accounting.invoices i ON i.id = pm.invoice_id
    WHERE i.tenant_id = p_tenant AND i.customer_id = pr.customer_id AND pm.voided_at IS NULL AND NOT coalesce(pm.is_write_off, false)
      AND pm.created_at >= pr.created_at::timestamp;
    IF v_got >= pr.amount - 0.01 THEN
      UPDATE accounting.payment_promises SET status = 'kept', received = least(v_got, pr.amount), resolved_at = now() WHERE id = pr.id;
      INSERT INTO accounting.followup_notes (tenant_id, customer_id, level_name, note, action, promise_id, created_by_email)
        VALUES (p_tenant, pr.customer_id, 'Promise kept', format('Promise of %s by %s was kept.', accounting.doc_money(pr.amount, v_cur), to_char(pr.promised_date, 'DD Mon YYYY')),
                'promise_kept', pr.id, 'Get-ly');
      v_changed := v_changed + 1;
    ELSIF current_date > pr.promised_date + v_grace THEN
      UPDATE accounting.payment_promises SET status = 'broken', received = v_got, resolved_at = now() WHERE id = pr.id;
      INSERT INTO accounting.followup_notes (tenant_id, customer_id, level_name, note, next_date, action, promise_id, created_by_email)
        VALUES (p_tenant, pr.customer_id, 'Promise missed',
                format('Promised %s by %s; %s came in. Follow up today.', accounting.doc_money(pr.amount, v_cur),
                       to_char(pr.promised_date, 'DD Mon YYYY'), accounting.doc_money(v_got, v_cur)),
                current_date, 'promise_broken', pr.id, 'Get-ly');
      v_changed := v_changed + 1;
      v_to := lower(btrim(coalesce(pr.customer_email, '')));
      IF v_email AND accounting.doc_email_blocker(p_tenant) IS NULL AND accounting.doc_email_valid(v_to) THEN
        BEGIN
          d := accounting.doc_email_build(p_tenant, 'statement', pr.customer_id, NULL, current_date);
          d := d || jsonb_build_object(
            'subject', format('Your payment promised for %s', to_char(pr.promised_date, 'DD Mon YYYY')),
            'intro', format('You told us you would pay %s by %s. We have not received it yet, so here is your statement.%s',
              accounting.doc_money(pr.amount, v_cur), to_char(pr.promised_date, 'DD Mon YYYY'),
              CASE WHEN accounting.online_payments_on(p_tenant)
                THEN ' You can pay online here: ' || accounting.app_url() || '/pay/statement/' || accounting.statement_pay_token(p_tenant, pr.customer_id)
                ELSE '' END));
          PERFORM accounting.doc_email_queue(p_tenant, d, v_to, NULL);
        EXCEPTION WHEN others THEN
          RAISE WARNING 'Missed-promise email for % failed: %', pr.id, SQLERRM;
        END;
      END IF;
    ELSIF v_got <> pr.received THEN
      UPDATE accounting.payment_promises SET received = v_got WHERE id = pr.id;
    END IF;
  END LOOP;
  RETURN v_changed;
END $$;

CREATE OR REPLACE FUNCTION accounting.coll_check_promises_all()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE t UUID; n INT := 0;
BEGIN
  FOR t IN SELECT DISTINCT tenant_id FROM accounting.payment_promises WHERE status = 'open' LOOP
    BEGIN
      n := n + accounting.coll_check_promises(t);
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Promise check for % failed: %', t, SQLERRM;
    END;
  END LOOP;
  RETURN n;
END $$;

-- The chase list ---------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.coll_chase_list(p_tenant UUID)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE result jsonb; s accounting.collection_settings; v_cur TEXT;
BEGIN
  IF NOT accounting.ar_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  -- Keep promises current before ranking (cheap: only open promises)
  IF EXISTS (SELECT 1 FROM accounting.payment_promises WHERE tenant_id = p_tenant AND status = 'open') THEN
    PERFORM accounting.coll_check_promises(p_tenant);
  END IF;
  SELECT * INTO s FROM accounting.collection_settings WHERE tenant_id = p_tenant;
  v_cur := accounting.base_currency(p_tenant);

  WITH items AS (SELECT * FROM accounting.coll_open_items(p_tenant)),
  agg AS (
    SELECT customer_id,
      sum(base_balance) FILTER (WHERE days > 0 AND NOT disputed) AS overdue,
      sum(base_balance) FILTER (WHERE days <= 0 AND NOT disputed) AS not_due,
      sum(base_balance) FILTER (WHERE disputed) AS disputed,
      sum(base_balance * days) FILTER (WHERE days > 0 AND NOT disputed) AS weighted,
      max(days) FILTER (WHERE days > 0 AND NOT disputed) AS oldest_days,
      count(*) FILTER (WHERE days > 0 AND NOT disputed) AS overdue_count,
      jsonb_agg(jsonb_build_object('id', invoice_id, 'invoice_number', invoice_number, 'due_date', due_date, 'currency', currency,
        'balance', balance, 'base_balance', base_balance, 'days', days, 'disputed', disputed,
        'early', accounting.early_pay_offer(invoice_id)) ORDER BY due_date) AS invoices
    FROM items GROUP BY customer_id
  ),
  hist AS (
    SELECT i.customer_id, count(*) AS paid_count,
      round(avg(greatest(i.paid_at::date - coalesce(i.due_date, i.invoice_date), 0))) AS avg_late,
      round(100.0 * count(*) FILTER (WHERE i.paid_at::date > coalesce(i.due_date, i.invoice_date)) / count(*)) AS late_pct
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status = 'paid' AND i.paid_at >= now() - interval '365 days' AND i.customer_id IS NOT NULL
    GROUP BY i.customer_id
  ),
  prom AS (
    SELECT customer_id,
      count(*) FILTER (WHERE status = 'broken' AND created_at >= now() - interval '365 days') AS broken,
      count(*) FILTER (WHERE status = 'kept' AND created_at >= now() - interval '365 days') AS kept,
      (array_agg(jsonb_build_object('id', id, 'date', promised_date, 'amount', amount, 'received', received) ORDER BY promised_date)
        FILTER (WHERE status = 'open'))[1] AS open_promise
    FROM accounting.payment_promises WHERE tenant_id = p_tenant GROUP BY customer_id
  ),
  last_note AS (
    SELECT DISTINCT ON (customer_id) customer_id, created_at, action, level_name, note, next_date
    FROM accounting.followup_notes WHERE tenant_id = p_tenant ORDER BY customer_id, created_at DESC
  ),
  rows AS (
    SELECT a.*, c.name, c.email, c.phone, c.credit_limit,
      coalesce(h.paid_count, 0) AS paid_count, h.avg_late, h.late_pct,
      coalesce(p.broken, 0) AS broken, coalesce(p.kept, 0) AS kept, p.open_promise,
      l.created_at AS last_at, l.action AS last_action, l.level_name AS last_level, l.next_date,
      (SELECT sum(x.base_balance) FROM items x WHERE x.customer_id = a.customer_id) AS owed,
      accounting.coll_hold_reason(p_tenant, a.customer_id, 0) AS hold_reason,
      round(coalesce(a.weighted, 0)
        * (1 + least(coalesce(h.avg_late, 15), 90) / 90.0)   -- no history counts as a little late
        * (1 + 0.25 * least(coalesce(p.broken, 0), 4)), 2) AS score
    FROM agg a
    JOIN accounting.customers c ON c.id = a.customer_id
    LEFT JOIN hist h ON h.customer_id = a.customer_id
    LEFT JOIN prom p ON p.customer_id = a.customer_id
    LEFT JOIN last_note l ON l.customer_id = a.customer_id
    WHERE coalesce(a.overdue, 0) > 0
  ),
  ranked AS (
    SELECT r.*,
      (r.open_promise IS NOT NULL AND (r.open_promise->>'date')::date >= current_date)
        OR (r.next_date IS NOT NULL AND r.next_date > current_date) AS waiting,
      array_remove(ARRAY[
        format('%s overdue on %s invoice%s, oldest %s days', accounting.doc_money(r.overdue, v_cur), r.overdue_count,
               CASE WHEN r.overdue_count = 1 THEN '' ELSE 's' END, r.oldest_days),
        CASE WHEN r.paid_count >= 2 AND r.avg_late >= 7 THEN format('Usually pays %s days late (%s%% of %s paid invoices late)', r.avg_late, r.late_pct, r.paid_count)
             WHEN r.paid_count >= 2 AND r.avg_late < 7 THEN format('Usually pays on time (%s paid invoices)', r.paid_count)
             ELSE 'No payment history yet' END,
        CASE WHEN r.broken > 0 THEN format('Broke %s promise%s to pay this year', r.broken, CASE WHEN r.broken = 1 THEN '' ELSE 's' END) END,
        CASE WHEN r.credit_limit IS NOT NULL AND r.owed > r.credit_limit THEN format('Over credit limit by %s', accounting.doc_money(r.owed - r.credit_limit, v_cur)) END,
        CASE WHEN r.disputed > 0 THEN format('%s under dispute, left out', accounting.doc_money(r.disputed, v_cur)) END,
        CASE WHEN r.hold_reason IS NOT NULL THEN 'New sales orders are on hold' END,
        CASE WHEN r.last_at IS NULL THEN 'Never chased' END
      ], NULL) AS reasons,
      CASE
        WHEN r.open_promise IS NOT NULL AND (r.open_promise->>'date')::date >= current_date THEN 'wait'
        WHEN r.last_action = 'promise_broken' THEN 'call'
        WHEN r.oldest_days > 60 OR r.broken > 0 THEN 'call'
        WHEN r.last_at IS NULL THEN 'statement'
        ELSE 'reminder' END AS suggested
    FROM rows r
  )
  SELECT jsonb_build_object(
    'currency', v_cur,
    'rows', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'customer_id', customer_id, 'name', name, 'email', email, 'phone', phone, 'credit_limit', credit_limit,
        'overdue', overdue, 'not_due', coalesce(not_due, 0), 'disputed', coalesce(disputed, 0), 'owed', owed,
        'oldest_days', oldest_days, 'overdue_count', overdue_count, 'score', score,
        'paid_count', paid_count, 'avg_late', avg_late, 'late_pct', late_pct, 'broken', broken, 'kept', kept,
        'open_promise', open_promise, 'last_at', last_at, 'last_action', last_action, 'last_level', last_level,
        'next_date', next_date, 'waiting', waiting, 'hold_reason', hold_reason, 'reasons', to_jsonb(reasons),
        'suggested', suggested, 'invoices', invoices) ORDER BY waiting, score DESC, overdue DESC) FROM ranked), '[]'::jsonb),
    'totals', jsonb_build_object(
      'overdue', coalesce((SELECT sum(overdue) FROM ranked), 0),
      'customers', (SELECT count(*) FROM ranked),
      'to_chase', (SELECT count(*) FROM ranked WHERE NOT waiting),
      'to_chase_amount', coalesce((SELECT sum(overdue) FROM ranked WHERE NOT waiting), 0),
      'over_60', coalesce((SELECT sum(x.base_balance) FROM accounting.coll_open_items(p_tenant) x WHERE x.days > 60 AND NOT x.disputed), 0),
      'promised_open', coalesce((SELECT sum(amount - received) FROM accounting.payment_promises WHERE tenant_id = p_tenant AND status = 'open'), 0),
      'broken_today', (SELECT count(*) FROM accounting.payment_promises WHERE tenant_id = p_tenant AND status = 'broken' AND resolved_at::date = current_date)),
    'channels', jsonb_build_object(
      'email', accounting.doc_email_blocker(p_tenant) IS NULL,
      'email_blocker', accounting.doc_email_blocker(p_tenant),
      'whatsapp', EXISTS (SELECT 1 FROM accounting.reminder_whatsapp w JOIN marketing.wa_templates t ON t.id = w.template_id
                          JOIN marketing.wa_connections c ON c.tenant_id = w.tenant_id WHERE w.tenant_id = p_tenant),
      'pay_links', accounting.online_payments_on(p_tenant)),
    'settings', CASE WHEN s.tenant_id IS NULL THEN jsonb_build_object('hold_enabled', false, 'hold_days', 60, 'block_over_limit', false,
                       'promise_grace_days', 1, 'promise_email', false)
                     ELSE to_jsonb(s) - 'tenant_id' - 'updated_by' END,
    'can_manage', accounting.ar_manager(p_tenant)
  ) INTO result;
  RETURN result;
END $$;

-- One customer's collections view: open items, promises, history, terms ---------------------------
CREATE OR REPLACE FUNCTION accounting.coll_customer(p_tenant UUID, p_customer UUID)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c accounting.customers; t accounting.customer_credit_terms;
BEGIN
  IF NOT accounting.ar_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO c FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;
  SELECT * INTO t FROM accounting.customer_credit_terms WHERE customer_id = p_customer;
  RETURN jsonb_build_object(
    'customer', jsonb_build_object('id', c.id, 'name', c.name, 'email', c.email, 'phone', c.phone, 'credit_limit', c.credit_limit),
    'currency', accounting.base_currency(p_tenant),
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.invoice_id, 'invoice_number', x.invoice_number, 'invoice_date', x.invoice_date,
        'due_date', x.due_date, 'currency', x.currency, 'balance', x.balance, 'base_balance', x.base_balance, 'days', x.days,
        'disputed', x.disputed, 'early', accounting.early_pay_offer(x.invoice_id)) ORDER BY x.due_date)
      FROM accounting.coll_open_items(p_tenant) x WHERE x.customer_id = p_customer), '[]'::jsonb),
    'promises', coalesce((SELECT jsonb_agg(to_jsonb(p) - 'tenant_id' ORDER BY p.created_at DESC)
      FROM (SELECT * FROM accounting.payment_promises WHERE tenant_id = p_tenant AND customer_id = p_customer ORDER BY created_at DESC LIMIT 20) p), '[]'::jsonb),
    'history', coalesce((SELECT jsonb_agg(jsonb_build_object('id', n.id, 'created_at', n.created_at, 'action', n.action, 'level_name', n.level_name,
        'note', n.note, 'next_date', n.next_date, 'by', n.created_by_email) ORDER BY n.created_at DESC)
      FROM (SELECT * FROM accounting.followup_notes WHERE tenant_id = p_tenant AND customer_id = p_customer ORDER BY created_at DESC LIMIT 30) n), '[]'::jsonb),
    'terms', jsonb_build_object('own', to_jsonb(t) - 'tenant_id' - 'updated_by', 'effective', accounting.coll_terms(p_tenant, p_customer)),
    'hold_reason', accounting.coll_hold_reason(p_tenant, p_customer, 0),
    'whatsapp_opted_in', EXISTS (SELECT 1 FROM marketing.wa_connections w JOIN marketing.wa_consents k ON k.tenant_id = w.tenant_id
                                 WHERE w.tenant_id = p_tenant AND k.phone = marketing.wa_phone(c.phone, w.country_code) AND k.status = 'opted_in')
  );
END $$;

-- Log a call, visit or note ----------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.coll_log(p_tenant UUID, p_customer UUID, p_action TEXT, p_note TEXT, p_next DATE DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_action NOT IN ('call', 'visit', 'note') THEN RAISE EXCEPTION 'Choose call, visit or note'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF length(btrim(coalesce(p_note, ''))) = 0 THEN RAISE EXCEPTION 'Say what happened'; END IF;
  IF length(p_note) > 2000 THEN RAISE EXCEPTION 'Keep the note under 2,000 characters'; END IF;
  IF p_next IS NOT NULL AND p_next < current_date THEN RAISE EXCEPTION 'The next follow-up date cannot be in the past'; END IF;
  INSERT INTO accounting.followup_notes (tenant_id, customer_id, level_name, note, next_date, action, created_by, created_by_email)
  VALUES (p_tenant, p_customer, CASE p_action WHEN 'call' THEN 'Call' WHEN 'visit' THEN 'Visit' ELSE 'Note' END, btrim(p_note), p_next, p_action,
          auth.uid(), (SELECT email FROM auth.users WHERE id = auth.uid()))
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Record a promise to pay ------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.coll_promise_add(p_tenant UUID, p_customer UUID, p_date DATE, p_amount NUMERIC, p_note TEXT DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id UUID; v_email TEXT; v_owed NUMERIC; v_cur TEXT := accounting.base_currency(p_tenant);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF p_date IS NULL OR p_date < current_date THEN RAISE EXCEPTION 'Choose today or a later date'; END IF;
  IF p_date > current_date + 365 THEN RAISE EXCEPTION 'Choose a date within a year'; END IF;
  IF coalesce(p_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount they promised'; END IF;
  SELECT coalesce(sum(base_balance), 0) INTO v_owed FROM accounting.coll_open_items(p_tenant) WHERE customer_id = p_customer;
  IF round(p_amount, 2) > round(v_owed, 2) THEN RAISE EXCEPTION 'That is more than the % they owe', accounting.doc_money(v_owed, v_cur); END IF;
  -- A new promise replaces an open one
  UPDATE accounting.payment_promises SET status = 'cancelled', resolved_at = now()
    WHERE tenant_id = p_tenant AND customer_id = p_customer AND status = 'open';
  v_email := (SELECT email FROM auth.users WHERE id = auth.uid());
  INSERT INTO accounting.payment_promises (tenant_id, customer_id, promised_date, amount, note, created_by, created_by_email)
    VALUES (p_tenant, p_customer, p_date, round(p_amount, 2), nullif(btrim(coalesce(p_note, '')), ''), auth.uid(), v_email)
    RETURNING id INTO v_id;
  INSERT INTO accounting.followup_notes (tenant_id, customer_id, level_name, note, next_date, action, promise_id, created_by, created_by_email)
    VALUES (p_tenant, p_customer, 'Promise to pay',
            format('Promised %s by %s.%s', accounting.doc_money(round(p_amount, 2), v_cur), to_char(p_date, 'DD Mon YYYY'), coalesce(' ' || nullif(btrim(p_note), ''), '')),
            p_date + 1, 'promise', v_id, auth.uid(), v_email);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION accounting.coll_promise_cancel(p_tenant UUID, p_id UUID)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.payment_promises SET status = 'cancelled', resolved_at = now()
    WHERE id = p_id AND tenant_id = p_tenant AND status = 'open';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only an open promise can be cancelled'; END IF;
END $$;

-- Send a statement or a reminder, by email or WhatsApp --------------------------------------------
CREATE OR REPLACE FUNCTION accounting.coll_send(p_tenant UUID, p_customer UUID, p_kind TEXT, p_channel TEXT, p_message TEXT DEFAULT NULL, p_to TEXT DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  cu accounting.customers;
  v_cur TEXT := accounting.base_currency(p_tenant);
  v_link TEXT;
  v_overdue NUMERIC; v_count INT; v_from DATE;
  d jsonb; v_to TEXT; v_block TEXT; v_lines TEXT := ''; x RECORD;
  co RECORD; v_phone TEXT; v_vals TEXT[]; v_campaign UUID;
  v_by TEXT := (SELECT email FROM auth.users WHERE id = auth.uid());
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_kind NOT IN ('statement', 'reminder') THEN RAISE EXCEPTION 'Choose a statement or a reminder'; END IF;
  IF p_channel NOT IN ('email', 'whatsapp') THEN RAISE EXCEPTION 'Choose email or WhatsApp'; END IF;
  IF char_length(coalesce(p_message, '')) > 2000 THEN RAISE EXCEPTION 'Keep the message under 2,000 characters'; END IF;
  SELECT * INTO cu FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;

  SELECT coalesce(sum(base_balance) FILTER (WHERE days > 0 AND NOT disputed), 0), count(*) FILTER (WHERE days > 0 AND NOT disputed), min(invoice_date)
    INTO v_overdue, v_count, v_from FROM accounting.coll_open_items(p_tenant) WHERE customer_id = p_customer;
  IF p_kind = 'reminder' AND v_count = 0 THEN RAISE EXCEPTION '% has nothing overdue', cu.name; END IF;
  IF accounting.online_payments_on(p_tenant) THEN
    v_link := accounting.app_url() || '/pay/statement/' || accounting.statement_pay_token(p_tenant, p_customer);
  END IF;

  IF p_channel = 'email' THEN
    v_block := accounting.doc_email_blocker(p_tenant);
    IF v_block IS NOT NULL THEN RAISE EXCEPTION '%', v_block; END IF;
    d := accounting.doc_email_build(p_tenant, 'statement', p_customer, least(coalesce(v_from, current_date), (date_trunc('month', current_date) - interval '2 months')::date), current_date);
    v_to := lower(btrim(coalesce(nullif(btrim(coalesce(p_to, '')), ''), d->>'to', '')));
    IF NOT accounting.doc_email_valid(v_to) THEN RAISE EXCEPTION 'Add an email address for % first', cu.name; END IF;
    IF p_kind = 'reminder' THEN
      FOR x IN SELECT * FROM accounting.coll_open_items(p_tenant) WHERE customer_id = p_customer AND days > 0 AND NOT disputed ORDER BY due_date LOOP
        v_lines := v_lines || format(E'- %s, due %s: %s (%s days overdue)\n', x.invoice_number, to_char(x.due_date, 'DD Mon YYYY'),
          accounting.doc_money(x.balance, x.currency), x.days);
      END LOOP;
      d := d || jsonb_build_object(
        'subject', format('Payment reminder: %s overdue', accounting.doc_money(v_overdue, v_cur)),
        'intro', 'A friendly reminder that these invoices are now overdue. If you have already paid, thank you, and please ignore this.',
        'body_main', format(E'Overdue invoices:\n%s\nTotal overdue: %s', v_lines, accounting.doc_money(v_overdue, v_cur))
          || coalesce(E'\n\nPay everything online in one go: ' || v_link, '')
          || accounting.doc_email_footer(p_tenant, true));
    ELSIF v_link IS NOT NULL THEN
      d := d || jsonb_build_object('body_main', 'Pay everything you owe online in one go: ' || v_link || E'\n\n' || (d->>'body_main'));
    END IF;
    PERFORM accounting.doc_email_queue(p_tenant, d, v_to, p_message);
    INSERT INTO accounting.followup_notes (tenant_id, customer_id, level_name, note, next_date, action, created_by, created_by_email)
      VALUES (p_tenant, p_customer, CASE p_kind WHEN 'reminder' THEN 'Reminder emailed' ELSE 'Statement emailed' END,
              format('Sent to %s%s.', v_to, CASE WHEN v_link IS NOT NULL THEN ' with a pay-all link' ELSE '' END),
              current_date + 3, CASE p_kind WHEN 'reminder' THEN 'email' ELSE 'statement' END, auth.uid(), v_by);
    RETURN jsonb_build_object('queued', true, 'channel', 'email', 'to', v_to, 'pay_link', v_link IS NOT NULL);
  END IF;

  -- WhatsApp: the approved reminder template from Automatic reminders (230), through the consent-checked queue (139)
  SELECT t.id AS template_id, t.body, c.mode, c.country_code INTO co
  FROM accounting.reminder_whatsapp w
  JOIN marketing.wa_templates t ON t.id = w.template_id AND t.tenant_id = w.tenant_id AND t.category = 'utility'
  JOIN marketing.wa_connections c ON c.tenant_id = w.tenant_id
  WHERE w.tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Connect WhatsApp and pick a reminder template in Automatic reminders first'; END IF;
  v_phone := marketing.wa_phone(coalesce(nullif(btrim(coalesce(p_to, '')), ''), cu.phone), co.country_code);
  IF v_phone IS NULL THEN RAISE EXCEPTION 'Add a mobile number for % first', cu.name; END IF;
  IF NOT EXISTS (SELECT 1 FROM marketing.wa_consents k WHERE k.tenant_id = p_tenant AND k.phone = v_phone AND k.status = 'opted_in') THEN
    RAISE EXCEPTION '% has not agreed to WhatsApp messages, so we can’t send one. Email them instead.', cu.name;
  END IF;
  IF EXISTS (SELECT 1 FROM marketing.wa_messages m JOIN marketing.wa_campaigns g ON g.id = m.campaign_id
             WHERE m.tenant_id = p_tenant AND m.phone = v_phone AND g.name LIKE 'Collections:%' AND g.launched_at > now() - interval '20 hours') THEN
    RAISE EXCEPTION 'A WhatsApp message already went to % today', cu.name;
  END IF;
  v_vals := (ARRAY[
    coalesce(nullif(btrim(cu.name), ''), 'there'),
    CASE WHEN v_count > 0 THEN v_count || CASE WHEN v_count = 1 THEN ' overdue invoice' ELSE ' overdue invoices' END ELSE 'your statement' END,
    v_cur || ' ' || to_char(CASE WHEN v_count > 0 THEN v_overdue ELSE (SELECT coalesce(sum(base_balance), 0) FROM accounting.coll_open_items(p_tenant) WHERE customer_id = p_customer) END, 'FM999,999,999,990.00'),
    coalesce(v_link, 'reply to this message')
  ])[1:greatest(marketing.wa_variable_count(co.body), 0)];
  INSERT INTO marketing.wa_campaigns (tenant_id, name, template_id, variable_values, status, mode, launched_at)
    VALUES (p_tenant, left('Collections: ' || cu.name, 120), co.template_id, coalesce(v_vals, '{}'), 'sending', co.mode, now())
    RETURNING id INTO v_campaign;
  INSERT INTO marketing.wa_messages (tenant_id, campaign_id, phone, name) VALUES (p_tenant, v_campaign, v_phone, cu.name);
  INSERT INTO accounting.followup_notes (tenant_id, customer_id, level_name, note, next_date, action, created_by, created_by_email)
    VALUES (p_tenant, p_customer, 'WhatsApp reminder', format('Sent to %s%s.', v_phone, CASE WHEN co.mode = 'test' THEN ' (test mode, simulated)' ELSE '' END),
            current_date + 3, 'whatsapp', auth.uid(), v_by);
  RETURN jsonb_build_object('queued', true, 'channel', 'whatsapp', 'to', v_phone, 'test_mode', co.mode = 'test');
END $$;

-- Settings and per-customer terms (owners, admins, accountants) -----------------------------------
CREATE OR REPLACE FUNCTION accounting.coll_save_settings(p_tenant UUID, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_pct NUMERIC := nullif(p_data->>'discount_pct', '')::numeric; v_days INT := nullif(p_data->>'discount_days', '')::int;
BEGIN
  IF NOT accounting.ar_manager(p_tenant) THEN RAISE EXCEPTION 'Only an owner, admin or accountant can change credit control' USING ERRCODE = '42501'; END IF;
  IF (v_pct IS NULL) <> (v_days IS NULL) THEN RAISE EXCEPTION 'Enter both the discount and the days it lasts, or neither'; END IF;
  INSERT INTO accounting.collection_settings AS s (tenant_id, hold_enabled, hold_days, block_over_limit, default_terms_days, discount_pct,
      discount_days, promise_grace_days, promise_email, updated_by, updated_at)
  VALUES (p_tenant, coalesce((p_data->>'hold_enabled')::boolean, false), coalesce(nullif(p_data->>'hold_days', '')::int, 60),
      coalesce((p_data->>'block_over_limit')::boolean, false), nullif(p_data->>'default_terms_days', '')::int, v_pct, v_days,
      coalesce(nullif(p_data->>'promise_grace_days', '')::int, 1), coalesce((p_data->>'promise_email')::boolean, false), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET hold_enabled = EXCLUDED.hold_enabled, hold_days = EXCLUDED.hold_days,
      block_over_limit = EXCLUDED.block_over_limit, default_terms_days = EXCLUDED.default_terms_days, discount_pct = EXCLUDED.discount_pct,
      discount_days = EXCLUDED.discount_days, promise_grace_days = EXCLUDED.promise_grace_days, promise_email = EXCLUDED.promise_email,
      updated_by = EXCLUDED.updated_by, updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION accounting.coll_save_terms(p_tenant UUID, p_customer UUID, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_pct NUMERIC := nullif(p_data->>'discount_pct', '')::numeric; v_days INT := nullif(p_data->>'discount_days', '')::int;
BEGIN
  IF NOT accounting.ar_manager(p_tenant) THEN RAISE EXCEPTION 'Only an owner, admin or accountant can change credit terms' USING ERRCODE = '42501'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF v_pct > 0 AND v_days IS NULL THEN RAISE EXCEPTION 'Enter how many days the discount lasts'; END IF;
  IF p_data ? 'credit_limit' THEN
    UPDATE accounting.customers SET credit_limit = round(nullif(p_data->>'credit_limit', '')::numeric, 2) WHERE id = p_customer AND tenant_id = p_tenant;
  END IF;
  INSERT INTO accounting.customer_credit_terms AS t (customer_id, tenant_id, terms_days, discount_pct, discount_days, hold_days, updated_by, updated_at)
  VALUES (p_customer, p_tenant, nullif(p_data->>'terms_days', '')::int, v_pct, CASE WHEN v_pct > 0 THEN v_days END,
          nullif(p_data->>'hold_days', '')::int, auth.uid(), now())
  ON CONFLICT (customer_id) DO UPDATE SET terms_days = EXCLUDED.terms_days, discount_pct = EXCLUDED.discount_pct,
      discount_days = EXCLUDED.discount_days, hold_days = EXCLUDED.hold_days, updated_by = EXCLUDED.updated_by, updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION accounting.coll_release_hold(p_tenant UUID, p_customer UUID, p_until DATE, p_note TEXT)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT accounting.ar_manager(p_tenant) THEN RAISE EXCEPTION 'Only an owner, admin or accountant can release a credit hold' USING ERRCODE = '42501'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF p_until IS NULL OR p_until < current_date OR p_until > current_date + 90 THEN RAISE EXCEPTION 'Release for up to 90 days'; END IF;
  IF length(btrim(coalesce(p_note, ''))) = 0 THEN RAISE EXCEPTION 'Say why the hold is released'; END IF;
  INSERT INTO accounting.customer_credit_terms AS t (customer_id, tenant_id, hold_released_until, hold_release_note, updated_by, updated_at)
  VALUES (p_customer, p_tenant, p_until, left(btrim(p_note), 500), auth.uid(), now())
  ON CONFLICT (customer_id) DO UPDATE SET hold_released_until = EXCLUDED.hold_released_until, hold_release_note = EXCLUDED.hold_release_note,
      updated_by = EXCLUDED.updated_by, updated_at = now();
  INSERT INTO accounting.followup_notes (tenant_id, customer_id, level_name, note, action, created_by, created_by_email)
  VALUES (p_tenant, p_customer, 'Credit hold released', format('Released until %s: %s', to_char(p_until, 'DD Mon YYYY'), btrim(p_note)),
          'hold_released', auth.uid(), (SELECT email FROM auth.users WHERE id = auth.uid()));
END $$;

-- Credit check for a new invoice or order (used by the invoice and order screens) ------------------
CREATE OR REPLACE FUNCTION accounting.coll_credit_check(p_tenant UUID, p_customer UUID, p_amount NUMERIC DEFAULT 0)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_limit NUMERIC; v_owed NUMERIC; v_orders NUMERIC; v_over NUMERIC;
BEGIN
  IF NOT accounting.ar_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT credit_limit INTO v_limit FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant;
  SELECT coalesce(sum(base_balance), 0), coalesce(max(days) FILTER (WHERE NOT disputed), 0) INTO v_owed, v_over
    FROM accounting.coll_open_items(p_tenant) WHERE customer_id = p_customer;
  SELECT coalesce(sum(o.total), 0) INTO v_orders FROM revenue.orders o
    WHERE o.tenant_id = p_tenant AND o.customer_id = p_customer AND o.status = 'open' AND o.invoice_id IS NULL;
  RETURN jsonb_build_object('credit_limit', v_limit, 'owed', v_owed, 'open_orders', v_orders,
    'after', v_owed + v_orders + coalesce(p_amount, 0),
    'over_by', CASE WHEN v_limit IS NOT NULL THEN greatest(v_owed + v_orders + coalesce(p_amount, 0) - v_limit, 0) END,
    'oldest_overdue_days', greatest(v_over, 0),
    'hold_reason', accounting.coll_hold_reason(p_tenant, p_customer, p_amount),
    'terms', accounting.coll_terms(p_tenant, p_customer));
END $$;

-- Results: DSO trend, cash in vs promised, best and worst payers -----------------------------------
CREATE OR REPLACE FUNCTION accounting.coll_results(p_tenant UUID)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_week DATE := date_trunc('week', current_date)::date; v_cur TEXT;
BEGIN
  IF NOT accounting.ar_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  v_cur := accounting.base_currency(p_tenant);
  RETURN jsonb_build_object(
    'currency', v_cur,
    -- DSO at the end of each of the last 12 weeks: what customers owed then / credit sales in the 90 days before x 90
    'dso', (SELECT jsonb_agg(jsonb_build_object('week', w, 'owed', owed, 'sales_90', sales,
              'dso', CASE WHEN sales > 0 THEN round(owed / sales * 90) END) ORDER BY w)
            FROM (
              SELECT w,
                (SELECT coalesce(sum(i.base_amount), 0)
                   - coalesce((SELECT sum(p.control_amount) FROM accounting.payments p JOIN accounting.invoices j ON j.id = p.invoice_id
                               WHERE j.tenant_id = p_tenant AND j.status NOT IN ('draft', 'void') AND j.invoice_date <= w AND p.voided_at IS NULL AND p.payment_date <= w), 0)
                   - coalesce((SELECT sum(c.base_amount) FROM accounting.credit_notes c JOIN accounting.invoices j ON j.id = c.invoice_id
                               WHERE j.tenant_id = p_tenant AND j.status NOT IN ('draft', 'void') AND j.invoice_date <= w AND c.voided_at IS NULL
                                 AND c.refund_account_id IS NULL AND c.credit_date <= w), 0)
                 FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND i.invoice_date <= w) AS owed,
                (SELECT coalesce(sum(i.base_amount), 0) FROM accounting.invoices i
                 WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND i.invoice_date BETWEEN w - 89 AND w) AS sales
              FROM (SELECT (v_week - 7 * g + 6)::date AS w FROM generate_series(0, 11) g) weeks
              WHERE w <= current_date + 6
            ) x),
    -- Cash in against promises, this week and the three before
    'weeks', (SELECT jsonb_agg(jsonb_build_object('week', ws,
                'collected', (SELECT coalesce(sum(p.base_amount), 0) FROM accounting.payments p JOIN accounting.invoices i ON i.id = p.invoice_id
                              WHERE i.tenant_id = p_tenant AND p.voided_at IS NULL AND NOT coalesce(p.is_write_off, false)
                                AND p.payment_date BETWEEN ws AND ws + 6),
                'promised', (SELECT coalesce(sum(amount), 0) FROM accounting.payment_promises
                             WHERE tenant_id = p_tenant AND status <> 'cancelled' AND promised_date BETWEEN ws AND ws + 6),
                'promised_kept', (SELECT coalesce(sum(amount), 0) FROM accounting.payment_promises
                                  WHERE tenant_id = p_tenant AND status = 'kept' AND promised_date BETWEEN ws AND ws + 6),
                'promised_broken', (SELECT coalesce(sum(amount), 0) FROM accounting.payment_promises
                                    WHERE tenant_id = p_tenant AND status = 'broken' AND promised_date BETWEEN ws AND ws + 6)) ORDER BY ws DESC)
              FROM (SELECT (v_week - 7 * g)::date AS ws FROM generate_series(0, 3) g) w),
    'promise_rate', (SELECT jsonb_build_object('kept', count(*) FILTER (WHERE status = 'kept'), 'broken', count(*) FILTER (WHERE status = 'broken'),
                       'open', count(*) FILTER (WHERE status = 'open'))
                     FROM accounting.payment_promises WHERE tenant_id = p_tenant AND created_at >= now() - interval '90 days'),
    'discounts', (SELECT jsonb_build_object('count', count(*), 'amount', coalesce(sum(c.base_amount), 0))
                  FROM accounting.invoice_early_pay e JOIN accounting.credit_notes c ON c.id = e.credit_note_id AND c.voided_at IS NULL
                  WHERE e.tenant_id = p_tenant AND e.applied_at >= now() - interval '90 days'),
    'ageing', (accounting.aged_balances(p_tenant, 'receivable'))->'totals',
    -- Payers over the last year: average days late on paid invoices (at least two)
    'payers', (SELECT jsonb_agg(r ORDER BY r.avg_late, r.name) FROM (
                 SELECT c.id, c.name, count(*) AS paid, round(avg(i.paid_at::date - coalesce(i.due_date, i.invoice_date))) AS avg_late,
                   sum(i.base_amount) AS paid_amount,
                   (SELECT coalesce(sum(x.base_balance), 0) FROM accounting.coll_open_items(p_tenant) x WHERE x.customer_id = c.id AND x.days > 0) AS overdue_now
                 FROM accounting.invoices i JOIN accounting.customers c ON c.id = i.customer_id
                 WHERE i.tenant_id = p_tenant AND i.status = 'paid' AND i.paid_at >= now() - interval '365 days'
                 GROUP BY c.id, c.name HAVING count(*) >= 2) r)
  );
END $$;

-- Grants -----------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION accounting.statement_pay_token(UUID, UUID), accounting.coll_open_items(UUID), accounting.coll_check_promises(UUID),
  accounting.coll_check_promises_all() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.statement_pay_link(UUID, UUID), accounting.coll_chase_list(UUID), accounting.coll_customer(UUID, UUID),
  accounting.coll_log(UUID, UUID, TEXT, TEXT, DATE), accounting.coll_promise_add(UUID, UUID, DATE, NUMERIC, TEXT),
  accounting.coll_promise_cancel(UUID, UUID), accounting.coll_send(UUID, UUID, TEXT, TEXT, TEXT, TEXT),
  accounting.coll_save_settings(UUID, jsonb), accounting.coll_save_terms(UUID, UUID, jsonb),
  accounting.coll_release_hold(UUID, UUID, DATE, TEXT), accounting.coll_credit_check(UUID, UUID, NUMERIC),
  accounting.coll_results(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.statement_pay_link(UUID, UUID), accounting.coll_chase_list(UUID), accounting.coll_customer(UUID, UUID),
  accounting.coll_log(UUID, UUID, TEXT, TEXT, DATE), accounting.coll_promise_add(UUID, UUID, DATE, NUMERIC, TEXT),
  accounting.coll_promise_cancel(UUID, UUID), accounting.coll_send(UUID, UUID, TEXT, TEXT, TEXT, TEXT),
  accounting.coll_save_settings(UUID, jsonb), accounting.coll_save_terms(UUID, UUID, jsonb),
  accounting.coll_release_hold(UUID, UUID, DATE, TEXT), accounting.coll_credit_check(UUID, UUID, NUMERIC),
  accounting.coll_results(UUID) TO authenticated;

-- Daily: settle promises (kept / broken) for every company, before the working day
SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'ar-promises-daily';
SELECT cron.schedule('ar-promises-daily', '5 5 * * *', $$SELECT accounting.coll_check_promises_all()$$);

NOTIFY pgrst, 'reload schema';
