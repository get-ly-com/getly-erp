-- 291: Discovery research keeps a company's own public contact details
--
-- Research may now return a company's general business email and main phone, but only when
-- they were read on the company's own website (contact_source must be a page on the same
-- domain) and the email belongs to that domain. Personal emails on free-mail domains and
-- anything sourced elsewhere are dropped here, whatever the model sends.
-- The details show on the prospect and are copied onto the CRM lead by add_to_crm.

ALTER TABLE discovery.prospects
  ADD COLUMN IF NOT EXISTS contact_email TEXT,
  ADD COLUMN IF NOT EXISTS contact_phone TEXT,
  ADD COLUMN IF NOT EXISTS contact_source TEXT;

-- Checks one research item's contact details against its company domain
CREATE OR REPLACE FUNCTION discovery.company_contact(p_item JSONB, p_domain TEXT)
RETURNS JSONB LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $$
DECLARE src TEXT; host TEXT; em TEXT; ph TEXT;
BEGIN
  src := btrim(coalesce(p_item->>'contact_source', ''));
  host := lower(substring(src FROM '^https?://([^/:?#]+)'));
  host := regexp_replace(coalesce(host, ''), '^www\.', '');
  IF p_domain IS NULL OR host = '' OR NOT (host = p_domain OR host LIKE '%.' || p_domain) OR length(src) > 500 THEN
    RETURN jsonb_build_object('email', NULL, 'phone', NULL, 'source', NULL);
  END IF;
  em := lower(btrim(coalesce(p_item->>'email', '')));
  IF em !~ '^[a-z0-9._%+-]+@([a-z0-9-]+\.)+[a-z]{2,}$'
     OR NOT (split_part(em, '@', 2) = p_domain OR split_part(em, '@', 2) LIKE '%.' || p_domain) THEN em := NULL; END IF;
  ph := regexp_replace(coalesce(p_item->>'phone', ''), '[^0-9+]', '', 'g');
  IF ph !~ '^\+?[0-9]{7,15}$' THEN ph := NULL; END IF;
  IF em IS NULL AND ph IS NULL THEN src := NULL; END IF;
  RETURN jsonb_build_object('email', left(em, 254), 'phone', CASE WHEN ph IS NULL THEN NULL ELSE left(btrim(p_item->>'phone'), 40) END, 'source', src);
END $$;

-- research_end: store the checked contact details on new and existing prospects
DO $mig$
DECLARE def TEXT;
BEGIN
  def := pg_get_functiondef('discovery.research_end(uuid,uuid,integer,integer,numeric,jsonb,jsonb,text)'::regprocedure);
  IF position('company_contact' IN def) > 0 THEN RETURN; END IF;
  def := replace(def, 'v_url TEXT; v_claim TEXT; v_name TEXT; v_score INT;',
                      'v_url TEXT; v_claim TEXT; v_name TEXT; v_score INT; v_contact JSONB;');
  def := replace(def, '      v_score := CASE WHEN (it->>''score'') ~ ''^\d{1,3}$'' THEN least((it->>''score'')::int, 100) END;',
                      '      v_score := CASE WHEN (it->>''score'') ~ ''^\d{1,3}$'' THEN least((it->>''score'')::int, 100) END;
      v_contact := discovery.company_contact(it, d);');
  def := replace(def, '          last_checked_at = now()
        WHERE id = v_id;',
                      '          last_checked_at = now(),
          contact_email = coalesce(v_contact->>''email'', contact_email),
          contact_phone = coalesce(v_contact->>''phone'', contact_phone),
          contact_source = CASE WHEN v_contact->>''source'' IS NOT NULL THEN v_contact->>''source'' ELSE contact_source END
        WHERE id = v_id;');
  def := replace(def, 'domain, country, city, industry, size_hint, opener, research_run_id, last_checked_at)',
                      'domain, country, city, industry, size_hint, opener, research_run_id, last_checked_at, contact_email, contact_phone, contact_source)');
  def := replace(def, 'nullif(left(it->>''size_hint'', 80), ''''), nullif(left(it->>''opener'', 400), ''''), p_run, now())',
                      'nullif(left(it->>''size_hint'', 80), ''''), nullif(left(it->>''opener'', 400), ''''), p_run, now(),
          v_contact->>''email'', v_contact->>''phone'', v_contact->>''source'')');
  IF (length(def) - length(replace(def, 'v_contact', ''))) / length('v_contact') < 8 THEN
    RAISE EXCEPTION 'research_end did not match the expected text; not changed';
  END IF;
  EXECUTE def;
END $mig$;

-- add_to_crm: the lead gets the company email and phone
CREATE OR REPLACE FUNCTION discovery.add_to_crm(p_tenant uuid, p_prospect uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE p discovery.prospects; src TEXT; v_lead UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM discovery.prospects WHERE id = p_prospect AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Prospect not found'; END IF;
  IF p.status = 'added' THEN RETURN p.lead_id; END IF;
  SELECT name INTO src FROM discovery.sources WHERE id = p.source_id;
  INSERT INTO crm.leads (tenant_id, name, company_name, email, phone, source, notes, owner_id)
  VALUES (p_tenant, p.company, p.company, p.contact_email, p.contact_phone,
    left('Discovery: ' || coalesce(src, CASE WHEN p.external_id LIKE 'research:%' THEN 'research' ELSE 'feed' END), 120),
    concat_ws(E'\n', p.signal, nullif(p.website, ''), nullif(p.link, ''),
      CASE WHEN p.score IS NOT NULL THEN format('Fit score %s/100: %s', p.score, coalesce(p.reason, '')) END,
      CASE WHEN p.contact_source IS NOT NULL THEN 'Contact details from ' || p.contact_source END),
    auth.uid())
  RETURNING id INTO v_lead;
  UPDATE discovery.prospects SET status = 'added', lead_id = v_lead, decided_by = auth.uid(), decided_at = now() WHERE id = p_prospect;
  RETURN v_lead;
END;
$function$;

-- research_overview: send the contact details to the page
DO $mig$
DECLARE def TEXT;
BEGIN
  def := pg_get_functiondef('discovery.research_overview(uuid)'::regprocedure);
  IF position('contact_email' IN def) > 0 THEN RETURN; END IF;
  def := replace(def, '''size_hint'', p.size_hint, ''opener'', p.opener, ''watched'', p.watched,',
                      '''size_hint'', p.size_hint, ''opener'', p.opener, ''watched'', p.watched,
        ''email'', p.contact_email, ''phone'', p.contact_phone, ''contact_source'', p.contact_source,');
  IF position('contact_email' IN def) = 0 THEN RAISE EXCEPTION 'research_overview did not match; not changed'; END IF;
  EXECUTE def;
END $mig$;
