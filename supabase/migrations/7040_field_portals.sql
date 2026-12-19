-- 7040: Field service portals
--  1. Customer portal links: one private link per customer (expires, can be turned off). The customer sees their
--     equipment, past and upcoming visits and what is left on their service agreements, and can ask for a visit.
--  2. Contractor portal: outside contractors (company, contact, rate). A job can be offered to one by a private link;
--     they accept or decline, say they are on the way / on site, finish with notes and send their bill amount.
-- Links are 32 random bytes (64 hex characters). Only a SHA-256 hash of each link is stored, so the full link is
-- shown once, when it is made. Every public function checks the link, its expiry and whether it was turned off,
-- and only ever reads rows for that one customer (or that one job).
-- Contractor bills are recorded here and flagged for the accounts team: there is no clean RPC that makes a
-- supplier bill, so nothing is posted to the books automatically.

BEGIN;

-- Requests from the portal become ordinary jobs with status 'new' and source 'portal'
ALTER TABLE field.jobs DROP CONSTRAINT IF EXISTS jobs_source_check;
ALTER TABLE field.jobs ADD CONSTRAINT jobs_source_check
  CHECK (source = ANY (ARRAY['manual','deal','ticket','agreement','follow_up','online','plan','portal']));

CREATE OR REPLACE FUNCTION field.portal_hash(p_token text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  SELECT encode(extensions.digest(p_token, 'sha256'), 'hex')
$function$;
REVOKE ALL ON FUNCTION field.portal_hash(text) FROM PUBLIC, anon, authenticated;

-- ============================================================ 1. Customer portal links
CREATE TABLE IF NOT EXISTS field.portal_links (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  token_hash text NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  hint text NOT NULL CHECK (hint ~ '^[0-9a-f]{6}$'),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  last_used_at timestamptz,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS portal_links_customer_idx ON field.portal_links (tenant_id, customer_id, created_at DESC);
ALTER TABLE field.portal_links ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON field.portal_links;
CREATE POLICY tenant_rows ON field.portal_links FOR SELECT USING (field.is_member(tenant_id));
REVOKE ALL ON field.portal_links FROM anon, authenticated;

-- Which link a request came in through (for the per-link daily limit)
ALTER TABLE field.jobs ADD COLUMN IF NOT EXISTS portal_link_id uuid REFERENCES field.portal_links(id) ON DELETE SET NULL;

-- Internal: the live link for a token, or nothing
CREATE OR REPLACE FUNCTION field.portal_link(p_token text)
 RETURNS field.portal_links
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT l.* FROM field.portal_links l
  WHERE p_token ~ '^[0-9a-f]{64}$' AND l.token_hash = field.portal_hash(p_token)
    AND l.revoked_at IS NULL AND l.expires_at > now()
$function$;
REVOKE ALL ON FUNCTION field.portal_link(text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION field.create_portal_link(p_tenant uuid, p_customer uuid, p_days integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_token text := encode(extensions.gen_random_bytes(32), 'hex');
  v_days int := least(greatest(coalesce(p_days, 90), 1), 365);
  v_id uuid;
  v_expires timestamptz := now() + make_interval(days => least(greatest(coalesce(p_days, 90), 1), 365));
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;
  IF (SELECT count(*) FROM field.portal_links WHERE tenant_id = p_tenant AND customer_id = p_customer
        AND revoked_at IS NULL AND expires_at > now()) >= 5 THEN
    RAISE EXCEPTION 'This customer already has 5 live links. Turn one off first';
  END IF;
  INSERT INTO field.portal_links (tenant_id, customer_id, token_hash, hint, expires_at)
  VALUES (p_tenant, p_customer, field.portal_hash(v_token), left(v_token, 6), v_expires)
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'token', v_token, 'days', v_days, 'expires_at', v_expires,
    'link', accounting.app_url() || '/portal/field/' || v_token);
END $function$;

CREATE OR REPLACE FUNCTION field.revoke_portal_link(p_tenant uuid, p_link uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_manager(p_tenant);
  UPDATE field.portal_links SET revoked_at = now() WHERE id = p_link AND tenant_id = p_tenant AND revoked_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Link not found or already turned off'; END IF;
  RETURN true;
END $function$;

CREATE OR REPLACE FUNCTION field.list_portal_links(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_manager(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'customer_id', l.customer_id, 'customer', c.name,
      'hint', l.hint, 'expires_at', l.expires_at, 'revoked_at', l.revoked_at, 'last_used_at', l.last_used_at,
      'created_at', l.created_at,
      'state', CASE WHEN l.revoked_at IS NOT NULL THEN 'off' WHEN l.expires_at <= now() THEN 'expired' ELSE 'live' END)
    ORDER BY l.created_at DESC)
    FROM (SELECT * FROM field.portal_links WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 300) l
    JOIN accounting.customers c ON c.id = l.customer_id), '[]');
END $function$;

-- Public: everything the customer may see. NULL for a wrong, expired or turned-off link.
CREATE OR REPLACE FUNCTION field.portal_by_token(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  l field.portal_links;
  zone text;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  l := field.portal_link(p_token);
  IF l.id IS NULL THEN RETURN NULL; END IF;
  UPDATE field.portal_links SET last_used_at = now() WHERE id = l.id AND (last_used_at IS NULL OR last_used_at < now() - interval '5 minutes');
  zone := field.zone(l.tenant_id);
  RETURN jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = l.tenant_id),
    'customer', (SELECT name FROM accounting.customers WHERE id = l.customer_id),
    'expires_on', to_char(l.expires_at AT TIME ZONE zone, 'YYYY-MM-DD'),
    'equipment', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'kind', e.kind, 'make', e.make, 'model', e.model,
        'serial_number', e.serial_number, 'location', e.location_note, 'site_address', e.site_address,
        'warranty_ends', e.warranty_ends, 'last_service_on', e.last_service_on, 'next_service_on', e.next_service_on)
      ORDER BY lower(coalesce(e.kind, '')), e.created_at)
      FROM (SELECT * FROM field.equipment WHERE tenant_id = l.tenant_id AND customer_id = l.customer_id AND status = 'active'
            ORDER BY created_at LIMIT 200) e), '[]'),
    'upcoming', coalesce((SELECT jsonb_agg(jsonb_build_object('number', field.label(j.number), 'title', j.title, 'status', j.status,
        'date', to_char(coalesce(j.scheduled_start, j.window_start) AT TIME ZONE zone, 'YYYY-MM-DD'),
        'from', to_char(coalesce(j.scheduled_start, j.window_start) AT TIME ZONE zone, 'HH24:MI'),
        'to', to_char(coalesce(j.scheduled_end, j.window_end) AT TIME ZONE zone, 'HH24:MI'),
        'site_address', j.site_address, 'token', j.token)
      ORDER BY coalesce(j.scheduled_start, j.window_start, j.created_at))
      FROM (SELECT * FROM field.jobs WHERE tenant_id = l.tenant_id AND customer_id = l.customer_id
            AND status NOT IN ('completed', 'cancelled') ORDER BY created_at DESC LIMIT 50) j), '[]'),
    'history', coalesce((SELECT jsonb_agg(jsonb_build_object('number', field.label(j.number), 'title', j.title,
        'date', to_char(j.completed_at AT TIME ZONE zone, 'YYYY-MM-DD'), 'work_summary', j.work_summary,
        'site_address', j.site_address, 'token', j.token)
      ORDER BY j.completed_at DESC)
      FROM (SELECT * FROM field.jobs WHERE tenant_id = l.tenant_id AND customer_id = l.customer_id
            AND status = 'completed' ORDER BY completed_at DESC LIMIT 50) j), '[]'),
    'agreements', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'number', a.number, 'title', a.title,
        'ends_on', a.ends_on, 'next_visit', a.next_visit, 'site_address', a.site_address,
        'allowance', field.allowance_usage(a))
      ORDER BY a.created_at)
      FROM field.agreements a WHERE a.tenant_id = l.tenant_id AND a.customer_id = l.customer_id AND a.status = 'active'), '[]'));
END $function$;
REVOKE ALL ON FUNCTION field.portal_by_token(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION field.portal_by_token(text) TO anon, authenticated;

-- Public: ask for a visit. Makes a 'new' job for this customer that the office then schedules.
CREATE OR REPLACE FUNCTION field.portal_request(p_token text, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  l field.portal_links;
  c accounting.customers;
  v_problem text := left(btrim(coalesce(p_data->>'problem', '')), 2000);
  v_phone text := left(btrim(coalesce(p_data->>'phone', '')), 40);
  v_address text := left(btrim(coalesce(p_data->>'address', '')), 500);
  v_urgent boolean := coalesce(p_data->>'urgent', '') = 'true';
  v_equipment uuid;
  v_agreement uuid;
  v_job uuid;
  j field.jobs;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link is not available'; END IF;
  l := field.portal_link(p_token);
  IF l.id IS NULL THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT * INTO c FROM accounting.customers WHERE id = l.customer_id AND tenant_id = l.tenant_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link is not available'; END IF;

  IF char_length(v_problem) < 5 THEN RAISE EXCEPTION 'Tell us what needs doing'; END IF;
  IF v_phone <> '' AND v_phone !~ '^\+?[0-9 ()\-.]{6,40}$' THEN RAISE EXCEPTION 'Check the phone number'; END IF;
  -- Only this customer's own equipment and agreements can be named
  IF coalesce(p_data->>'equipment_id', '') ~ '^[0-9a-f-]{36}$' THEN
    SELECT id INTO v_equipment FROM field.equipment
    WHERE id = (p_data->>'equipment_id')::uuid AND tenant_id = l.tenant_id AND customer_id = l.customer_id;
    IF v_equipment IS NULL THEN RAISE EXCEPTION 'Equipment not found'; END IF;
  END IF;
  IF coalesce(p_data->>'agreement_id', '') ~ '^[0-9a-f-]{36}$' THEN
    SELECT id INTO v_agreement FROM field.agreements
    WHERE id = (p_data->>'agreement_id')::uuid AND tenant_id = l.tenant_id AND customer_id = l.customer_id AND status = 'active';
    IF v_agreement IS NULL THEN RAISE EXCEPTION 'Service agreement not found'; END IF;
  END IF;

  IF (SELECT count(*) FROM field.jobs WHERE portal_link_id = l.id AND created_at > now() - interval '1 day') >= 5 THEN
    RAISE EXCEPTION 'You have already sent 5 requests today. We will be in touch soon';
  END IF;
  IF (SELECT count(*) FROM field.jobs WHERE tenant_id = l.tenant_id AND source = 'portal' AND created_at > now() - interval '1 hour') >= 60 THEN
    RAISE EXCEPTION 'We are getting a lot of requests right now. Please try again in a little while';
  END IF;

  v_job := field.save_job_core(l.tenant_id, NULL, jsonb_build_object(
    'title', left(CASE WHEN v_equipment IS NOT NULL THEN 'Request: ' || (SELECT concat_ws(' ', make, model, kind) FROM field.equipment WHERE id = v_equipment)
      ELSE 'Service request' END, 200),
    'customer_id', c.id, 'customer_phone', nullif(v_phone, ''), 'site_address', nullif(v_address, ''),
    'agreement_id', v_agreement, 'priority', CASE WHEN v_urgent THEN 'high' ELSE 'normal' END,
    'description', left('Asked for through the customer portal.' || E'\n\n' || v_problem, 4000)), 'portal');
  UPDATE field.jobs SET portal_link_id = l.id WHERE id = v_job;
  IF v_equipment IS NOT NULL THEN
    INSERT INTO field.job_equipment (tenant_id, job_id, equipment_id, note) VALUES (l.tenant_id, v_job, v_equipment, 'Named by the customer');
  END IF;
  INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (l.tenant_id, v_job, 'new', 'Asked for by the customer through their portal');
  SELECT * INTO j FROM field.jobs WHERE id = v_job;

  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT l.tenant_id, m.user_id, left('Visit request from ' || c.name, 200), left(v_problem, 500),
    '/saas/field/jobs/' || v_job, 'field-portal-request:' || v_job
  FROM public.tenant_members m WHERE m.tenant_id = l.tenant_id AND m.role IN ('owner', 'admin')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;

  RETURN jsonb_build_object('ok', true, 'number', field.label(j.number), 'title', j.title, 'token', j.token);
END $function$;
REVOKE ALL ON FUNCTION field.portal_request(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION field.portal_request(text, jsonb) TO anon, authenticated;

-- ============================================================ 2. Contractors
CREATE TABLE IF NOT EXISTS field.contractors (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  company text NOT NULL CHECK (length(btrim(company)) BETWEEN 1 AND 200),
  contact_name text CHECK (contact_name IS NULL OR length(contact_name) <= 200),
  phone text CHECK (phone IS NULL OR length(phone) <= 40),
  email text CHECK (email IS NULL OR length(email) <= 254),
  rate numeric(12,2) CHECK (rate IS NULL OR rate BETWEEN 0 AND 1000000),
  rate_unit text NOT NULL DEFAULT 'hour' CHECK (rate_unit IN ('hour', 'job')),
  skills text[] NOT NULL DEFAULT '{}' CHECK (cardinality(skills) <= 20),
  vendor_id uuid REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  notes text CHECK (notes IS NULL OR length(notes) <= 2000),
  active boolean NOT NULL DEFAULT true,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS contractors_tenant_idx ON field.contractors (tenant_id, lower(company));
ALTER TABLE field.contractors ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON field.contractors;
CREATE POLICY tenant_rows ON field.contractors FOR SELECT USING (field.is_member(tenant_id));
REVOKE ALL ON field.contractors FROM anon;
GRANT SELECT ON field.contractors TO authenticated;

CREATE TABLE IF NOT EXISTS field.contractor_offers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  job_id uuid NOT NULL REFERENCES field.jobs(id) ON DELETE CASCADE,
  contractor_id uuid NOT NULL REFERENCES field.contractors(id) ON DELETE CASCADE,
  token_hash text NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  status text NOT NULL DEFAULT 'offered'
    CHECK (status IN ('offered', 'accepted', 'declined', 'on_the_way', 'on_site', 'done', 'withdrawn')),
  rate numeric(12,2) CHECK (rate IS NULL OR rate BETWEEN 0 AND 1000000),
  rate_unit text NOT NULL DEFAULT 'hour' CHECK (rate_unit IN ('hour', 'job')),
  message text CHECK (message IS NULL OR length(message) <= 1000),
  reply_note text CHECK (reply_note IS NULL OR length(reply_note) <= 1000),
  completion_notes text CHECK (completion_notes IS NULL OR length(completion_notes) <= 4000),
  labour_minutes int CHECK (labour_minutes IS NULL OR labour_minutes BETWEEN 0 AND 10080),
  bill_amount numeric(12,2) CHECK (bill_amount IS NULL OR bill_amount BETWEEN 0 AND 10000000),
  bill_reference text CHECK (bill_reference IS NULL OR length(bill_reference) <= 100),
  bill_status text NOT NULL DEFAULT 'none' CHECK (bill_status IN ('none', 'to_enter', 'entered', 'rejected')),
  billed_at timestamptz,
  expires_at timestamptz NOT NULL,
  responded_at timestamptz,
  completed_at timestamptz,
  withdrawn_at timestamptz,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS contractor_offers_tenant_idx ON field.contractor_offers (tenant_id, created_at DESC);
-- One live offer per job at a time
CREATE UNIQUE INDEX IF NOT EXISTS contractor_offers_one_live ON field.contractor_offers (job_id)
  WHERE status IN ('offered', 'accepted', 'on_the_way', 'on_site');
ALTER TABLE field.contractor_offers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON field.contractor_offers;
CREATE POLICY tenant_rows ON field.contractor_offers FOR SELECT USING (field.is_member(tenant_id));
REVOKE ALL ON field.contractor_offers FROM anon, authenticated;

CREATE OR REPLACE FUNCTION field.save_contractor(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_company text := left(btrim(coalesce(p_data->>'company', '')), 200);
  v_email text := nullif(lower(left(btrim(coalesce(p_data->>'email', '')), 254)), '');
  v_rate numeric := nullif(p_data->>'rate', '')::numeric;
  v_unit text := coalesce(nullif(p_data->>'rate_unit', ''), 'hour');
  v_vendor uuid := nullif(p_data->>'vendor_id', '')::uuid;
  v_id uuid;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF v_company = '' THEN RAISE EXCEPTION 'Enter the contractor''s company name'; END IF;
  IF v_email IS NOT NULL AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Check the email address'; END IF;
  IF v_unit NOT IN ('hour', 'job') THEN RAISE EXCEPTION 'Rate is per hour or per job'; END IF;
  IF v_rate IS NOT NULL AND (v_rate < 0 OR v_rate > 1000000) THEN RAISE EXCEPTION 'Check the rate'; END IF;
  IF v_vendor IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Supplier not found';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.contractors (tenant_id, company, contact_name, phone, email, rate, rate_unit, vendor_id, notes, active)
    VALUES (p_tenant, v_company, nullif(left(btrim(coalesce(p_data->>'contact_name', '')), 200), ''),
      nullif(left(btrim(coalesce(p_data->>'phone', '')), 40), ''), v_email, v_rate, v_unit, v_vendor,
      nullif(left(btrim(coalesce(p_data->>'notes', '')), 2000), ''), coalesce((p_data->>'active')::boolean, true))
    RETURNING id INTO v_id;
  ELSE
    UPDATE field.contractors SET company = v_company,
      contact_name = nullif(left(btrim(coalesce(p_data->>'contact_name', '')), 200), ''),
      phone = nullif(left(btrim(coalesce(p_data->>'phone', '')), 40), ''), email = v_email, rate = v_rate, rate_unit = v_unit,
      vendor_id = v_vendor, notes = nullif(left(btrim(coalesce(p_data->>'notes', '')), 2000), ''),
      active = coalesce((p_data->>'active')::boolean, active)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Contractor not found'; END IF;
  END IF;
  RETURN v_id;
END $function$;

CREATE OR REPLACE FUNCTION field.list_contractors(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(to_jsonb(c) - 'tenant_id' - 'created_by'
      || jsonb_build_object('vendor', (SELECT name FROM accounting.vendors WHERE id = c.vendor_id),
        'jobs_done', (SELECT count(*) FROM field.contractor_offers o WHERE o.contractor_id = c.id AND o.status = 'done'))
    ORDER BY c.active DESC, lower(c.company))
    FROM field.contractors c WHERE c.tenant_id = p_tenant), '[]');
END $function$;

CREATE OR REPLACE FUNCTION field.offer_job(p_tenant uuid, p_job uuid, p_contractor uuid, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  j field.jobs;
  k field.contractors;
  v_token text := encode(extensions.gen_random_bytes(32), 'hex');
  v_days int := least(greatest(coalesce(nullif(p_data->>'days', '')::int, 7), 1), 60);
  v_rate numeric := nullif(p_data->>'rate', '')::numeric;
  v_id uuid;
BEGIN
  PERFORM field.require_manager(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF j.status IN ('completed', 'cancelled') THEN RAISE EXCEPTION 'This job is closed'; END IF;
  SELECT * INTO k FROM field.contractors WHERE id = p_contractor AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contractor not found'; END IF;
  IF EXISTS (SELECT 1 FROM field.contractor_offers WHERE job_id = p_job AND status IN ('offered', 'accepted', 'on_the_way', 'on_site')) THEN
    RAISE EXCEPTION 'This job is already with a contractor. Take that offer back first';
  END IF;
  IF v_rate IS NOT NULL AND (v_rate < 0 OR v_rate > 1000000) THEN RAISE EXCEPTION 'Check the rate'; END IF;
  INSERT INTO field.contractor_offers (tenant_id, job_id, contractor_id, token_hash, rate, rate_unit, message, expires_at)
  VALUES (p_tenant, p_job, p_contractor, field.portal_hash(v_token), coalesce(v_rate, k.rate),
    CASE WHEN p_data->>'rate_unit' IN ('hour', 'job') THEN p_data->>'rate_unit' ELSE k.rate_unit END,
    nullif(left(btrim(coalesce(p_data->>'message', '')), 1000), ''), now() + make_interval(days => v_days))
  RETURNING id INTO v_id;
  INSERT INTO field.job_events (tenant_id, job_id, status, note)
  VALUES (p_tenant, p_job, j.status, left('Offered to contractor ' || k.company, 300));
  RETURN jsonb_build_object('id', v_id, 'token', v_token, 'link', accounting.app_url() || '/contractor/' || v_token,
    'contractor', k.company, 'phone', k.phone, 'email', k.email);
END $function$;

CREATE OR REPLACE FUNCTION field.withdraw_offer(p_tenant uuid, p_offer uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE o field.contractor_offers;
BEGIN
  PERFORM field.require_manager(p_tenant);
  UPDATE field.contractor_offers SET status = 'withdrawn', withdrawn_at = now()
  WHERE id = p_offer AND tenant_id = p_tenant AND status IN ('offered', 'accepted', 'on_the_way', 'on_site')
  RETURNING * INTO o;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Offer not found or already finished'; END IF;
  INSERT INTO field.job_events (tenant_id, job_id, status, note)
  SELECT p_tenant, o.job_id, j.status, 'Contractor offer taken back' FROM field.jobs j WHERE j.id = o.job_id;
  RETURN true;
END $function$;

-- Accounts: mark a contractor's bill as entered in the books (or rejected)
CREATE OR REPLACE FUNCTION field.mark_contractor_bill(p_tenant uuid, p_offer uuid, p_status text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF p_status NOT IN ('entered', 'rejected', 'to_enter') THEN RAISE EXCEPTION 'Unknown bill status'; END IF;
  UPDATE field.contractor_offers SET bill_status = p_status
  WHERE id = p_offer AND tenant_id = p_tenant AND bill_amount IS NOT NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'No bill on this offer'; END IF;
  RETURN true;
END $function$;

CREATE OR REPLACE FUNCTION field.list_offers(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', o.id, 'job_id', o.job_id, 'job_number', field.label(j.number),
      'job_title', j.title, 'customer', j.customer_name, 'contractor_id', o.contractor_id, 'contractor', k.company,
      'status', CASE WHEN o.status = 'offered' AND o.expires_at <= now() THEN 'expired' ELSE o.status END,
      'rate', o.rate, 'rate_unit', o.rate_unit, 'reply_note', o.reply_note, 'completion_notes', o.completion_notes,
      'labour_minutes', o.labour_minutes, 'bill_amount', o.bill_amount, 'bill_reference', o.bill_reference,
      'bill_status', o.bill_status, 'billed_at', o.billed_at, 'expires_at', o.expires_at, 'created_at', o.created_at)
    ORDER BY o.created_at DESC)
    FROM (SELECT * FROM field.contractor_offers WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 300) o
    JOIN field.jobs j ON j.id = o.job_id JOIN field.contractors k ON k.id = o.contractor_id), '[]');
END $function$;

-- Internal: the offer for a token. Withdrawn offers and offers not yet answered after their expiry give nothing.
CREATE OR REPLACE FUNCTION field.offer_for_token(p_token text)
 RETURNS field.contractor_offers
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT o.* FROM field.contractor_offers o
  WHERE p_token ~ '^[0-9a-f]{64}$' AND o.token_hash = field.portal_hash(p_token)
    AND o.status <> 'withdrawn'
    AND (o.status <> 'offered' OR o.expires_at > now())
    -- A link stops working 60 days after the work is done
    AND (o.completed_at IS NULL OR o.completed_at > now() - interval '60 days')
    AND (o.status <> 'declined' OR o.responded_at > now() - interval '7 days')
$function$;
REVOKE ALL ON FUNCTION field.offer_for_token(text) FROM PUBLIC, anon, authenticated;

-- Public: what the contractor may see. Customer phone only once they have accepted.
CREATE OR REPLACE FUNCTION field.contractor_by_token(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  o field.contractor_offers;
  j field.jobs;
  zone text;
  v_accepted boolean;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  o := field.offer_for_token(p_token);
  IF o.id IS NULL THEN RETURN NULL; END IF;
  SELECT * INTO j FROM field.jobs WHERE id = o.job_id AND tenant_id = o.tenant_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  zone := field.zone(o.tenant_id);
  v_accepted := o.status IN ('accepted', 'on_the_way', 'on_site', 'done');
  RETURN jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = o.tenant_id),
    'contractor', (SELECT company FROM field.contractors WHERE id = o.contractor_id),
    'status', o.status, 'job_status', j.status, 'rate', o.rate, 'rate_unit', o.rate_unit, 'message', o.message,
    'expires_at', o.expires_at, 'number', field.label(j.number), 'title', j.title, 'description', j.description,
    'priority', j.priority, 'site_address', j.site_address,
    'job_type', (SELECT name FROM field.job_types WHERE id = j.job_type_id),
    'date', to_char(coalesce(j.scheduled_start, j.window_start) AT TIME ZONE zone, 'YYYY-MM-DD'),
    'from', to_char(coalesce(j.scheduled_start, j.window_start) AT TIME ZONE zone, 'HH24:MI'),
    'to', to_char(coalesce(j.scheduled_end, j.window_end) AT TIME ZONE zone, 'HH24:MI'),
    'customer_name', CASE WHEN v_accepted THEN j.customer_name ELSE split_part(btrim(j.customer_name), ' ', 1) END,
    'customer_phone', CASE WHEN v_accepted AND o.status <> 'done' THEN j.customer_phone END,
    'completion_notes', o.completion_notes, 'labour_minutes', o.labour_minutes,
    'bill_amount', o.bill_amount, 'bill_reference', o.bill_reference, 'bill_status', o.bill_status);
END $function$;
REVOKE ALL ON FUNCTION field.contractor_by_token(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION field.contractor_by_token(text) TO anon, authenticated;

-- Public: accept, decline, on the way, on site
CREATE OR REPLACE FUNCTION field.contractor_respond(p_token text, p_action text, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  o field.contractor_offers;
  j field.jobs;
  k text;
  v_note text := nullif(left(btrim(coalesce(p_note, '')), 1000), '');
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link is not available'; END IF;
  o := field.offer_for_token(p_token);
  IF o.id IS NULL THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT * INTO o FROM field.contractor_offers WHERE id = o.id FOR UPDATE;
  SELECT * INTO j FROM field.jobs WHERE id = o.job_id AND tenant_id = o.tenant_id FOR UPDATE;
  SELECT company INTO k FROM field.contractors WHERE id = o.contractor_id;
  IF j.status IN ('completed', 'cancelled') AND p_action <> 'decline' THEN RAISE EXCEPTION 'This job is closed'; END IF;

  IF p_action = 'accept' AND o.status = 'offered' THEN
    UPDATE field.contractor_offers SET status = 'accepted', responded_at = now(), reply_note = v_note WHERE id = o.id;
    INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (o.tenant_id, j.id, j.status, left(k || ' accepted the job', 300));
  ELSIF p_action = 'decline' AND o.status = 'offered' THEN
    UPDATE field.contractor_offers SET status = 'declined', responded_at = now(), reply_note = v_note WHERE id = o.id;
    INSERT INTO field.job_events (tenant_id, job_id, status, note)
    VALUES (o.tenant_id, j.id, j.status, left(k || ' turned the job down' || coalesce(': ' || v_note, ''), 300));
  ELSIF p_action = 'on_the_way' AND o.status = 'accepted' THEN
    UPDATE field.contractor_offers SET status = 'on_the_way' WHERE id = o.id;
    UPDATE field.jobs SET status = 'travelling', travel_at = now(), updated_at = now() WHERE id = j.id;
    INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (o.tenant_id, j.id, 'travelling', left(k || ' is on the way', 300));
  ELSIF p_action = 'on_site' AND o.status IN ('accepted', 'on_the_way') THEN
    UPDATE field.contractor_offers SET status = 'on_site' WHERE id = o.id;
    UPDATE field.jobs SET status = 'on_site', arrived_at = now(), updated_at = now() WHERE id = j.id;
    INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (o.tenant_id, j.id, 'on_site', left(k || ' is on site', 300));
  ELSE
    RAISE EXCEPTION 'That step is not possible now';
  END IF;
  RETURN field.contractor_by_token(p_token);
END $function$;
REVOKE ALL ON FUNCTION field.contractor_respond(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION field.contractor_respond(text, text, text) TO anon, authenticated;

-- Public: finish the job with notes
CREATE OR REPLACE FUNCTION field.contractor_complete(p_token text, p_notes text, p_minutes integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  o field.contractor_offers;
  j field.jobs;
  k text;
  v_notes text := left(btrim(coalesce(p_notes, '')), 4000);
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link is not available'; END IF;
  o := field.offer_for_token(p_token);
  IF o.id IS NULL THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT * INTO o FROM field.contractor_offers WHERE id = o.id FOR UPDATE;
  IF o.status NOT IN ('accepted', 'on_the_way', 'on_site') THEN RAISE EXCEPTION 'Accept the job first'; END IF;
  IF char_length(v_notes) < 5 THEN RAISE EXCEPTION 'Say what you did'; END IF;
  IF p_minutes IS NOT NULL AND (p_minutes < 0 OR p_minutes > 10080) THEN RAISE EXCEPTION 'Check the time spent'; END IF;
  SELECT * INTO j FROM field.jobs WHERE id = o.job_id AND tenant_id = o.tenant_id FOR UPDATE;
  IF j.status IN ('completed', 'cancelled') THEN RAISE EXCEPTION 'This job is closed'; END IF;
  SELECT company INTO k FROM field.contractors WHERE id = o.contractor_id;

  UPDATE field.contractor_offers SET status = 'done', completion_notes = v_notes, labour_minutes = p_minutes, completed_at = now()
  WHERE id = o.id;
  UPDATE field.jobs SET status = 'completed', completed_at = now(), arrived_at = coalesce(arrived_at, now()),
    labour_minutes = coalesce(p_minutes, labour_minutes),
    work_summary = left(coalesce(nullif(work_summary, '') || E'\n\n', '') || 'Done by ' || k || ': ' || v_notes, 4000),
    updated_at = now()
  WHERE id = j.id;
  INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (o.tenant_id, j.id, 'completed', left('Finished by contractor ' || k, 300));
  RETURN field.contractor_by_token(p_token);
END $function$;
REVOKE ALL ON FUNCTION field.contractor_complete(text, text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION field.contractor_complete(text, text, integer) TO anon, authenticated;

-- Public: send the bill amount. Recorded and flagged for the accounts team ('to_enter').
CREATE OR REPLACE FUNCTION field.contractor_bill(p_token text, p_amount numeric, p_reference text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  o field.contractor_offers;
  k text;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link is not available'; END IF;
  o := field.offer_for_token(p_token);
  IF o.id IS NULL THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT * INTO o FROM field.contractor_offers WHERE id = o.id FOR UPDATE;
  IF o.status <> 'done' THEN RAISE EXCEPTION 'Finish the job before you send your bill'; END IF;
  IF o.bill_status IN ('entered') THEN RAISE EXCEPTION 'Your bill has already been entered. Contact the office to change it'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount > 10000000 THEN RAISE EXCEPTION 'Enter the bill amount'; END IF;
  SELECT company INTO k FROM field.contractors WHERE id = o.contractor_id;
  UPDATE field.contractor_offers SET bill_amount = round(p_amount, 2),
    bill_reference = nullif(left(btrim(coalesce(p_reference, '')), 100), ''), bill_status = 'to_enter', billed_at = now()
  WHERE id = o.id;

  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT o.tenant_id, m.user_id, left('Contractor bill from ' || k, 200),
    'Amount ' || round(p_amount, 2)::text || '. Enter it as a supplier bill, then mark it entered on the Contractors page.',
    '/dashboard/field/contractors', 'field-contractor-bill:' || o.id || ':' || extract(epoch FROM now())::bigint
  FROM public.tenant_members m WHERE m.tenant_id = o.tenant_id AND m.role IN ('owner', 'admin')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  RETURN field.contractor_by_token(p_token);
END $function$;
REVOKE ALL ON FUNCTION field.contractor_bill(text, numeric, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION field.contractor_bill(text, numeric, text) TO anon, authenticated;

-- ============================================================ grants
DO $grants$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'field.create_portal_link(uuid, uuid, integer)', 'field.revoke_portal_link(uuid, uuid)', 'field.list_portal_links(uuid)',
    'field.save_contractor(uuid, uuid, jsonb)', 'field.list_contractors(uuid)', 'field.offer_job(uuid, uuid, uuid, jsonb)',
    'field.withdraw_offer(uuid, uuid)', 'field.mark_contractor_bill(uuid, uuid, text)', 'field.list_offers(uuid)']
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $grants$;

COMMIT;
