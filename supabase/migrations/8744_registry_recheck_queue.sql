-- 8744 Re-check queue. A newly registered company with no website yet is not dropped: it waits here and
-- registry research searches for it again every 3 weeks, up to 4 times, until its website (and email) appears.

CREATE TABLE IF NOT EXISTS discovery.registry_waitlist (
  tenant_id UUID NOT NULL,
  external_id TEXT NOT NULL,            -- the register's id, e.g. 'ie:833398'
  company TEXT NOT NULL,
  country TEXT,
  candidate JSONB NOT NULL,             -- the register record as research uses it
  attempts INT NOT NULL DEFAULT 1,
  next_check DATE NOT NULL DEFAULT (current_date + 21),
  status TEXT NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting', 'found', 'gave_up')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, external_id)
);
CREATE INDEX IF NOT EXISTS registry_waitlist_due_idx ON discovery.registry_waitlist (tenant_id, status, next_check);
ALTER TABLE discovery.registry_waitlist ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON discovery.registry_waitlist;
CREATE POLICY tenant_rows ON discovery.registry_waitlist FOR SELECT USING (
  tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
GRANT SELECT ON discovery.registry_waitlist TO authenticated;

-- Companies due for another search, plus every id already on the list (so a run doesn't check them as new)
CREATE OR REPLACE FUNCTION discovery.waitlist_due(p_tenant UUID, p_limit INT DEFAULT 10)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  RETURN jsonb_build_object(
    'due', coalesce((SELECT jsonb_agg(w.candidate) FROM (
      SELECT candidate FROM discovery.registry_waitlist
       WHERE tenant_id = p_tenant AND status = 'waiting' AND next_check <= current_date
       ORDER BY next_check, created_at LIMIT least(greatest(coalesce(p_limit, 10), 0), 50)) w), '[]'),
    'listed', coalesce((SELECT jsonb_agg(external_id) FROM discovery.registry_waitlist WHERE tenant_id = p_tenant), '[]'));
END $$;

-- Record a run: p_missed = candidates searched with no website found; p_found = external ids now found
CREATE OR REPLACE FUNCTION discovery.waitlist_record(p_tenant UUID, p_missed JSONB, p_found JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c JSONB; n_new INT := 0; n_retry INT := 0; n_gave INT := 0; n_found INT := 0; v_att INT;
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  IF jsonb_typeof(p_found) = 'array' THEN
    UPDATE discovery.registry_waitlist SET status = 'found', updated_at = now()
     WHERE tenant_id = p_tenant AND external_id IN (SELECT jsonb_array_elements_text(p_found)) AND status = 'waiting';
    GET DIAGNOSTICS n_found = ROW_COUNT;
  END IF;
  IF jsonb_typeof(p_missed) = 'array' THEN
    FOR c IN SELECT * FROM jsonb_array_elements(p_missed) LIMIT 100 LOOP
      CONTINUE WHEN coalesce(c->>'external_id', '') = '' OR coalesce(c->>'company', '') = '';
      SELECT attempts INTO v_att FROM discovery.registry_waitlist WHERE tenant_id = p_tenant AND external_id = c->>'external_id';
      IF v_att IS NULL THEN
        INSERT INTO discovery.registry_waitlist (tenant_id, external_id, company, country, candidate)
        VALUES (p_tenant, left(c->>'external_id', 100), left(c->>'company', 200), left(c->>'country', 2), c);
        n_new := n_new + 1;
      ELSIF v_att >= 4 THEN
        UPDATE discovery.registry_waitlist SET status = 'gave_up', updated_at = now() WHERE tenant_id = p_tenant AND external_id = c->>'external_id';
        n_gave := n_gave + 1;
      ELSE
        UPDATE discovery.registry_waitlist SET attempts = attempts + 1, next_check = current_date + 21, updated_at = now()
         WHERE tenant_id = p_tenant AND external_id = c->>'external_id';
        n_retry := n_retry + 1;
      END IF;
    END LOOP;
  END IF;
  RETURN jsonb_build_object('waiting_new', n_new, 'waiting_again', n_retry, 'gave_up', n_gave, 'found', n_found,
    'waiting_total', (SELECT count(*) FROM discovery.registry_waitlist WHERE tenant_id = p_tenant AND status = 'waiting'));
END $$;

GRANT EXECUTE ON FUNCTION discovery.waitlist_due(UUID, INT), discovery.waitlist_record(UUID, JSONB, JSONB) TO authenticated;
