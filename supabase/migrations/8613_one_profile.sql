-- 8613 One profile per person (rules only, no AI).
-- The same person can be an email contact, an SMS/WhatsApp contact, a CRM lead or contact, a customer and a website
-- visitor. This adds a side layer that says "these records are the same person". It never merges, edits or deletes
-- the source rows: it only writes to marketing.identities / identity_links / identity_matches.
-- Match rules (full confidence): same email (lower case, trimmed), same phone (digits only, leading 00 -> +),
-- a website visitor already tied to a CRM contact by crm.track_identify, and the email/phone on CRM contacts,
-- CRM leads and customers. Same name + same company is only a "possible same person" for a manager to confirm.
-- OFF by default per company. When on, contact limits (6960) count all addresses of one person together.

-- ───────────────────────── Normalising ─────────────────────────

CREATE OR REPLACE FUNCTION marketing.person_email(p TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = ''
AS $$
  SELECT CASE WHEN position('@' IN btrim(coalesce(p, ''))) > 1 THEN left(lower(btrim(p)), 254) END;
$$;

CREATE OR REPLACE FUNCTION marketing.person_phone(p TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = ''
AS $$
  SELECT CASE WHEN length(d) BETWEEN 7 AND 15 THEN '+' || d END
  FROM (SELECT regexp_replace(regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g'), '^00', '') AS d) x;
$$;
GRANT EXECUTE ON FUNCTION marketing.person_email(TEXT), marketing.person_phone(TEXT) TO authenticated;

-- ───────────────────────── Tables ─────────────────────────

CREATE TABLE IF NOT EXISTS marketing.identity_settings (
  tenant_id   UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled     BOOLEAN NOT NULL DEFAULT false,
  last_run_at TIMESTAMPTZ,
  last_result JSONB,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE marketing.identity_settings ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS marketing.identities (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  display_name TEXT CHECK (length(display_name) <= 200),
  company      TEXT CHECK (length(company) <= 200),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_identities_tenant ON marketing.identities (tenant_id, created_at);
CREATE INDEX IF NOT EXISTS idx_identities_name ON marketing.identities (tenant_id, lower(display_name), lower(company))
  WHERE company IS NOT NULL;
ALTER TABLE marketing.identities ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS marketing.identity_links (
  id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  identity_id UUID NOT NULL REFERENCES marketing.identities(id) ON DELETE CASCADE,
  kind        TEXT NOT NULL CHECK (kind IN ('email', 'phone', 'crm_contact', 'crm_lead', 'visitor', 'customer')),
  value       TEXT NOT NULL CHECK (length(value) BETWEEN 1 AND 254),
  source      TEXT NOT NULL CHECK (length(source) <= 60),
  confidence  SMALLINT NOT NULL DEFAULT 100 CHECK (confidence BETWEEN 0 AND 100),
  pinned      BOOLEAN NOT NULL DEFAULT false,   -- set by unlink: the daily run won't fold it back in
  linked_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  linked_by   UUID,
  UNIQUE (tenant_id, kind, value)
);
CREATE INDEX IF NOT EXISTS idx_identity_links_identity ON marketing.identity_links (identity_id);
ALTER TABLE marketing.identity_links ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS marketing.identity_matches (
  id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  identity_a  UUID NOT NULL REFERENCES marketing.identities(id) ON DELETE CASCADE,
  identity_b  UUID NOT NULL REFERENCES marketing.identities(id) ON DELETE CASCADE,
  reason      TEXT NOT NULL CHECK (length(reason) <= 200),
  confidence  SMALLINT NOT NULL DEFAULT 60 CHECK (confidence BETWEEN 0 AND 99),
  status      TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'rejected')),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  decided_by  UUID,
  decided_at  TIMESTAMPTZ,
  CHECK (identity_a < identity_b),
  UNIQUE (tenant_id, identity_a, identity_b)
);
CREATE INDEX IF NOT EXISTS idx_identity_matches_pending ON marketing.identity_matches (tenant_id, created_at DESC) WHERE status = 'pending';
ALTER TABLE marketing.identity_matches ENABLE ROW LEVEL SECURITY;

-- Phone lookups on the message queues by normalised number (contact limits across one person)
CREATE INDEX IF NOT EXISTS idx_sms_messages_person_phone ON marketing.sms_messages (tenant_id, marketing.person_phone(phone), created_at DESC);
CREATE INDEX IF NOT EXISTS idx_wa_messages_person_phone ON marketing.wa_messages (tenant_id, marketing.person_phone(phone), created_at DESC);

-- ───────────────────────── Internal helpers ─────────────────────────

CREATE OR REPLACE FUNCTION marketing.identity_enabled(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM marketing.identity_settings WHERE tenant_id = p_tenant AND enabled);
$$;
REVOKE ALL ON FUNCTION marketing.identity_enabled(UUID) FROM PUBLIC, anon, authenticated;

-- The person behind an email, phone or CRM contact (no access check: callers check first)
CREATE OR REPLACE FUNCTION marketing.identity_find(p_tenant UUID, p_email TEXT, p_phone TEXT, p_contact UUID)
RETURNS UUID
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT l.identity_id FROM marketing.identity_links l
  WHERE l.tenant_id = p_tenant AND (
       (l.kind = 'email' AND l.value = marketing.person_email(p_email))
    OR (l.kind = 'phone' AND l.value = marketing.person_phone(p_phone))
    OR (l.kind = 'crm_contact' AND l.value = p_contact::text))
  ORDER BY CASE l.kind WHEN 'email' THEN 1 WHEN 'phone' THEN 2 ELSE 3 END
  LIMIT 1;
$$;
REVOKE ALL ON FUNCTION marketing.identity_find(UUID, TEXT, TEXT, UUID) FROM PUBLIC, anon, authenticated;

-- Fold one person into another (our own layer only; source records are untouched)
CREATE OR REPLACE FUNCTION marketing.identity_merge(p_tenant UUID, p_keep UUID, p_drop UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d marketing.identities;
BEGIN
  IF p_keep = p_drop THEN RETURN; END IF;
  SELECT * INTO d FROM marketing.identities WHERE id = p_drop AND tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN; END IF;
  UPDATE marketing.identity_links SET identity_id = p_keep WHERE tenant_id = p_tenant AND identity_id = p_drop;
  UPDATE marketing.identities SET display_name = coalesce(display_name, d.display_name),
    company = coalesce(company, d.company), updated_at = now()
  WHERE id = p_keep AND tenant_id = p_tenant;
  DELETE FROM marketing.identities WHERE id = p_drop AND tenant_id = p_tenant;  -- its matches go with it
END;
$$;
REVOKE ALL ON FUNCTION marketing.identity_merge(UUID, UUID, UUID) FROM PUBLIC, anon, authenticated;

-- ───────────────────────── Refresh (daily, bounded) ─────────────────────────

-- Links up to 5,000 not-yet-linked records per run, then lists possible same people (same name + same company).
CREATE OR REPLACE FUNCTION marketing.identity_refresh(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c_cap CONSTANT INT := 5000;
  c_match_cap CONSTANT INT := 200;
  r RECORD;
  v_ids UUID[];
  v_target UUID;
  v_drop UUID;
  v_records INT := 0;
  v_new INT := 0;
  v_merged INT := 0;
  v_matches INT := 0;
BEGIN
  FOR r IN
    SELECT x.* FROM (
      SELECT 1 AS ord, 'crm_contact'::text AS kind, c.id::text AS ref, 'CRM contact'::text AS source,
        marketing.person_email(c.email) AS email, marketing.person_phone(c.phone) AS phone, NULL::text AS contact_ref,
        nullif(btrim(c.name), '') AS name, nullif(btrim(co.name), '') AS company
      FROM crm.contacts c LEFT JOIN crm.companies co ON co.id = c.company_id AND co.tenant_id = c.tenant_id
      WHERE c.tenant_id = p_tenant
      UNION ALL
      SELECT 2, 'crm_lead', l.id::text, 'CRM lead', marketing.person_email(l.email), marketing.person_phone(l.phone),
        l.converted_contact_id::text, nullif(btrim(l.name), ''), nullif(btrim(l.company_name), '')
      FROM crm.leads l WHERE l.tenant_id = p_tenant
      UNION ALL
      SELECT 3, 'customer', cu.id::text, 'Customer', marketing.person_email(cu.email), marketing.person_phone(cu.phone),
        NULL, nullif(btrim(cu.name), ''), NULL
      FROM accounting.customers cu WHERE cu.tenant_id = p_tenant
      UNION ALL
      SELECT 4, 'visitor', v.visitor_id, 'Website', NULL, NULL, v.contact_id::text, NULL, NULL
      FROM crm.track_visitors v WHERE v.tenant_id = p_tenant AND v.contact_id IS NOT NULL
      UNION ALL
      SELECT 5, CASE WHEN k.channel = 'email' THEN 'email' ELSE 'phone' END,
        CASE WHEN k.channel = 'email' THEN marketing.person_email(k.address) ELSE marketing.person_phone(k.address) END,
        CASE WHEN k.channel = 'email' THEN 'Email list' ELSE 'SMS list' END,
        CASE WHEN k.channel = 'email' THEN marketing.person_email(k.address) END,
        CASE WHEN k.channel <> 'email' THEN marketing.person_phone(k.address) END,
        NULL, nullif(btrim(k.name), ''), NULL
      FROM marketing.consents k WHERE k.tenant_id = p_tenant
      UNION ALL
      SELECT 6, 'phone', marketing.person_phone(s.phone), 'SMS list', NULL, marketing.person_phone(s.phone), NULL, nullif(btrim(s.name), ''), NULL
      FROM marketing.sms_consents s WHERE s.tenant_id = p_tenant
      UNION ALL
      SELECT 7, 'phone', marketing.person_phone(w.phone), 'WhatsApp list', NULL, marketing.person_phone(w.phone), NULL, nullif(btrim(w.name), ''), NULL
      FROM marketing.wa_consents w WHERE w.tenant_id = p_tenant
    ) x
    WHERE x.ref IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM marketing.identity_links il WHERE il.tenant_id = p_tenant AND il.kind = x.kind AND il.value = x.ref)
    ORDER BY x.ord
    LIMIT c_cap
  LOOP
    v_records := v_records + 1;
    -- Every person this record points at, oldest first; people with an unlinked (pinned) record are never folded in
    SELECT array_agg(i.id ORDER BY (EXISTS (SELECT 1 FROM marketing.identity_links p WHERE p.identity_id = i.id AND p.pinned)), i.created_at, i.id)
    INTO v_ids
    FROM marketing.identities i
    WHERE i.tenant_id = p_tenant AND i.id IN (
      SELECT l.identity_id FROM marketing.identity_links l
      WHERE l.tenant_id = p_tenant AND (
           (l.kind = r.kind AND l.value = r.ref)
        OR (r.email IS NOT NULL AND l.kind = 'email' AND l.value = r.email)
        OR (r.phone IS NOT NULL AND l.kind = 'phone' AND l.value = r.phone)
        OR (r.contact_ref IS NOT NULL AND l.kind = 'crm_contact' AND l.value = r.contact_ref)));

    IF v_ids IS NULL THEN
      INSERT INTO marketing.identities (tenant_id, display_name, company)
      VALUES (p_tenant, left(r.name, 200), left(r.company, 200)) RETURNING id INTO v_target;
      v_new := v_new + 1;
    ELSE
      v_target := v_ids[1];
      FOREACH v_drop IN ARRAY v_ids[2:] LOOP
        IF NOT EXISTS (SELECT 1 FROM marketing.identity_links p WHERE p.identity_id = v_drop AND p.pinned)
           AND NOT EXISTS (SELECT 1 FROM marketing.identity_links p WHERE p.identity_id = v_target AND p.pinned) THEN
          PERFORM marketing.identity_merge(p_tenant, v_target, v_drop);
          v_merged := v_merged + 1;
        END IF;
      END LOOP;
      UPDATE marketing.identities SET display_name = coalesce(display_name, left(r.name, 200)),
        company = coalesce(company, left(r.company, 200)), updated_at = now()
      WHERE id = v_target AND (display_name IS NULL OR company IS NULL) AND (r.name IS NOT NULL OR r.company IS NOT NULL);
    END IF;

    INSERT INTO marketing.identity_links (tenant_id, identity_id, kind, value, source)
    SELECT p_tenant, v_target, k.kind, k.value, r.source
    FROM (VALUES (r.kind, r.ref), ('email', r.email), ('phone', r.phone), ('crm_contact', r.contact_ref)) k(kind, value)
    WHERE k.value IS NOT NULL
    ON CONFLICT (tenant_id, kind, value) DO NOTHING;
  END LOOP;

  -- Possible same person: same name and same company, different people, never decided before
  INSERT INTO marketing.identity_matches (tenant_id, identity_a, identity_b, reason)
  SELECT p_tenant, a.id, b.id, left('Same name and company: ' || a.display_name || ', ' || a.company, 200)
  FROM marketing.identities a
  JOIN marketing.identities b ON b.tenant_id = a.tenant_id AND a.id < b.id
    AND lower(b.display_name) = lower(a.display_name) AND lower(b.company) = lower(a.company)
  WHERE a.tenant_id = p_tenant AND a.company IS NOT NULL AND a.display_name IS NOT NULL
  LIMIT c_match_cap
  ON CONFLICT (tenant_id, identity_a, identity_b) DO NOTHING;
  GET DIAGNOSTICS v_matches = ROW_COUNT;

  UPDATE marketing.identity_settings SET last_run_at = now(),
    last_result = jsonb_build_object('records', v_records, 'new_people', v_new, 'joined', v_merged, 'possible', v_matches, 'more', v_records >= c_cap)
  WHERE tenant_id = p_tenant;
  RETURN json_build_object('records', v_records, 'new_people', v_new, 'joined', v_merged, 'possible', v_matches, 'more', v_records >= c_cap);
END;
$$;
REVOKE ALL ON FUNCTION marketing.identity_refresh(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.identity_tick()
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t UUID;
BEGIN
  FOR t IN SELECT tenant_id FROM marketing.identity_settings WHERE enabled LOOP
    BEGIN
      PERFORM marketing.identity_refresh(t);
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'identity_refresh % failed: %', t, SQLERRM;
    END;
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION marketing.identity_tick() FROM PUBLIC, anon, authenticated;

-- ───────────────────────── Contact limits across one person (replaces 6960) ─────────────────────────

-- Same signature and grants as 6960. When one profile per person is OFF for the company, the count is exactly the
-- 6960 count. When ON and the address belongs to a known person, it counts every email, phone, CRM contact and lead
-- of that person.
CREATE OR REPLACE FUNCTION marketing.messages_to_person(p_tenant UUID, p_email TEXT, p_phone TEXT, p_contact UUID, p_since TIMESTAMPTZ)
RETURNS INT
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_emails TEXT[];
  v_phones TEXT[];
  v_contacts UUID[];
  v_leads UUID[];
BEGIN
  IF marketing.identity_enabled(p_tenant) THEN
    v_id := marketing.identity_find(p_tenant, p_email, p_phone, p_contact);
  END IF;

  IF v_id IS NULL THEN
    -- Unchanged 6960 count
    RETURN (
      (SELECT count(*) FROM marketing.sends s
        WHERE s.tenant_id = p_tenant AND s.created_at >= p_since
          AND s.kind IN ('campaign', 'journey') AND s.status NOT IN ('failed', 'bounced', 'skipped', 'cancelled')
          AND ((p_email IS NOT NULL AND lower(s.address) = p_email)
            OR (p_phone IS NOT NULL AND s.channel = 'sms' AND s.address = p_phone)
            OR (p_contact IS NOT NULL AND s.contact_id = p_contact)))
      + (SELECT count(*) FROM marketing.sms_messages m
        WHERE m.tenant_id = p_tenant AND m.created_at >= p_since AND m.campaign_id IS NOT NULL
          AND m.status NOT IN ('failed', 'skipped') AND p_phone IS NOT NULL AND m.phone = p_phone)
      + (SELECT count(*) FROM marketing.wa_messages w
        WHERE w.tenant_id = p_tenant AND w.created_at >= p_since AND w.campaign_id IS NOT NULL
          AND w.status NOT IN ('failed', 'skipped')
          AND ((p_phone IS NOT NULL AND w.phone = p_phone) OR (p_contact IS NOT NULL AND w.contact_id = p_contact)))
    )::int;
  END IF;

  SELECT array_agg(l.value) FILTER (WHERE l.kind = 'email'),
         array_agg(l.value) FILTER (WHERE l.kind = 'phone'),
         array_agg(l.value::uuid) FILTER (WHERE l.kind = 'crm_contact'),
         array_agg(l.value::uuid) FILTER (WHERE l.kind = 'crm_lead')
  INTO v_emails, v_phones, v_contacts, v_leads
  FROM marketing.identity_links l WHERE l.tenant_id = p_tenant AND l.identity_id = v_id;
  -- The address being sent to always counts, even if it is written differently from the stored link
  v_emails := array_remove(coalesce(v_emails, '{}') || p_email, NULL);
  v_phones := array_remove(coalesce(v_phones, '{}') || marketing.person_phone(p_phone), NULL);
  v_contacts := array_remove(coalesce(v_contacts, '{}') || p_contact, NULL);
  v_leads := coalesce(v_leads, '{}');

  RETURN (
    (SELECT count(*) FROM marketing.sends s
      WHERE s.tenant_id = p_tenant AND s.created_at >= p_since
        AND s.kind IN ('campaign', 'journey') AND s.status NOT IN ('failed', 'bounced', 'skipped', 'cancelled')
        AND (lower(s.address) = ANY (v_emails)
          OR (s.channel = 'sms' AND (s.address = p_phone OR marketing.person_phone(s.address) = ANY (v_phones)))
          OR s.contact_id = ANY (v_contacts)
          OR s.lead_id = ANY (v_leads)))
    + (SELECT count(*) FROM marketing.sms_messages m
      WHERE m.tenant_id = p_tenant AND m.created_at >= p_since AND m.campaign_id IS NOT NULL
        AND m.status NOT IN ('failed', 'skipped')
        AND (m.phone = p_phone OR marketing.person_phone(m.phone) = ANY (v_phones)))
    + (SELECT count(*) FROM marketing.wa_messages w
      WHERE w.tenant_id = p_tenant AND w.created_at >= p_since AND w.campaign_id IS NOT NULL
        AND w.status NOT IN ('failed', 'skipped')
        AND (w.phone = p_phone OR marketing.person_phone(w.phone) = ANY (v_phones) OR w.contact_id = ANY (v_contacts)))
  )::int;
END;
$$;
REVOKE ALL ON FUNCTION marketing.messages_to_person(UUID, TEXT, TEXT, UUID, TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;

-- ───────────────────────── Screen RPCs ─────────────────────────

-- Which person is this email or phone? NULL when unknown or switched off.
CREATE OR REPLACE FUNCTION marketing.person_of(p_tenant UUID, p_email TEXT, p_phone TEXT)
RETURNS UUID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN marketing.identity_find(p_tenant, p_email, p_phone, NULL);
END;
$$;
REVOKE ALL ON FUNCTION marketing.person_of(UUID, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.person_of(UUID, TEXT, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.people_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s marketing.identity_settings;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM marketing.identity_settings WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'enabled', coalesce(s.enabled, false), 'last_run_at', s.last_run_at, 'last_result', s.last_result,
    'stats', json_build_object(
      'people', (SELECT count(*) FROM marketing.identities WHERE tenant_id = p_tenant),
      'joined', (SELECT count(*) FROM (SELECT 1 FROM marketing.identity_links WHERE tenant_id = p_tenant
                   GROUP BY identity_id HAVING count(DISTINCT kind) > 1) j),
      'links', (SELECT count(*) FROM marketing.identity_links WHERE tenant_id = p_tenant),
      'possible', (SELECT count(*) FROM marketing.identity_matches WHERE tenant_id = p_tenant AND status = 'pending')),
    'matches', (SELECT coalesce(json_agg(x ORDER BY x.created_at DESC), '[]'::json) FROM (
        SELECT mt.id, mt.reason, mt.confidence, mt.created_at,
          json_build_object('id', a.id, 'name', a.display_name, 'company', a.company,
            'links', (SELECT coalesce(json_agg(json_build_object('kind', l.kind, 'value', l.value, 'source', l.source)), '[]'::json)
                      FROM marketing.identity_links l WHERE l.identity_id = a.id AND l.kind IN ('email', 'phone'))) AS a,
          json_build_object('id', b.id, 'name', b.display_name, 'company', b.company,
            'links', (SELECT coalesce(json_agg(json_build_object('kind', l.kind, 'value', l.value, 'source', l.source)), '[]'::json)
                      FROM marketing.identity_links l WHERE l.identity_id = b.id AND l.kind IN ('email', 'phone'))) AS b
        FROM marketing.identity_matches mt
        JOIN marketing.identities a ON a.id = mt.identity_a
        JOIN marketing.identities b ON b.id = mt.identity_b
        WHERE mt.tenant_id = p_tenant AND mt.status = 'pending'
        ORDER BY mt.created_at DESC LIMIT 50) x),
    'can_manage', marketing.caller_manages(p_tenant));
END;
$$;
REVOKE ALL ON FUNCTION marketing.people_overview(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.people_overview(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.people_search(p_tenant UUID, p_q TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_q TEXT := left(btrim(coalesce(p_q, '')), 100);
  v_like TEXT;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(v_q) < 2 THEN RETURN '[]'::json; END IF;
  v_like := '%' || replace(replace(replace(lower(v_q), '\', '\\'), '%', '\%'), '_', '\_') || '%';
  RETURN (SELECT coalesce(json_agg(x), '[]'::json) FROM (
    SELECT i.id, i.display_name AS name, i.company,
      (SELECT count(*) FROM marketing.identity_links l WHERE l.identity_id = i.id) AS links,
      (SELECT string_agg(l.value, ', ' ORDER BY l.kind) FROM marketing.identity_links l
        WHERE l.identity_id = i.id AND l.kind IN ('email', 'phone')) AS addresses
    FROM marketing.identities i
    WHERE i.tenant_id = p_tenant AND (
         lower(i.display_name) LIKE v_like OR lower(i.company) LIKE v_like
      OR EXISTS (SELECT 1 FROM marketing.identity_links l WHERE l.identity_id = i.id AND l.kind IN ('email', 'phone')
                   AND (l.value LIKE v_like OR l.value = marketing.person_phone(v_q))))
    ORDER BY i.display_name NULLS LAST LIMIT 30) x);
END;
$$;
REVOKE ALL ON FUNCTION marketing.people_search(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.people_search(UUID, TEXT) TO authenticated;

-- Everything known about one person across marketing, CRM, website and invoices (newest 100 of each)
CREATE OR REPLACE FUNCTION marketing.person_profile(p_tenant UUID, p_identity UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  i marketing.identities;
  v_emails TEXT[];
  v_phones TEXT[];
  v_contacts UUID[];
  v_leads UUID[];
  v_customers UUID[];
  v_visitors TEXT[];
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO i FROM marketing.identities WHERE id = p_identity AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;

  SELECT coalesce(array_agg(l.value) FILTER (WHERE l.kind = 'email'), '{}'),
         coalesce(array_agg(l.value) FILTER (WHERE l.kind = 'phone'), '{}'),
         coalesce(array_agg(l.value::uuid) FILTER (WHERE l.kind = 'crm_contact'), '{}'),
         coalesce(array_agg(l.value::uuid) FILTER (WHERE l.kind = 'crm_lead'), '{}'),
         coalesce(array_agg(l.value::uuid) FILTER (WHERE l.kind = 'customer'), '{}'),
         coalesce(array_agg(l.value) FILTER (WHERE l.kind = 'visitor'), '{}')
  INTO v_emails, v_phones, v_contacts, v_leads, v_customers, v_visitors
  FROM marketing.identity_links l WHERE l.tenant_id = p_tenant AND l.identity_id = p_identity;

  RETURN json_build_object(
    'person', json_build_object('id', i.id, 'name', i.display_name, 'company', i.company, 'created_at', i.created_at),
    'links', (SELECT coalesce(json_agg(json_build_object('id', l.id, 'kind', l.kind, 'value', l.value, 'source', l.source,
                'confidence', l.confidence, 'pinned', l.pinned, 'linked_at', l.linked_at,
                'label', CASE l.kind
                  WHEN 'crm_contact' THEN (SELECT c.name FROM crm.contacts c WHERE c.tenant_id = p_tenant AND c.id::text = l.value)
                  WHEN 'crm_lead' THEN (SELECT x.name FROM crm.leads x WHERE x.tenant_id = p_tenant AND x.id::text = l.value)
                  WHEN 'customer' THEN (SELECT cu.name FROM accounting.customers cu WHERE cu.tenant_id = p_tenant AND cu.id::text = l.value)
                  ELSE l.value END) ORDER BY l.kind, l.linked_at), '[]'::json)
              FROM marketing.identity_links l WHERE l.tenant_id = p_tenant AND l.identity_id = p_identity),
    'timeline', (SELECT coalesce(json_agg(t ORDER BY t.at DESC), '[]'::json) FROM (
        (SELECT s.created_at AS at, 'message'::text AS type, s.channel AS channel,
           coalesce(s.subject, c.name, initcap(s.kind)) AS title, s.status AS detail, s.address AS address
         FROM marketing.sends s LEFT JOIN marketing.campaigns c ON c.id = s.campaign_id
         WHERE s.tenant_id = p_tenant AND (lower(s.address) = ANY (v_emails)
           OR (s.channel = 'sms' AND marketing.person_phone(s.address) = ANY (v_phones))
           OR s.contact_id = ANY (v_contacts) OR s.lead_id = ANY (v_leads))
         ORDER BY s.created_at DESC LIMIT 100)
        UNION ALL
        (SELECT m.created_at, 'message', 'sms', coalesce(c.name, 'SMS'), m.status, m.phone
         FROM marketing.sms_messages m LEFT JOIN marketing.campaigns c ON c.id = m.campaign_id
         WHERE m.tenant_id = p_tenant AND marketing.person_phone(m.phone) = ANY (v_phones)
         ORDER BY m.created_at DESC LIMIT 100)
        UNION ALL
        (SELECT w.created_at, 'message', 'whatsapp', coalesce(c.name, 'WhatsApp'), w.status, w.phone
         FROM marketing.wa_messages w LEFT JOIN marketing.campaigns c ON c.id = w.campaign_id
         WHERE w.tenant_id = p_tenant AND (marketing.person_phone(w.phone) = ANY (v_phones) OR w.contact_id = ANY (v_contacts))
         ORDER BY w.created_at DESC LIMIT 100)
        UNION ALL
        (SELECT k.at, 'click', s.channel, left(k.url, 200), coalesce(s.subject, ''), s.address
         FROM marketing.clicks k JOIN marketing.sends s ON s.id = k.send_id AND s.tenant_id = k.tenant_id
         WHERE k.tenant_id = p_tenant AND (lower(s.address) = ANY (v_emails) OR s.contact_id = ANY (v_contacts) OR s.lead_id = ANY (v_leads))
         ORDER BY k.at DESC LIMIT 100)
        UNION ALL
        (SELECT pv.viewed_at, 'visit', 'web', coalesce(nullif(pv.title, ''), left(pv.url, 200)), left(pv.url, 200), pv.visitor_id
         FROM crm.page_views pv WHERE pv.tenant_id = p_tenant AND pv.visitor_id = ANY (v_visitors)
         ORDER BY pv.viewed_at DESC LIMIT 100)
        UNION ALL
        (SELECT l.created_at AT TIME ZONE 'UTC', 'lead', 'crm', coalesce(l.name, 'Lead'), l.status, l.source
         FROM crm.leads l WHERE l.tenant_id = p_tenant AND l.id = ANY (v_leads) LIMIT 100)
        UNION ALL
        (SELECT d.created_at AT TIME ZONE 'UTC', 'deal', 'crm', d.title, coalesce(d.value, 0)::text, NULL
         FROM crm.deals d WHERE d.tenant_id = p_tenant AND d.contact_id = ANY (v_contacts)
         ORDER BY d.created_at DESC LIMIT 100)
        UNION ALL
        (SELECT coalesce(v.invoice_date::timestamp, v.created_at) AT TIME ZONE 'UTC', 'invoice', 'accounts',
           coalesce(v.invoice_number, 'Invoice'), v.status, coalesce(v.amount, 0)::text || ' ' || coalesce(v.currency, '')
         FROM accounting.invoices v WHERE v.tenant_id = p_tenant
           AND (v.customer_id = ANY (v_customers) OR marketing.person_email(v.customer_email) = ANY (v_emails))
         ORDER BY v.created_at DESC LIMIT 100)
      ) t),
    'can_manage', marketing.caller_manages(p_tenant));
END;
$$;
REVOKE ALL ON FUNCTION marketing.person_profile(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.person_profile(UUID, UUID) TO authenticated;

-- Turn on/off (manager). Turning on links everyone straight away. Turning off keeps the links but nothing uses them.
CREATE OR REPLACE FUNCTION marketing.people_save(p_tenant UUID, p_enabled BOOLEAN)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO marketing.identity_settings AS s (tenant_id, enabled, updated_at)
  VALUES (p_tenant, coalesce(p_enabled, false), now())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, updated_at = now();
  IF coalesce(p_enabled, false) THEN RETURN marketing.identity_refresh(p_tenant); END IF;
  RETURN json_build_object('records', 0);
END;
$$;
REVOKE ALL ON FUNCTION marketing.people_save(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.people_save(UUID, BOOLEAN) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.people_refresh_now(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT marketing.identity_enabled(p_tenant) THEN RAISE EXCEPTION 'Turn on one profile per person first'; END IF;
  RETURN marketing.identity_refresh(p_tenant);
END;
$$;
REVOKE ALL ON FUNCTION marketing.people_refresh_now(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.people_refresh_now(UUID) TO authenticated;

-- Confirm (join the two people) or reject (keep them apart for good) a possible match
CREATE OR REPLACE FUNCTION marketing.people_match_decide(p_tenant UUID, p_match BIGINT, p_same BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  mt marketing.identity_matches;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO mt FROM marketing.identity_matches WHERE id = p_match AND tenant_id = p_tenant AND status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This match was already decided'; END IF;
  IF coalesce(p_same, false) THEN
    UPDATE marketing.identity_links SET confidence = least(confidence, mt.confidence), linked_by = auth.uid()
    WHERE tenant_id = p_tenant AND identity_id = mt.identity_b;
    PERFORM marketing.identity_merge(p_tenant, mt.identity_a, mt.identity_b);  -- the match row goes with identity_b
  ELSE
    UPDATE marketing.identity_matches SET status = 'rejected', decided_by = auth.uid(), decided_at = now() WHERE id = mt.id;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION marketing.people_match_decide(UUID, BIGINT, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.people_match_decide(UUID, BIGINT, BOOLEAN) TO authenticated;

-- "Not the same person": move one record out to its own profile and keep it there
CREATE OR REPLACE FUNCTION marketing.people_unlink(p_tenant UUID, p_link BIGINT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  l marketing.identity_links;
  v_new UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO l FROM marketing.identity_links WHERE id = p_link AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF (SELECT count(*) FROM marketing.identity_links WHERE identity_id = l.identity_id) < 2 THEN
    RAISE EXCEPTION 'This is the only record for this person';
  END IF;
  INSERT INTO marketing.identities (tenant_id, display_name)
  VALUES (p_tenant, CASE WHEN l.kind IN ('email', 'phone') THEN l.value END) RETURNING id INTO v_new;
  UPDATE marketing.identity_links SET identity_id = v_new, pinned = true, linked_by = auth.uid(), linked_at = now()
  WHERE id = l.id;
  RETURN v_new;
END;
$$;
REVOKE ALL ON FUNCTION marketing.people_unlink(UUID, BIGINT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.people_unlink(UUID, BIGINT) TO authenticated;

-- Daily run for companies that turned it on
DO $$
BEGIN
  PERFORM cron.unschedule('marketing-one-profile') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'marketing-one-profile');
  PERFORM cron.schedule('marketing-one-profile', '41 3 * * *', 'SELECT marketing.identity_tick()');
END $$;
