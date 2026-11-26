-- 1119: Automatic sending and credit notes for the direct e-invoicing schemes Spain (verifactu), Greece (mydata) and
-- Colombia (dian). Same pattern as MyInvois (1020): a trigger queues documents, pg_cron wakes a server route every
-- minute, the route sends what is due and retries failures with growing gaps.
--   - einvoice.direct_submissions gains kind ('invoice' | 'credit'), credit_note_id and next_attempt_at
--   - a company turns on automatic sending per scheme with settings.auto_send = true
--   - issuing an invoice (draft -> sent/partial/paid, or created already issued) queues it
--   - a credit note against an invoice that scheme accepted queues the credit note
--   - srv_direct_claim (Egypt, Kenya) now ignores credit rows; srv_direct_claim_doc is the version with credit notes
--   - srv_direct_result sets the next retry: failed -> 1, 4, 9 ... minutes (up to 6 hours); submitted -> 1 minute
-- Egypt and Kenya keep their own flow unchanged.

ALTER TABLE einvoice.direct_submissions ADD COLUMN IF NOT EXISTS kind text NOT NULL DEFAULT 'invoice';
ALTER TABLE einvoice.direct_submissions ADD COLUMN IF NOT EXISTS credit_note_id uuid REFERENCES accounting.credit_notes(id) ON DELETE SET NULL;
ALTER TABLE einvoice.direct_submissions ADD COLUMN IF NOT EXISTS next_attempt_at timestamptz NOT NULL DEFAULT now();
DO $c$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'direct_submissions_kind_check') THEN
    ALTER TABLE einvoice.direct_submissions ADD CONSTRAINT direct_submissions_kind_check CHECK (kind IN ('invoice', 'credit'));
  END IF;
END $c$;
-- 1000 allowed one row per invoice per scheme; a credit note row now sits next to its invoice's row, so uniqueness moves
-- to one row per document (the invoice, or each credit note against it).
ALTER TABLE einvoice.direct_submissions DROP CONSTRAINT IF EXISTS direct_submissions_tenant_id_scheme_environment_invoice_id_key;
CREATE UNIQUE INDEX IF NOT EXISTS direct_submissions_doc_idx ON einvoice.direct_submissions
  (tenant_id, scheme, environment, invoice_id, coalesce(credit_note_id, '00000000-0000-0000-0000-000000000000'::uuid));
CREATE INDEX IF NOT EXISTS direct_submissions_due_idx ON einvoice.direct_submissions (next_attempt_at) WHERE status IN ('queued', 'failed', 'submitted', 'submitting');

-- Egypt and Kenya: their claim only ever looks at invoice rows
DO $do$
DECLARE d text := pg_get_functiondef('einvoice.srv_direct_claim(text,uuid,text,uuid,text,boolean)'::regprocedure);
BEGIN
  IF position('credit_note_id IS NULL' IN d) = 0 THEN
    d := replace(d, $q$AND environment = p.environment AND invoice_id = p_invoice FOR UPDATE;$q$, $q$AND environment = p.environment AND invoice_id = p_invoice AND credit_note_id IS NULL FOR UPDATE;$q$);
    IF position('credit_note_id IS NULL' IN d) = 0 THEN RAISE EXCEPTION '1119: srv_direct_claim patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('einvoice.srv_direct_result(text,uuid,uuid,jsonb)'::regprocedure);
  IF position('next_attempt_at' IN d) = 0 THEN
    d := replace(d, $q$    claimed_at    = NULL,$q$, $q$    claimed_at    = NULL,
    next_attempt_at = CASE coalesce(p_data->>'status', status)
                        WHEN 'failed' THEN now() + least(attempts * attempts, 360) * interval '1 minute'
                        WHEN 'submitted' THEN now() + interval '1 minute'
                        ELSE next_attempt_at END,$q$);
    IF position('next_attempt_at' IN d) = 0 THEN RAISE EXCEPTION '1119: srv_direct_result patch did not apply'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

-- Claim one document (invoice or credit note) to send; gives it a sequence number when the scheme numbers documents
CREATE OR REPLACE FUNCTION einvoice.srv_direct_claim_doc(p_key text, p_tenant uuid, p_scheme text, p_invoice uuid, p_credit uuid, p_number text, p_seq boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p einvoice.direct_profiles; d einvoice.direct_submissions; v_seq bigint;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO p FROM einvoice.direct_profiles WHERE tenant_id = p_tenant AND scheme = p_scheme FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Set up e-invoicing first' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO d FROM einvoice.direct_submissions WHERE tenant_id = p_tenant AND scheme = p_scheme AND environment = p.environment
    AND invoice_id = p_invoice AND credit_note_id IS NOT DISTINCT FROM p_credit FOR UPDATE;
  IF FOUND THEN
    IF d.status IN ('valid', 'submitted', 'demo', 'cancelled') THEN RAISE EXCEPTION 'This document has already gone through' USING ERRCODE = 'P0001'; END IF;
    IF d.status = 'submitting' AND d.claimed_at > now() - interval '2 minutes' THEN RAISE EXCEPTION 'This one is being sent right now' USING ERRCODE = 'P0001'; END IF;
    IF p_seq AND d.seq_no IS NULL THEN
      v_seq := p.next_number;
      UPDATE einvoice.direct_profiles SET next_number = next_number + 1, updated_at = now() WHERE tenant_id = p_tenant AND scheme = p_scheme;
    END IF;
    UPDATE einvoice.direct_submissions SET status = 'submitting', claimed_at = now(), attempts = attempts + 1, seq_no = coalesce(seq_no, v_seq), updated_at = now()
     WHERE id = d.id RETURNING * INTO d;
  ELSE
    IF p_seq THEN
      v_seq := p.next_number;
      UPDATE einvoice.direct_profiles SET next_number = next_number + 1, updated_at = now() WHERE tenant_id = p_tenant AND scheme = p_scheme;
    END IF;
    INSERT INTO einvoice.direct_submissions (tenant_id, scheme, environment, invoice_id, credit_note_id, kind, number, seq_no, status, claimed_at, attempts, created_by)
    VALUES (p_tenant, p_scheme, p.environment, p_invoice, p_credit, CASE WHEN p_credit IS NULL THEN 'invoice' ELSE 'credit' END,
            left(coalesce(p_number, ''), 100), v_seq, 'submitting', now(), 1, auth.uid())
    RETURNING * INTO d;
  END IF;
  RETURN to_jsonb(d);
END $$;

-- A credit note and the record of its original invoice in one scheme (number, date, the authority's id and payload)
CREATE OR REPLACE FUNCTION einvoice.srv_direct_credit_source(p_key text, p_tenant uuid, p_scheme text, p_credit uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c accounting.credit_notes; o einvoice.direct_submissions; inv accounting.invoices;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO c FROM accounting.credit_notes WHERE id = p_credit AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Credit note not found' USING ERRCODE = 'P0001'; END IF;
  IF c.voided_at IS NOT NULL THEN RAISE EXCEPTION 'This credit note was voided' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = c.invoice_id AND tenant_id = p_tenant;
  SELECT * INTO o FROM einvoice.direct_submissions WHERE tenant_id = p_tenant AND scheme = p_scheme AND invoice_id = c.invoice_id
    AND credit_note_id IS NULL AND status IN ('valid', 'cancelled') ORDER BY updated_at DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'The original invoice has not been accepted by the tax authority yet, so the credit note cannot refer to it' USING ERRCODE = 'P0001'; END IF;
  RETURN jsonb_build_object('id', c.id, 'number', c.credit_number, 'date', c.credit_date, 'amount', c.amount, 'tax', coalesce(c.tax_amount, 0),
    'reason', c.reason, 'invoice_id', c.invoice_id, 'invoice_total', inv.amount, 'currency', coalesce(inv.currency, ''),
    'original', jsonb_build_object('number', o.number, 'official_id', o.official_id, 'environment', o.environment, 'payload', o.payload,
      'issue_date', coalesce(inv.invoice_date, inv.created_at::date)));
END $$;

-- What the queue should work on now
CREATE OR REPLACE FUNCTION einvoice.srv_direct_due(p_key text, p_limit integer DEFAULT 25)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'tenant_id', d.tenant_id, 'scheme', d.scheme, 'status', d.status,
      'invoice_id', d.invoice_id, 'credit_note_id', d.credit_note_id) ORDER BY d.next_attempt_at), '[]') FROM (
    SELECT d.* FROM einvoice.direct_submissions d
    JOIN einvoice.direct_profiles p ON p.tenant_id = d.tenant_id AND p.scheme = d.scheme AND p.environment = d.environment
    WHERE d.scheme IN ('verifactu', 'mydata', 'dian')
      AND ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now())
        OR (d.status = 'submitted' AND d.scheme = 'dian' AND d.next_attempt_at <= now())
        OR (d.status = 'submitting' AND d.claimed_at < now() - interval '2 minutes'))
      AND d.attempts < 12
    ORDER BY d.next_attempt_at LIMIT greatest(1, least(coalesce(p_limit, 25), 100))) d);
END $$;

-- Queue an issued invoice for every scheme the company sends automatically
CREATE OR REPLACE FUNCTION einvoice.direct_invoice_queued()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF coalesce(NEW.status, '') NOT IN ('sent', 'partial', 'paid') THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND coalesce(OLD.status, '') <> 'draft' THEN RETURN NEW; END IF;
  INSERT INTO einvoice.direct_submissions (tenant_id, scheme, environment, invoice_id, kind, number, status, next_attempt_at)
  SELECT NEW.tenant_id, p.scheme, p.environment, NEW.id, 'invoice', left(coalesce(NEW.invoice_number, ''), 100), 'queued', now()
    FROM einvoice.direct_profiles p
   WHERE p.tenant_id = NEW.tenant_id AND p.scheme IN ('verifactu', 'mydata', 'dian') AND coalesce((p.settings->>'auto_send')::boolean, false)
  ON CONFLICT DO NOTHING;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS direct_invoice_queued ON accounting.invoices;
CREATE TRIGGER direct_invoice_queued AFTER INSERT OR UPDATE OF status ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION einvoice.direct_invoice_queued();

-- Queue a credit note for every scheme that accepted its invoice and sends automatically
CREATE OR REPLACE FUNCTION einvoice.direct_credit_queued()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.voided_at IS NOT NULL OR NEW.invoice_id IS NULL THEN RETURN NEW; END IF;
  INSERT INTO einvoice.direct_submissions (tenant_id, scheme, environment, invoice_id, credit_note_id, kind, number, status, next_attempt_at)
  SELECT NEW.tenant_id, s.scheme, s.environment, NEW.invoice_id, NEW.id, 'credit', left(coalesce(NEW.credit_number, ''), 100), 'queued', now()
    FROM einvoice.direct_submissions s
    JOIN einvoice.direct_profiles p ON p.tenant_id = s.tenant_id AND p.scheme = s.scheme AND p.environment = s.environment
   WHERE s.tenant_id = NEW.tenant_id AND s.invoice_id = NEW.invoice_id AND s.credit_note_id IS NULL AND s.status = 'valid'
     AND s.scheme IN ('verifactu', 'mydata', 'dian') AND coalesce((p.settings->>'auto_send')::boolean, false)
  ON CONFLICT DO NOTHING;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS direct_credit_queued ON accounting.credit_notes;
CREATE TRIGGER direct_credit_queued AFTER INSERT ON accounting.credit_notes
  FOR EACH ROW EXECUTE FUNCTION einvoice.direct_credit_queued();

-- Wakes /api/einvoice/direct-queue when something is due (pg_cron every minute)
CREATE OR REPLACE FUNCTION einvoice.direct_kick()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k text := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM einvoice.direct_submissions d
    WHERE d.scheme IN ('verifactu', 'mydata', 'dian') AND d.attempts < 12
      AND ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now())
        OR (d.status = 'submitted' AND d.scheme = 'dian' AND d.next_attempt_at <= now())
        OR (d.status = 'submitting' AND d.claimed_at < now() - interval '2 minutes'))) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(
    url := accounting.app_url() || '/api/einvoice/direct-queue',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END $$;

DO $$ BEGIN
  PERFORM cron.unschedule('direct-einvoice-queue') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'direct-einvoice-queue');
  PERFORM cron.schedule('direct-einvoice-queue', '* * * * *', 'SELECT einvoice.direct_kick()');
END $$;

REVOKE ALL ON FUNCTION einvoice.srv_direct_claim_doc(text, uuid, text, uuid, uuid, text, boolean), einvoice.srv_direct_credit_source(text, uuid, text, uuid),
  einvoice.srv_direct_due(text, integer), einvoice.direct_invoice_queued(), einvoice.direct_credit_queued(), einvoice.direct_kick() FROM PUBLIC, anon, authenticated;
-- The queue worker calls these without a signed-in user (anon key); each one checks the server key (einvoice.require_server),
-- the same way the MyInvois worker's functions are granted (1020).
GRANT EXECUTE ON FUNCTION einvoice.srv_direct_claim_doc(text, uuid, text, uuid, uuid, text, boolean), einvoice.srv_direct_credit_source(text, uuid, text, uuid),
  einvoice.srv_direct_due(text, integer), einvoice.srv_direct_context(text, uuid, text), einvoice.srv_direct_source(text, uuid, text, uuid),
  einvoice.srv_direct_result(text, uuid, uuid, jsonb), einvoice.srv_direct_setup(text, uuid, text, jsonb), einvoice.srv_direct_get(text, uuid, uuid),
  einvoice.srv_vf_begin(text, uuid), einvoice.srv_vf_commit(text, uuid, jsonb) TO anon, authenticated;

-- The settings screens list credit notes and which sent records are credit notes
DO $do$
DECLARE d text := pg_get_functiondef('einvoice.direct_overview(uuid)'::regprocedure);
BEGIN
  IF position('credit_notes' IN d) = 0 THEN
    d := replace(d, $q$'customer', i.customer_name, 'amount', i.amount, 'currency', i.currency) x$q$,
                    $q$'customer', i.customer_name, 'amount', i.amount, 'currency', i.currency, 'kind', d.kind, 'credit_note_id', d.credit_note_id) x$q$);
    d := replace(d, $q$    'invoices', coalesce(($q$, $q$    'credit_notes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'invoice_id', c.invoice_id, 'number', c.credit_number,
        'amount', c.amount, 'date', c.credit_date, 'reason', c.reason, 'invoice_number', i.invoice_number, 'currency', i.currency) ORDER BY c.created_at DESC)
      FROM (SELECT * FROM accounting.credit_notes WHERE tenant_id = p_tenant AND voided_at IS NULL ORDER BY created_at DESC LIMIT 100) c
      JOIN accounting.invoices i ON i.id = c.invoice_id), '[]'),
    'invoices', coalesce(($q$);
    IF position('credit_notes' IN d) = 0 OR position($q$'kind', d.kind$q$ IN d) = 0 THEN RAISE EXCEPTION '1119: direct_overview patch did not apply'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

NOTIFY pgrst, 'reload schema';
