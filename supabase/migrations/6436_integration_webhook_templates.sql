-- Gap register #51 (Integrations, MEDIUM): "integration templates". integration-service already
-- has a real, wired webhook/API-key/inbound-hook system (migration 033 and later). What was
-- missing was a small built-in library of common webhook templates (Slack, Zapier, a generic
-- REST webhook...) that pre-fill the event type(s) and a sample payload shape, so a tenant can
-- start a webhook from a template instead of picking events from scratch. The tenant always
-- supplies their own URL: a template never carries or guesses one. Static reference data the
-- app ships with, not AI-generated and not a marketplace. Idempotent: safe to run again.

CREATE TABLE IF NOT EXISTS integrations.webhook_templates (
  key TEXT PRIMARY KEY CHECK (key ~ '^[a-z0-9][a-z0-9_-]{0,79}$'),
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 80),
  description TEXT NOT NULL CHECK (length(trim(description)) BETWEEN 1 AND 300),
  events TEXT[] NOT NULL CHECK (cardinality(events) BETWEEN 1 AND 20 AND events <@ integrations.event_names()),
  suggested_name TEXT NOT NULL CHECK (length(trim(suggested_name)) BETWEEN 1 AND 80),
  sample_payload JSONB NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMP NOT NULL DEFAULT now()
);

ALTER TABLE integrations.webhook_templates ENABLE ROW LEVEL SECURITY;

-- Static, non-tenant reference data: readable by any signed-in user, same as the rest of the
-- app's picklists. Nothing secret or tenant-scoped lives here (no URL, no secret).
DROP POLICY IF EXISTS read_active ON integrations.webhook_templates;
CREATE POLICY read_active ON integrations.webhook_templates FOR SELECT TO authenticated
  USING (is_active);

GRANT SELECT ON integrations.webhook_templates TO authenticated;

-- One row per template. Re-run keeps the shipped set in sync (these are not tenant-editable).
INSERT INTO integrations.webhook_templates (key, name, description, events, suggested_name, sample_payload) VALUES
  ('slack_deal_won', 'Slack: deal won', 'Notify a Slack channel (via its Incoming Webhook URL) when a deal is marked won.',
    ARRAY['deal.won'], 'Slack - Deal won',
    '{"id":"00000000-0000-0000-0000-000000000000","event":"deal.won","company_id":"00000000-0000-0000-0000-000000000000","created_at":"2026-01-01T00:00:00Z","data":{"id":"00000000-0000-0000-0000-000000000000","title":"Example deal","value":1000,"stage_id":"00000000-0000-0000-0000-000000000000","stage":"Won","contact_id":"00000000-0000-0000-0000-000000000000","company_id":"00000000-0000-0000-0000-000000000000","closed_at":"2026-01-01T00:00:00Z"}}'::jsonb),
  ('slack_deal_lost', 'Slack: deal lost', 'Notify a Slack channel (via its Incoming Webhook URL) when a deal is marked lost.',
    ARRAY['deal.lost'], 'Slack - Deal lost',
    '{"id":"00000000-0000-0000-0000-000000000000","event":"deal.lost","company_id":"00000000-0000-0000-0000-000000000000","created_at":"2026-01-01T00:00:00Z","data":{"id":"00000000-0000-0000-0000-000000000000","title":"Example deal","value":1000,"stage_id":"00000000-0000-0000-0000-000000000000","stage":"Lost","contact_id":"00000000-0000-0000-0000-000000000000","company_id":"00000000-0000-0000-0000-000000000000","closed_at":"2026-01-01T00:00:00Z","lost_reason":"Example reason"}}'::jsonb),
  ('slack_new_lead', 'Slack: new lead', 'Notify a Slack channel (via its Incoming Webhook URL) whenever a new lead is captured.',
    ARRAY['lead.created'], 'Slack - New lead',
    '{"id":"00000000-0000-0000-0000-000000000000","event":"lead.created","company_id":"00000000-0000-0000-0000-000000000000","created_at":"2026-01-01T00:00:00Z","data":{"id":"00000000-0000-0000-0000-000000000000","name":"Example lead","email":"lead@example.com","company_name":"Example Co","source":"web","status":"new","from_form":true}}'::jsonb),
  ('zapier_new_invoice', 'Zapier: new invoice', 'Send new invoices to a Zapier "Catch Hook" webhook, to start a Zap.',
    ARRAY['invoice.created'], 'Zapier - New invoice',
    '{"id":"00000000-0000-0000-0000-000000000000","event":"invoice.created","company_id":"00000000-0000-0000-0000-000000000000","created_at":"2026-01-01T00:00:00Z","data":{"id":"00000000-0000-0000-0000-000000000000","invoice_number":"INV-0001","status":"draft","customer_id":"00000000-0000-0000-0000-000000000000","amount":1000,"currency":"USD","invoice_date":"2026-01-01","due_date":"2026-01-31"}}'::jsonb),
  ('generic_payment_received', 'Generic REST webhook: payment received', 'POST a JSON payload to any REST endpoint of your own when an invoice is paid.',
    ARRAY['invoice.paid'], 'Payment received webhook',
    '{"id":"00000000-0000-0000-0000-000000000000","event":"invoice.paid","company_id":"00000000-0000-0000-0000-000000000000","created_at":"2026-01-01T00:00:00Z","data":{"id":"00000000-0000-0000-0000-000000000000","invoice_number":"INV-0001","status":"paid","customer_id":"00000000-0000-0000-0000-000000000000","amount":1000,"currency":"USD","invoice_date":"2026-01-01","due_date":"2026-01-31","amount_paid":1000,"paid_at":"2026-01-02T00:00:00Z"}}'::jsonb),
  ('generic_new_contact', 'Generic REST webhook: new contact', 'POST a JSON payload to any REST endpoint of your own whenever a new contact is added.',
    ARRAY['contact.created'], 'New contact webhook',
    '{"id":"00000000-0000-0000-0000-000000000000","event":"contact.created","company_id":"00000000-0000-0000-0000-000000000000","created_at":"2026-01-01T00:00:00Z","data":{"id":"00000000-0000-0000-0000-000000000000","name":"Example contact","email":"contact@example.com","company_id":"00000000-0000-0000-0000-000000000000","source":"web"}}'::jsonb),
  ('hr_leave_approved', 'HR: leave approved', 'Notify an HR system or chat channel whenever a leave request is approved.',
    ARRAY['leave.approved'], 'Leave approved webhook',
    '{"id":"00000000-0000-0000-0000-000000000000","event":"leave.approved","company_id":"00000000-0000-0000-0000-000000000000","created_at":"2026-01-01T00:00:00Z","data":{"id":"00000000-0000-0000-0000-000000000000","employee_id":"00000000-0000-0000-0000-000000000000","leave_type_id":"00000000-0000-0000-0000-000000000000","start_date":"2026-01-06","end_date":"2026-01-10","half_day":false,"days":5}}'::jsonb),
  ('payrun_approved_notice', 'Payroll: pay run approved', 'Notify finance when a pay run is approved, with its totals only (never anyone''s own pay).',
    ARRAY['payrun.approved'], 'Pay run approved webhook',
    '{"id":"00000000-0000-0000-0000-000000000000","event":"payrun.approved","company_id":"00000000-0000-0000-0000-000000000000","created_at":"2026-01-01T00:00:00Z","data":{"id":"00000000-0000-0000-0000-000000000000","run_number":"PR-0001","period_start":"2026-01-01","period_end":"2026-01-31","pay_date":"2026-02-01","gross":10000,"deductions":2000,"net":8000,"employer_costs":1200}}'::jsonb)
ON CONFLICT (key) DO UPDATE SET
  name = excluded.name, description = excluded.description, events = excluded.events,
  suggested_name = excluded.suggested_name, sample_payload = excluded.sample_payload, is_active = true;

-- Lists the active templates. No tenant data in them, but callers must still be signed in and
-- a member of the tenant they are browsing from, same as the rest of the Integrations page.
CREATE OR REPLACE FUNCTION integrations.list_webhook_templates(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN (
    SELECT coalesce(json_agg(r ORDER BY r.name), '[]'::json) FROM (
      SELECT t.key, t.name, t.description, t.events, t.suggested_name, t.sample_payload
      FROM integrations.webhook_templates t WHERE t.is_active
    ) r
  );
END;
$$;

-- Pre-fills a new webhook's name and events from a template; the tenant still supplies p_url
-- themselves (a template never carries or guesses an address). Reuses save_webhook for every
-- bit of validation (name length, URL shape, event list) so nothing is duplicated or drifts.
CREATE OR REPLACE FUNCTION integrations.create_webhook_from_template(p_tenant UUID, p_template TEXT, p_url TEXT, p_name TEXT DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  tpl integrations.webhook_templates;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO tpl FROM integrations.webhook_templates WHERE key = p_template AND is_active;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Template not found';
  END IF;
  RETURN integrations.save_webhook(p_tenant, NULL, coalesce(nullif(trim(coalesce(p_name, '')), ''), tpl.suggested_name), p_url, tpl.events);
END;
$$;

REVOKE EXECUTE ON FUNCTION integrations.list_webhook_templates(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION integrations.list_webhook_templates(uuid) TO authenticated;
REVOKE EXECUTE ON FUNCTION integrations.create_webhook_from_template(uuid, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION integrations.create_webhook_from_template(uuid, text, text, text) TO authenticated;

NOTIFY pgrst, 'reload config';
NOTIFY pgrst, 'reload schema';
