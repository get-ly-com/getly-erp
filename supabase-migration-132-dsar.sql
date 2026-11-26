-- 132: Privacy requests (data subject requests) in Governance
-- People ask to see, delete, correct, move, object to or restrict use of their data (GDPR, Saudi PDPL, UAE PDPL, CCPA).
-- Each request gets a number, a deadline worked out from the law, one optional extension, a status and a full log.
-- dsar_find_person searches the ERP by email (and exact name) and says where this person's data lives.
-- Note: an unrelated, empty grc.privacy_requests table already existed (no functions use it), so this uses grc.dsar_* names and leaves it alone.

CREATE TABLE grc.dsar_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  person_name TEXT NOT NULL,
  person_email TEXT NOT NULL DEFAULT '',
  request_type TEXT NOT NULL CHECK (request_type IN ('access', 'deletion', 'correction', 'portability', 'objection', 'restriction')),
  law TEXT NOT NULL CHECK (law IN ('gdpr', 'ksa_pdpl', 'uae_pdpl', 'ccpa', 'other')),
  details TEXT NOT NULL DEFAULT '',
  received_on DATE NOT NULL,
  due_on DATE NOT NULL,
  extended_days INT NOT NULL DEFAULT 0,
  extension_reason TEXT,
  extended_at TIMESTAMPTZ,
  status TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'verifying', 'in_progress', 'completed', 'refused')),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  response_note TEXT NOT NULL DEFAULT '',
  completed_on DATE,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE INDEX dsar_requests_due ON grc.dsar_requests (tenant_id, status, due_on);

CREATE TABLE grc.dsar_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  request_id UUID NOT NULL REFERENCES grc.dsar_requests(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  by_user UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX dsar_events_request ON grc.dsar_events (request_id, at);

ALTER TABLE grc.dsar_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE grc.dsar_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.dsar_requests FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON grc.dsar_events FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
REVOKE ALL ON grc.dsar_requests, grc.dsar_events FROM PUBLIC, anon;
GRANT SELECT ON grc.dsar_requests, grc.dsar_events TO authenticated;

-- Days to answer, and how long one extension can add
CREATE FUNCTION grc.dsar_days(p_law TEXT, p_extension BOOLEAN)
RETURNS INT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p_extension
    THEN CASE p_law WHEN 'gdpr' THEN 60 WHEN 'ccpa' THEN 45 ELSE 30 END
    ELSE CASE p_law WHEN 'ccpa' THEN 45 ELSE 30 END END;
$$;

CREATE FUNCTION grc.dsar_log(p_tenant UUID, p_request UUID, p_kind TEXT, p_note TEXT)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO grc.dsar_events (tenant_id, request_id, kind, note, by_user) VALUES (p_tenant, p_request, p_kind, left(coalesce(p_note, ''), 2000), auth.uid());
$$;

CREATE FUNCTION grc.dsar_list(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'requests', coalesce((
      SELECT json_agg(json_build_object(
        'id', r.id, 'number', r.number, 'person_name', r.person_name, 'person_email', r.person_email, 'request_type', r.request_type,
        'law', r.law, 'details', r.details, 'received_on', r.received_on, 'due_on', r.due_on, 'extended_days', r.extended_days,
        'extension_reason', r.extension_reason, 'status', r.status, 'owner_id', r.owner_id, 'owner', grc.person_name(r.owner_id),
        'response_note', r.response_note, 'completed_on', r.completed_on, 'created_at', r.created_at)
        ORDER BY (r.status IN ('completed', 'refused')), r.due_on, r.number)
      FROM grc.dsar_requests r WHERE r.tenant_id = p_tenant), '[]'::json),
    'people', grc.people(p_tenant),
    'can_manage', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')));
END;
$$;

CREATE FUNCTION grc.save_dsar(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'person_name', ''));
  v_email TEXT := lower(btrim(coalesce(p_data->>'person_email', '')));
  v_type TEXT := coalesce(nullif(p_data->>'request_type', ''), 'access');
  v_law TEXT := coalesce(nullif(p_data->>'law', ''), 'gdpr');
  v_received DATE := coalesce(grc.date_or_null(p_data->>'received_on'), current_date);
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_ext INT;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Add the person''s name'; END IF;
  IF v_email <> '' AND v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'That email doesn''t look right'; END IF;
  IF v_type NOT IN ('access', 'deletion', 'correction', 'portability', 'objection', 'restriction') THEN RAISE EXCEPTION 'Choose what they are asking for'; END IF;
  IF v_law NOT IN ('gdpr', 'ksa_pdpl', 'uae_pdpl', 'ccpa', 'other') THEN RAISE EXCEPTION 'Choose which law applies'; END IF;
  IF v_received > current_date THEN RAISE EXCEPTION 'The received date can''t be in the future'; END IF;
  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('grc.dsar_requests:' || p_tenant::text));
    INSERT INTO grc.dsar_requests (tenant_id, number, person_name, person_email, request_type, law, details, received_on, due_on, owner_id, created_by)
    VALUES (p_tenant, (SELECT coalesce(max(number), 0) + 1 FROM grc.dsar_requests WHERE tenant_id = p_tenant),
      v_name, v_email, v_type, v_law, left(coalesce(p_data->>'details', ''), 4000), v_received,
      v_received + grc.dsar_days(v_law, false), coalesce(v_owner, auth.uid()), auth.uid())
    RETURNING id INTO v_id;
    PERFORM grc.dsar_log(p_tenant, v_id, 'created', format('Logged, due %s', to_char(v_received + grc.dsar_days(v_law, false), 'Mon DD, YYYY')));
  ELSE
    SELECT extended_days INTO v_ext FROM grc.dsar_requests WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    UPDATE grc.dsar_requests SET person_name = v_name, person_email = v_email, request_type = v_type, law = v_law,
      details = left(coalesce(p_data->>'details', ''), 4000), received_on = v_received,
      due_on = v_received + grc.dsar_days(v_law, false) + v_ext, owner_id = v_owner, updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
    PERFORM grc.dsar_log(p_tenant, v_id, 'edited', 'Details changed');
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.set_dsar_status(p_tenant UUID, p_id UUID, p_status TEXT, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_old TEXT;
  v_note TEXT := btrim(coalesce(p_note, ''));
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_status NOT IN ('new', 'verifying', 'in_progress', 'completed', 'refused') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  SELECT status INTO v_old FROM grc.dsar_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_status IN ('completed', 'refused') AND v_note = '' THEN
    RAISE EXCEPTION 'Say what you sent them, or why you refused. Regulators ask.';
  END IF;
  UPDATE grc.dsar_requests SET status = p_status,
    response_note = CASE WHEN p_status IN ('completed', 'refused') THEN left(v_note, 4000) ELSE response_note END,
    completed_on = CASE WHEN p_status IN ('completed', 'refused') THEN current_date ELSE NULL END,
    updated_at = now()
  WHERE id = p_id;
  PERFORM grc.dsar_log(p_tenant, p_id, 'status', format('%s to %s%s', v_old, p_status, CASE WHEN v_note <> '' THEN ': ' || v_note ELSE '' END));
END;
$$;

CREATE FUNCTION grc.extend_dsar(p_tenant UUID, p_id UUID, p_reason TEXT)
RETURNS DATE
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r grc.dsar_requests;
  v_reason TEXT := btrim(coalesce(p_reason, ''));
  v_days INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO r FROM grc.dsar_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.extended_days > 0 THEN RAISE EXCEPTION 'This request has already been extended once'; END IF;
  IF r.status IN ('completed', 'refused') THEN RAISE EXCEPTION 'This request is already closed'; END IF;
  IF length(v_reason) < 5 THEN RAISE EXCEPTION 'Say why you need more time. You must tell the person too.'; END IF;
  v_days := grc.dsar_days(r.law, true);
  UPDATE grc.dsar_requests SET extended_days = v_days, extension_reason = left(v_reason, 1000), extended_at = now(),
    due_on = due_on + v_days, updated_at = now() WHERE id = p_id;
  PERFORM grc.dsar_log(p_tenant, p_id, 'extended', format('Extended by %s days to %s: %s', v_days, to_char(r.due_on + v_days, 'Mon DD, YYYY'), v_reason));
  RETURN r.due_on + v_days;
END;
$$;

CREATE FUNCTION grc.add_dsar_note(p_tenant UUID, p_id UUID, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Write a note first'; END IF;
  IF NOT EXISTS (SELECT 1 FROM grc.dsar_requests WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM grc.dsar_log(p_tenant, p_id, 'note', btrim(p_note));
  UPDATE grc.dsar_requests SET updated_at = now() WHERE id = p_id;
END;
$$;

-- Where does this person's data live? Matches the email exactly (any case), and the full name exactly when given.
CREATE FUNCTION grc.dsar_find_person(p_tenant UUID, p_email TEXT, p_name TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  e TEXT := nullif(lower(btrim(coalesce(p_email, ''))), '');
  n TEXT := CASE WHEN length(btrim(coalesce(p_name, ''))) >= 3 THEN lower(btrim(p_name)) END;
  v JSONB := '[]'::jsonb;
  c INT;
  items JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF e IS NULL AND n IS NULL THEN RAISE EXCEPTION 'Add an email or a full name to search'; END IF;

  -- CRM contacts
  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', x.name, 'sub', x.email, 'href', '/saas/crm/contact/' || x.id)) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM crm.contacts t
      WHERE t.tenant_id = p_tenant AND (lower(t.email) = e OR lower(btrim(t.name)) = n)) x;
  v := v || jsonb_build_object('area', 'CRM contacts', 'count', c, 'href', '/saas/crm/contacts', 'items', items);

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', x.name, 'sub', x.status, 'href', '/saas/crm/lead/' || x.id)) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM crm.leads t
      WHERE t.tenant_id = p_tenant AND (lower(t.email) = e OR lower(btrim(t.name)) = n)) x;
  v := v || jsonb_build_object('area', 'CRM leads', 'count', c, 'href', '/saas/crm/leads', 'items', items);

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', x.name, 'sub', x.email, 'href', '/saas/accounting/customers')) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM accounting.customers t
      WHERE t.tenant_id = p_tenant AND (lower(t.email) = e OR lower(btrim(t.name)) = n)) x;
  v := v || jsonb_build_object('area', 'Customers', 'count', c, 'href', '/saas/accounting/customers', 'items', items);

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', 'Invoice ' || x.invoice_number, 'sub', x.status, 'href', '/saas/accounting/invoice/' || x.id)) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM accounting.invoices t
      WHERE t.tenant_id = p_tenant AND (lower(t.customer_email) = e OR lower(btrim(t.customer_name)) = n)) x;
  v := v || jsonb_build_object('area', 'Invoices', 'count', c, 'href', '/saas/accounting', 'items', items,
    'keep', 'Invoices are usually kept for tax law even after a deletion request.');

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', '#' || x.number || ' ' || x.subject, 'sub', x.status, 'href', '/saas/chat/tickets?id=' || x.id)) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM chat.tickets t
      WHERE t.tenant_id = p_tenant AND (lower(t.customer_email) = e OR lower(btrim(t.customer_name)) = n)) x;
  v := v || jsonb_build_object('area', 'Support tickets', 'count', c, 'href', '/saas/chat/tickets', 'items', items);

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', coalesce(nullif(x.visitor_name, ''), 'Chat'), 'sub', to_char(x.created_at, 'Mon DD, YYYY'), 'href', '/saas/chat')) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM chat.conversations t
      WHERE t.tenant_id = p_tenant AND (lower(t.visitor_email) = e OR lower(btrim(t.visitor_name)) = n)) x;
  v := v || jsonb_build_object('area', 'Chat conversations', 'count', c, 'href', '/saas/chat', 'items', items);

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', coalesce(nullif(x.name, ''), x.email, 'Member'), 'sub', l.name, 'href', '/saas/marketing/audience')) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM marketing.list_members t
      WHERE t.tenant_id = p_tenant AND (lower(t.email) = e OR lower(btrim(t.name)) = n)) x
      LEFT JOIN marketing.lists l ON l.id = x.list_id;
  v := v || jsonb_build_object('area', 'Marketing lists', 'count', c, 'href', '/saas/marketing/audience', 'items', items);

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', coalesce(nullif(x.subject, ''), x.channel), 'sub', x.status, 'href', '/saas/marketing')) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM marketing.sends t
      WHERE t.tenant_id = p_tenant AND (lower(t.address) = e OR lower(btrim(t.name)) = n)) x;
  v := v || jsonb_build_object('area', 'Marketing messages sent', 'count', c, 'href', '/saas/marketing', 'items', items);

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', x.channel || ': ' || x.status, 'sub', x.address, 'href', '/saas/marketing/audience')) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM marketing.consents t
      WHERE t.tenant_id = p_tenant AND (lower(t.address) = e OR lower(btrim(t.name)) = n)) x;
  v := v || jsonb_build_object('area', 'Marketing consent', 'count', c, 'href', '/saas/marketing/audience', 'items', items);

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', to_char(x.starts_at, 'Mon DD, YYYY'), 'sub', x.status, 'href', '/saas/scheduler')) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.starts_at DESC) rn FROM scheduler.bookings t
      WHERE t.tenant_id = p_tenant AND (lower(t.customer_email) = e OR lower(btrim(t.customer_name)) = n)) x;
  v := v || jsonb_build_object('area', 'Bookings', 'count', c, 'href', '/saas/scheduler', 'items', items);

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', 'Order ' || x.number, 'sub', x.status, 'href', '/saas/shop/orders?id=' || x.id)) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM commerce.orders t
      WHERE t.tenant_id = p_tenant AND (lower(t.email) = e OR lower(btrim(t.customer_name)) = n)) x;
  v := v || jsonb_build_object('area', 'Shop orders', 'count', c, 'href', '/saas/shop/orders', 'items', items);

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', x.first_name || ' ' || x.last_name, 'sub', x.job_title, 'href', '/saas/hr/employee/' || x.id)) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM hr.employees t
      WHERE t.tenant_id = p_tenant AND (lower(t.email) = e OR lower(btrim(t.first_name || ' ' || t.last_name)) = n)) x;
  v := v || jsonb_build_object('area', 'Employees', 'count', c, 'href', '/saas/hr', 'items', items,
    'keep', 'Employment records often have to be kept by labour law.');

  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('label', x.full_name, 'sub', x.stage, 'href', '/saas/hr/recruitment/' || x.job_id)) FILTER (WHERE x.rn <= 5), '[]')
    INTO c, items FROM (SELECT t.*, row_number() OVER (ORDER BY t.created_at DESC) rn FROM hr.applicants t
      WHERE t.tenant_id = p_tenant AND (lower(t.email) = e OR lower(btrim(t.full_name)) = n)) x;
  v := v || jsonb_build_object('area', 'Job applicants', 'count', c, 'href', '/saas/hr/recruitment', 'items', items);

  RETURN json_build_object('areas', v, 'total', (SELECT coalesce(sum((a->>'count')::int), 0) FROM jsonb_array_elements(v) a));
END;
$$;

CREATE FUNCTION grc.dsar_detail(p_tenant UUID, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r grc.dsar_requests;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM grc.dsar_requests WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'events', coalesce((SELECT json_agg(json_build_object('id', ev.id, 'kind', ev.kind, 'note', ev.note, 'by', grc.person_name(ev.by_user), 'at', ev.at) ORDER BY ev.at DESC)
      FROM grc.dsar_events ev WHERE ev.request_id = p_id), '[]'::json),
    'found', grc.dsar_find_person(p_tenant, r.person_email, r.person_name));
END;
$$;

REVOKE ALL ON FUNCTION grc.dsar_days(TEXT, BOOLEAN), grc.dsar_log(UUID, UUID, TEXT, TEXT), grc.dsar_list(UUID),
  grc.save_dsar(UUID, UUID, JSONB), grc.set_dsar_status(UUID, UUID, TEXT, TEXT), grc.extend_dsar(UUID, UUID, TEXT),
  grc.add_dsar_note(UUID, UUID, TEXT), grc.dsar_find_person(UUID, TEXT, TEXT), grc.dsar_detail(UUID, UUID)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION grc.dsar_list(UUID), grc.save_dsar(UUID, UUID, JSONB), grc.set_dsar_status(UUID, UUID, TEXT, TEXT),
  grc.extend_dsar(UUID, UUID, TEXT), grc.add_dsar_note(UUID, UUID, TEXT), grc.dsar_find_person(UUID, TEXT, TEXT),
  grc.dsar_detail(UUID, UUID)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
