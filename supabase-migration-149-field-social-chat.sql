-- Migration 149: field option estimates, customer alerts, social inbox, team chat huddles
-- Additive only.

-- ============================================================
-- 1. Field service option estimates (good / better / best)
-- ============================================================
CREATE TABLE IF NOT EXISTS field.estimates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  customer_name TEXT NOT NULL CHECK (length(btrim(customer_name)) BETWEEN 1 AND 200),
  customer_phone TEXT CHECK (length(customer_phone) <= 40),
  customer_email TEXT CHECK (length(customer_email) <= 254),
  site_address TEXT CHECK (length(site_address) <= 500),
  job_type_id UUID REFERENCES field.job_types(id) ON DELETE SET NULL,
  notes TEXT CHECK (length(notes) <= 2000),
  currency TEXT NOT NULL DEFAULT 'USD' CHECK (currency ~ '^[A-Z]{3}$'),
  options JSONB NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(options) = 'array'),
  valid_until DATE,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'sent', 'approved', 'declined')),
  token TEXT NOT NULL UNIQUE DEFAULT (replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '')),
  sent_at TIMESTAMPTZ,
  viewed_at TIMESTAMPTZ,
  chosen_option TEXT,
  signed_name TEXT CHECK (length(signed_name) <= 200),
  decided_at TIMESTAMPTZ,
  decline_reason TEXT CHECK (length(decline_reason) <= 500),
  job_id UUID REFERENCES field.jobs(id) ON DELETE SET NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
ALTER TABLE field.estimates ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS estimates_read ON field.estimates;
CREATE POLICY estimates_read ON field.estimates FOR SELECT TO authenticated USING (field.is_member(tenant_id));
REVOKE ALL ON field.estimates FROM PUBLIC, anon;
GRANT SELECT ON field.estimates TO authenticated;

-- Cleans the option groups: [{key, name, description, lines:[{description, quantity, unit_price}]}] with totals worked out here
CREATE OR REPLACE FUNCTION field.clean_options(p_options JSONB)
RETURNS JSONB LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  o JSONB; l JSONB; v_lines JSONB; v_out JSONB := '[]'; v_total NUMERIC; v_qty NUMERIC; v_price NUMERIC; v_desc TEXT; v_name TEXT; i INT := 0;
BEGIN
  IF p_options IS NULL OR jsonb_typeof(p_options) <> 'array' OR jsonb_array_length(p_options) = 0 THEN
    RAISE EXCEPTION 'Add at least one option';
  END IF;
  IF jsonb_array_length(p_options) > 3 THEN
    RAISE EXCEPTION 'An estimate can have up to three options';
  END IF;
  FOR o IN SELECT * FROM jsonb_array_elements(p_options) LOOP
    i := i + 1;
    v_name := left(btrim(coalesce(o->>'name', '')), 60);
    IF v_name = '' THEN v_name := (ARRAY['Good', 'Better', 'Best'])[i]; END IF;
    v_lines := '[]'; v_total := 0;
    FOR l IN SELECT * FROM jsonb_array_elements(coalesce(o->'lines', '[]')) LOOP
      v_desc := left(btrim(coalesce(l->>'description', '')), 300);
      CONTINUE WHEN v_desc = '';
      v_qty := coalesce(nullif(l->>'quantity', '')::numeric, 1);
      v_price := coalesce(nullif(l->>'unit_price', '')::numeric, 0);
      IF v_qty <= 0 OR v_qty > 100000 OR v_price < 0 OR v_price > 100000000 THEN
        RAISE EXCEPTION 'Check the quantity and price on "%"', v_desc;
      END IF;
      v_lines := v_lines || jsonb_build_object('description', v_desc, 'quantity', v_qty, 'unit_price', v_price, 'amount', round(v_qty * v_price, 2));
      v_total := v_total + round(v_qty * v_price, 2);
    END LOOP;
    IF jsonb_array_length(v_lines) = 0 THEN
      RAISE EXCEPTION 'Add at least one line to the % option', v_name;
    END IF;
    IF jsonb_array_length(v_lines) > 50 THEN
      RAISE EXCEPTION 'An option can have up to 50 lines';
    END IF;
    v_out := v_out || jsonb_build_object('key', (ARRAY['good', 'better', 'best'])[i], 'name', v_name,
      'description', nullif(left(btrim(coalesce(o->>'description', '')), 500), ''), 'lines', v_lines, 'total', v_total);
  END LOOP;
  RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION field.estimate_json(e field.estimates)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT to_jsonb(e) - 'tenant_id' || jsonb_build_object(
    'label', 'EST-' || lpad(e.number::text, 4, '0'),
    'job_type', (SELECT name FROM field.job_types WHERE id = e.job_type_id),
    'job_number', (SELECT field.label(j.number) FROM field.jobs j WHERE j.id = e.job_id),
    'low_total', (SELECT min((x->>'total')::numeric) FROM jsonb_array_elements(e.options) x),
    'high_total', (SELECT max((x->>'total')::numeric) FROM jsonb_array_elements(e.options) x));
$$;

CREATE OR REPLACE FUNCTION field.list_estimates(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object(
    'estimates', coalesce((SELECT jsonb_agg(field.estimate_json(e) ORDER BY e.number DESC) FROM field.estimates e WHERE e.tenant_id = p_tenant), '[]'),
    'job_types', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM field.job_types WHERE tenant_id = p_tenant AND active), '[]'),
    'currency', coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant LIMIT 1), 'USD'));
END;
$$;

CREATE OR REPLACE FUNCTION field.save_estimate(p_tenant UUID, p_estimate UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  e field.estimates;
  c accounting.customers;
  v_customer UUID := nullif(p_data->>'customer_id', '')::uuid;
  v_name TEXT := btrim(coalesce(p_data->>'customer_name', ''));
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_type UUID := nullif(p_data->>'job_type_id', '')::uuid;
  v_options JSONB := field.clean_options(p_data->'options');
  v_next INT;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF p_estimate IS NOT NULL THEN
    SELECT * INTO e FROM field.estimates WHERE id = p_estimate AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Estimate not found'; END IF;
    IF e.status IN ('approved', 'declined') THEN RAISE EXCEPTION 'The customer has already answered this estimate, so it can no longer change'; END IF;
  END IF;
  IF v_customer IS NOT NULL THEN
    SELECT * INTO c FROM accounting.customers WHERE id = v_customer AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;
    v_name := coalesce(nullif(v_name, ''), c.name);
  END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Enter the customer''s name'; END IF;
  IF v_title = '' THEN RAISE EXCEPTION 'Describe the work in a few words'; END IF;
  IF v_type IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.job_types WHERE id = v_type AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Job type not found';
  END IF;

  IF p_estimate IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 6349));
    SELECT coalesce(max(number), 0) + 1 INTO v_next FROM field.estimates WHERE tenant_id = p_tenant;
    INSERT INTO field.estimates (tenant_id, number, title, customer_id, customer_name, customer_phone, customer_email, site_address,
      job_type_id, notes, currency, options, valid_until, created_by)
    VALUES (p_tenant, v_next, v_title, v_customer, v_name,
      coalesce(nullif(btrim(coalesce(p_data->>'customer_phone', '')), ''), nullif(c.phone, '')),
      coalesce(nullif(btrim(coalesce(p_data->>'customer_email', '')), ''), nullif(c.email, '')),
      coalesce(nullif(btrim(coalesce(p_data->>'site_address', '')), ''), nullif(c.address, '')),
      v_type, nullif(btrim(coalesce(p_data->>'notes', '')), ''),
      coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant LIMIT 1), 'USD'),
      v_options, nullif(p_data->>'valid_until', '')::date, auth.uid())
    RETURNING * INTO e;
  ELSE
    UPDATE field.estimates SET title = v_title, customer_id = v_customer, customer_name = v_name,
      customer_phone = nullif(btrim(coalesce(p_data->>'customer_phone', '')), ''),
      customer_email = nullif(btrim(coalesce(p_data->>'customer_email', '')), ''),
      site_address = nullif(btrim(coalesce(p_data->>'site_address', '')), ''),
      job_type_id = v_type, notes = nullif(btrim(coalesce(p_data->>'notes', '')), ''),
      options = v_options, valid_until = nullif(p_data->>'valid_until', '')::date, updated_at = now()
    WHERE id = p_estimate RETURNING * INTO e;
  END IF;
  RETURN field.estimate_json(e);
END;
$$;

CREATE OR REPLACE FUNCTION field.send_estimate(p_tenant UUID, p_estimate UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e field.estimates;
BEGIN
  PERFORM field.require_editor(p_tenant);
  UPDATE field.estimates SET status = 'sent', sent_at = coalesce(sent_at, now()), updated_at = now()
  WHERE id = p_estimate AND tenant_id = p_tenant AND status IN ('draft', 'sent') RETURNING * INTO e;
  IF NOT FOUND THEN RAISE EXCEPTION 'Estimate not found, or the customer has already answered it'; END IF;
  RETURN field.estimate_json(e);
END;
$$;

CREATE OR REPLACE FUNCTION field.delete_estimate(p_tenant UUID, p_estimate UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  DELETE FROM field.estimates WHERE id = p_estimate AND tenant_id = p_tenant AND status <> 'approved';
  IF NOT FOUND THEN RAISE EXCEPTION 'Estimate not found, or it is approved and has a job'; END IF;
  RETURN jsonb_build_object('success', true);
END;
$$;

-- Public: what the customer sees from the link
CREATE OR REPLACE FUNCTION field.estimate_by_token(p_token TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e field.estimates;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO e FROM field.estimates WHERE token = p_token AND status <> 'draft';
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF e.viewed_at IS NULL THEN
    UPDATE field.estimates SET viewed_at = now() WHERE id = e.id;
  END IF;
  RETURN jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = e.tenant_id),
    'label', 'EST-' || lpad(e.number::text, 4, '0'), 'title', e.title, 'status', e.status,
    'customer_name', e.customer_name, 'site_address', e.site_address, 'notes', e.notes,
    'currency', e.currency, 'options', e.options, 'valid_until', e.valid_until,
    'expired', e.valid_until IS NOT NULL AND e.valid_until < current_date,
    'chosen_option', e.chosen_option, 'signed_name', e.signed_name, 'decided_at', e.decided_at);
END;
$$;

-- Public: the customer picks an option and signs. This creates the field job.
CREATE OR REPLACE FUNCTION field.approve_estimate_by_token(p_token TEXT, p_option TEXT, p_name TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  e field.estimates;
  o JSONB;
  v_name TEXT := left(btrim(coalesce(p_name, '')), 200);
  v_desc TEXT;
  v_job UUID;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This estimate link is not available'; END IF;
  SELECT * INTO e FROM field.estimates WHERE token = p_token FOR UPDATE;
  IF NOT FOUND OR e.status = 'draft' THEN RAISE EXCEPTION 'This estimate link is not available'; END IF;
  IF e.status <> 'sent' THEN RAISE EXCEPTION 'This estimate has already been answered'; END IF;
  IF e.valid_until IS NOT NULL AND e.valid_until < current_date THEN
    RAISE EXCEPTION 'This estimate has expired. Please ask % for a new one', (SELECT name FROM public.tenants WHERE id = e.tenant_id);
  END IF;
  IF length(v_name) < 2 THEN RAISE EXCEPTION 'Type your full name to sign'; END IF;
  SELECT x INTO o FROM jsonb_array_elements(e.options) x WHERE x->>'key' = p_option;
  IF o IS NULL THEN RAISE EXCEPTION 'Choose one of the options'; END IF;

  v_desc := left('Approved estimate EST-' || lpad(e.number::text, 4, '0') || ' – ' || (o->>'name') || ' option, signed by ' || v_name || E'\n'
    || (SELECT string_agg('• ' || (l->>'quantity') || ' × ' || (l->>'description') || ' @ ' || (l->>'unit_price') || ' = ' || (l->>'amount'), E'\n')
        FROM jsonb_array_elements(o->'lines') l)
    || E'\nTotal: ' || (o->>'total') || ' ' || e.currency
    || coalesce(E'\n\n' || e.notes, ''), 4000);

  v_job := field.save_job_core(e.tenant_id, NULL, jsonb_build_object(
    'title', left(e.title || ' (' || (o->>'name') || ')', 200),
    'customer_id', e.customer_id, 'customer_name', e.customer_name,
    'customer_phone', e.customer_phone, 'customer_email', e.customer_email,
    'site_address', e.site_address, 'job_type_id', e.job_type_id, 'description', v_desc), 'manual');
  INSERT INTO field.job_events (tenant_id, job_id, status, note)
  VALUES (e.tenant_id, v_job, 'new', 'Customer approved estimate EST-' || lpad(e.number::text, 4, '0') || ' (' || (o->>'name') || ')');

  UPDATE field.estimates SET status = 'approved', chosen_option = p_option, signed_name = v_name, decided_at = now(),
    job_id = v_job, updated_at = now() WHERE id = e.id;
  RETURN field.estimate_by_token(p_token);
END;
$$;

CREATE OR REPLACE FUNCTION field.decline_estimate_by_token(p_token TEXT, p_reason TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This estimate link is not available'; END IF;
  UPDATE field.estimates SET status = 'declined', decided_at = now(), decline_reason = nullif(left(btrim(coalesce(p_reason, '')), 500), ''), updated_at = now()
  WHERE token = p_token AND status = 'sent';
  IF NOT FOUND THEN RAISE EXCEPTION 'This estimate has already been answered'; END IF;
  RETURN field.estimate_by_token(p_token);
END;
$$;

-- ============================================================
-- 2. Customer alerts: on my way / arrived / job done + rate us
-- ============================================================
CREATE TABLE IF NOT EXISTS field.customer_alerts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  job_id UUID NOT NULL REFERENCES field.jobs(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('on_my_way', 'arrived', 'done')),
  channel TEXT NOT NULL CHECK (channel IN ('whatsapp', 'whatsapp_link', 'email')),
  status TEXT NOT NULL CHECK (status IN ('simulated', 'opened')),
  recipient TEXT CHECK (length(recipient) <= 254),
  body TEXT NOT NULL CHECK (length(body) <= 2000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS customer_alerts_job ON field.customer_alerts (job_id, created_at DESC);
ALTER TABLE field.customer_alerts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS customer_alerts_read ON field.customer_alerts;
CREATE POLICY customer_alerts_read ON field.customer_alerts FOR SELECT TO authenticated USING (field.is_member(tenant_id));
REVOKE ALL ON field.customer_alerts FROM PUBLIC, anon;
GRANT SELECT ON field.customer_alerts TO authenticated;

CREATE OR REPLACE FUNCTION field.alert_info(p_tenant UUID, p_job UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE j field.jobs; zone TEXT;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  zone := field.zone(p_tenant);
  RETURN jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'whatsapp_mode', (SELECT mode FROM marketing.wa_connections WHERE tenant_id = p_tenant),
    'token', j.token,
    'customer_name', j.customer_name, 'phone', j.customer_phone, 'email', j.customer_email,
    'technician', (SELECT split_part(t.display_name, ' ', 1) FROM field.technicians t WHERE t.id = j.technician_id),
    'eta_time', to_char(j.eta_at AT TIME ZONE zone, 'HH24:MI'),
    'sent', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', a.kind, 'channel', a.channel, 'status', a.status, 'created_at', a.created_at) ORDER BY a.created_at DESC)
      FROM field.customer_alerts a WHERE a.job_id = j.id), '[]'));
END;
$$;

-- Records an alert. With WhatsApp connected in test mode the message is simulated (never sent);
-- otherwise the person sends it themselves from the WhatsApp link or email that opens.
CREATE OR REPLACE FUNCTION field.log_alert(p_tenant UUID, p_job UUID, p_kind TEXT, p_channel TEXT, p_body TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE j field.jobs; v_mode TEXT; v_status TEXT := 'opened'; v_to TEXT;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF p_kind NOT IN ('on_my_way', 'arrived', 'done') OR p_channel NOT IN ('whatsapp', 'whatsapp_link', 'email') THEN
    RAISE EXCEPTION 'Choose how to send the message';
  END IF;
  IF btrim(coalesce(p_body, '')) = '' THEN RAISE EXCEPTION 'Write the message first'; END IF;
  IF p_channel = 'whatsapp' THEN
    SELECT mode INTO v_mode FROM marketing.wa_connections WHERE tenant_id = p_tenant;
    IF v_mode IS DISTINCT FROM 'test' THEN
      RAISE EXCEPTION 'WhatsApp is not connected in test mode. Use the WhatsApp link instead';
    END IF;
    v_status := 'simulated';
  END IF;
  v_to := CASE WHEN p_channel = 'email' THEN j.customer_email ELSE j.customer_phone END;
  INSERT INTO field.customer_alerts (tenant_id, job_id, kind, channel, status, recipient, body, created_by)
  VALUES (p_tenant, p_job, p_kind, p_channel, v_status, v_to, left(btrim(p_body), 2000), auth.uid());
  INSERT INTO field.job_events (tenant_id, job_id, status, note)
  VALUES (p_tenant, p_job, j.status, left(CASE p_kind WHEN 'on_my_way' THEN 'On-my-way message' WHEN 'arrived' THEN 'Arrived message' ELSE 'Job done message' END
    || CASE v_status WHEN 'simulated' THEN ' simulated on WhatsApp (test mode)' WHEN 'opened' THEN ' opened in ' || CASE p_channel WHEN 'email' THEN 'email' ELSE 'WhatsApp' END END, 300));
  RETURN field.alert_info(p_tenant, p_job);
END;
$$;

-- ============================================================
-- 3. Social unified inbox
-- ============================================================
CREATE TABLE IF NOT EXISTS social.inbox_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id UUID REFERENCES social.accounts(id) ON DELETE SET NULL,
  post_id UUID REFERENCES social.posts(id) ON DELETE SET NULL,
  kind TEXT NOT NULL DEFAULT 'comment' CHECK (kind IN ('comment', 'mention', 'message', 'review')),
  author_name TEXT NOT NULL CHECK (length(btrim(author_name)) BETWEEN 1 AND 120),
  body TEXT NOT NULL CHECK (length(btrim(body)) BETWEEN 1 AND 4000),
  link_url TEXT CHECK (length(link_url) <= 1000),
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done')),
  assigned_to UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  reply_text TEXT CHECK (length(reply_text) <= 4000),
  replied_at TIMESTAMPTZ,
  replied_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  done_at TIMESTAMPTZ,
  done_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS inbox_items_tenant ON social.inbox_items (tenant_id, status, received_at DESC);
ALTER TABLE social.inbox_items ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS inbox_items_read ON social.inbox_items;
CREATE POLICY inbox_items_read ON social.inbox_items FOR SELECT TO authenticated USING (social.is_member(tenant_id));
REVOKE ALL ON social.inbox_items FROM PUBLIC, anon;
GRANT SELECT ON social.inbox_items TO authenticated;

CREATE OR REPLACE FUNCTION social.inbox_json(i social.inbox_items)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT to_jsonb(i) - 'tenant_id' || jsonb_build_object(
    'platform', a.platform, 'handle', a.handle, 'profile_url', a.profile_url,
    'post_title', (SELECT title FROM social.posts WHERE id = i.post_id))
  FROM (SELECT 1) x LEFT JOIN social.accounts a ON a.id = i.account_id;
$$;

CREATE OR REPLACE FUNCTION social.inbox(p_tenant UUID, p_filters JSONB DEFAULT '{}')
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_role TEXT := social.role_in(p_tenant);
  v_status TEXT := nullif(p_filters->>'status', '');
  v_account UUID := nullif(p_filters->>'account_id', '')::uuid;
  v_platform TEXT := nullif(p_filters->>'platform', '');
  v_assigned TEXT := nullif(p_filters->>'assigned', '');
  v_search TEXT := nullif(btrim(coalesce(p_filters->>'search', '')), '');
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'can_edit', v_role <> 'viewer',
    'items', coalesce((SELECT jsonb_agg(social.inbox_json(i) ORDER BY i.received_at DESC) FROM (
      SELECT i.* FROM social.inbox_items i LEFT JOIN social.accounts a ON a.id = i.account_id
      WHERE i.tenant_id = p_tenant
        AND (v_status IS NULL OR i.status = v_status)
        AND (v_account IS NULL OR i.account_id = v_account)
        AND (v_platform IS NULL OR a.platform = v_platform)
        AND (v_assigned IS NULL OR (v_assigned = 'me' AND i.assigned_to = auth.uid()) OR (v_assigned = 'nobody' AND i.assigned_to IS NULL))
        AND (v_search IS NULL OR i.body ILIKE '%' || v_search || '%' OR i.author_name ILIKE '%' || v_search || '%')
      ORDER BY i.received_at DESC LIMIT 300) i), '[]'),
    'counts', jsonb_build_object(
      'open', (SELECT count(*) FROM social.inbox_items WHERE tenant_id = p_tenant AND status = 'open'),
      'mine', (SELECT count(*) FROM social.inbox_items WHERE tenant_id = p_tenant AND status = 'open' AND assigned_to = auth.uid()),
      'unassigned', (SELECT count(*) FROM social.inbox_items WHERE tenant_id = p_tenant AND status = 'open' AND assigned_to IS NULL)),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'platform', platform, 'handle', handle, 'profile_url', profile_url) ORDER BY platform, handle)
      FROM social.accounts WHERE tenant_id = p_tenant AND is_active), '[]'),
    'posts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'title', title) ORDER BY posted_at DESC NULLS LAST)
      FROM (SELECT id, title, posted_at FROM social.posts WHERE tenant_id = p_tenant AND status = 'posted' ORDER BY posted_at DESC NULLS LAST LIMIT 50) p), '[]'),
    'members', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id,
        'name', coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), nullif(u.raw_user_meta_data->>'name', ''), split_part(u.email, '@', 1))) ORDER BY u.email)
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant AND m.role <> 'viewer'), '[]'),
    'me', auth.uid());
END;
$$;

CREATE OR REPLACE FUNCTION social.save_inbox_item(p_tenant UUID, p_item UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  i social.inbox_items;
  v_account UUID := nullif(p_data->>'account_id', '')::uuid;
  v_post UUID := nullif(p_data->>'post_id', '')::uuid;
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'comment');
  v_author TEXT := left(btrim(coalesce(p_data->>'author_name', '')), 120);
  v_body TEXT := btrim(coalesce(p_data->>'body', ''));
  v_link TEXT := nullif(btrim(coalesce(p_data->>'link_url', '')), '');
BEGIN
  PERFORM social.require_editor(p_tenant);
  IF v_account IS NOT NULL AND NOT EXISTS (SELECT 1 FROM social.accounts WHERE id = v_account AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Account not found';
  END IF;
  IF v_post IS NOT NULL AND NOT EXISTS (SELECT 1 FROM social.posts WHERE id = v_post AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Post not found';
  END IF;
  IF v_kind NOT IN ('comment', 'mention', 'message', 'review') THEN RAISE EXCEPTION 'Choose what kind of message this is'; END IF;
  IF v_author = '' THEN RAISE EXCEPTION 'Enter who wrote it'; END IF;
  IF v_body = '' THEN RAISE EXCEPTION 'Paste what they wrote'; END IF;
  IF length(v_body) > 4000 THEN RAISE EXCEPTION 'That is too long to keep. Shorten it a little'; END IF;
  IF v_link IS NOT NULL AND v_link !~* '^https?://' THEN RAISE EXCEPTION 'The link must start with https://'; END IF;
  IF p_item IS NULL THEN
    INSERT INTO social.inbox_items (tenant_id, account_id, post_id, kind, author_name, body, link_url, received_at, created_by)
    VALUES (p_tenant, v_account, v_post, v_kind, v_author, v_body, v_link, coalesce(nullif(p_data->>'received_at', '')::timestamptz, now()), auth.uid())
    RETURNING * INTO i;
  ELSE
    UPDATE social.inbox_items SET account_id = v_account, post_id = v_post, kind = v_kind, author_name = v_author, body = v_body, link_url = v_link
    WHERE id = p_item AND tenant_id = p_tenant RETURNING * INTO i;
    IF NOT FOUND THEN RAISE EXCEPTION 'Message not found'; END IF;
  END IF;
  RETURN social.inbox_json(i);
END;
$$;

CREATE OR REPLACE FUNCTION social.inbox_update(p_tenant UUID, p_item UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i social.inbox_items; v_to UUID;
BEGIN
  PERFORM social.require_editor(p_tenant);
  SELECT * INTO i FROM social.inbox_items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Message not found'; END IF;
  IF p_data ? 'assigned_to' THEN
    v_to := nullif(p_data->>'assigned_to', '')::uuid;
    IF v_to IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_to) THEN
      RAISE EXCEPTION 'That person is not in this company';
    END IF;
    i.assigned_to := v_to;
  END IF;
  IF p_data ? 'done' THEN
    IF (p_data->>'done')::boolean THEN
      i.status := 'done'; i.done_at := now(); i.done_by := auth.uid();
    ELSE
      i.status := 'open'; i.done_at := NULL; i.done_by := NULL;
    END IF;
  END IF;
  IF p_data ? 'reply_text' THEN
    i.reply_text := nullif(left(btrim(coalesce(p_data->>'reply_text', '')), 4000), '');
    i.replied_at := CASE WHEN i.reply_text IS NULL THEN NULL ELSE now() END;
    i.replied_by := CASE WHEN i.reply_text IS NULL THEN NULL ELSE auth.uid() END;
  END IF;
  UPDATE social.inbox_items SET assigned_to = i.assigned_to, status = i.status, done_at = i.done_at, done_by = i.done_by,
    reply_text = i.reply_text, replied_at = i.replied_at, replied_by = i.replied_by
  WHERE id = p_item RETURNING * INTO i;
  RETURN social.inbox_json(i);
END;
$$;

CREATE OR REPLACE FUNCTION social.delete_inbox_item(p_tenant UUID, p_item UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM social.require_editor(p_tenant);
  DELETE FROM social.inbox_items WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Message not found'; END IF;
  RETURN jsonb_build_object('success', true);
END;
$$;

-- ============================================================
-- 4. Team chat huddles (Jitsi rooms)
-- ============================================================
CREATE TABLE IF NOT EXISTS discuss.huddles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id UUID NOT NULL REFERENCES discuss.channels(id) ON DELETE CASCADE,
  message_id BIGINT REFERENCES discuss.messages(id) ON DELETE SET NULL,
  room TEXT NOT NULL,
  started_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  ended_at TIMESTAMPTZ,
  ended_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  seen JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(seen) = 'object'),
  peak INT NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS huddles_channel ON discuss.huddles (channel_id, started_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS huddles_one_live ON discuss.huddles (channel_id) WHERE ended_at IS NULL;
ALTER TABLE discuss.huddles ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discuss.huddles FROM PUBLIC, anon, authenticated;

-- People count as in the huddle while their page pinged in the last 90 seconds
CREATE OR REPLACE FUNCTION discuss.huddle_json(h discuss.huddles)
RETURNS JSONB LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT jsonb_build_object('id', h.id, 'channel_id', h.channel_id, 'message_id', h.message_id,
    'url', 'https://meet.jit.si/' || h.room, 'started_by', h.started_by, 'started_at', h.started_at,
    'ended_at', h.ended_at, 'ended_by', h.ended_by, 'peak', h.peak,
    'participants', coalesce((SELECT jsonb_agg(k) FROM jsonb_each_text(h.seen) s(k, v)
      WHERE h.ended_at IS NULL AND v::timestamptz > now() - interval '90 seconds'), '[]'));
$$;

CREATE OR REPLACE FUNCTION discuss.channel_huddles(p_tenant UUID, p_channel UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_channel discuss.channels := discuss.my_channel(p_tenant, p_channel);
BEGIN
  -- A huddle nobody has been in for 30 minutes is closed on its own
  UPDATE discuss.huddles SET ended_at = now()
  WHERE channel_id = v_channel.id AND ended_at IS NULL AND started_at < now() - interval '30 minutes'
    AND NOT EXISTS (SELECT 1 FROM jsonb_each_text(seen) s(k, v) WHERE v::timestamptz > now() - interval '30 minutes');
  RETURN coalesce((SELECT jsonb_agg(discuss.huddle_json(h) ORDER BY h.started_at DESC)
    FROM (SELECT * FROM discuss.huddles WHERE channel_id = v_channel.id ORDER BY started_at DESC LIMIT 50) h), '[]');
END;
$$;

CREATE OR REPLACE FUNCTION discuss.start_huddle(p_tenant UUID, p_channel UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID := discuss.require_user();
  v_channel discuss.channels := discuss.my_channel(p_tenant, p_channel);
  h discuss.huddles;
  v_message JSONB;
BEGIN
  IF v_channel.archived_at IS NOT NULL THEN RAISE EXCEPTION 'This conversation is archived'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(v_channel.id::text, 149));
  SELECT * INTO h FROM discuss.huddles WHERE channel_id = v_channel.id AND ended_at IS NULL;
  IF FOUND THEN RETURN discuss.huddle_json(h); END IF;
  v_message := discuss.post_message(p_tenant, v_channel.id, 'Huddle started — join', NULL, '[]'::jsonb, NULL);
  INSERT INTO discuss.huddles (tenant_id, channel_id, message_id, room, started_by, seen, peak)
  VALUES (p_tenant, v_channel.id, (v_message->>'id')::bigint,
    'getly-huddle-' || replace(gen_random_uuid()::text, '-', ''), v_user, jsonb_build_object(v_user::text, now()), 1)
  RETURNING * INTO h;
  RETURN discuss.huddle_json(h);
END;
$$;

-- p_here true while someone is in the huddle (called every 30s), false when they leave
CREATE OR REPLACE FUNCTION discuss.huddle_ping(p_tenant UUID, p_huddle UUID, p_here BOOLEAN)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_user UUID := discuss.require_user(); h discuss.huddles;
BEGIN
  SELECT * INTO h FROM discuss.huddles WHERE id = p_huddle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That huddle wasn''t found'; END IF;
  PERFORM discuss.my_channel(p_tenant, h.channel_id);
  IF h.ended_at IS NOT NULL THEN RETURN discuss.huddle_json(h); END IF;
  UPDATE discuss.huddles SET seen = CASE WHEN p_here THEN seen || jsonb_build_object(v_user::text, now()) ELSE seen - v_user::text END
  WHERE id = p_huddle RETURNING * INTO h;
  UPDATE discuss.huddles SET peak = greatest(peak, jsonb_array_length(discuss.huddle_json(h)->'participants')) WHERE id = p_huddle RETURNING * INTO h;
  RETURN discuss.huddle_json(h);
END;
$$;

CREATE OR REPLACE FUNCTION discuss.end_huddle(p_tenant UUID, p_huddle UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_user UUID := discuss.require_user(); h discuss.huddles;
BEGIN
  SELECT * INTO h FROM discuss.huddles WHERE id = p_huddle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That huddle wasn''t found'; END IF;
  PERFORM discuss.my_channel(p_tenant, h.channel_id);
  IF h.ended_at IS NULL THEN
    UPDATE discuss.huddles SET ended_at = now(), ended_by = v_user, seen = '{}' WHERE id = p_huddle RETURNING * INTO h;
  END IF;
  RETURN discuss.huddle_json(h);
END;
$$;

-- ============================================================
-- Grants
-- ============================================================
DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'field.clean_options(jsonb)', 'field.estimate_json(field.estimates)', 'field.list_estimates(uuid)', 'field.save_estimate(uuid,uuid,jsonb)',
    'field.send_estimate(uuid,uuid)', 'field.delete_estimate(uuid,uuid)', 'field.estimate_by_token(text)',
    'field.approve_estimate_by_token(text,text,text)', 'field.decline_estimate_by_token(text,text)',
    'field.alert_info(uuid,uuid)', 'field.log_alert(uuid,uuid,text,text,text)',
    'social.inbox_json(social.inbox_items)', 'social.inbox(uuid,jsonb)', 'social.save_inbox_item(uuid,uuid,jsonb)',
    'social.inbox_update(uuid,uuid,jsonb)', 'social.delete_inbox_item(uuid,uuid)',
    'discuss.huddle_json(discuss.huddles)', 'discuss.channel_huddles(uuid,uuid)', 'discuss.start_huddle(uuid,uuid)',
    'discuss.huddle_ping(uuid,uuid,boolean)', 'discuss.end_huddle(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  -- The customer's estimate page is public (the 64-character token is the key)
  GRANT EXECUTE ON FUNCTION field.estimate_by_token(text) TO anon;
  GRANT EXECUTE ON FUNCTION field.approve_estimate_by_token(text,text,text) TO anon;
  GRANT EXECUTE ON FUNCTION field.decline_estimate_by_token(text,text) TO anon;
  REVOKE EXECUTE ON FUNCTION field.clean_options(jsonb), field.estimate_json(field.estimates), social.inbox_json(social.inbox_items), discuss.huddle_json(discuss.huddles) FROM authenticated;
END $$;

NOTIFY pgrst, 'reload schema';
