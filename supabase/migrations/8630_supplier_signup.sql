-- 8630 Supplier self-registration. A company sends a supplier a link (or puts one open link on its website);
-- the supplier fills in company, tax, bank and insurance details themselves. Each form lands on the
-- existing supplier onboarding checklist (8180), where staff still check every step, bank details by a
-- second person, before approving. Nothing the supplier types is trusted until someone ticks it.

-- Links: one per invited supplier (tied to an onboarding, one supplier) or open (anyone with it can apply)
CREATE TABLE IF NOT EXISTS analytics.vob8180_links (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  onboarding_id uuid REFERENCES analytics.vob8180_onboarding(id) ON DELETE CASCADE,
  token_hash    text NOT NULL UNIQUE,
  label         text NOT NULL DEFAULT '' CHECK (length(label) <= 120),
  expires_at    timestamptz NOT NULL,
  revoked_at    timestamptz,
  created_by    uuid,
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS vob8180_links_tenant ON analytics.vob8180_links (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS vob8180_links_onboarding ON analytics.vob8180_links (onboarding_id);

-- What the supplier sent, one form per onboarding
CREATE TABLE IF NOT EXISTS analytics.vob8180_forms (
  onboarding_id uuid PRIMARY KEY REFERENCES analytics.vob8180_onboarding(id) ON DELETE CASCADE,
  tenant_id     uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  link_id       uuid REFERENCES analytics.vob8180_links(id) ON DELETE SET NULL,
  data          jsonb NOT NULL,
  submissions   int NOT NULL DEFAULT 1,
  submitted_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS vob8180_forms_link ON analytics.vob8180_forms (link_id, submitted_at);

-- Only reachable through the functions below
ALTER TABLE analytics.vob8180_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE analytics.vob8180_forms ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON analytics.vob8180_links, analytics.vob8180_forms FROM anon, authenticated;

CREATE OR REPLACE FUNCTION analytics.vob8180_hash(p_token text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex')
$$;

-- The checklist steps, shared by staff-started and supplier-started onboardings
CREATE OR REPLACE FUNCTION analytics.vob8180_add_steps(p_tenant uuid, p_id uuid, p_handles_data boolean)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  INSERT INTO analytics.vob8180_steps (tenant_id, onboarding_id, position, step_key, label, help, required)
  SELECT p_tenant, p_id, x.pos, x.k, x.l, x.h, x.req FROM (VALUES
    (1, 'details', 'Company details collected', 'Legal name, address, registration number and a named contact.', true),
    (2, 'tax', 'Tax number checked', 'VAT or tax number matches the legal name, checked on the official register where there is one.', true),
    (3, 'bank', 'Bank details checked by a second person', 'Call the supplier on a number you already had, not one from the email. Must be ticked by someone other than the person who started this.', true),
    (4, 'contract', 'Contract or terms signed', 'Price, payment terms and notice period agreed in writing.', true),
    (5, 'insurance', 'Insurance certificate on file', 'Public liability or professional cover, with its expiry date noted.', false),
    (6, 'security', 'Security review done', 'They will see or hold your customer or staff data, so run a review under Governance, Supplier security.', coalesce(p_handles_data, false))
  ) AS x(pos, k, l, h, req)
$$;
REVOKE ALL ON FUNCTION analytics.vob8180_add_steps(uuid, uuid, boolean) FROM PUBLIC, anon, authenticated;

-- Same behaviour as before, steps now come from vob8180_add_steps
CREATE OR REPLACE FUNCTION analytics.vob8180_start(p_tenant uuid, p_name text, p_email text, p_handles_data boolean, p_vendor uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid; v_uid uuid := (SELECT auth.uid());
BEGIN
  PERFORM analytics.vob8180_require(p_tenant, true);
  IF coalesce(btrim(p_name), '') = '' THEN RAISE EXCEPTION 'Give the supplier a name' USING errcode = '22023'; END IF;
  IF p_vendor IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.vendors v WHERE v.id = p_vendor AND v.tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That supplier is not in this company' USING errcode = '22023';
  END IF;
  INSERT INTO analytics.vob8180_onboarding (tenant_id, vendor_id, name, contact_email, handles_data, created_by)
  VALUES (p_tenant, p_vendor, left(btrim(p_name), 200), left(coalesce(btrim(p_email), ''), 200), coalesce(p_handles_data, false), v_uid)
  RETURNING id INTO v_id;
  PERFORM analytics.vob8180_add_steps(p_tenant, v_id, p_handles_data);
  RETURN v_id;
END $$;

-- Make a link. With p_onboarding it is for that one supplier; without, it is an open "apply to supply us" link.
-- Returns the link token once; only its hash is kept.
CREATE OR REPLACE FUNCTION analytics.vob8180_link_create(p_tenant uuid, p_onboarding uuid, p_label text, p_days int)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_token text := encode(extensions.gen_random_bytes(24), 'hex');
  v_days int := coalesce(p_days, 30);
  o analytics.vob8180_onboarding;
  v_id uuid;
BEGIN
  PERFORM analytics.vob8180_require(p_tenant, true);
  IF v_days NOT BETWEEN 1 AND 365 THEN RAISE EXCEPTION 'A link lasts between 1 and 365 days' USING errcode = '22023'; END IF;
  IF p_onboarding IS NOT NULL THEN
    SELECT * INTO o FROM analytics.vob8180_onboarding WHERE id = p_onboarding AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Onboarding not found' USING errcode = 'P0002'; END IF;
    IF o.status <> 'in_progress' THEN RAISE EXCEPTION 'This onboarding is already decided' USING errcode = '22023'; END IF;
    -- one live link per supplier: a new one replaces the old
    UPDATE analytics.vob8180_links SET revoked_at = now() WHERE onboarding_id = p_onboarding AND revoked_at IS NULL;
  ELSIF (SELECT count(*) FROM analytics.vob8180_links WHERE tenant_id = p_tenant AND onboarding_id IS NULL
         AND revoked_at IS NULL AND expires_at > now()) >= 10 THEN
    RAISE EXCEPTION 'Up to 10 open links at a time. Turn one off first.' USING errcode = '22023';
  END IF;
  INSERT INTO analytics.vob8180_links (tenant_id, onboarding_id, token_hash, label, expires_at, created_by)
  VALUES (p_tenant, p_onboarding, analytics.vob8180_hash(v_token),
          left(coalesce(nullif(btrim(p_label), ''), CASE WHEN p_onboarding IS NULL THEN 'Open link' ELSE o.name END), 120),
          now() + make_interval(days => v_days), (SELECT auth.uid()))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'token', v_token);
END $$;

CREATE OR REPLACE FUNCTION analytics.vob8180_link_revoke(p_tenant uuid, p_link uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM analytics.vob8180_require(p_tenant, true);
  UPDATE analytics.vob8180_links SET revoked_at = now() WHERE id = p_link AND tenant_id = p_tenant AND revoked_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Link not found or already off' USING errcode = 'P0002'; END IF;
END $$;

-- Create the supplier record from what they sent, and link it
CREATE OR REPLACE FUNCTION analytics.vob8180_make_vendor(p_tenant uuid, p_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE o analytics.vob8180_onboarding; f analytics.vob8180_forms; v_id uuid; d jsonb;
BEGIN
  PERFORM analytics.vob8180_require(p_tenant, true);
  SELECT * INTO o FROM analytics.vob8180_onboarding WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Onboarding not found' USING errcode = 'P0002'; END IF;
  IF o.vendor_id IS NOT NULL THEN RAISE EXCEPTION 'Already linked to a supplier record' USING errcode = '22023'; END IF;
  SELECT * INTO f FROM analytics.vob8180_forms WHERE onboarding_id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'The supplier hasn''t sent their form yet' USING errcode = '22023'; END IF;
  d := f.data;
  INSERT INTO accounting.vendors (tenant_id, name, email, phone, address, tax_number)
  VALUES (p_tenant, coalesce(nullif(d->>'trading_name', ''), d->>'legal_name'), nullif(d->>'email', ''), nullif(d->>'phone', ''),
          concat_ws(', ', nullif(d->>'address', ''), nullif(d->>'country', '')), nullif(d->>'tax_number', ''))
  RETURNING id INTO v_id;
  UPDATE analytics.vob8180_onboarding SET vendor_id = v_id WHERE id = p_id;
  RETURN v_id;
END $$;

-- Staff view, as before plus the supplier's form, its link, and the company's open links.
-- Bank details are shown only to people who can manage onboarding.
CREATE OR REPLACE FUNCTION analytics.vob8180_view(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r text := analytics.vob8180_require(p_tenant, false); v_manage boolean := r IN ('owner', 'admin', 'accountant');
BEGIN
  RETURN jsonb_build_object(
    'can_manage', v_manage,
    'me', (SELECT auth.uid()),
    'onboardings', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'id', o.id, 'name', o.name, 'contact_email', o.contact_email, 'handles_data', o.handles_data, 'status', o.status,
        'vendor_id', o.vendor_id, 'vendor_name', v.name, 'decision_note', o.decision_note, 'decided_at', o.decided_at,
        'created_at', o.created_at, 'created_by', o.created_by,
        'created_by_name', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = o.created_by),
        'steps', (SELECT coalesce(jsonb_agg(jsonb_build_object(
            'id', s.id, 'key', s.step_key, 'label', s.label, 'help', s.help, 'required', s.required, 'done', s.done,
            'done_at', s.done_at, 'note', s.note,
            'done_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = s.done_by))
          ORDER BY s.position), '[]'::jsonb) FROM analytics.vob8180_steps s WHERE s.onboarding_id = o.id),
        'form', (SELECT jsonb_build_object(
            'data', CASE WHEN v_manage THEN f.data
                         ELSE f.data - ARRAY['bank_name', 'account_name', 'account_number', 'bank_code'] END,
            'submitted_at', f.submitted_at, 'submissions', f.submissions, 'by_link', f.link_id IS NOT NULL)
          FROM analytics.vob8180_forms f WHERE f.onboarding_id = o.id),
        'link', CASE WHEN v_manage THEN (SELECT jsonb_build_object('id', l.id, 'expires_at', l.expires_at, 'created_at', l.created_at)
          FROM analytics.vob8180_links l WHERE l.onboarding_id = o.id AND l.revoked_at IS NULL AND l.expires_at > now()
          ORDER BY l.created_at DESC LIMIT 1) END
      ) ORDER BY (o.status = 'in_progress') DESC, o.created_at DESC)
      FROM (SELECT * FROM analytics.vob8180_onboarding x WHERE x.tenant_id = p_tenant ORDER BY x.created_at DESC LIMIT 300) o
      LEFT JOIN accounting.vendors v ON v.id = o.vendor_id AND v.tenant_id = p_tenant), '[]'::jsonb),
    'open_links', CASE WHEN v_manage THEN coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', l.id, 'label', l.label, 'expires_at', l.expires_at, 'created_at', l.created_at,
          'forms', (SELECT count(*) FROM analytics.vob8180_forms f WHERE f.link_id = l.id)) ORDER BY l.created_at DESC)
      FROM analytics.vob8180_links l WHERE l.tenant_id = p_tenant AND l.onboarding_id IS NULL
        AND l.revoked_at IS NULL AND l.expires_at > now()), '[]'::jsonb) ELSE '[]'::jsonb END,
    'suppliers', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name) ORDER BY v.name)
      FROM (SELECT x.id, x.name FROM accounting.vendors x WHERE x.tenant_id = p_tenant ORDER BY x.name LIMIT 1000) v), '[]'::jsonb));
END $$;

-- Public: what the supplier sees before filling in
CREATE OR REPLACE FUNCTION accounting.supplier_signup_info(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE l analytics.vob8180_links; o analytics.vob8180_onboarding; f analytics.vob8180_forms;
BEGIN
  IF length(coalesce(p_token, '')) <> 48 THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  SELECT * INTO l FROM analytics.vob8180_links WHERE token_hash = analytics.vob8180_hash(p_token);
  IF NOT FOUND OR l.revoked_at IS NOT NULL OR l.expires_at <= now() THEN
    RAISE EXCEPTION 'This link has expired or been turned off. Ask the company for a new one.';
  END IF;
  IF l.onboarding_id IS NOT NULL THEN
    SELECT * INTO o FROM analytics.vob8180_onboarding WHERE id = l.onboarding_id;
    SELECT * INTO f FROM analytics.vob8180_forms WHERE onboarding_id = l.onboarding_id;
  END IF;
  RETURN jsonb_build_object(
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = l.tenant_id),
    'invited', l.onboarding_id IS NOT NULL,
    'name', o.name,
    'email', nullif(o.contact_email, ''),
    'decided', coalesce(o.status, 'in_progress') <> 'in_progress',
    'sent_at', f.submitted_at);
END $$;

-- Public: the supplier sends the form
CREATE OR REPLACE FUNCTION accounting.supplier_signup_submit(p_token text, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  l analytics.vob8180_links; o analytics.vob8180_onboarding;
  v_id uuid; d jsonb; v_email text; v_old jsonb;
  t text;
  k text;
BEGIN
  IF length(coalesce(p_token, '')) <> 48 THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  SELECT * INTO l FROM analytics.vob8180_links WHERE token_hash = analytics.vob8180_hash(p_token) FOR UPDATE;
  IF NOT FOUND OR l.revoked_at IS NOT NULL OR l.expires_at <= now() THEN
    RAISE EXCEPTION 'This link has expired or been turned off. Ask the company for a new one.';
  END IF;
  IF jsonb_typeof(coalesce(p_data, 'null'::jsonb)) <> 'object' THEN RAISE EXCEPTION 'Fill in the form'; END IF;

  -- Keep only known fields, trimmed and capped
  d := '{}'::jsonb;
  FOREACH k IN ARRAY ARRAY['legal_name', 'trading_name', 'registration_number', 'tax_number', 'address', 'country',
      'contact_name', 'email', 'phone', 'website', 'bank_name', 'account_name', 'account_number', 'bank_code',
      'payment_terms', 'insurer', 'insurance_expiry', 'notes'] LOOP
    t := nullif(btrim(coalesce(p_data->>k, '')), '');
    IF t IS NOT NULL THEN d := d || jsonb_build_object(k, left(t, CASE WHEN k IN ('address', 'notes') THEN 1000 ELSE 200 END)); END IF;
  END LOOP;
  d := d || jsonb_build_object('handles_data', coalesce((p_data->>'handles_data')::boolean, false));

  IF d->>'legal_name' IS NULL THEN RAISE EXCEPTION 'Enter your company''s legal name'; END IF;
  IF d->>'address' IS NULL THEN RAISE EXCEPTION 'Enter your company address'; END IF;
  IF d->>'contact_name' IS NULL THEN RAISE EXCEPTION 'Enter a contact name'; END IF;
  v_email := lower(coalesce(d->>'email', ''));
  IF v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  d := jsonb_set(d, '{email}', to_jsonb(v_email));
  IF d->>'account_number' IS NULL THEN RAISE EXCEPTION 'Enter your bank account number or IBAN'; END IF;
  IF d ? 'insurance_expiry' AND (d->>'insurance_expiry') !~ '^\d{4}-\d{2}-\d{2}$' THEN RAISE EXCEPTION 'Enter the insurance expiry as a date'; END IF;
  IF coalesce((p_data->>'confirm')::boolean, false) IS NOT TRUE THEN RAISE EXCEPTION 'Confirm the details are correct'; END IF;

  IF l.onboarding_id IS NOT NULL THEN
    -- Invited supplier: fill in, or correct until staff have started checking bank details
    SELECT * INTO o FROM analytics.vob8180_onboarding WHERE id = l.onboarding_id FOR UPDATE;
    IF o.status <> 'in_progress' THEN RAISE EXCEPTION 'Your application has already been decided. Contact the company directly.'; END IF;
    SELECT data INTO v_old FROM analytics.vob8180_forms WHERE onboarding_id = o.id;
    IF v_old IS NOT NULL AND EXISTS (SELECT 1 FROM analytics.vob8180_steps WHERE onboarding_id = o.id AND step_key = 'bank' AND done)
       AND (v_old->>'account_number', v_old->>'bank_code', v_old->>'account_name') IS DISTINCT FROM (d->>'account_number', d->>'bank_code', d->>'account_name') THEN
      RAISE EXCEPTION 'Your bank details have already been checked. To change them, contact the company directly.';
    END IF;
    IF (SELECT submissions FROM analytics.vob8180_forms WHERE onboarding_id = o.id) >= 10 THEN
      RAISE EXCEPTION 'This form has been sent too many times. Contact the company directly.';
    END IF;
    INSERT INTO analytics.vob8180_forms (onboarding_id, tenant_id, link_id, data)
    VALUES (o.id, o.tenant_id, l.id, d)
    ON CONFLICT (onboarding_id) DO UPDATE SET data = excluded.data, link_id = excluded.link_id,
      submissions = analytics.vob8180_forms.submissions + 1, submitted_at = now();
    UPDATE analytics.vob8180_onboarding SET contact_email = CASE WHEN contact_email = '' THEN v_email ELSE contact_email END,
      handles_data = handles_data OR (d->>'handles_data')::boolean WHERE id = o.id;
    IF (d->>'handles_data')::boolean THEN
      UPDATE analytics.vob8180_steps SET required = true WHERE onboarding_id = o.id AND step_key = 'security';
    END IF;
    v_id := o.id;
  ELSE
    -- Open link: a new onboarding per supplier, with limits against floods
    IF (SELECT count(*) FROM analytics.vob8180_forms WHERE link_id = l.id AND submitted_at > now() - interval '1 day') >= 25 THEN
      RAISE EXCEPTION 'Too many applications today. Try again tomorrow.';
    END IF;
    IF EXISTS (SELECT 1 FROM analytics.vob8180_onboarding x WHERE x.tenant_id = l.tenant_id AND x.status = 'in_progress'
               AND lower(x.contact_email) = v_email) THEN
      RAISE EXCEPTION 'An application with this email is already being reviewed.';
    END IF;
    INSERT INTO analytics.vob8180_onboarding (tenant_id, name, contact_email, handles_data, created_by)
    VALUES (l.tenant_id, left(coalesce(d->>'trading_name', d->>'legal_name'), 200), v_email, (d->>'handles_data')::boolean, l.created_by)
    RETURNING id INTO v_id;
    PERFORM analytics.vob8180_add_steps(l.tenant_id, v_id, (d->>'handles_data')::boolean);
    INSERT INTO analytics.vob8180_forms (onboarding_id, tenant_id, link_id, data) VALUES (v_id, l.tenant_id, l.id, d);
  END IF;

  RETURN jsonb_build_object('ok', true, 'company', (SELECT t2.name FROM public.tenants t2 WHERE t2.id = l.tenant_id));
END $$;

REVOKE ALL ON FUNCTION analytics.vob8180_hash(text), analytics.vob8180_link_create(uuid, uuid, text, int),
  analytics.vob8180_link_revoke(uuid, uuid), analytics.vob8180_make_vendor(uuid, uuid),
  accounting.supplier_signup_info(text), accounting.supplier_signup_submit(text, jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION analytics.vob8180_hash(text), analytics.vob8180_link_create(uuid, uuid, text, int),
  analytics.vob8180_link_revoke(uuid, uuid), analytics.vob8180_make_vendor(uuid, uuid) FROM anon;
GRANT EXECUTE ON FUNCTION analytics.vob8180_link_create(uuid, uuid, text, int), analytics.vob8180_link_revoke(uuid, uuid),
  analytics.vob8180_make_vendor(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.supplier_signup_info(text), accounting.supplier_signup_submit(text, jsonb) TO anon, authenticated;
