-- 922d: vulnerability register with fix-by SLAs (Governance > Vulnerabilities, /saas/governance/vulnerabilities)
--
-- Record security weaknesses found by scans, pen tests, supplier advisories, bug reports or staff: what is affected,
-- severity (critical, high, medium, low, with optional CVSS and CVE), who owns the fix. Each severity has a fix-by
-- SLA in days (defaults 7, 30, 90, 180, editable per company); the due date is set from it when the item is found
-- and can be overridden with a reason. The register shows what is overdue, SLA met rate and average days to fix.
-- Risk acceptance needs an owner or admin, a reason and a review date. A daily job (07:02) tells owners and the
-- fix owner in the bell when an item is due in 3 days or has gone past its SLA.
--
-- Who sees what: governance managers (owners, admins, governance.manage) see and change everything; the person who
-- owns a fix sees and updates their items; any member who can edit can report a new one (and sees what they reported).

CREATE TABLE grc.vuln_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  sla_critical INT NOT NULL DEFAULT 7 CHECK (sla_critical BETWEEN 1 AND 365),
  sla_high INT NOT NULL DEFAULT 30 CHECK (sla_high BETWEEN 1 AND 365),
  sla_medium INT NOT NULL DEFAULT 90 CHECK (sla_medium BETWEEN 1 AND 730),
  sla_low INT NOT NULL DEFAULT 180 CHECK (sla_low BETWEEN 1 AND 730),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE grc.vulnerabilities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  ref_number INT NOT NULL,
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 200),
  description TEXT CHECK (length(description) <= 8000),
  asset TEXT CHECK (length(asset) <= 200),
  severity TEXT NOT NULL CHECK (severity IN ('critical', 'high', 'medium', 'low')),
  cvss NUMERIC(3, 1) CHECK (cvss BETWEEN 0 AND 10),
  cve TEXT CHECK (cve ~ '^CVE-\d{4}-\d{4,}$'),
  source TEXT NOT NULL DEFAULT 'scan' CHECK (source IN ('scan', 'pentest', 'bug_report', 'advisory', 'audit', 'internal', 'other')),
  found_on DATE NOT NULL DEFAULT current_date,
  due_on DATE NOT NULL,
  due_reason TEXT CHECK (length(due_reason) <= 500),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'in_progress', 'fixed', 'accepted', 'false_positive')),
  fixed_on DATE,
  fix_notes TEXT CHECK (length(fix_notes) <= 4000),
  accepted_reason TEXT CHECK (length(accepted_reason) <= 2000),
  accepted_until DATE,
  accepted_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  risk_id UUID REFERENCES grc.risks(id) ON DELETE SET NULL,
  reported_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, ref_number),
  CHECK (fixed_on IS NULL OR fixed_on >= found_on)
);
CREATE INDEX vulnerabilities_tenant ON grc.vulnerabilities (tenant_id, status, due_on);
CREATE INDEX vulnerabilities_owner ON grc.vulnerabilities (owner_id);
CREATE INDEX vulnerabilities_reported ON grc.vulnerabilities (reported_by);
CREATE INDEX vulnerabilities_risk ON grc.vulnerabilities (risk_id);

CREATE FUNCTION grc.vuln_manager(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND access.gate(p_tenant, 'governance.manage') <> 'deny'
    AND (grc.is_manager(p_tenant) OR access.gate(p_tenant, 'governance.manage') = 'allow');
$$;

CREATE FUNCTION grc.vuln_can_see(p_tenant UUID, v grc.vulnerabilities)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT v.tenant_id = p_tenant AND (grc.vuln_manager(p_tenant)
    OR (grc.is_member(p_tenant) AND auth.uid() IN (v.owner_id, v.reported_by)));
$$;

CREATE FUNCTION grc.vuln_sla(p_tenant UUID, p_severity TEXT)
RETURNS INT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE p_severity WHEN 'critical' THEN coalesce(s.sla_critical, 7) WHEN 'high' THEN coalesce(s.sla_high, 30)
    WHEN 'medium' THEN coalesce(s.sla_medium, 90) ELSE coalesce(s.sla_low, 180) END
  FROM (SELECT 1) one LEFT JOIN grc.vuln_settings s ON s.tenant_id = p_tenant;
$$;

ALTER TABLE grc.vuln_settings ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.vuln_settings FOR SELECT TO authenticated USING (grc.is_member(tenant_id));
ALTER TABLE grc.vulnerabilities ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.vulnerabilities FOR SELECT TO authenticated USING (grc.vuln_can_see(tenant_id, vulnerabilities));
REVOKE ALL ON grc.vuln_settings, grc.vulnerabilities FROM PUBLIC, anon;
GRANT SELECT ON grc.vuln_settings, grc.vulnerabilities TO authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.vulnerabilities FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.vuln_settings FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- ============================================================ register
CREATE FUNCTION grc.vulnerabilities_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_mgr BOOLEAN;
BEGIN
  IF NOT grc.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  v_mgr := grc.vuln_manager(p_tenant);
  RETURN json_build_object(
    'can_manage', v_mgr,
    'settings', json_build_object('critical', grc.vuln_sla(p_tenant, 'critical'), 'high', grc.vuln_sla(p_tenant, 'high'),
                                  'medium', grc.vuln_sla(p_tenant, 'medium'), 'low', grc.vuln_sla(p_tenant, 'low')),
    'people', grc.people(p_tenant),
    'risks', CASE WHEN v_mgr THEN (SELECT coalesce(json_agg(json_build_object('id', r.id, 'title', r.title) ORDER BY r.title), '[]'::json)
                                   FROM grc.risks r WHERE r.tenant_id = p_tenant) ELSE '[]'::json END,
    'items', (SELECT coalesce(json_agg(json_build_object(
        'id', v.id, 'number', v.ref_number, 'title', v.title, 'description', coalesce(v.description, ''), 'asset', coalesce(v.asset, ''),
        'severity', v.severity, 'cvss', v.cvss, 'cve', coalesce(v.cve, ''), 'source', v.source, 'found_on', v.found_on, 'due_on', v.due_on,
        'due_reason', coalesce(v.due_reason, ''), 'sla_days', grc.vuln_sla(p_tenant, v.severity),
        'owner_id', v.owner_id, 'owner', grc.person_name(v.owner_id), 'status', v.status, 'fixed_on', v.fixed_on,
        'fix_notes', coalesce(v.fix_notes, ''), 'accepted_reason', coalesce(v.accepted_reason, ''), 'accepted_until', v.accepted_until,
        'accepted_by', grc.person_name(v.accepted_by), 'risk_id', v.risk_id, 'risk', (SELECT title FROM grc.risks WHERE id = v.risk_id),
        'reported_by', grc.person_name(v.reported_by), 'created_at', v.created_at, 'updated_at', v.updated_at,
        'open', v.status IN ('open', 'in_progress'),
        'overdue', v.status IN ('open', 'in_progress') AND v.due_on < current_date,
        'met_sla', CASE WHEN v.status = 'fixed' THEN v.fixed_on <= v.due_on END,
        'days_open', CASE WHEN v.status = 'fixed' THEN v.fixed_on - v.found_on ELSE current_date - v.found_on END,
        'can_edit', v_mgr OR auth.uid() IN (v.owner_id, v.reported_by))
        ORDER BY (v.status IN ('open', 'in_progress')) DESC, array_position(ARRAY['critical', 'high', 'medium', 'low'], v.severity), v.due_on), '[]'::json)
      FROM grc.vulnerabilities v WHERE v.tenant_id = p_tenant AND (v_mgr OR auth.uid() IN (v.owner_id, v.reported_by))),
    'stats', (SELECT json_build_object(
        'open', count(*) FILTER (WHERE status IN ('open', 'in_progress')),
        'open_critical', count(*) FILTER (WHERE status IN ('open', 'in_progress') AND severity = 'critical'),
        'open_high', count(*) FILTER (WHERE status IN ('open', 'in_progress') AND severity = 'high'),
        'overdue', count(*) FILTER (WHERE status IN ('open', 'in_progress') AND due_on < current_date),
        'due_week', count(*) FILTER (WHERE status IN ('open', 'in_progress') AND due_on BETWEEN current_date AND current_date + 7),
        'fixed_90', count(*) FILTER (WHERE status = 'fixed' AND fixed_on > current_date - 90),
        'met_90', count(*) FILTER (WHERE status = 'fixed' AND fixed_on > current_date - 90 AND fixed_on <= due_on),
        'avg_fix_days', round(avg(fixed_on - found_on) FILTER (WHERE status = 'fixed' AND fixed_on > current_date - 365), 1),
        'accepted_review', count(*) FILTER (WHERE status = 'accepted' AND accepted_until <= current_date))
      FROM grc.vulnerabilities WHERE tenant_id = p_tenant AND (v_mgr OR auth.uid() IN (owner_id, reported_by)))
  );
END $$;

-- ============================================================ save
CREATE FUNCTION grc.save_vulnerability(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v grc.vulnerabilities;
  v_id UUID := p_id;
  v_mgr BOOLEAN;
  v_role TEXT;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_sev TEXT := coalesce(nullif(p_data->>'severity', ''), 'medium');
  v_found DATE := coalesce(nullif(p_data->>'found_on', '')::date, current_date);
  v_due DATE := nullif(p_data->>'due_on', '')::date;
  v_owner UUID := nullif(p_data->>'owner_id', '')::uuid;
  v_risk UUID := nullif(p_data->>'risk_id', '')::uuid;
  v_cve TEXT := upper(nullif(btrim(coalesce(p_data->>'cve', '')), ''));
  v_cvss NUMERIC := nullif(p_data->>'cvss', '')::numeric;
  v_next INT;
  v_default DATE;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role <> 'viewer', 'Your role can only view this company');
  v_mgr := grc.vuln_manager(p_tenant);

  IF length(v_title) = 0 OR length(v_title) > 200 THEN RAISE EXCEPTION 'Enter a title of up to 200 characters'; END IF;
  IF v_sev NOT IN ('critical', 'high', 'medium', 'low') THEN RAISE EXCEPTION 'Choose a severity'; END IF;
  IF coalesce(p_data->>'source', 'scan') NOT IN ('scan', 'pentest', 'bug_report', 'advisory', 'audit', 'internal', 'other') THEN RAISE EXCEPTION 'Choose where it was found'; END IF;
  IF v_found > current_date THEN RAISE EXCEPTION 'The found date can''t be in the future'; END IF;
  IF v_cve IS NOT NULL AND v_cve !~ '^CVE-\d{4}-\d{4,}$' THEN RAISE EXCEPTION 'Write the CVE like CVE-2024-12345'; END IF;
  IF v_cvss IS NOT NULL AND v_cvss NOT BETWEEN 0 AND 10 THEN RAISE EXCEPTION 'CVSS is a score from 0 to 10'; END IF;
  IF v_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_owner) THEN RAISE EXCEPTION 'The owner must be in your team'; END IF;
  IF v_risk IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.risks WHERE id = v_risk AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Risk not found'; END IF;
  IF length(p_data->>'description') > 8000 OR length(p_data->>'asset') > 200 OR length(p_data->>'due_reason') > 500 THEN RAISE EXCEPTION 'One of the fields is too long'; END IF;

  IF v_id IS NOT NULL THEN
    SELECT * INTO v FROM grc.vulnerabilities WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND OR NOT grc.vuln_can_see(p_tenant, v) THEN RAISE EXCEPTION 'Vulnerability not found'; END IF;
    IF NOT v_mgr AND v.status IN ('accepted', 'false_positive') THEN RAISE EXCEPTION 'Only an owner or admin can change a closed item'; END IF;
  END IF;

  v_default := v_found + grc.vuln_sla(p_tenant, v_sev);
  IF v_due IS NULL THEN v_due := v_default; END IF;
  IF v_due < v_found THEN RAISE EXCEPTION 'The fix-by date can''t be before it was found'; END IF;
  IF v_due > v_default AND NOT v_mgr AND v_due IS DISTINCT FROM v.due_on THEN RAISE EXCEPTION 'Only an owner or admin can give more time than the SLA'; END IF;
  IF v_due <> v_default AND length(btrim(coalesce(p_data->>'due_reason', ''))) = 0 THEN RAISE EXCEPTION 'Say why the fix-by date differs from the SLA'; END IF;

  IF v_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 9224));
    SELECT coalesce(max(ref_number), 0) + 1 INTO v_next FROM grc.vulnerabilities WHERE tenant_id = p_tenant;
    INSERT INTO grc.vulnerabilities (tenant_id, ref_number, title, severity, due_on, reported_by)
      VALUES (p_tenant, v_next, v_title, v_sev, v_due, auth.uid()) RETURNING id INTO v_id;
  END IF;
  UPDATE grc.vulnerabilities SET title = v_title, description = nullif(btrim(p_data->>'description'), ''), asset = nullif(btrim(p_data->>'asset'), ''),
    severity = v_sev, cvss = v_cvss, cve = v_cve, source = coalesce(nullif(p_data->>'source', ''), 'scan'), found_on = v_found, due_on = v_due,
    due_reason = CASE WHEN v_due <> v_default THEN nullif(btrim(p_data->>'due_reason'), '') END, owner_id = v_owner,
    risk_id = CASE WHEN v_mgr THEN v_risk ELSE risk_id END, updated_at = now()
  WHERE id = v_id AND tenant_id = p_tenant RETURNING * INTO v;

  IF v.owner_id IS NOT NULL AND v.owner_id IS DISTINCT FROM auth.uid() THEN
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    VALUES (p_tenant, v.owner_id, left('Vulnerability to fix: ' || v.title, 200),
      format('%s severity. Fix by %s.', initcap(v.severity), to_char(v.due_on, 'FMDD Mon YYYY')),
      '/saas/governance/vulnerabilities?id=' || v.id, 'vuln-owner-' || v.id || '-' || v.owner_id)
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  END IF;
  RETURN v_id;
END $$;

-- ============================================================ status: in progress, fixed, accepted, false positive, reopen
CREATE FUNCTION grc.vulnerability_status(p_tenant UUID, p_id UUID, p_status TEXT, p_data JSONB DEFAULT '{}'::jsonb)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v grc.vulnerabilities; v_mgr BOOLEAN; v_role TEXT; v_fixed DATE := coalesce(nullif(p_data->>'fixed_on', '')::date, current_date);
  v_until DATE := nullif(p_data->>'accepted_until', '')::date; v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role <> 'viewer', 'Your role can only view this company');
  v_mgr := grc.vuln_manager(p_tenant);
  SELECT * INTO v FROM grc.vulnerabilities WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR NOT grc.vuln_can_see(p_tenant, v) THEN RAISE EXCEPTION 'Vulnerability not found'; END IF;
  IF length(v_note) > 4000 THEN RAISE EXCEPTION 'Keep the note under 4,000 characters'; END IF;

  IF p_status IN ('open', 'in_progress') THEN
    IF v.status IN ('accepted', 'false_positive') AND NOT v_mgr THEN RAISE EXCEPTION 'Only an owner or admin can reopen this'; END IF;
    UPDATE grc.vulnerabilities SET status = p_status, fixed_on = NULL, accepted_reason = NULL, accepted_until = NULL, accepted_by = NULL, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_status = 'fixed' THEN
    IF v_fixed > current_date OR v_fixed < v.found_on THEN RAISE EXCEPTION 'The fixed date must be between when it was found and today'; END IF;
    IF v_note IS NULL THEN RAISE EXCEPTION 'Say how it was fixed, for example the patch or version'; END IF;
    UPDATE grc.vulnerabilities SET status = 'fixed', fixed_on = v_fixed, fix_notes = v_note, updated_at = now() WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_status IN ('accepted', 'false_positive') THEN
    IF NOT v_mgr THEN RAISE EXCEPTION 'Only an owner or admin can accept a risk or mark a false positive'; END IF;
    IF v_note IS NULL THEN RAISE EXCEPTION 'Say why'; END IF;
    IF p_status = 'accepted' AND (v_until IS NULL OR v_until <= current_date OR v_until > current_date + 730) THEN
      RAISE EXCEPTION 'Choose a review date within the next two years';
    END IF;
    UPDATE grc.vulnerabilities SET status = p_status, accepted_reason = v_note, accepted_until = CASE WHEN p_status = 'accepted' THEN v_until END,
      accepted_by = auth.uid(), fixed_on = NULL, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Choose a status';
  END IF;
END $$;

-- ============================================================ SLA settings
CREATE FUNCTION grc.save_vuln_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c INT := nullif(p_data->>'critical', '')::int; h INT := nullif(p_data->>'high', '')::int;
  m INT := nullif(p_data->>'medium', '')::int; l INT := nullif(p_data->>'low', '')::int;
BEGIN
  IF NOT grc.vuln_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change the SLAs'; END IF;
  PERFORM access.check(p_tenant, true, true, 'Not allowed');
  IF c IS NULL OR h IS NULL OR m IS NULL OR l IS NULL THEN RAISE EXCEPTION 'Enter days for every severity'; END IF;
  IF c NOT BETWEEN 1 AND 365 OR h NOT BETWEEN 1 AND 365 OR m NOT BETWEEN 1 AND 730 OR l NOT BETWEEN 1 AND 730 THEN RAISE EXCEPTION 'Days must be between 1 and 365 (730 for medium and low)'; END IF;
  IF NOT (c <= h AND h <= m AND m <= l) THEN RAISE EXCEPTION 'More severe items need the same or a shorter SLA'; END IF;
  INSERT INTO grc.vuln_settings (tenant_id, sla_critical, sla_high, sla_medium, sla_low) VALUES (p_tenant, c, h, m, l)
  ON CONFLICT (tenant_id) DO UPDATE SET sla_critical = c, sla_high = h, sla_medium = m, sla_low = l, updated_at = now();
END $$;

CREATE FUNCTION grc.delete_vulnerability(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT grc.vuln_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can delete'; END IF;
  PERFORM access.check(p_tenant, true, true, 'Not allowed');
  DELETE FROM grc.vulnerabilities WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vulnerability not found'; END IF;
END $$;

-- ============================================================ daily SLA alerts (cron)
CREATE FUNCTION grc.vuln_alerts()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n INT;
BEGIN
  WITH due AS (
    SELECT v.* FROM grc.vulnerabilities v
    WHERE (v.status IN ('open', 'in_progress') AND v.due_on <= current_date + 3)
       OR (v.status = 'accepted' AND v.accepted_until <= current_date)
  ), targets AS (
    SELECT d.id, d.tenant_id, d.title, d.severity, d.due_on, d.status, d.accepted_until, m.user_id AS target
    FROM due d JOIN public.tenant_members m ON m.tenant_id = d.tenant_id AND m.role IN ('owner', 'admin')
    WHERE NOT demo.is_demo_tenant(d.tenant_id)
    UNION
    SELECT d.id, d.tenant_id, d.title, d.severity, d.due_on, d.status, d.accepted_until, d.owner_id
    FROM due d WHERE d.owner_id IS NOT NULL AND NOT demo.is_demo_tenant(d.tenant_id)
  )
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT t.tenant_id, t.target,
    left(CASE WHEN t.status = 'accepted' THEN 'Accepted risk to review: ' WHEN t.due_on < current_date THEN 'Past its fix-by date: ' ELSE 'Due to be fixed soon: ' END || t.title, 200),
    CASE WHEN t.status = 'accepted' THEN 'The acceptance has reached its review date.'
         ELSE format('%s severity. Fix by %s.', initcap(t.severity), to_char(t.due_on, 'FMDD Mon YYYY')) END,
    '/saas/governance/vulnerabilities?id=' || t.id,
    'vuln-' || t.id || '-' || CASE WHEN t.status = 'accepted' THEN 'review-' || t.accepted_until WHEN t.due_on < current_date THEN 'overdue-' || t.due_on ELSE 'soon-' || t.due_on END
  FROM targets t
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

REVOKE EXECUTE ON FUNCTION grc.vuln_manager(UUID), grc.vuln_can_see(UUID, grc.vulnerabilities), grc.vuln_sla(UUID, TEXT),
  grc.vulnerabilities_list(UUID), grc.save_vulnerability(UUID, UUID, JSONB), grc.vulnerability_status(UUID, UUID, TEXT, JSONB),
  grc.save_vuln_settings(UUID, JSONB), grc.delete_vulnerability(UUID, UUID), grc.vuln_alerts() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION grc.vuln_manager(UUID), grc.vuln_can_see(UUID, grc.vulnerabilities), grc.vuln_sla(UUID, TEXT),
  grc.vulnerabilities_list(UUID), grc.save_vulnerability(UUID, UUID, JSONB), grc.vulnerability_status(UUID, UUID, TEXT, JSONB),
  grc.save_vuln_settings(UUID, JSONB), grc.delete_vulnerability(UUID, UUID) TO authenticated;

SELECT cron.schedule('vulnerability-sla-alerts', '2 7 * * *', 'SELECT grc.vuln_alerts()');

NOTIFY pgrst, 'reload schema';
