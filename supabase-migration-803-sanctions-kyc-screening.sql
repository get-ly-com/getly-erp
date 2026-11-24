-- 803: Sanctions and KYC screening in Governance (/saas/governance/screening), for every company, not only banks.
-- Each row is one recorded check of a customer, supplier or person: which lists were checked (UN, OFAC SDN, EU,
-- UK HMT, a local list), the date, the result (clear, potential match, confirmed match), who reviewed it and the
-- decision, the KYC level (simplified, standard, enhanced) with the documents checked, and when to screen again
-- (12 months after the check unless set). Rescreening adds a new row, so the history stays.
-- No outside sanctions service is called. The check is done on the official lists and recorded here.
-- Reuse of bank compliance (322): accounting.fin_watchlist holds name lists a company loads by CSV on the bank
-- compliance page. grc.screening_watchlist compares a name against them with accounting.fin_name_score, so a company
-- that has loaded lists sees likely hits while it records the check. fin_kyc and fin_screening_hits stay as they are:
-- they are keyed on bank members (crm.contacts) and run automatic screening, which this register does not replace.
-- Gates: accounting.require_member / require_manager, which call the Access Brain gate (module governance).
-- Deciding on a potential or confirmed match and deleting a record need an owner or admin.

CREATE TABLE grc.screenings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subject_type TEXT NOT NULL CHECK (subject_type IN ('customer', 'supplier', 'person')),
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  subject_name TEXT NOT NULL CHECK (length(btrim(subject_name)) BETWEEN 1 AND 200),
  country TEXT NOT NULL DEFAULT '' CHECK (length(country) <= 80),
  lists TEXT[] NOT NULL CHECK (cardinality(lists) >= 1 AND lists <@ ARRAY['un', 'ofac_sdn', 'eu', 'uk_hmt', 'local']::text[]),
  local_list TEXT NOT NULL DEFAULT '' CHECK (length(local_list) <= 200),
  screened_on DATE NOT NULL,
  screened_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  result TEXT NOT NULL CHECK (result IN ('clear', 'potential_match', 'confirmed_match')),
  match_details TEXT NOT NULL DEFAULT '' CHECK (length(match_details) <= 4000),
  decision TEXT NOT NULL DEFAULT 'pending' CHECK (decision IN ('pending', 'approved', 'false_positive', 'rejected', 'escalated')),
  decision_note TEXT NOT NULL DEFAULT '' CHECK (length(decision_note) <= 4000),
  reviewed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  reviewed_on DATE,
  kyc_level TEXT NOT NULL DEFAULT 'standard' CHECK (kyc_level IN ('simplified', 'standard', 'enhanced')),
  pep BOOLEAN NOT NULL DEFAULT false,
  documents TEXT[] NOT NULL DEFAULT '{}' CHECK (documents <@ ARRAY['id_document', 'proof_of_address', 'company_registration',
    'ownership', 'source_of_funds', 'tax_certificate', 'bank_reference', 'other']::text[]),
  documents_note TEXT NOT NULL DEFAULT '' CHECK (length(documents_note) <= 2000),
  rescreen_on DATE NOT NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (subject_type = 'customer' OR customer_id IS NULL),
  CHECK (subject_type = 'supplier' OR vendor_id IS NULL)
);
CREATE INDEX screenings_tenant ON grc.screenings (tenant_id, screened_on DESC);
CREATE INDEX screenings_due ON grc.screenings (tenant_id, rescreen_on);
CREATE INDEX screenings_customer ON grc.screenings (customer_id) WHERE customer_id IS NOT NULL;
CREATE INDEX screenings_vendor ON grc.screenings (vendor_id) WHERE vendor_id IS NOT NULL;

ALTER TABLE grc.screenings ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.screenings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
REVOKE ALL ON grc.screenings FROM PUBLIC, anon;
GRANT SELECT ON grc.screenings TO authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.screenings FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- The same customer, supplier or person across checks: the latest row is the one that counts
CREATE FUNCTION grc.screening_key(p_type TEXT, p_customer UUID, p_vendor UUID, p_name TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT coalesce('c:' || p_customer::text, 'v:' || p_vendor::text, p_type || ':' || lower(regexp_replace(btrim(p_name), '\s+', ' ', 'g')));
$$;

-- Decision rules, shared by save and decide
CREATE FUNCTION grc.screening_check_decision(p_tenant UUID, p_result TEXT, p_decision TEXT)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF p_decision NOT IN ('pending', 'approved', 'false_positive', 'rejected', 'escalated') THEN RAISE EXCEPTION 'Choose a decision'; END IF;
  IF p_decision = 'false_positive' AND p_result <> 'potential_match' THEN
    RAISE EXCEPTION 'Only a potential match can be cleared as not the same party';
  END IF;
  IF p_decision = 'approved' AND p_result = 'confirmed_match' THEN
    RAISE EXCEPTION 'A confirmed match can''t be approved. Reject or escalate it.';
  END IF;
  IF p_decision = 'approved' AND p_result = 'potential_match' THEN
    RAISE EXCEPTION 'Clear the potential match as not the same party, or escalate it';
  END IF;
  IF p_result <> 'clear' AND p_decision <> 'pending' THEN
    PERFORM accounting.require_manager(p_tenant);
  END IF;
END;
$$;

-- ============================================================ list
CREATE FUNCTION grc.screenings(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM grc.must_read(p_tenant);
  RETURN (
    WITH s AS (
      SELECT x.*, grc.screening_key(x.subject_type, x.customer_id, x.vendor_id, x.subject_name) AS k
      FROM grc.screenings x WHERE x.tenant_id = p_tenant
    ), latest AS (
      SELECT DISTINCT ON (k) id FROM s ORDER BY k, screened_on DESC, created_at DESC
    )
    SELECT json_build_object(
      'screenings', coalesce((SELECT json_agg(json_build_object(
          'id', s.id, 'subject_type', s.subject_type, 'customer_id', s.customer_id, 'vendor_id', s.vendor_id,
          'subject_name', s.subject_name, 'country', s.country, 'lists', s.lists, 'local_list', s.local_list,
          'screened_on', s.screened_on, 'screened_by_id', s.screened_by, 'screened_by', grc.person_name(s.screened_by),
          'result', s.result, 'match_details', s.match_details, 'decision', s.decision, 'decision_note', s.decision_note,
          'reviewed_by_id', s.reviewed_by, 'reviewed_by', grc.person_name(s.reviewed_by), 'reviewed_on', s.reviewed_on,
          'kyc_level', s.kyc_level, 'pep', s.pep, 'documents', s.documents, 'documents_note', s.documents_note,
          'rescreen_on', s.rescreen_on, 'is_latest', s.id IN (SELECT id FROM latest), 'updated_at', s.updated_at)
          ORDER BY s.screened_on DESC, s.created_at DESC) FROM s), '[]'::json),
      'stats', json_build_object(
        'due_rescreen', (SELECT count(*) FROM s WHERE s.id IN (SELECT id FROM latest) AND s.decision <> 'rejected' AND s.rescreen_on <= current_date),
        'due_soon', (SELECT count(*) FROM s WHERE s.id IN (SELECT id FROM latest) AND s.decision <> 'rejected'
          AND s.rescreen_on > current_date AND s.rescreen_on <= current_date + 30),
        'open_potential', (SELECT count(*) FROM s WHERE s.result = 'potential_match' AND s.decision = 'pending'),
        'open_confirmed', (SELECT count(*) FROM s WHERE s.result = 'confirmed_match' AND s.decision = 'pending'),
        'parties', (SELECT count(*) FROM latest)),
      'customers', coalesce((SELECT json_agg(json_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
        FROM accounting.customers c WHERE c.tenant_id = p_tenant AND coalesce(c.is_active, true)), '[]'::json),
      'suppliers', coalesce((SELECT json_agg(json_build_object('id', v.id, 'name', v.name) ORDER BY v.name)
        FROM accounting.vendors v WHERE v.tenant_id = p_tenant AND coalesce(v.is_active, true)), '[]'::json),
      'watchlists', coalesce((SELECT json_agg(json_build_object('list_name', w.list_name, 'names', w.n) ORDER BY w.list_name)
        FROM (SELECT list_name, count(*) n FROM accounting.fin_watchlist WHERE tenant_id = p_tenant GROUP BY list_name) w), '[]'::json),
      'people', grc.people(p_tenant),
      'can_manage', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'))
    )
  );
END;
$$;

-- Likely hits for a name in the watchlists this company loaded on the bank compliance page (no outside service)
CREATE FUNCTION grc.screening_watchlist(p_tenant UUID, p_name TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_min INT := coalesce((SELECT match_score FROM accounting.fin_rail_settings WHERE tenant_id = p_tenant), 80);
BEGIN
  PERFORM grc.must_read(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) < 2 THEN RETURN '[]'::json; END IF;
  RETURN coalesce((SELECT json_agg(m ORDER BY m.score DESC, m.name) FROM (
    SELECT w.list_name, w.name, w.country, accounting.fin_name_score(p_name, w.name) AS score
    FROM accounting.fin_watchlist w WHERE w.tenant_id = p_tenant
  ) m WHERE m.score >= v_min), '[]'::json);
END;
$$;

-- ============================================================ save
CREATE FUNCTION grc.save_screening(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_type TEXT := coalesce(nullif(p_data->>'subject_type', ''), 'customer');
  v_customer UUID := CASE WHEN v_type = 'customer' THEN grc.uuid_or_null(p_data->>'customer_id') END;
  v_vendor UUID := CASE WHEN v_type = 'supplier' THEN grc.uuid_or_null(p_data->>'vendor_id') END;
  v_name TEXT := btrim(coalesce(p_data->>'subject_name', ''));
  v_lists TEXT[];
  v_docs TEXT[];
  v_local TEXT := btrim(coalesce(p_data->>'local_list', ''));
  v_on DATE := coalesce(grc.date_or_null(p_data->>'screened_on'), current_date);
  v_result TEXT := coalesce(nullif(p_data->>'result', ''), 'clear');
  v_decision TEXT;
  v_level TEXT := coalesce(nullif(p_data->>'kyc_level', ''), 'standard');
  v_pep BOOLEAN := coalesce((p_data->>'pep')::boolean, false);
  v_rescreen DATE := grc.date_or_null(p_data->>'rescreen_on');
  v_reviewer UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'reviewed_by'));
  v_reviewed_on DATE := grc.date_or_null(p_data->>'reviewed_on');
  v_old_decision TEXT;
  v_old_result TEXT;
  v_old_reviewer UUID;
  v_old_reviewed_on DATE;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_type NOT IN ('customer', 'supplier', 'person') THEN RAISE EXCEPTION 'Choose a customer, supplier or person'; END IF;
  IF v_customer IS NOT NULL THEN
    SELECT CASE WHEN v_name = '' THEN c.name ELSE v_name END INTO v_name FROM accounting.customers c WHERE c.id = v_customer AND c.tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose one of your customers'; END IF;
  END IF;
  IF v_vendor IS NOT NULL THEN
    SELECT CASE WHEN v_name = '' THEN v.name ELSE v_name END INTO v_name FROM accounting.vendors v WHERE v.id = v_vendor AND v.tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose one of your suppliers'; END IF;
  END IF;
  v_name := btrim(coalesce(v_name, ''));
  IF length(v_name) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Add the name you screened'; END IF;

  SELECT coalesce(array_agg(DISTINCT x), '{}') INTO v_lists FROM jsonb_array_elements_text(coalesce(p_data->'lists', '[]'::jsonb)) x;
  IF cardinality(v_lists) = 0 THEN RAISE EXCEPTION 'Tick at least one list you checked'; END IF;
  IF NOT v_lists <@ ARRAY['un', 'ofac_sdn', 'eu', 'uk_hmt', 'local']::text[] THEN RAISE EXCEPTION 'Choose lists from the options'; END IF;
  IF 'local' = ANY (v_lists) AND v_local = '' THEN RAISE EXCEPTION 'Name the local list you checked'; END IF;
  IF NOT ('local' = ANY (v_lists)) THEN v_local := ''; END IF;
  IF length(v_local) > 200 THEN RAISE EXCEPTION 'The local list name can be up to 200 characters'; END IF;

  SELECT coalesce(array_agg(DISTINCT x), '{}') INTO v_docs FROM jsonb_array_elements_text(coalesce(p_data->'documents', '[]'::jsonb)) x;
  IF NOT v_docs <@ ARRAY['id_document', 'proof_of_address', 'company_registration', 'ownership', 'source_of_funds',
      'tax_certificate', 'bank_reference', 'other']::text[] THEN RAISE EXCEPTION 'Choose documents from the options'; END IF;

  IF v_on > current_date THEN RAISE EXCEPTION 'The screening date can''t be in the future'; END IF;
  IF v_result NOT IN ('clear', 'potential_match', 'confirmed_match') THEN RAISE EXCEPTION 'Choose the result'; END IF;
  IF v_result <> 'clear' AND btrim(coalesce(p_data->>'match_details', '')) = '' THEN
    RAISE EXCEPTION 'Say which list entry it matched';
  END IF;
  IF v_level NOT IN ('simplified', 'standard', 'enhanced') THEN RAISE EXCEPTION 'Choose the KYC level'; END IF;
  IF (v_pep OR v_result = 'confirmed_match') AND v_level <> 'enhanced' THEN
    RAISE EXCEPTION 'A politically exposed person or a confirmed match needs enhanced KYC';
  END IF;
  IF length(coalesce(p_data->>'match_details', '')) > 4000 OR length(coalesce(p_data->>'decision_note', '')) > 4000 THEN
    RAISE EXCEPTION 'Notes can be up to 4,000 characters';
  END IF;
  IF length(coalesce(p_data->>'documents_note', '')) > 2000 THEN RAISE EXCEPTION 'The documents note can be up to 2,000 characters'; END IF;
  v_rescreen := coalesce(v_rescreen, (v_on + interval '12 months')::date);
  IF v_rescreen <= v_on THEN RAISE EXCEPTION 'The rescreen date must be after the screening date'; END IF;

  -- A clear result is approved unless a decision is given; a match waits for a reviewer
  v_decision := coalesce(nullif(p_data->>'decision', ''), CASE WHEN v_result = 'clear' THEN 'approved' ELSE 'pending' END);
  IF p_id IS NOT NULL THEN
    SELECT decision, result, reviewed_by, reviewed_on INTO v_old_decision, v_old_result, v_old_reviewer, v_old_reviewed_on FROM grc.screenings WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  -- Only check the reviewer gate when the decision or the result it rests on changes
  IF p_id IS NULL OR v_old_decision IS DISTINCT FROM v_decision OR v_old_result IS DISTINCT FROM v_result THEN
    PERFORM grc.screening_check_decision(p_tenant, v_result, v_decision);
  END IF;
  IF v_decision = 'pending' THEN
    v_reviewer := NULL; v_reviewed_on := NULL;
  ELSE
    v_reviewer := coalesce(v_reviewer, CASE WHEN v_old_decision = v_decision THEN v_old_reviewer END, auth.uid());
    v_reviewed_on := coalesce(v_reviewed_on, CASE WHEN v_old_decision = v_decision THEN v_old_reviewed_on END, current_date);
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO grc.screenings (tenant_id, subject_type, customer_id, vendor_id, subject_name, country, lists, local_list, screened_on,
      screened_by, result, match_details, decision, decision_note, reviewed_by, reviewed_on, kyc_level, pep, documents, documents_note,
      rescreen_on, created_by)
    VALUES (p_tenant, v_type, v_customer, v_vendor, v_name, left(btrim(coalesce(p_data->>'country', '')), 80), v_lists, v_local, v_on,
      coalesce(grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'screened_by')), auth.uid()), v_result,
      coalesce(p_data->>'match_details', ''), v_decision, coalesce(p_data->>'decision_note', ''), v_reviewer, v_reviewed_on,
      v_level, v_pep, v_docs, coalesce(p_data->>'documents_note', ''), v_rescreen, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.screenings SET subject_type = v_type, customer_id = v_customer, vendor_id = v_vendor, subject_name = v_name,
      country = left(btrim(coalesce(p_data->>'country', '')), 80), lists = v_lists, local_list = v_local, screened_on = v_on,
      screened_by = coalesce(grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'screened_by')), screened_by),
      result = v_result, match_details = coalesce(p_data->>'match_details', ''), decision = v_decision,
      decision_note = coalesce(p_data->>'decision_note', ''), reviewed_by = v_reviewer, reviewed_on = v_reviewed_on,
      kyc_level = v_level, pep = v_pep, documents = v_docs, documents_note = coalesce(p_data->>'documents_note', ''),
      rescreen_on = v_rescreen, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

-- Records the reviewer's decision on a check (the reviewer is the person signed in)
CREATE FUNCTION grc.decide_screening(p_tenant UUID, p_id UUID, p_decision TEXT, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_result TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT result INTO v_result FROM grc.screenings WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_decision = 'pending' THEN RAISE EXCEPTION 'Choose a decision'; END IF;
  PERFORM grc.screening_check_decision(p_tenant, v_result, p_decision);
  IF v_result <> 'clear' AND btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Say why you decided this'; END IF;
  IF length(coalesce(p_note, '')) > 4000 THEN RAISE EXCEPTION 'Notes can be up to 4,000 characters'; END IF;
  UPDATE grc.screenings SET decision = p_decision, decision_note = btrim(coalesce(p_note, '')), reviewed_by = auth.uid(),
    reviewed_on = current_date, updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
END;
$$;

-- ============================================================ delete (owners and admins)
CREATE FUNCTION grc.delete_screening(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM grc.screenings WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION grc.screening_key(TEXT, UUID, UUID, TEXT), grc.screening_check_decision(UUID, TEXT, TEXT),
  grc.screenings(UUID), grc.screening_watchlist(UUID, TEXT), grc.save_screening(UUID, UUID, JSONB),
  grc.decide_screening(UUID, UUID, TEXT, TEXT), grc.delete_screening(UUID, UUID)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION grc.screenings(UUID), grc.screening_watchlist(UUID, TEXT), grc.save_screening(UUID, UUID, JSONB),
  grc.decide_screening(UUID, UUID, TEXT, TEXT), grc.delete_screening(UUID, UUID)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
