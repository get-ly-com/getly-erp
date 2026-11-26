-- 841: Customer invoice disputes in Accounting (/saas/accounting/disputes). Round 5 item 2 (was 826).
-- A dispute is raised on one sales invoice, for the whole invoice or for some of its lines, with an amount, a reason
-- (pricing, quantity, damaged, not received, duplicate, quality, other), the customer contact who raised it and a note.
-- Each dispute has an owner, a due date and a status: open, investigating, resolved by credit note, resolved by reissue,
-- rejected (the customer pays) or withdrawn. Every change and note goes on the dispute's timeline.
--
-- Hold on reminders: while a dispute is open or investigating, the invoice is held out of automatic reminders.
-- The only change to the reminder code is one line in accounting.reminder_steps, which feeds all three users of it
-- (accounting.queue_reminders for email, accounting.queue_whatsapp_reminders, and the "planned" list in
-- accounting.reminder_overview):
--     WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.amount - i.amount_paid - i.amount_credited > 0
--   +   AND NOT accounting.invoice_on_hold(i.id)
-- accounting.invoice_on_hold(invoice) is true while the invoice has an open or investigating dispute. The rest of
-- reminder_steps is unchanged. The manual follow-ups list (accounting.followup_list) is not changed.
--
-- Resolution by credit note calls the existing accounting.create_credit_note (same checks, numbering and ledger entry
-- as a credit note raised from the invoice) for the agreed amount, and links the credit note to the dispute.
-- Resolution by reissue can name the replacement invoice; the original is not voided here.
--
-- RPCs (all p_tenant first, SECURITY DEFINER, search_path ''):
--   accounting.dispute_overview(p_tenant)                     list, stats, open invoices to raise on, people
--   accounting.dispute_detail(p_tenant, p_id)                 one dispute with its invoice lines and timeline
--   accounting.dispute_save(p_tenant, p_id, p_data)           raise (p_id null) or edit an open dispute
--   accounting.dispute_add_note(p_tenant, p_id, p_note)       a note on the timeline
--   accounting.dispute_set_status(p_tenant, p_id, p_data)     investigating, resolved by reissue, rejected, withdrawn, reopen
--   accounting.dispute_resolve_credit(p_tenant, p_id, p_data) credit note for the agreed amount, then resolved
--   accounting.dispute_delete(p_tenant, p_id)                 managers; not once a credit note was issued
--   accounting.invoice_dispute_badge(p_tenant, p_invoice)     for the invoice page badge

-- ============================================================ tables
CREATE TABLE IF NOT EXISTS accounting.invoice_disputes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  reference text NOT NULL,
  invoice_id uuid NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  customer_id uuid REFERENCES accounting.customers(id) ON DELETE SET NULL,
  scope text NOT NULL DEFAULT 'invoice' CHECK (scope IN ('invoice', 'lines')),
  lines jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(lines) = 'array'),
  amount numeric(18,2) NOT NULL CHECK (amount > 0),
  reason text NOT NULL CHECK (reason IN ('pricing', 'quantity', 'damaged', 'not_received', 'duplicate', 'quality', 'other')),
  contact_name text CHECK (length(contact_name) <= 200),
  contact_email text CHECK (length(contact_email) <= 200),
  contact_phone text CHECK (length(contact_phone) <= 50),
  note text CHECK (length(note) <= 4000),
  owner_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  raised_on date NOT NULL DEFAULT current_date,
  due_on date,
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open', 'investigating', 'resolved_credit', 'resolved_reissue', 'rejected', 'withdrawn')),
  resolution_note text CHECK (length(resolution_note) <= 4000),
  resolved_amount numeric(18,2),
  credit_note_id uuid REFERENCES accounting.credit_notes(id) ON DELETE SET NULL,
  reissue_invoice_id uuid REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  resolved_at timestamptz,
  resolved_by uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, reference)
);
-- One live dispute per invoice; it is what holds the invoice out of reminders
CREATE UNIQUE INDEX IF NOT EXISTS invoice_disputes_one_live ON accounting.invoice_disputes (invoice_id)
  WHERE status IN ('open', 'investigating');
CREATE INDEX IF NOT EXISTS invoice_disputes_tenant ON accounting.invoice_disputes (tenant_id, status, raised_on DESC);

CREATE TABLE IF NOT EXISTS accounting.invoice_dispute_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  dispute_id uuid NOT NULL REFERENCES accounting.invoice_disputes(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('raised', 'note', 'status', 'edit', 'credit')),
  body text CHECK (length(body) <= 4000),
  from_status text,
  to_status text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS invoice_dispute_events_dispute ON accounting.invoice_dispute_events (dispute_id, created_at);
CREATE INDEX IF NOT EXISTS invoice_dispute_events_tenant ON accounting.invoice_dispute_events (tenant_id);

ALTER TABLE accounting.invoice_disputes ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.invoice_dispute_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON accounting.invoice_disputes;
DROP POLICY IF EXISTS tenant_rows ON accounting.invoice_dispute_events;
CREATE POLICY tenant_rows ON accounting.invoice_disputes FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.invoice_dispute_events FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
REVOKE ALL ON accounting.invoice_disputes, accounting.invoice_dispute_events FROM anon;
GRANT SELECT ON accounting.invoice_disputes, accounting.invoice_dispute_events TO authenticated;

-- ============================================================ helpers
CREATE OR REPLACE FUNCTION accounting.invoice_on_hold(p_invoice uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM accounting.invoice_disputes d WHERE d.invoice_id = p_invoice AND d.status IN ('open', 'investigating'));
$$;

CREATE OR REPLACE FUNCTION accounting.dispute_reason_label(p_reason text)
RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_reason WHEN 'pricing' THEN 'Pricing' WHEN 'quantity' THEN 'Quantity' WHEN 'damaged' THEN 'Damaged'
    WHEN 'not_received' THEN 'Not received' WHEN 'duplicate' THEN 'Duplicate' WHEN 'quality' THEN 'Quality' ELSE 'Other' END;
$$;

CREATE OR REPLACE FUNCTION accounting.dispute_status_label(p_status text)
RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_status WHEN 'open' THEN 'Open' WHEN 'investigating' THEN 'Investigating'
    WHEN 'resolved_credit' THEN 'Resolved by credit note' WHEN 'resolved_reissue' THEN 'Resolved by reissue'
    WHEN 'rejected' THEN 'Rejected, customer pays' WHEN 'withdrawn' THEN 'Withdrawn' ELSE p_status END;
$$;

CREATE OR REPLACE FUNCTION accounting.dispute_person(p_user uuid)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), nullif(btrim(u.raw_user_meta_data->>'name'), ''), u.email)
  FROM auth.users u WHERE u.id = p_user;
$$;

CREATE OR REPLACE FUNCTION accounting.dispute_log(p_tenant uuid, p_dispute uuid, p_kind text, p_body text, p_from text, p_to text)
RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO accounting.invoice_dispute_events (tenant_id, dispute_id, kind, body, from_status, to_status, created_by)
  VALUES (p_tenant, p_dispute, p_kind, nullif(btrim(coalesce(p_body, '')), ''), p_from, p_to, auth.uid());
$$;

-- ============================================================ the one reminder change
-- Same as before (migration of reminder_steps) with one added condition: invoices on hold are left out.
CREATE OR REPLACE FUNCTION accounting.reminder_steps(p_tenant uuid)
 RETURNS TABLE(invoice_id uuid, customer_id uuid, number text, customer text, email text, amount numeric, currency text, due date, step text, step_label text, step_date date, message text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH st AS (
    SELECT coalesce(r.days_before, 0) AS days_before, coalesce(r.on_due, true) AS on_due
    FROM (SELECT 1) one LEFT JOIN accounting.reminder_settings r ON r.tenant_id = p_tenant
  ),
  levels AS (
    SELECT l.days_overdue, l.name, l.message FROM accounting.followup_levels l WHERE l.tenant_id = p_tenant
    UNION ALL
    SELECT d.days_overdue, d.name, d.message FROM accounting.default_followup_levels() d
    WHERE NOT EXISTS (SELECT 1 FROM accounting.followup_levels WHERE tenant_id = p_tenant)
  ),
  inv AS (
    SELECT i.id, i.customer_id, i.invoice_number, coalesce(c.name, i.customer_name) AS customer,
      nullif(btrim(coalesce(c.email, i.customer_email)), '') AS email,
      i.amount - i.amount_paid - i.amount_credited AS amount,
      coalesce(nullif(i.currency, ''), accounting.base_currency(p_tenant)) AS currency,
      coalesce(i.due_date, i.invoice_date) AS due
    FROM accounting.invoices i
    LEFT JOIN accounting.customers c ON c.id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.amount - i.amount_paid - i.amount_credited > 0
      AND NOT accounting.invoice_on_hold(i.id)
  )
  SELECT inv.id, inv.customer_id, inv.invoice_number, inv.customer, inv.email, inv.amount, inv.currency, inv.due, s.step, s.label, s.d, s.message
  FROM inv CROSS JOIN st
  CROSS JOIN LATERAL (
    SELECT 'before' AS step, 'Before due date' AS label, inv.due - st.days_before AS d, NULL::text AS message WHERE st.days_before > 0
    UNION ALL
    SELECT 'due', 'On the due date', inv.due, NULL WHERE st.on_due
    UNION ALL
    SELECT 'after:' || l.days_overdue, l.name, inv.due + l.days_overdue, l.message FROM levels l
  ) s;
$function$;

-- ============================================================ read
CREATE OR REPLACE FUNCTION accounting.dispute_row(d accounting.invoice_disputes)
RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'id', d.id, 'reference', d.reference, 'invoice_id', d.invoice_id, 'invoice_number', i.invoice_number,
    'invoice_status', i.status, 'invoice_due', coalesce(i.due_date, i.invoice_date),
    'balance', i.amount - i.amount_paid - i.amount_credited, 'invoice_total', i.amount,
    'currency', coalesce(nullif(i.currency, ''), accounting.base_currency(d.tenant_id)),
    'customer_id', coalesce(d.customer_id, i.customer_id), 'customer', coalesce(c.name, i.customer_name),
    'scope', d.scope, 'lines', d.lines, 'amount', d.amount, 'reason', d.reason, 'reason_label', accounting.dispute_reason_label(d.reason),
    'contact_name', d.contact_name, 'contact_email', d.contact_email, 'contact_phone', d.contact_phone, 'note', d.note,
    'owner_id', d.owner_id, 'owner', accounting.dispute_person(d.owner_id),
    'raised_on', d.raised_on, 'due_on', d.due_on, 'status', d.status, 'status_label', accounting.dispute_status_label(d.status),
    'live', d.status IN ('open', 'investigating'),
    'overdue', d.status IN ('open', 'investigating') AND d.due_on IS NOT NULL AND d.due_on < current_date,
    'days_open', CASE WHEN d.status IN ('open', 'investigating') THEN current_date - d.raised_on
      ELSE (coalesce(d.resolved_at, d.updated_at) AT TIME ZONE 'UTC')::date - d.raised_on END,
    'resolution_note', d.resolution_note, 'resolved_amount', d.resolved_amount, 'resolved_at', d.resolved_at,
    'resolved_by', accounting.dispute_person(d.resolved_by),
    'credit_note_id', d.credit_note_id, 'credit_number', cn.credit_number, 'credit_voided', cn.voided_at IS NOT NULL,
    'reissue_invoice_id', d.reissue_invoice_id, 'reissue_number', ri.invoice_number,
    'created_by', accounting.dispute_person(d.created_by), 'created_at', d.created_at, 'updated_at', d.updated_at)
  FROM accounting.invoices i
  LEFT JOIN accounting.customers c ON c.id = coalesce(d.customer_id, i.customer_id)
  LEFT JOIN accounting.credit_notes cn ON cn.id = d.credit_note_id
  LEFT JOIN accounting.invoices ri ON ri.id = d.reissue_invoice_id
  WHERE i.id = d.invoice_id;
$$;

CREATE OR REPLACE FUNCTION accounting.dispute_overview(p_tenant uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role text;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'can_manage', v_role IN ('owner', 'admin'),
    'disputes', coalesce((SELECT jsonb_agg(accounting.dispute_row(d)
        ORDER BY (d.status IN ('open', 'investigating')) DESC, d.due_on NULLS LAST, d.raised_on DESC, d.reference DESC)
      FROM accounting.invoice_disputes d WHERE d.tenant_id = p_tenant), '[]'::jsonb),
    'stats', (SELECT jsonb_build_object(
        'open', count(*) FILTER (WHERE d.status IN ('open', 'investigating')),
        'investigating', count(*) FILTER (WHERE d.status = 'investigating'),
        'overdue', count(*) FILTER (WHERE d.status IN ('open', 'investigating') AND d.due_on < current_date),
        -- What reminders are holding back: the balance of each held invoice, in the base currency
        'on_hold', coalesce(sum(round((i.amount - i.amount_paid - i.amount_credited) * i.exchange_rate, 2))
          FILTER (WHERE d.status IN ('open', 'investigating') AND i.status IN ('sent', 'partial')), 0),
        'disputed', coalesce(sum(round(d.amount * i.exchange_rate, 2)) FILTER (WHERE d.status IN ('open', 'investigating')), 0),
        'resolved_12m', count(*) FILTER (WHERE d.status NOT IN ('open', 'investigating') AND d.resolved_at > now() - interval '12 months'),
        'avg_days', round(avg((d.resolved_at AT TIME ZONE 'UTC')::date - d.raised_on)
          FILTER (WHERE d.status NOT IN ('open', 'investigating') AND d.resolved_at > now() - interval '12 months'), 1),
        'credited_12m', coalesce(sum(round(d.resolved_amount * i.exchange_rate, 2))
          FILTER (WHERE d.status = 'resolved_credit' AND d.resolved_at > now() - interval '12 months'), 0))
      FROM accounting.invoice_disputes d JOIN accounting.invoices i ON i.id = d.invoice_id WHERE d.tenant_id = p_tenant),
    'reasons', coalesce((SELECT jsonb_agg(jsonb_build_object('reason', r.reason, 'label', accounting.dispute_reason_label(r.reason),
        'count', r.n, 'open', r.live) ORDER BY r.n DESC, r.reason)
      FROM (SELECT d.reason, count(*) AS n, count(*) FILTER (WHERE d.status IN ('open', 'investigating')) AS live
            FROM accounting.invoice_disputes d WHERE d.tenant_id = p_tenant AND d.raised_on > current_date - 365
            GROUP BY d.reason) r), '[]'::jsonb),
    -- Invoices a dispute can be raised on: posted, with a balance, and not already disputed
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'number', x.invoice_number, 'customer', x.customer_name,
        'balance', x.amount - x.amount_paid - x.amount_credited, 'currency', x.currency, 'due', coalesce(x.due_date, x.invoice_date))
        ORDER BY x.invoice_date DESC, x.invoice_number DESC)
      FROM (SELECT i.* FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial')
              AND i.amount - i.amount_paid - i.amount_credited > 0 AND NOT accounting.invoice_on_hold(i.id)
            ORDER BY i.invoice_date DESC LIMIT 500) x), '[]'::jsonb),
    'people', grc.people(p_tenant)
  );
END $$;

CREATE OR REPLACE FUNCTION accounting.dispute_detail(p_tenant uuid, p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d accounting.invoice_disputes;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT * INTO d FROM accounting.invoice_disputes WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN accounting.dispute_row(d) || jsonb_build_object(
    'invoice_lines', (SELECT coalesce(jsonb_agg(jsonb_build_object('index', l.ord - 1, 'description', l.v->>'description',
        'quantity', (l.v->>'quantity')::numeric, 'unit_price', (l.v->>'unit_price')::numeric,
        'amount', round((l.v->>'quantity')::numeric * (l.v->>'unit_price')::numeric, 2)) ORDER BY l.ord), '[]'::jsonb)
      FROM accounting.invoices i, jsonb_array_elements(i.line_items) WITH ORDINALITY l(v, ord) WHERE i.id = d.invoice_id),
    'events', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'kind', e.kind, 'body', e.body,
        'from_status', e.from_status, 'to_status', e.to_status, 'to_label', accounting.dispute_status_label(e.to_status),
        'by', accounting.dispute_person(e.created_by), 'at', e.created_at) ORDER BY e.created_at DESC, e.id)
      FROM accounting.invoice_dispute_events e WHERE e.dispute_id = d.id), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION accounting.invoice_dispute_badge(p_tenant uuid, p_invoice uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN jsonb_build_object(
    'live', (SELECT jsonb_build_object('id', d.id, 'reference', d.reference, 'status', d.status,
        'status_label', accounting.dispute_status_label(d.status), 'amount', d.amount,
        'reason_label', accounting.dispute_reason_label(d.reason), 'due_on', d.due_on)
      FROM accounting.invoice_disputes d WHERE d.tenant_id = p_tenant AND d.invoice_id = p_invoice
        AND d.status IN ('open', 'investigating') LIMIT 1),
    'count', (SELECT count(*) FROM accounting.invoice_disputes d WHERE d.tenant_id = p_tenant AND d.invoice_id = p_invoice));
END $$;

-- ============================================================ write
CREATE OR REPLACE FUNCTION accounting.dispute_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d accounting.invoice_disputes;
  inv accounting.invoices;
  v_invoice uuid;
  v_scope text := coalesce(nullif(p_data->>'scope', ''), 'invoice');
  v_reason text := nullif(p_data->>'reason', '');
  v_lines jsonb := '[]'::jsonb;
  v_line_total numeric;
  v_amount numeric;
  v_balance numeric;
  v_owner uuid;
  v_due date;
  v_raised date;
  v_next bigint;
  v_id uuid;
  v_changes text[] := '{}';
BEGIN
  PERFORM accounting.require_member(p_tenant);

  IF p_id IS NOT NULL THEN
    SELECT * INTO d FROM accounting.invoice_disputes WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF d.status NOT IN ('open', 'investigating') THEN RAISE EXCEPTION 'This dispute is closed. Reopen it to change it.'; END IF;
    v_invoice := d.invoice_id;
  ELSE
    BEGIN v_invoice := (p_data->>'invoice_id')::uuid; EXCEPTION WHEN others THEN v_invoice := NULL; END;
    IF v_invoice IS NULL THEN RAISE EXCEPTION 'Choose the invoice'; END IF;
  END IF;

  SELECT * INTO inv FROM accounting.invoices WHERE id = v_invoice AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  v_balance := inv.amount - inv.amount_paid - inv.amount_credited;
  IF p_id IS NULL AND (inv.status NOT IN ('sent', 'partial') OR v_balance <= 0) THEN
    RAISE EXCEPTION 'Only a sent invoice with a balance can be disputed';
  END IF;
  IF p_id IS NULL AND accounting.invoice_on_hold(v_invoice) THEN
    RAISE EXCEPTION 'This invoice already has an open dispute';
  END IF;

  v_reason := coalesce(v_reason, d.reason);
  IF v_reason IS NULL OR v_reason NOT IN ('pricing', 'quantity', 'damaged', 'not_received', 'duplicate', 'quality', 'other') THEN
    RAISE EXCEPTION 'Choose a reason';
  END IF;
  IF v_scope NOT IN ('invoice', 'lines') THEN RAISE EXCEPTION 'Choose the whole invoice or some lines'; END IF;

  -- Disputed lines are picked by their position on the invoice; their description and amount are kept as they were
  IF v_scope = 'lines' THEN
    IF jsonb_typeof(p_data->'lines') <> 'array' OR jsonb_array_length(p_data->'lines') = 0 THEN
      RAISE EXCEPTION 'Pick at least one line';
    END IF;
    SELECT coalesce(jsonb_agg(jsonb_build_object('index', l.ord - 1, 'description', l.v->>'description',
        'quantity', (l.v->>'quantity')::numeric, 'amount', round((l.v->>'quantity')::numeric * (l.v->>'unit_price')::numeric, 2))
        ORDER BY l.ord), '[]'::jsonb),
      coalesce(sum(round((l.v->>'quantity')::numeric * (l.v->>'unit_price')::numeric, 2)), 0)
    INTO v_lines, v_line_total
    FROM jsonb_array_elements(inv.line_items) WITH ORDINALITY l(v, ord)
    WHERE (l.ord - 1)::text IN (SELECT jsonb_array_elements_text(p_data->'lines'));
    IF jsonb_array_length(v_lines) <> (SELECT count(DISTINCT x) FROM jsonb_array_elements_text(p_data->'lines') x) THEN
      RAISE EXCEPTION 'A line you picked is not on this invoice';
    END IF;
  END IF;

  BEGIN v_amount := round(nullif(p_data->>'amount', '')::numeric, 2); EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter the amount as a number'; END;
  v_amount := coalesce(v_amount, CASE WHEN v_scope = 'lines' THEN least(v_line_total, v_balance) ELSE v_balance END);
  IF v_amount IS NULL OR v_amount <= 0 THEN RAISE EXCEPTION 'Enter the amount in dispute'; END IF;
  IF v_amount > v_balance THEN
    RAISE EXCEPTION 'That is more than the % still owed on %', v_balance, inv.invoice_number;
  END IF;

  IF nullif(p_data->>'owner_id', '') IS NOT NULL THEN
    BEGIN v_owner := (p_data->>'owner_id')::uuid; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Owner not found'; END;
    IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_owner) THEN
      RAISE EXCEPTION 'The owner must be on the team';
    END IF;
  END IF;
  BEGIN
    v_due := nullif(p_data->>'due_on', '')::date;
    v_raised := coalesce(nullif(p_data->>'raised_on', '')::date, d.raised_on, current_date);
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter dates as YYYY-MM-DD'; END;
  IF v_raised > current_date THEN RAISE EXCEPTION 'The date raised cannot be in the future'; END IF;
  IF v_due IS NOT NULL AND v_due < v_raised THEN RAISE EXCEPTION 'The due date is before the date it was raised'; END IF;

  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':disputes', 0));
    SELECT coalesce(max(substring(reference FROM '\d+$')::bigint), 0) + 1 INTO v_next
      FROM accounting.invoice_disputes WHERE tenant_id = p_tenant;
    INSERT INTO accounting.invoice_disputes (tenant_id, reference, invoice_id, customer_id, scope, lines, amount, reason,
        contact_name, contact_email, contact_phone, note, owner_id, raised_on, due_on, created_by)
      VALUES (p_tenant, 'DSP-' || lpad(v_next::text, 4, '0'), v_invoice, inv.customer_id, v_scope, v_lines, v_amount, v_reason,
        nullif(btrim(p_data->>'contact_name'), ''), nullif(btrim(p_data->>'contact_email'), ''), nullif(btrim(p_data->>'contact_phone'), ''),
        nullif(btrim(p_data->>'note'), ''), coalesce(v_owner, auth.uid()), v_raised, coalesce(v_due, v_raised + 14), auth.uid())
      RETURNING id INTO v_id;
    PERFORM accounting.dispute_log(p_tenant, v_id, 'raised',
      accounting.dispute_reason_label(v_reason) || ', ' || to_char(v_amount, 'FM999,999,999,990.00')
        || CASE WHEN v_scope = 'lines' THEN ' on ' || jsonb_array_length(v_lines) || CASE WHEN jsonb_array_length(v_lines) = 1 THEN ' line' ELSE ' lines' END ELSE ' on the whole invoice' END
        || '. Reminders are held until it is resolved.' || coalesce(' ' || nullif(btrim(p_data->>'note'), ''), ''),
      NULL, 'open');
    RETURN v_id;
  END IF;

  IF d.amount <> v_amount THEN v_changes := v_changes || ('amount ' || to_char(d.amount, 'FM999,999,999,990.00') || ' to ' || to_char(v_amount, 'FM999,999,999,990.00')); END IF;
  IF d.reason <> v_reason THEN v_changes := v_changes || ('reason to ' || lower(accounting.dispute_reason_label(v_reason))); END IF;
  IF d.owner_id IS DISTINCT FROM coalesce(v_owner, d.owner_id) THEN v_changes := v_changes || ('owner to ' || coalesce(accounting.dispute_person(v_owner), 'no one')); END IF;
  IF d.due_on IS DISTINCT FROM v_due THEN v_changes := v_changes || ('due date to ' || coalesce(to_char(v_due, 'FMDD Mon YYYY'), 'none')); END IF;
  IF d.scope <> v_scope OR d.lines <> v_lines THEN v_changes := v_changes || 'disputed lines'::text; END IF;

  UPDATE accounting.invoice_disputes SET scope = v_scope, lines = v_lines, amount = v_amount, reason = v_reason,
      contact_name = nullif(btrim(p_data->>'contact_name'), ''), contact_email = nullif(btrim(p_data->>'contact_email'), ''),
      contact_phone = nullif(btrim(p_data->>'contact_phone'), ''), note = nullif(btrim(p_data->>'note'), ''),
      owner_id = coalesce(v_owner, owner_id), raised_on = v_raised, due_on = v_due, updated_at = now()
    WHERE id = p_id;
  IF cardinality(v_changes) > 0 THEN
    PERFORM accounting.dispute_log(p_tenant, p_id, 'edit', 'Changed ' || array_to_string(v_changes, ', ') || '.', NULL, NULL);
  END IF;
  RETURN p_id;
END $$;

CREATE OR REPLACE FUNCTION accounting.dispute_add_note(p_tenant uuid, p_id uuid, p_note text)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.invoice_disputes WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(btrim(coalesce(p_note, ''))) = 0 THEN RAISE EXCEPTION 'Write a note'; END IF;
  IF length(p_note) > 4000 THEN RAISE EXCEPTION 'Keep the note under 4000 characters'; END IF;
  PERFORM accounting.dispute_log(p_tenant, p_id, 'note', p_note, NULL, NULL);
  UPDATE accounting.invoice_disputes SET updated_at = now() WHERE id = p_id;
  RETURN p_id;
END $$;

-- Status changes other than a credit note: investigating, resolved_reissue, rejected, withdrawn, or open (reopen)
CREATE OR REPLACE FUNCTION accounting.dispute_set_status(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d accounting.invoice_disputes;
  v_status text := p_data->>'status';
  v_note text := nullif(btrim(coalesce(p_data->>'note', '')), '');
  v_reissue uuid;
  v_closing boolean;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM accounting.invoice_disputes WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_status IS NULL OR v_status NOT IN ('open', 'investigating', 'resolved_reissue', 'rejected', 'withdrawn') THEN
    RAISE EXCEPTION 'Choose a status. To resolve with a credit note, use Issue credit note.';
  END IF;
  IF v_status = d.status THEN RAISE EXCEPTION 'It is already %', lower(accounting.dispute_status_label(v_status)); END IF;
  v_closing := v_status IN ('resolved_reissue', 'rejected', 'withdrawn');

  IF d.status = 'resolved_credit' THEN
    RAISE EXCEPTION 'This dispute was settled with credit note %. Void that credit note on the invoice first, then raise a new dispute if needed.',
      (SELECT credit_number FROM accounting.credit_notes WHERE id = d.credit_note_id);
  END IF;
  IF d.status NOT IN ('open', 'investigating') AND v_status <> 'open' THEN
    RAISE EXCEPTION 'Reopen the dispute first';
  END IF;
  IF v_status = 'open' AND d.status NOT IN ('investigating') AND accounting.invoice_on_hold(d.invoice_id) THEN
    RAISE EXCEPTION 'This invoice already has another open dispute';
  END IF;
  IF v_closing AND v_note IS NULL THEN RAISE EXCEPTION 'Add a note saying how it was settled'; END IF;

  IF v_status = 'resolved_reissue' AND nullif(p_data->>'reissue_invoice_id', '') IS NOT NULL THEN
    BEGIN v_reissue := (p_data->>'reissue_invoice_id')::uuid; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Replacement invoice not found'; END;
    IF v_reissue = d.invoice_id OR NOT EXISTS (SELECT 1 FROM accounting.invoices WHERE id = v_reissue AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Replacement invoice not found';
    END IF;
  END IF;

  UPDATE accounting.invoice_disputes SET status = v_status,
      resolution_note = CASE WHEN v_closing THEN v_note WHEN v_status = 'open' THEN NULL ELSE resolution_note END,
      reissue_invoice_id = CASE WHEN v_status = 'resolved_reissue' THEN v_reissue WHEN v_status = 'open' THEN NULL ELSE reissue_invoice_id END,
      resolved_at = CASE WHEN v_closing THEN now() WHEN v_status IN ('open', 'investigating') THEN NULL ELSE resolved_at END,
      resolved_by = CASE WHEN v_closing THEN auth.uid() WHEN v_status IN ('open', 'investigating') THEN NULL ELSE resolved_by END,
      resolved_amount = CASE WHEN v_status IN ('open', 'investigating') THEN NULL ELSE resolved_amount END,
      updated_at = now()
    WHERE id = p_id;
  PERFORM accounting.dispute_log(p_tenant, p_id, 'status',
    CASE WHEN v_status = 'open' AND d.status <> 'investigating' THEN 'Reopened. Reminders are held again.'
         WHEN v_closing AND d.status IN ('open', 'investigating') THEN 'Reminders resume for any balance left.' ELSE NULL END
    || coalesce(' ' || v_note, ''), d.status, v_status);
  RETURN p_id;
END $$;

-- Settle with a credit note for the agreed amount, through the existing credit note function
CREATE OR REPLACE FUNCTION accounting.dispute_resolve_credit(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d accounting.invoice_disputes;
  v_amount numeric;
  v_date date;
  v_note text := nullif(btrim(coalesce(p_data->>'note', '')), '');
  v_credit uuid;
  v_number text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM accounting.invoice_disputes WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status NOT IN ('open', 'investigating') THEN RAISE EXCEPTION 'This dispute is closed'; END IF;
  BEGIN
    v_amount := round(coalesce(nullif(p_data->>'amount', '')::numeric, d.amount), 2);
    v_date := coalesce(nullif(p_data->>'date', '')::date, current_date);
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter the amount as a number and the date as YYYY-MM-DD'; END;

  v_credit := accounting.create_credit_note(p_tenant, d.invoice_id, v_date, v_amount,
    left('Dispute ' || d.reference || ': ' || accounting.dispute_reason_label(d.reason) || coalesce('. ' || v_note, ''), 500));
  SELECT credit_number INTO v_number FROM accounting.credit_notes WHERE id = v_credit;

  UPDATE accounting.invoice_disputes SET status = 'resolved_credit', credit_note_id = v_credit, resolved_amount = v_amount,
      resolution_note = v_note, resolved_at = now(), resolved_by = auth.uid(), updated_at = now()
    WHERE id = p_id;
  PERFORM accounting.dispute_log(p_tenant, p_id, 'credit',
    'Credit note ' || v_number || ' for ' || to_char(v_amount, 'FM999,999,999,990.00') || '. Reminders resume for any balance left.'
      || coalesce(' ' || v_note, ''), d.status, 'resolved_credit');
  RETURN jsonb_build_object('credit_note_id', v_credit, 'credit_number', v_number, 'amount', v_amount);
END $$;

CREATE OR REPLACE FUNCTION accounting.dispute_delete(p_tenant uuid, p_id uuid)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d accounting.invoice_disputes;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO d FROM accounting.invoice_disputes WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.credit_note_id IS NOT NULL THEN
    RAISE EXCEPTION 'A credit note was issued for this dispute, so it is kept as the record of why';
  END IF;
  DELETE FROM accounting.invoice_disputes WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION accounting.invoice_on_hold(uuid), accounting.dispute_reason_label(text), accounting.dispute_status_label(text),
  accounting.dispute_person(uuid), accounting.dispute_log(uuid, uuid, text, text, text, text),
  accounting.dispute_row(accounting.invoice_disputes)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.dispute_overview(uuid), accounting.dispute_detail(uuid, uuid), accounting.invoice_dispute_badge(uuid, uuid),
  accounting.dispute_save(uuid, uuid, jsonb), accounting.dispute_add_note(uuid, uuid, text), accounting.dispute_set_status(uuid, uuid, jsonb),
  accounting.dispute_resolve_credit(uuid, uuid, jsonb), accounting.dispute_delete(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION accounting.dispute_overview(uuid), accounting.dispute_detail(uuid, uuid), accounting.invoice_dispute_badge(uuid, uuid),
  accounting.dispute_save(uuid, uuid, jsonb), accounting.dispute_add_note(uuid, uuid, text), accounting.dispute_set_status(uuid, uuid, jsonb),
  accounting.dispute_resolve_credit(uuid, uuid, jsonb), accounting.dispute_delete(uuid, uuid)
  TO authenticated;
