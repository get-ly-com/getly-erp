-- 8743 Trade-based outreach. Each prospect is tagged with one of ErpJoy's trades (core.industry_taxonomy,
-- level 3) from its registry industry code (NACE / UK SIC) or, failing that, from what its website says.
-- Each trade group (taxonomy level 1) can have its own sequence; auto_outreach uses it when set.

ALTER TABLE discovery.prospects ADD COLUMN IF NOT EXISTS trade_code TEXT;
ALTER TABLE discovery.prospects ADD COLUMN IF NOT EXISTS trade_group TEXT;
CREATE INDEX IF NOT EXISTS prospects_trade_group_idx ON discovery.prospects (tenant_id, trade_group);

-- Best trade for an industry code and/or a description. Codes: 'NACE 47.11', 'SIC 47110' (UK SIC 2007 = NACE + 1 digit).
CREATE OR REPLACE FUNCTION discovery.match_trade(p_code TEXT, p_hint TEXT)
RETURNS TEXT LANGUAGE plpgsql STABLE SET search_path TO '' AS $$
DECLARE v_nace TEXT; v_code TEXT; v_q tsquery; v_words TEXT;
BEGIN
  v_nace := substring(coalesce(p_code, '') from '(\d{2}\.?\d{1,2})');
  IF v_nace IS NOT NULL AND position('.' in v_nace) = 0 THEN v_nace := left(v_nace, 2) || '.' || substr(v_nace, 3, 2); END IF;
  v_words := lower(regexp_replace(coalesce(p_hint, ''), '[^a-zA-Z ]', ' ', 'g'));
  v_words := btrim(regexp_replace(v_words, '\s+', ' ', 'g'));
  IF v_words <> '' THEN
    v_q := to_tsquery('english', array_to_string(ARRAY(
      SELECT DISTINCT w FROM unnest(string_to_array(v_words, ' ')) w WHERE length(w) > 2 AND w NOT IN ('and','the','for','with','services','company','ltd','limited')
    ), ' | '));
  END IF;
  -- 1) exact NACE code, best text match among those
  IF v_nace IS NOT NULL THEN
    SELECT t.code INTO v_code FROM core.industry_taxonomy t
     WHERE t.level = 3 AND t.nace = v_nace
     ORDER BY CASE WHEN v_q IS NULL THEN 0 ELSE ts_rank((setweight(to_tsvector('english', t.name), 'A') || setweight(to_tsvector('english', coalesce(t.words, '')), 'B')), v_q) END DESC, t.sort LIMIT 1;
    IF v_code IS NOT NULL THEN RETURN v_code; END IF;
  END IF;
  -- 2) description words, limited to the same NACE division when there is one
  IF v_q IS NOT NULL AND v_q::text <> '' THEN
    SELECT t.code INTO v_code FROM core.industry_taxonomy t
     WHERE t.level = 3 AND (setweight(to_tsvector('english', t.name), 'A') || setweight(to_tsvector('english', coalesce(t.words, '')), 'B')) @@ v_q
       AND (v_nace IS NULL OR left(coalesce(t.nace, ''), 2) = left(v_nace, 2) OR NOT EXISTS (
         SELECT 1 FROM core.industry_taxonomy z WHERE z.level = 3 AND left(coalesce(z.nace, ''), 2) = left(v_nace, 2)))
     ORDER BY ts_rank((setweight(to_tsvector('english', t.name), 'A') || setweight(to_tsvector('english', coalesce(t.words, '')), 'B')), v_q) DESC, t.sort LIMIT 1;
    IF v_code IS NOT NULL THEN RETURN v_code; END IF;
  END IF;
  -- 3) any trade in the NACE division
  IF v_nace IS NOT NULL THEN
    SELECT t.code INTO v_code FROM core.industry_taxonomy t WHERE t.level = 3 AND left(coalesce(t.nace, ''), 2) = left(v_nace, 2) ORDER BY t.sort LIMIT 1;
  END IF;
  RETURN v_code;
END $$;

-- Tag prospects (by domain) with their trade. p_items: [{domain, code, trade}]
CREATE OR REPLACE FUNCTION discovery.tag_trades(p_tenant UUID, p_items JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE it JSONB; v_trade TEXT; v_name TEXT; n INT := 0; d TEXT;
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  IF jsonb_typeof(p_items) <> 'array' THEN RETURN jsonb_build_object('tagged', 0); END IF;
  FOR it IN SELECT * FROM jsonb_array_elements(p_items) LIMIT 200 LOOP
    d := discovery.clean_domain(it->>'domain');
    IF d IS NULL THEN CONTINUE; END IF;
    -- The model's pick from the trade list wins when it is a real trade; otherwise match the code and words
    SELECT t.code INTO v_trade FROM core.industry_taxonomy t WHERE t.level = 3 AND t.code = btrim(coalesce(it->>'trade_code', ''));
    IF v_trade IS NULL THEN v_trade := discovery.match_trade(left(it->>'code', 40), left(it->>'trade', 200)); END IF;
    IF v_trade IS NULL THEN CONTINUE; END IF;
    SELECT name INTO v_name FROM core.industry_taxonomy WHERE code = v_trade;
    UPDATE discovery.prospects SET trade_code = v_trade, trade_group = split_part(v_trade, '.', 1),
           industry = coalesce(v_name, industry)
     WHERE tenant_id = p_tenant AND domain = d;
    IF FOUND THEN n := n + 1; END IF;
  END LOOP;
  RETURN jsonb_build_object('tagged', n);
END $$;

-- Every trade code, one per line, for the research model to pick from
CREATE OR REPLACE FUNCTION discovery.trade_list()
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT string_agg(code, E'\n' ORDER BY sort) FROM core.industry_taxonomy WHERE level = 3
$$;

-- One sequence per trade group
CREATE TABLE IF NOT EXISTS discovery.trade_sequences (
  tenant_id UUID NOT NULL,
  trade_group TEXT NOT NULL,
  sequence_id UUID NOT NULL REFERENCES crm.sequences(id) ON DELETE CASCADE,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, trade_group)
);
ALTER TABLE discovery.trade_sequences ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON discovery.trade_sequences;
CREATE POLICY tenant_rows ON discovery.trade_sequences FOR SELECT USING (
  tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
GRANT SELECT ON discovery.trade_sequences TO authenticated;

CREATE OR REPLACE FUNCTION discovery.set_trade_sequence(p_tenant UUID, p_group TEXT, p_sequence UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM core.industry_taxonomy WHERE code = p_group AND level = 1) THEN RAISE EXCEPTION 'Unknown trade group'; END IF;
  IF p_sequence IS NULL THEN
    DELETE FROM discovery.trade_sequences WHERE tenant_id = p_tenant AND trade_group = p_group;
  ELSE
    IF NOT EXISTS (SELECT 1 FROM crm.sequences WHERE id = p_sequence AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Sequence not found'; END IF;
    INSERT INTO discovery.trade_sequences (tenant_id, trade_group, sequence_id) VALUES (p_tenant, p_group, p_sequence)
    ON CONFLICT (tenant_id, trade_group) DO UPDATE SET sequence_id = excluded.sequence_id, updated_at = now();
  END IF;
  RETURN jsonb_build_object('trade_group', p_group, 'sequence_id', p_sequence);
END $$;

-- Prospects by trade group, with the sequence each group goes to
CREATE OR REPLACE FUNCTION discovery.trade_groups(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not allowed'; END IF;
  RETURN coalesce((SELECT jsonb_agg(g ORDER BY g->>'name') FROM (
    SELECT jsonb_build_object('code', t.code, 'name', t.name,
      'prospects', (SELECT count(*) FROM discovery.prospects p WHERE p.tenant_id = p_tenant AND p.trade_group = t.code),
      'with_email', (SELECT count(*) FROM discovery.prospects p WHERE p.tenant_id = p_tenant AND p.trade_group = t.code AND coalesce(p.contact_email, '') <> ''),
      'sequence_id', ts.sequence_id, 'sequence', s.name) g
    FROM core.industry_taxonomy t
    LEFT JOIN discovery.trade_sequences ts ON ts.tenant_id = p_tenant AND ts.trade_group = t.code
    LEFT JOIN crm.sequences s ON s.id = ts.sequence_id
    WHERE t.level = 1) x), '[]');
END $$;

-- auto_outreach: each prospect goes to its trade group's sequence when one is set, otherwise to p_sequence
CREATE OR REPLACE FUNCTION discovery.auto_outreach(p_tenant UUID, p_sequence UUID, p_min_score INTEGER DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  p RECORD; r JSON; v_min INT; v_domain TEXT; v_seq UUID;
  added INT := 0; companies INT := 0; skipped JSONB := '[]';
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.sequences WHERE id = p_sequence AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Sequence not found'; END IF;
  SELECT coalesce(p_min_score, (SELECT min_score FROM discovery.profiles WHERE tenant_id = p_tenant), 60) INTO v_min;
  FOR p IN
    SELECT x.*, coalesce(ts.sequence_id, p_sequence) AS target_seq FROM discovery.prospects x
      LEFT JOIN discovery.trade_sequences ts ON ts.tenant_id = p_tenant AND ts.trade_group = x.trade_group
     WHERE x.tenant_id = p_tenant AND x.status <> 'dismissed' AND coalesce(x.score, 0) >= v_min
       AND coalesce(btrim(x.contact_email), '') <> ''
       AND NOT EXISTS (
         SELECT 1 FROM discovery.contacts dc JOIN crm.sequence_enrollments en ON en.contact_id = dc.crm_contact_id
          WHERE dc.tenant_id = p_tenant AND dc.prospect_id = x.id)
     ORDER BY x.score DESC NULLS LAST LIMIT 50
  LOOP
    v_seq := p.target_seq;
    v_domain := coalesce(p.domain, discovery.clean_domain(p.website), lower(split_part(p.contact_email, '@', 2)));
    IF NOT EXISTS (SELECT 1 FROM discovery.contacts dc WHERE dc.tenant_id = p_tenant AND lower(dc.email) = lower(btrim(p.contact_email))) THEN
      INSERT INTO discovery.contacts (tenant_id, prospect_id, domain, company, name, email, source, created_by)
      VALUES (p_tenant, p.id, v_domain, p.company, p.company, lower(btrim(p.contact_email)), 'website', auth.uid());
    END IF;
    BEGIN
      r := discovery.prospect_to_sequence(p_tenant, p.id, v_seq);
      added := added + coalesce((r->>'added')::int, 0);
      IF coalesce((r->>'added')::int, 0) > 0 THEN
        companies := companies + 1;
        UPDATE discovery.prospects SET status = 'added', decided_by = coalesce(decided_by, auth.uid()), decided_at = coalesce(decided_at, now())
         WHERE id = p.id AND status <> 'added';
      END IF;
      skipped := skipped || coalesce((r->'skipped')::jsonb, '[]'::jsonb);
    EXCEPTION WHEN others THEN
      skipped := skipped || jsonb_build_object('name', p.company, 'reason', SQLERRM);
    END;
  END LOOP;
  RETURN json_build_object('companies', companies, 'added', added, 'min_score', v_min, 'skipped', skipped);
END;
$function$;

GRANT EXECUTE ON FUNCTION discovery.trade_list(), discovery.tag_trades(UUID, JSONB), discovery.set_trade_sequence(UUID, TEXT, UUID), discovery.trade_groups(UUID) TO authenticated;
