-- 890: Supplier security reviews (third-party risk) in Governance, /saas/governance/vendor-risk
-- * A vendor profile sits on an existing supplier (accounting.vendors), one per supplier. Nothing is copied: the name,
--   email and status come from the supplier record.
-- * Profile: how critical the supplier is (low, medium, high, critical), what data it can reach (none, internal,
--   personal, special category), the services it provides, an owner and an optional link to a risk in grc.risks.
-- * Review frequency comes from the risk: high tier (critical, special category data, or high and personal data) every
--   6 months, medium tier (high, medium or personal data) every 12 months, low tier every 24 months. An owner can pick
--   another frequency, but a supplier rated high or critical on its last assessment is always reviewed within 6 months.
-- * Questionnaire templates (grc.vendor_templates, grc.vendor_template_questions). A starter security template of 20
--   questions covers access control, encryption, incident response, backups, subprocessors and certifications.
-- * Assessments copy the template's questions (grc.vendor_answers), so later template edits don't change past answers.
--   Answers are yes, partly, no or not applicable, each question weighted 1 to 3. The score is the weighted share of
--   yes (partly counts half, not applicable is left out). Suggested rating: 85+ low, 70+ medium, 50+ high, below 50
--   critical. The reviewer can pick another rating with a note.
-- * Two ways to answer: manual entry in the app, or the supplier portal: a private link (/vendor-review/<token>) the
--   supplier opens without an account, the same pattern as the carbon figures and quote links. public.vendor_review and
--   public.vendor_review_submit are the only functions anon can call; the token is the key.
-- * Evidence (grc.vendor_evidence): SOC 2 Type I or II, ISO 27001, DPA, pen test, insurance, other, with issue and expiry
--   dates. Files go in the private bucket vendor-evidence at <tenant>/<file>, the petty-cash storage pattern.
-- * Findings (grc.vendor_findings) with severity, owner and due date, and remediation actions under each finding
--   (grc.vendor_actions), each with an owner and a due date.
-- * Links: vendor to processing activities (grc.vendor_processing, to grc.processing_activities, whose processors field
--   is free text) and to the risk register (grc.risks via vendor_profiles.risk_id; raise_vendor_risk creates a third
--   party risk through grc.save_risk).
-- * Bell alerts (crm.notifications, the 812 pattern, daily cron): reviews due in 14 days or overdue, evidence expiring in
--   30 days or expired, remediation actions overdue, and a portal answer coming in.
-- Gates: accounting.require_member / require_manager (Access Brain, module governance). Templates, deleting a profile
-- or a completed assessment need an owner or admin. Every DELETE and UPDATE has a WHERE (pg_safeupdate).

-- ============================================================ tables
CREATE TABLE grc.vendor_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  criticality TEXT NOT NULL DEFAULT 'medium' CHECK (criticality IN ('low', 'medium', 'high', 'critical')),
  data_access TEXT NOT NULL DEFAULT 'none' CHECK (data_access IN ('none', 'internal', 'personal', 'special')),
  services TEXT NOT NULL DEFAULT '' CHECK (length(services) <= 2000),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  contact_email TEXT NOT NULL DEFAULT '' CHECK (length(contact_email) <= 200),
  risk_id UUID REFERENCES grc.risks(id) ON DELETE SET NULL,
  review_months SMALLINT CHECK (review_months IN (3, 6, 12, 24)),
  rating TEXT CHECK (rating IN ('low', 'medium', 'high', 'critical')),
  last_reviewed_on DATE,
  last_review_note TEXT NOT NULL DEFAULT '' CHECK (length(last_review_note) <= 2000),
  next_review_on DATE NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'offboarded')),
  notes TEXT NOT NULL DEFAULT '' CHECK (length(notes) <= 4000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, vendor_id)
);
CREATE INDEX vendor_profiles_due ON grc.vendor_profiles (tenant_id, next_review_on);
CREATE INDEX vendor_profiles_vendor ON grc.vendor_profiles (vendor_id);
CREATE INDEX vendor_profiles_risk ON grc.vendor_profiles (risk_id) WHERE risk_id IS NOT NULL;
CREATE INDEX vendor_profiles_owner ON grc.vendor_profiles (owner_id) WHERE owner_id IS NOT NULL;

CREATE TABLE grc.vendor_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 160),
  description TEXT NOT NULL DEFAULT '' CHECK (length(description) <= 2000),
  starter_key TEXT,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, starter_key)
);

CREATE TABLE grc.vendor_template_questions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  template_id UUID NOT NULL REFERENCES grc.vendor_templates(id) ON DELETE CASCADE,
  position SMALLINT NOT NULL,
  section TEXT NOT NULL CHECK (section IN ('access_control', 'encryption', 'incident_response', 'backups', 'subprocessors', 'certifications', 'other')),
  question TEXT NOT NULL CHECK (length(btrim(question)) BETWEEN 1 AND 500),
  guidance TEXT NOT NULL DEFAULT '' CHECK (length(guidance) <= 1000),
  weight SMALLINT NOT NULL DEFAULT 2 CHECK (weight BETWEEN 1 AND 3)
);
CREATE INDEX vendor_template_questions_tpl ON grc.vendor_template_questions (template_id, position);

CREATE TABLE grc.vendor_assessments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  profile_id UUID NOT NULL REFERENCES grc.vendor_profiles(id) ON DELETE CASCADE,
  template_id UUID REFERENCES grc.vendor_templates(id) ON DELETE SET NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  method TEXT NOT NULL DEFAULT 'manual' CHECK (method IN ('manual', 'portal')),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'sent', 'submitted', 'completed', 'cancelled')),
  token TEXT UNIQUE,
  contact_email TEXT NOT NULL DEFAULT '' CHECK (length(contact_email) <= 200),
  message TEXT NOT NULL DEFAULT '' CHECK (length(message) <= 2000),
  due_on DATE,
  sent_at TIMESTAMPTZ,
  respondent TEXT NOT NULL DEFAULT '' CHECK (length(respondent) <= 160),
  submitted_at TIMESTAMPTZ,
  score NUMERIC(5, 1),
  suggested_rating TEXT CHECK (suggested_rating IN ('low', 'medium', 'high', 'critical')),
  rating TEXT CHECK (rating IN ('low', 'medium', 'high', 'critical')),
  rating_note TEXT NOT NULL DEFAULT '' CHECK (length(rating_note) <= 2000),
  completed_on DATE,
  completed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (method = 'manual' OR token IS NOT NULL)
);
CREATE INDEX vendor_assessments_profile ON grc.vendor_assessments (profile_id, created_at DESC);
CREATE INDEX vendor_assessments_tenant ON grc.vendor_assessments (tenant_id, status);
CREATE INDEX vendor_assessments_template ON grc.vendor_assessments (template_id) WHERE template_id IS NOT NULL;

CREATE TABLE grc.vendor_answers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  assessment_id UUID NOT NULL REFERENCES grc.vendor_assessments(id) ON DELETE CASCADE,
  position SMALLINT NOT NULL,
  section TEXT NOT NULL,
  question TEXT NOT NULL,
  guidance TEXT NOT NULL DEFAULT '',
  weight SMALLINT NOT NULL DEFAULT 2 CHECK (weight BETWEEN 1 AND 3),
  answer TEXT CHECK (answer IN ('yes', 'partial', 'no', 'na')),
  comment TEXT NOT NULL DEFAULT '' CHECK (length(comment) <= 2000)
);
CREATE INDEX vendor_answers_assessment ON grc.vendor_answers (assessment_id, position);

CREATE TABLE grc.vendor_evidence (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  profile_id UUID NOT NULL REFERENCES grc.vendor_profiles(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('soc2_type1', 'soc2_type2', 'iso27001', 'dpa', 'pen_test', 'insurance', 'other')),
  title TEXT NOT NULL DEFAULT '' CHECK (length(title) <= 200),
  issued_on DATE,
  expires_on DATE,
  file_path TEXT CHECK (file_path IS NULL OR length(file_path) <= 300),
  file_name TEXT NOT NULL DEFAULT '' CHECK (length(file_name) <= 200),
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 2000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (expires_on IS NULL OR issued_on IS NULL OR expires_on >= issued_on)
);
CREATE INDEX vendor_evidence_profile ON grc.vendor_evidence (profile_id);
CREATE INDEX vendor_evidence_expiry ON grc.vendor_evidence (tenant_id, expires_on) WHERE expires_on IS NOT NULL;

CREATE TABLE grc.vendor_findings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  profile_id UUID NOT NULL REFERENCES grc.vendor_profiles(id) ON DELETE CASCADE,
  assessment_id UUID REFERENCES grc.vendor_assessments(id) ON DELETE SET NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 300),
  detail TEXT NOT NULL DEFAULT '' CHECK (length(detail) <= 4000),
  severity TEXT NOT NULL DEFAULT 'medium' CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'in_progress', 'resolved', 'accepted')),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  due_on DATE,
  closed_on DATE,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX vendor_findings_profile ON grc.vendor_findings (profile_id);
CREATE INDEX vendor_findings_assessment ON grc.vendor_findings (assessment_id) WHERE assessment_id IS NOT NULL;
CREATE INDEX vendor_findings_owner ON grc.vendor_findings (owner_id) WHERE owner_id IS NOT NULL;

CREATE TABLE grc.vendor_actions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  finding_id UUID NOT NULL REFERENCES grc.vendor_findings(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 300),
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 2000),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  due_on DATE,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'in_progress', 'done')),
  done_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX vendor_actions_finding ON grc.vendor_actions (finding_id);
CREATE INDEX vendor_actions_owner ON grc.vendor_actions (owner_id) WHERE owner_id IS NOT NULL;

CREATE TABLE grc.vendor_processing (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  profile_id UUID NOT NULL REFERENCES grc.vendor_profiles(id) ON DELETE CASCADE,
  activity_id UUID NOT NULL REFERENCES grc.processing_activities(id) ON DELETE CASCADE,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (profile_id, activity_id)
);
CREATE INDEX vendor_processing_activity ON grc.vendor_processing (activity_id);

-- ============================================================ row level security (read for members; writes go through the functions)
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['vendor_profiles', 'vendor_templates', 'vendor_template_questions', 'vendor_assessments', 'vendor_answers',
      'vendor_evidence', 'vendor_findings', 'vendor_actions', 'vendor_processing'] LOOP
    EXECUTE format('ALTER TABLE grc.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON grc.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('REVOKE ALL ON grc.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON grc.%I TO authenticated', t);
    EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row()', t);
  END LOOP;
END $$;
-- The portal token is a secret: signed-in users can read every column but the token (the functions show it to the company)
REVOKE SELECT ON grc.vendor_assessments FROM authenticated;
GRANT SELECT (id, tenant_id, profile_id, template_id, title, method, status, contact_email, message, due_on, sent_at, respondent,
  submitted_at, score, suggested_rating, rating, rating_note, completed_on, completed_by, created_by, created_at, updated_at)
  ON grc.vendor_assessments TO authenticated;

-- ============================================================ evidence files: vendor-evidence/<tenant>/<file>
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('vendor-evidence', 'vendor-evidence', false, 20971520, ARRAY['application/pdf', 'image/jpeg', 'image/png', 'image/webp',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document', 'application/msword', 'application/zip', 'text/plain'])
ON CONFLICT (id) DO NOTHING;

CREATE FUNCTION grc.can_use_vendor_file(p_name TEXT, p_write BOOLEAN)
RETURNS BOOLEAN
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE folders TEXT[] := storage.foldername(p_name); v_tenant UUID;
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 1 THEN RETURN false; END IF;
  BEGIN v_tenant := folders[1]::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  RETURN EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = v_tenant AND user_id = auth.uid() AND (NOT p_write OR role <> 'viewer'));
END $$;

DROP POLICY IF EXISTS vendor_evidence_read ON storage.objects;
CREATE POLICY vendor_evidence_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'vendor-evidence' AND grc.can_use_vendor_file(name, false));
DROP POLICY IF EXISTS vendor_evidence_upload ON storage.objects;
CREATE POLICY vendor_evidence_upload ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'vendor-evidence' AND grc.can_use_vendor_file(name, true));
DROP POLICY IF EXISTS vendor_evidence_remove ON storage.objects;
CREATE POLICY vendor_evidence_remove ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'vendor-evidence' AND grc.can_use_vendor_file(name, true));

-- ============================================================ helpers
-- Risk tier from how critical the supplier is and what data it reaches
CREATE FUNCTION grc.vendor_tier(p_criticality TEXT, p_access TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_criticality = 'critical' OR p_access = 'special' OR (p_criticality = 'high' AND p_access = 'personal') THEN 'high'
    WHEN p_criticality IN ('high', 'medium') OR p_access = 'personal' THEN 'medium'
    ELSE 'low' END;
$$;

-- Months between reviews: from the tier, or the owner's choice, and never more than 6 when rated high or critical
CREATE FUNCTION grc.vendor_review_months(p_criticality TEXT, p_access TEXT, p_rating TEXT, p_override SMALLINT)
RETURNS INT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p_rating IN ('high', 'critical') THEN least(m, 6) ELSE m END
  FROM (SELECT coalesce(p_override::int, CASE grc.vendor_tier(p_criticality, p_access) WHEN 'high' THEN 6 WHEN 'medium' THEN 12 ELSE 24 END) AS m) x;
$$;

CREATE FUNCTION grc.vendor_rating_of(p_score NUMERIC)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p_score IS NULL THEN NULL WHEN p_score >= 85 THEN 'low' WHEN p_score >= 70 THEN 'medium' WHEN p_score >= 50 THEN 'high' ELSE 'critical' END;
$$;

-- Weighted score out of 100: yes counts fully, partly counts half, not applicable is left out
CREATE FUNCTION grc.vendor_score(p_assessment UUID)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE WHEN sum(weight) FILTER (WHERE answer IN ('yes', 'partial', 'no')) > 0 THEN
    round(100.0 * sum(weight * CASE answer WHEN 'yes' THEN 1 WHEN 'partial' THEN 0.5 ELSE 0 END) FILTER (WHERE answer IN ('yes', 'partial', 'no'))
      / sum(weight) FILTER (WHERE answer IN ('yes', 'partial', 'no')), 1) END
  FROM grc.vendor_answers WHERE assessment_id = p_assessment;
$$;

-- Recalculates when the next review is due (from the last review, or from when the profile was added)
CREATE FUNCTION grc.vendor_set_next_review(p_profile UUID)
RETURNS DATE
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_next DATE;
BEGIN
  UPDATE grc.vendor_profiles p SET next_review_on = (coalesce(p.last_reviewed_on, p.created_at::date)
      + make_interval(months => grc.vendor_review_months(p.criticality, p.data_access, p.rating, p.review_months)))::date
  WHERE p.id = p_profile RETURNING p.next_review_on INTO v_next;
  RETURN v_next;
END;
$$;

-- Bell alert to the supplier's owner, or to owners and admins when it has no owner (not the person acting)
CREATE FUNCTION grc.vendor_notify(p_profile UUID, p_title TEXT, p_body TEXT, p_key TEXT, p_extra UUID DEFAULT NULL)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p.tenant_id, u.user_id, left(p_title, 200), left(p_body, 1000), '/saas/governance/vendor-risk?id=' || p.id, p_key
  FROM grc.vendor_profiles p
  CROSS JOIN LATERAL (
    SELECT p.owner_id AS user_id WHERE p.owner_id IS NOT NULL
      AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p.tenant_id AND m.user_id = p.owner_id)
    UNION
    SELECT m.user_id FROM public.tenant_members m WHERE m.tenant_id = p.tenant_id AND m.role IN ('owner', 'admin') AND p.owner_id IS NULL
    UNION
    SELECT p_extra WHERE p_extra IS NOT NULL AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p.tenant_id AND m.user_id = p_extra)
  ) u
  WHERE p.id = p_profile AND u.user_id IS DISTINCT FROM auth.uid()
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- The 20 question starter security template, created once per company
CREATE FUNCTION grc.vendor_starter_template(p_tenant UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id UUID;
BEGIN
  SELECT id INTO v_id FROM grc.vendor_templates WHERE tenant_id = p_tenant AND starter_key = 'security_v1';
  IF v_id IS NOT NULL THEN RETURN v_id; END IF;
  INSERT INTO grc.vendor_templates (tenant_id, name, description, starter_key, created_by)
  VALUES (p_tenant, 'Security review', 'Starter questions on access control, encryption, incident response, backups, subprocessors and certifications. Edit them to fit your suppliers.', 'security_v1', auth.uid())
  RETURNING id INTO v_id;
  INSERT INTO grc.vendor_template_questions (tenant_id, template_id, position, section, question, guidance, weight)
  SELECT p_tenant, v_id, q.pos, q.section, q.question, q.guidance, q.weight FROM (VALUES
    (1, 'access_control', 'Do you require multi-factor authentication for all staff who can reach systems holding our data?', 'Include remote access, email and admin consoles.', 3),
    (2, 'access_control', 'Is access to our data limited to staff who need it, and reviewed at least every 6 months?', '', 2),
    (3, 'access_control', 'Do you remove access within one working day when someone leaves or changes role?', '', 2),
    (4, 'access_control', 'Are admin accounts separate from everyday accounts, and is their activity logged?', '', 2),
    (5, 'encryption', 'Is our data encrypted in transit using TLS 1.2 or higher?', '', 3),
    (6, 'encryption', 'Is our data encrypted at rest, including in backups?', 'Say which standard, for example AES-256.', 3),
    (7, 'encryption', 'Are encryption keys kept in a key management service with restricted access?', '', 2),
    (8, 'incident_response', 'Do you have a written incident response plan that you test at least once a year?', '', 2),
    (9, 'incident_response', 'Will you tell us within 48 hours of finding a security incident or personal data breach that affects our data?', 'Data protection law often gives us 72 hours to tell the regulator.', 3),
    (10, 'incident_response', 'Do you keep a log of security incidents and share the root cause with affected customers?', '', 1),
    (11, 'backups', 'Do you back up our data at least once a day?', '', 2),
    (12, 'backups', 'Are backups kept apart from live systems, in another location or account?', '', 2),
    (13, 'backups', 'Do you test restoring from a backup at least once a year?', '', 2),
    (14, 'backups', 'Do you have a continuity plan with set recovery time and recovery point targets?', 'Give the targets in the comment.', 1),
    (15, 'subprocessors', 'Do you keep a list of the subprocessors that handle our data, and share it with us?', '', 2),
    (16, 'subprocessors', 'Will you tell us before adding or changing a subprocessor, so we can object?', '', 2),
    (17, 'subprocessors', 'Do your subprocessors sign data protection and security terms at least as strict as yours?', '', 2),
    (18, 'subprocessors', 'Is our data stored and processed only in the countries you have told us about?', 'List the countries in the comment.', 2),
    (19, 'certifications', 'Do you hold a current SOC 2 Type II report or ISO 27001 certificate that covers the service you provide us?', 'Upload the report or certificate as evidence.', 3),
    (20, 'certifications', 'Is an independent penetration test done at least once a year, with high findings fixed?', '', 2)
  ) AS q(pos, section, question, guidance, weight);
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.vendor_people_name(p_user UUID)
RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT CASE WHEN p_user IS NULL THEN NULL ELSE grc.person_name(p_user) END; $$;

-- ============================================================ list
CREATE FUNCTION grc.vendor_risk(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM grc.must_read(p_tenant);
  RETURN (
    WITH p AS (
      SELECT x.*, v.name AS vendor_name, v.email AS vendor_email, coalesce(v.is_active, true) AS vendor_active,
        grc.vendor_tier(x.criticality, x.data_access) AS tier,
        grc.vendor_review_months(x.criticality, x.data_access, x.rating, x.review_months) AS months
      FROM grc.vendor_profiles x JOIN accounting.vendors v ON v.id = x.vendor_id WHERE x.tenant_id = p_tenant
    ), ev AS (
      SELECT e.profile_id, count(*) AS n,
        count(*) FILTER (WHERE e.expires_on < current_date) AS expired,
        count(*) FILTER (WHERE e.expires_on >= current_date AND e.expires_on <= current_date + 60) AS expiring,
        bool_or(e.kind IN ('soc2_type2', 'soc2_type1', 'iso27001') AND (e.expires_on IS NULL OR e.expires_on >= current_date)) AS has_cert,
        bool_or(e.kind = 'dpa' AND (e.expires_on IS NULL OR e.expires_on >= current_date)) AS has_dpa,
        min(e.expires_on) FILTER (WHERE e.expires_on >= current_date) AS next_expiry
      FROM grc.vendor_evidence e WHERE e.tenant_id = p_tenant GROUP BY e.profile_id
    ), fi AS (
      SELECT f.profile_id, count(*) FILTER (WHERE f.status IN ('open', 'in_progress')) AS open,
        count(*) FILTER (WHERE f.status IN ('open', 'in_progress') AND f.due_on < current_date) AS late
      FROM grc.vendor_findings f WHERE f.tenant_id = p_tenant GROUP BY f.profile_id
    ), la AS (
      SELECT DISTINCT ON (a.profile_id) a.profile_id, a.id, a.title, a.status, a.score, a.rating, a.completed_on, a.method
      FROM grc.vendor_assessments a WHERE a.tenant_id = p_tenant AND a.status <> 'cancelled'
      ORDER BY a.profile_id, a.created_at DESC
    ), act AS (
      SELECT count(*) FILTER (WHERE a.status <> 'done') AS n_open, count(*) FILTER (WHERE a.status <> 'done' AND a.due_on < current_date) AS n_late
      FROM grc.vendor_actions a WHERE a.tenant_id = p_tenant
    )
    SELECT json_build_object(
      'profiles', coalesce((SELECT json_agg(json_build_object(
          'id', p.id, 'vendor_id', p.vendor_id, 'vendor_name', p.vendor_name, 'vendor_email', p.vendor_email, 'vendor_active', p.vendor_active,
          'criticality', p.criticality, 'data_access', p.data_access, 'services', p.services, 'owner_id', p.owner_id,
          'owner', grc.vendor_people_name(p.owner_id), 'contact_email', p.contact_email, 'risk_id', p.risk_id,
          'risk', (SELECT json_build_object('id', r.id, 'ref', r.ref, 'title', r.title, 'status', r.status, 'residual_score', r.residual_score)
                   FROM grc.risks r WHERE r.id = p.risk_id),
          'review_months', p.review_months, 'effective_months', p.months, 'tier', p.tier, 'rating', p.rating,
          'last_reviewed_on', p.last_reviewed_on, 'last_review_note', p.last_review_note, 'next_review_on', p.next_review_on,
          'status', p.status, 'notes', p.notes, 'updated_at', p.updated_at,
          'evidence', json_build_object('count', coalesce(ev.n, 0), 'expired', coalesce(ev.expired, 0), 'expiring', coalesce(ev.expiring, 0),
            'has_cert', coalesce(ev.has_cert, false), 'has_dpa', coalesce(ev.has_dpa, false), 'next_expiry', ev.next_expiry),
          'open_findings', coalesce(fi.open, 0), 'late_findings', coalesce(fi.late, 0),
          'latest', CASE WHEN la.id IS NOT NULL THEN json_build_object('id', la.id, 'title', la.title, 'status', la.status, 'score', la.score,
            'rating', la.rating, 'completed_on', la.completed_on, 'method', la.method) END)
          ORDER BY p.status, p.next_review_on, p.vendor_name)
        FROM p LEFT JOIN ev ON ev.profile_id = p.id LEFT JOIN fi ON fi.profile_id = p.id LEFT JOIN la ON la.profile_id = p.id), '[]'::json),
      'stats', json_build_object(
        'active', (SELECT count(*) FROM p WHERE p.status = 'active'),
        'high_tier', (SELECT count(*) FROM p WHERE p.status = 'active' AND p.tier = 'high'),
        'rated_high', (SELECT count(*) FROM p WHERE p.status = 'active' AND p.rating IN ('high', 'critical')),
        'unrated', (SELECT count(*) FROM p WHERE p.status = 'active' AND p.rating IS NULL),
        'reviews_overdue', (SELECT count(*) FROM p WHERE p.status = 'active' AND p.next_review_on < current_date),
        'reviews_soon', (SELECT count(*) FROM p WHERE p.status = 'active' AND p.next_review_on BETWEEN current_date AND current_date + 30),
        'evidence_expired', (SELECT coalesce(sum(ev.expired), 0) FROM ev JOIN p ON p.id = ev.profile_id WHERE p.status = 'active'),
        'evidence_expiring', (SELECT coalesce(sum(ev.expiring), 0) FROM ev JOIN p ON p.id = ev.profile_id WHERE p.status = 'active'),
        'open_findings', (SELECT coalesce(sum(fi.open), 0) FROM fi),
        'late_findings', (SELECT coalesce(sum(fi.late), 0) FROM fi),
        'open_actions', (SELECT n_open FROM act), 'late_actions', (SELECT n_late FROM act),
        'waiting', (SELECT count(*) FROM grc.vendor_assessments a WHERE a.tenant_id = p_tenant AND a.status IN ('draft', 'sent', 'submitted'))),
      'suppliers', coalesce((SELECT json_agg(json_build_object('id', v.id, 'name', v.name, 'email', v.email) ORDER BY v.name)
        FROM accounting.vendors v WHERE v.tenant_id = p_tenant AND coalesce(v.is_active, true)
          AND NOT EXISTS (SELECT 1 FROM grc.vendor_profiles x WHERE x.vendor_id = v.id)), '[]'::json),
      'templates', coalesce((SELECT json_agg(json_build_object('id', t.id, 'name', t.name, 'description', t.description, 'status', t.status,
          'is_starter', t.starter_key IS NOT NULL,
          'questions', coalesce((SELECT json_agg(json_build_object('id', q.id, 'position', q.position, 'section', q.section, 'question', q.question,
            'guidance', q.guidance, 'weight', q.weight) ORDER BY q.position) FROM grc.vendor_template_questions q WHERE q.template_id = t.id), '[]'::json),
          'used', (SELECT count(*) FROM grc.vendor_assessments a WHERE a.template_id = t.id)) ORDER BY t.status, t.name)
        FROM grc.vendor_templates t WHERE t.tenant_id = p_tenant), '[]'::json),
      'risks', coalesce((SELECT json_agg(json_build_object('id', r.id, 'ref', r.ref, 'title', r.title, 'category', r.category) ORDER BY r.ref)
        FROM grc.risks r WHERE r.tenant_id = p_tenant AND r.status = 'open'), '[]'::json),
      'activities', coalesce((SELECT json_agg(json_build_object('id', a.id, 'name', a.name, 'processors', a.processors, 'status', a.status) ORDER BY a.name)
        FROM grc.processing_activities a WHERE a.tenant_id = p_tenant), '[]'::json),
      'people', grc.people(p_tenant),
      'can_manage', grc.is_manager(p_tenant)
    )
  );
END;
$$;

-- One supplier: assessments with answers, evidence, findings with actions, processing activities
CREATE FUNCTION grc.vendor_risk_detail(p_tenant UUID, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_name TEXT;
BEGIN
  PERFORM grc.must_read(p_tenant);
  SELECT v.name INTO v_name FROM grc.vendor_profiles p JOIN accounting.vendors v ON v.id = p.vendor_id WHERE p.id = p_id AND p.tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'id', p_id,
    'assessments', coalesce((SELECT json_agg(json_build_object(
        'id', a.id, 'title', a.title, 'method', a.method, 'status', a.status,
        'token', CASE WHEN a.method = 'portal' AND a.status IN ('sent', 'submitted') THEN a.token END,
        'contact_email', a.contact_email, 'message', a.message, 'due_on', a.due_on, 'sent_at', a.sent_at,
        'respondent', a.respondent, 'submitted_at', a.submitted_at, 'score', a.score, 'live_score', grc.vendor_score(a.id),
        'suggested_rating', a.suggested_rating, 'rating', a.rating, 'rating_note', a.rating_note,
        'completed_on', a.completed_on, 'completed_by', grc.vendor_people_name(a.completed_by), 'created_at', a.created_at,
        'answers', coalesce((SELECT json_agg(json_build_object('id', x.id, 'position', x.position, 'section', x.section, 'question', x.question,
          'guidance', x.guidance, 'weight', x.weight, 'answer', x.answer, 'comment', x.comment) ORDER BY x.position)
          FROM grc.vendor_answers x WHERE x.assessment_id = a.id), '[]'::json))
        ORDER BY a.created_at DESC) FROM grc.vendor_assessments a WHERE a.profile_id = p_id), '[]'::json),
    'evidence', coalesce((SELECT json_agg(json_build_object('id', e.id, 'kind', e.kind, 'title', e.title, 'issued_on', e.issued_on,
        'expires_on', e.expires_on, 'file_path', e.file_path, 'file_name', e.file_name, 'note', e.note, 'created_at', e.created_at)
        ORDER BY e.expires_on NULLS LAST, e.created_at DESC) FROM grc.vendor_evidence e WHERE e.profile_id = p_id), '[]'::json),
    'findings', coalesce((SELECT json_agg(json_build_object('id', f.id, 'assessment_id', f.assessment_id, 'title', f.title, 'detail', f.detail,
        'severity', f.severity, 'status', f.status, 'owner_id', f.owner_id, 'owner', grc.vendor_people_name(f.owner_id), 'due_on', f.due_on,
        'closed_on', f.closed_on, 'created_at', f.created_at,
        'actions', coalesce((SELECT json_agg(json_build_object('id', a.id, 'title', a.title, 'note', a.note, 'owner_id', a.owner_id,
          'owner', grc.vendor_people_name(a.owner_id), 'due_on', a.due_on, 'status', a.status, 'done_at', a.done_at) ORDER BY a.created_at)
          FROM grc.vendor_actions a WHERE a.finding_id = f.id), '[]'::json))
        ORDER BY f.status IN ('resolved', 'accepted'), CASE f.severity WHEN 'critical' THEN 1 WHEN 'high' THEN 2 WHEN 'medium' THEN 3 ELSE 4 END, f.due_on NULLS LAST)
        FROM grc.vendor_findings f WHERE f.profile_id = p_id), '[]'::json),
    'processing', coalesce((SELECT json_agg(json_build_object('link_id', l.id, 'activity_id', a.id, 'name', a.name, 'status', a.status,
        'special_category', a.special_category) ORDER BY a.name)
        FROM grc.vendor_processing l JOIN grc.processing_activities a ON a.id = l.activity_id WHERE l.profile_id = p_id), '[]'::json),
    -- Activities that name this supplier in their processors text but aren't linked yet
    'suggested', coalesce((SELECT json_agg(json_build_object('id', a.id, 'name', a.name) ORDER BY a.name)
        FROM grc.processing_activities a WHERE a.tenant_id = p_tenant AND length(v_name) >= 3
          AND position(lower(v_name) IN lower(a.processors)) > 0
          AND NOT EXISTS (SELECT 1 FROM grc.vendor_processing l WHERE l.profile_id = p_id AND l.activity_id = a.id)), '[]'::json)
  );
END;
$$;

-- ============================================================ profile
CREATE FUNCTION grc.save_vendor_profile(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_vendor UUID := grc.uuid_or_null(p_data->>'vendor_id');
  v_crit TEXT := coalesce(nullif(p_data->>'criticality', ''), 'medium');
  v_access TEXT := coalesce(nullif(p_data->>'data_access', ''), 'none');
  v_months SMALLINT;
  v_risk UUID := grc.uuid_or_null(p_data->>'risk_id');
  v_email TEXT := lower(btrim(coalesce(p_data->>'contact_email', '')));
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'active');
  v_last DATE := grc.date_or_null(p_data->>'last_reviewed_on');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_crit NOT IN ('low', 'medium', 'high', 'critical') THEN RAISE EXCEPTION 'Choose how critical the supplier is'; END IF;
  IF v_access NOT IN ('none', 'internal', 'personal', 'special') THEN RAISE EXCEPTION 'Choose what data the supplier can reach'; END IF;
  IF v_status NOT IN ('active', 'offboarded') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  BEGIN v_months := nullif(p_data->>'review_months', '')::smallint; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Choose a review frequency'; END;
  IF v_months IS NOT NULL AND v_months NOT IN (3, 6, 12, 24) THEN RAISE EXCEPTION 'Choose a review frequency'; END IF;
  IF v_email <> '' AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF length(coalesce(p_data->>'services', '')) > 2000 THEN RAISE EXCEPTION 'Services can be up to 2,000 characters'; END IF;
  IF length(coalesce(p_data->>'notes', '')) > 4000 THEN RAISE EXCEPTION 'Notes can be up to 4,000 characters'; END IF;
  IF v_risk IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.risks WHERE id = v_risk AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a risk from your register'; END IF;
  IF v_last > current_date THEN RAISE EXCEPTION 'The last review can''t be in the future'; END IF;

  IF p_id IS NULL THEN
    IF v_vendor IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose one of your suppliers'; END IF;
    IF EXISTS (SELECT 1 FROM grc.vendor_profiles WHERE tenant_id = p_tenant AND vendor_id = v_vendor) THEN RAISE EXCEPTION 'This supplier already has a security profile'; END IF;
    INSERT INTO grc.vendor_profiles (tenant_id, vendor_id, criticality, data_access, services, owner_id, contact_email, risk_id, review_months,
      last_reviewed_on, next_review_on, status, notes, created_by)
    VALUES (p_tenant, v_vendor, v_crit, v_access, btrim(coalesce(p_data->>'services', '')),
      coalesce(grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id')), CASE WHEN p_data ? 'owner_id' THEN NULL ELSE auth.uid() END),
      v_email, v_risk, v_months, v_last, current_date, v_status, btrim(coalesce(p_data->>'notes', '')), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.vendor_profiles SET criticality = v_crit, data_access = v_access, services = btrim(coalesce(p_data->>'services', '')),
      owner_id = grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id')), contact_email = v_email, risk_id = v_risk,
      review_months = v_months, last_reviewed_on = CASE WHEN p_data ? 'last_reviewed_on' THEN v_last ELSE last_reviewed_on END,
      status = v_status, notes = btrim(coalesce(p_data->>'notes', '')), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  PERFORM grc.vendor_set_next_review(v_id);
  RETURN v_id;
END;
$$;

-- Marks the supplier reviewed today and sets the next review
CREATE FUNCTION grc.review_vendor(p_tenant UUID, p_id UUID, p_note TEXT DEFAULT NULL)
RETURNS DATE
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(coalesce(p_note, '')) > 2000 THEN RAISE EXCEPTION 'The note can be up to 2,000 characters'; END IF;
  UPDATE grc.vendor_profiles SET last_reviewed_on = current_date, last_review_note = btrim(coalesce(p_note, '')), updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN grc.vendor_set_next_review(p_id);
END;
$$;

-- Creates a third party risk in the risk register for this supplier and links it
CREATE FUNCTION grc.raise_vendor_risk(p_tenant UUID, p_id UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE p grc.vendor_profiles; v_name TEXT; v_i INT; v_l INT; v_rl INT; v_risk UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM grc.vendor_profiles WHERE id = p_id AND tenant_id = p_tenant;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p.risk_id IS NOT NULL AND EXISTS (SELECT 1 FROM grc.risks WHERE id = p.risk_id) THEN RAISE EXCEPTION 'This supplier is already linked to a risk'; END IF;
  SELECT name INTO v_name FROM accounting.vendors WHERE id = p.vendor_id;
  v_i := CASE p.criticality WHEN 'critical' THEN 5 WHEN 'high' THEN 4 WHEN 'medium' THEN 3 ELSE 2 END;
  IF p.data_access = 'special' THEN v_i := 5; ELSIF p.data_access = 'personal' THEN v_i := greatest(v_i, 4); END IF;
  v_l := CASE p.rating WHEN 'critical' THEN 4 WHEN 'high' THEN 4 WHEN 'medium' THEN 3 WHEN 'low' THEN 2 ELSE 3 END;
  v_rl := greatest(1, v_l - CASE WHEN p.rating IN ('low', 'medium') THEN 1 ELSE 0 END);
  v_risk := grc.save_risk(p_tenant, NULL, jsonb_build_object(
    'title', left('Supplier security: ' || v_name, 200), 'category', 'third_party',
    'description', left('A security failure or data breach at ' || v_name || CASE WHEN p.services <> '' THEN ' (' || p.services || ')' ELSE '' END
      || ' affects our data or service. Tracked in Supplier security reviews.', 4000),
    'owner_id', coalesce(p.owner_id::text, ''),
    'inherent_likelihood', v_l, 'inherent_impact', v_i, 'residual_likelihood', v_rl, 'residual_impact', v_i,
    'treatment', 'mitigate', 'review_months', least(12, grc.vendor_review_months(p.criticality, p.data_access, p.rating, p.review_months))));
  UPDATE grc.vendor_profiles SET risk_id = v_risk, updated_at = now() WHERE id = p_id AND tenant_id = p_tenant;
  RETURN v_risk;
END;
$$;

CREATE FUNCTION grc.link_vendor_processing(p_tenant UUID, p_profile UUID, p_activity UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.vendor_profiles WHERE id = p_profile AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM grc.processing_activities WHERE id = p_activity AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose an activity from your processing register'; END IF;
  INSERT INTO grc.vendor_processing (tenant_id, profile_id, activity_id, created_by) VALUES (p_tenant, p_profile, p_activity, auth.uid())
  ON CONFLICT (profile_id, activity_id) DO NOTHING RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'This activity is already linked'; END IF;
  RETURN v_id;
END;
$$;

-- ============================================================ templates (owners and admins)
CREATE FUNCTION grc.add_vendor_starter_template(p_tenant UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN grc.vendor_starter_template(p_tenant);
END;
$$;

CREATE FUNCTION grc.save_vendor_template(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'active');
  v_id UUID;
  q JSONB;
  v_pos INT := 0;
  v_weight INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 160 THEN RAISE EXCEPTION 'Give the template a name'; END IF;
  IF v_status NOT IN ('active', 'archived') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF length(coalesce(p_data->>'description', '')) > 2000 THEN RAISE EXCEPTION 'The description can be up to 2,000 characters'; END IF;
  IF jsonb_typeof(coalesce(p_data->'questions', '[]'::jsonb)) <> 'array' OR jsonb_array_length(coalesce(p_data->'questions', '[]'::jsonb)) = 0 THEN
    RAISE EXCEPTION 'Add at least one question';
  END IF;
  IF jsonb_array_length(p_data->'questions') > 200 THEN RAISE EXCEPTION 'A template can have up to 200 questions'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO grc.vendor_templates (tenant_id, name, description, status, created_by)
    VALUES (p_tenant, v_name, btrim(coalesce(p_data->>'description', '')), v_status, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE grc.vendor_templates SET name = v_name, description = btrim(coalesce(p_data->>'description', '')), status = v_status, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    -- Assessments keep their own copy of the questions, so the template's list can be replaced
    DELETE FROM grc.vendor_template_questions WHERE template_id = v_id;
  END IF;
  FOR q IN SELECT * FROM jsonb_array_elements(p_data->'questions') LOOP
    v_pos := v_pos + 1;
    IF length(btrim(coalesce(q->>'question', ''))) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Question % needs text, up to 500 characters', v_pos; END IF;
    IF coalesce(q->>'section', 'other') NOT IN ('access_control', 'encryption', 'incident_response', 'backups', 'subprocessors', 'certifications', 'other') THEN
      RAISE EXCEPTION 'Question % needs a section', v_pos;
    END IF;
    BEGIN v_weight := coalesce(nullif(q->>'weight', '')::int, 2); EXCEPTION WHEN others THEN RAISE EXCEPTION 'Question % needs a weight from 1 to 3', v_pos; END;
    IF v_weight NOT BETWEEN 1 AND 3 THEN RAISE EXCEPTION 'Question % needs a weight from 1 to 3', v_pos; END IF;
    INSERT INTO grc.vendor_template_questions (tenant_id, template_id, position, section, question, guidance, weight)
    VALUES (p_tenant, v_id, v_pos, coalesce(nullif(q->>'section', ''), 'other'), btrim(q->>'question'), left(btrim(coalesce(q->>'guidance', '')), 1000), v_weight);
  END LOOP;
  RETURN v_id;
END;
$$;

-- ============================================================ assessments
-- Starts an assessment from a template (the starter one when none is given). Portal: returns the private link token.
CREATE FUNCTION grc.start_vendor_assessment(p_tenant UUID, p_profile UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_tpl UUID := grc.uuid_or_null(p_data->>'template_id');
  v_method TEXT := coalesce(nullif(p_data->>'method', ''), 'manual');
  v_email TEXT := lower(btrim(coalesce(p_data->>'contact_email', '')));
  v_due DATE := grc.date_or_null(p_data->>'due_on');
  v_title TEXT;
  v_token TEXT;
  v_id UUID;
  v_vendor_email TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT coalesce(nullif(p.contact_email, ''), v.email, '') INTO v_vendor_email
  FROM grc.vendor_profiles p JOIN accounting.vendors v ON v.id = p.vendor_id WHERE p.id = p_profile AND p.tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_method NOT IN ('manual', 'portal') THEN RAISE EXCEPTION 'Choose how the supplier will answer'; END IF;
  IF EXISTS (SELECT 1 FROM grc.vendor_assessments WHERE profile_id = p_profile AND status IN ('draft', 'sent', 'submitted')) THEN
    RAISE EXCEPTION 'Finish or cancel the open assessment for this supplier first';
  END IF;
  IF v_tpl IS NULL THEN v_tpl := grc.vendor_starter_template(p_tenant); END IF;
  SELECT name INTO v_title FROM grc.vendor_templates WHERE id = v_tpl AND tenant_id = p_tenant AND status = 'active';
  IF v_title IS NULL THEN RAISE EXCEPTION 'Choose an active template'; END IF;
  IF NOT EXISTS (SELECT 1 FROM grc.vendor_template_questions WHERE template_id = v_tpl) THEN RAISE EXCEPTION 'That template has no questions'; END IF;
  IF v_email = '' THEN v_email := lower(coalesce(v_vendor_email, '')); END IF;
  IF v_email <> '' AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF v_due < current_date THEN RAISE EXCEPTION 'The due date can''t be in the past'; END IF;
  IF length(coalesce(p_data->>'message', '')) > 2000 THEN RAISE EXCEPTION 'The message can be up to 2,000 characters'; END IF;
  IF v_method = 'portal' THEN v_token := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''); END IF;
  v_title := left(coalesce(nullif(btrim(p_data->>'title'), ''), v_title || ' ' || to_char(current_date, 'Mon YYYY')), 200);

  INSERT INTO grc.vendor_assessments (tenant_id, profile_id, template_id, title, method, status, token, contact_email, message, due_on, sent_at, created_by)
  VALUES (p_tenant, p_profile, v_tpl, v_title, v_method, CASE WHEN v_method = 'portal' THEN 'sent' ELSE 'draft' END, v_token, v_email,
    btrim(coalesce(p_data->>'message', '')), v_due, CASE WHEN v_method = 'portal' THEN now() END, auth.uid())
  RETURNING id INTO v_id;
  INSERT INTO grc.vendor_answers (tenant_id, assessment_id, position, section, question, guidance, weight)
  SELECT p_tenant, v_id, q.position, q.section, q.question, q.guidance, q.weight FROM grc.vendor_template_questions q WHERE q.template_id = v_tpl;
  RETURN json_build_object('id', v_id, 'token', v_token);
END;
$$;

-- Shared by the app and the portal: writes answers onto an assessment's questions
CREATE FUNCTION grc.vendor_write_answers(p_assessment UUID, p_answers JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE a JSONB; v_answer TEXT;
BEGIN
  IF p_answers IS NULL THEN RETURN; END IF;
  IF jsonb_typeof(p_answers) <> 'array' THEN RAISE EXCEPTION 'Send the answers as a list'; END IF;
  FOR a IN SELECT * FROM jsonb_array_elements(p_answers) LOOP
    v_answer := nullif(a->>'answer', '');
    IF v_answer IS NOT NULL AND v_answer NOT IN ('yes', 'partial', 'no', 'na') THEN RAISE EXCEPTION 'Answer yes, partly, no or not applicable'; END IF;
    IF length(coalesce(a->>'comment', '')) > 2000 THEN RAISE EXCEPTION 'Comments can be up to 2,000 characters'; END IF;
    UPDATE grc.vendor_answers SET answer = v_answer, comment = btrim(coalesce(a->>'comment', ''))
    WHERE id = grc.uuid_or_null(a->>'id') AND assessment_id = p_assessment;
  END LOOP;
END;
$$;

-- Manual entry in the app (also corrects a portal answer before it is completed)
CREATE FUNCTION grc.save_vendor_answers(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS NUMERIC
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_status TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT status INTO v_status FROM grc.vendor_assessments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF v_status IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_status IN ('completed', 'cancelled') THEN RAISE EXCEPTION 'This assessment is closed'; END IF;
  IF length(coalesce(p_data->>'respondent', '')) > 160 THEN RAISE EXCEPTION 'The name can be up to 160 characters'; END IF;
  PERFORM grc.vendor_write_answers(p_id, p_data->'answers');
  UPDATE grc.vendor_assessments SET respondent = CASE WHEN p_data ? 'respondent' THEN btrim(coalesce(p_data->>'respondent', '')) ELSE respondent END,
    updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  RETURN grc.vendor_score(p_id);
END;
$$;

-- Scores the answers, records the rating and counts as a review of the supplier
CREATE FUNCTION grc.complete_vendor_assessment(p_tenant UUID, p_id UUID, p_rating TEXT DEFAULT NULL, p_note TEXT DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE a grc.vendor_assessments; v_score NUMERIC; v_suggested TEXT; v_rating TEXT; v_next DATE; v_missing INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO a FROM grc.vendor_assessments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF a.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF a.status IN ('completed', 'cancelled') THEN RAISE EXCEPTION 'This assessment is already closed'; END IF;
  SELECT count(*) INTO v_missing FROM grc.vendor_answers WHERE assessment_id = p_id AND answer IS NULL;
  IF v_missing > 0 THEN RAISE EXCEPTION '% % still % no answer', v_missing, CASE WHEN v_missing = 1 THEN 'question' ELSE 'questions' END, CASE WHEN v_missing = 1 THEN 'has' ELSE 'have' END; END IF;
  v_score := grc.vendor_score(p_id);
  IF v_score IS NULL THEN RAISE EXCEPTION 'Every question is marked not applicable, so there is nothing to score'; END IF;
  v_suggested := grc.vendor_rating_of(v_score);
  v_rating := coalesce(nullif(p_rating, ''), v_suggested);
  IF v_rating NOT IN ('low', 'medium', 'high', 'critical') THEN RAISE EXCEPTION 'Choose a rating'; END IF;
  IF v_rating <> v_suggested AND btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Say why you chose a different rating from the score'; END IF;
  IF length(coalesce(p_note, '')) > 2000 THEN RAISE EXCEPTION 'The note can be up to 2,000 characters'; END IF;
  UPDATE grc.vendor_assessments SET status = 'completed', score = v_score, suggested_rating = v_suggested, rating = v_rating,
    rating_note = btrim(coalesce(p_note, '')), completed_on = current_date, completed_by = auth.uid(), updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  UPDATE grc.vendor_profiles SET rating = v_rating, last_reviewed_on = current_date,
    last_review_note = left('Assessment completed: ' || a.title || ', score ' || v_score || '%', 2000), updated_at = now()
  WHERE id = a.profile_id AND tenant_id = p_tenant;
  v_next := grc.vendor_set_next_review(a.profile_id);
  RETURN json_build_object('score', v_score, 'suggested_rating', v_suggested, 'rating', v_rating, 'next_review_on', v_next);
END;
$$;

-- Cancels an open assessment (the portal link stops working)
CREATE FUNCTION grc.cancel_vendor_assessment(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE grc.vendor_assessments SET status = 'cancelled', updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant AND status IN ('draft', 'sent', 'submitted');
  IF NOT FOUND THEN RAISE EXCEPTION 'Only an open assessment can be cancelled'; END IF;
END;
$$;

-- ============================================================ evidence, findings, actions
CREATE FUNCTION grc.save_vendor_evidence(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_profile UUID := grc.uuid_or_null(p_data->>'profile_id');
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'other');
  v_issued DATE := grc.date_or_null(p_data->>'issued_on');
  v_expires DATE := grc.date_or_null(p_data->>'expires_on');
  v_path TEXT := nullif(btrim(coalesce(p_data->>'file_path', '')), '');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_kind NOT IN ('soc2_type1', 'soc2_type2', 'iso27001', 'dpa', 'pen_test', 'insurance', 'other') THEN RAISE EXCEPTION 'Choose the kind of evidence'; END IF;
  IF v_expires IS NOT NULL AND v_issued IS NOT NULL AND v_expires < v_issued THEN RAISE EXCEPTION 'The expiry date must be after the issue date'; END IF;
  IF v_issued > current_date THEN RAISE EXCEPTION 'The issue date can''t be in the future'; END IF;
  IF v_path IS NOT NULL AND (split_part(v_path, '/', 1) <> p_tenant::text OR v_path !~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,200}$') THEN RAISE EXCEPTION 'Upload the file again'; END IF;
  IF length(coalesce(p_data->>'title', '')) > 200 OR length(coalesce(p_data->>'file_name', '')) > 200 THEN RAISE EXCEPTION 'Names can be up to 200 characters'; END IF;
  IF length(coalesce(p_data->>'note', '')) > 2000 THEN RAISE EXCEPTION 'The note can be up to 2,000 characters'; END IF;
  IF p_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM grc.vendor_profiles WHERE id = v_profile AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    INSERT INTO grc.vendor_evidence (tenant_id, profile_id, kind, title, issued_on, expires_on, file_path, file_name, note, created_by)
    VALUES (p_tenant, v_profile, v_kind, btrim(coalesce(p_data->>'title', '')), v_issued, v_expires, v_path,
      btrim(coalesce(p_data->>'file_name', '')), btrim(coalesce(p_data->>'note', '')), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.vendor_evidence SET kind = v_kind, title = btrim(coalesce(p_data->>'title', '')), issued_on = v_issued, expires_on = v_expires,
      file_path = CASE WHEN p_data ? 'file_path' THEN v_path ELSE file_path END,
      file_name = CASE WHEN p_data ? 'file_path' THEN btrim(coalesce(p_data->>'file_name', '')) ELSE file_name END,
      note = btrim(coalesce(p_data->>'note', '')), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_vendor_finding(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_profile UUID := grc.uuid_or_null(p_data->>'profile_id');
  v_assessment UUID := grc.uuid_or_null(p_data->>'assessment_id');
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_sev TEXT := coalesce(nullif(p_data->>'severity', ''), 'medium');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'open');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_due DATE := grc.date_or_null(p_data->>'due_on');
  v_id UUID;
  v_old TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'Describe the finding in up to 300 characters'; END IF;
  IF v_sev NOT IN ('low', 'medium', 'high', 'critical') THEN RAISE EXCEPTION 'Choose a severity'; END IF;
  IF v_status NOT IN ('open', 'in_progress', 'resolved', 'accepted') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF length(coalesce(p_data->>'detail', '')) > 4000 THEN RAISE EXCEPTION 'Details can be up to 4,000 characters'; END IF;
  IF p_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM grc.vendor_profiles WHERE id = v_profile AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    IF v_assessment IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.vendor_assessments WHERE id = v_assessment AND profile_id = v_profile) THEN
      RAISE EXCEPTION 'Choose an assessment of this supplier';
    END IF;
    INSERT INTO grc.vendor_findings (tenant_id, profile_id, assessment_id, title, detail, severity, status, owner_id, due_on, closed_on, created_by)
    VALUES (p_tenant, v_profile, v_assessment, v_title, btrim(coalesce(p_data->>'detail', '')), v_sev, v_status, v_owner, v_due,
      CASE WHEN v_status IN ('resolved', 'accepted') THEN current_date END, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    SELECT status INTO v_old FROM grc.vendor_findings WHERE id = p_id AND tenant_id = p_tenant;
    IF v_old IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    UPDATE grc.vendor_findings SET title = v_title, detail = btrim(coalesce(p_data->>'detail', '')), severity = v_sev, status = v_status,
      owner_id = v_owner, due_on = v_due,
      closed_on = CASE WHEN v_status IN ('resolved', 'accepted') THEN coalesce(closed_on, current_date) END, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
  END IF;
  IF v_owner IS NOT NULL AND v_owner IS DISTINCT FROM auth.uid() AND v_status IN ('open', 'in_progress') THEN
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    SELECT p_tenant, v_owner, 'Supplier finding for you', left(v_title, 1000), '/saas/governance/vendor-risk?id=' || f.profile_id, 'vendor-finding-owner:' || v_id || ':' || v_owner
    FROM grc.vendor_findings f WHERE f.id = v_id
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_vendor_action(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_finding UUID := grc.uuid_or_null(p_data->>'finding_id');
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'open');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_due DATE := grc.date_or_null(p_data->>'due_on');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'Describe the action in up to 300 characters'; END IF;
  IF v_status NOT IN ('open', 'in_progress', 'done') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF length(coalesce(p_data->>'note', '')) > 2000 THEN RAISE EXCEPTION 'The note can be up to 2,000 characters'; END IF;
  IF p_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM grc.vendor_findings WHERE id = v_finding AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    INSERT INTO grc.vendor_actions (tenant_id, finding_id, title, note, owner_id, due_on, status, done_at, created_by)
    VALUES (p_tenant, v_finding, v_title, btrim(coalesce(p_data->>'note', '')), v_owner, v_due, v_status,
      CASE WHEN v_status = 'done' THEN now() END, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.vendor_actions SET title = v_title, note = CASE WHEN p_data ? 'note' THEN btrim(coalesce(p_data->>'note', '')) ELSE note END,
      owner_id = v_owner, due_on = v_due, status = v_status,
      done_at = CASE WHEN v_status = 'done' THEN coalesce(done_at, now()) END, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- ============================================================ delete path
-- Returns the evidence file paths that were removed, so the page can delete the files from storage
CREATE FUNCTION grc.delete_vendor_record(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_paths TEXT[] := '{}'; v_status TEXT;
BEGIN
  IF p_kind = 'profile' THEN
    PERFORM accounting.require_manager(p_tenant);
    SELECT coalesce(array_agg(file_path) FILTER (WHERE file_path IS NOT NULL), '{}') INTO v_paths FROM grc.vendor_evidence WHERE profile_id = p_id AND tenant_id = p_tenant;
    DELETE FROM grc.vendor_profiles WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'template' THEN
    PERFORM accounting.require_manager(p_tenant);
    DELETE FROM grc.vendor_templates WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'assessment' THEN
    SELECT status INTO v_status FROM grc.vendor_assessments WHERE id = p_id AND tenant_id = p_tenant;
    IF v_status = 'completed' THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF;
    DELETE FROM grc.vendor_assessments WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'evidence' THEN
    PERFORM accounting.require_member(p_tenant);
    SELECT coalesce(array_agg(file_path) FILTER (WHERE file_path IS NOT NULL), '{}') INTO v_paths FROM grc.vendor_evidence WHERE id = p_id AND tenant_id = p_tenant;
    DELETE FROM grc.vendor_evidence WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'finding' THEN
    PERFORM accounting.require_member(p_tenant);
    DELETE FROM grc.vendor_findings WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'action' THEN
    PERFORM accounting.require_member(p_tenant);
    DELETE FROM grc.vendor_actions WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'processing_link' THEN
    PERFORM accounting.require_member(p_tenant);
    DELETE FROM grc.vendor_processing WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Unknown record';
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object('paths', to_json(v_paths));
END;
$$;

-- ============================================================ supplier portal (no account; the token is the key)
CREATE FUNCTION public.vendor_review(p_token TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON;
BEGIN
  IF p_token IS NULL OR length(p_token) < 32 THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  SELECT json_build_object('company', t.name, 'supplier', v.name, 'title', a.title, 'message', nullif(a.message, ''), 'due_on', a.due_on,
    'status', a.status, 'open', a.status IN ('sent', 'submitted'), 'respondent', a.respondent, 'submitted_at', a.submitted_at,
    'questions', coalesce((SELECT json_agg(json_build_object('id', x.id, 'section', x.section, 'question', x.question, 'guidance', x.guidance,
      'answer', x.answer, 'comment', x.comment) ORDER BY x.position) FROM grc.vendor_answers x WHERE x.assessment_id = a.id), '[]'::json))
  INTO result
  FROM grc.vendor_assessments a JOIN grc.vendor_profiles p ON p.id = a.profile_id
  JOIN public.tenants t ON t.id = a.tenant_id JOIN accounting.vendors v ON v.id = p.vendor_id
  WHERE a.token = p_token AND a.method = 'portal' AND a.status IN ('sent', 'submitted', 'completed');
  IF result IS NULL THEN RAISE EXCEPTION 'This link isn''t valid any more. Ask the company for a new one.'; END IF;
  RETURN result;
END;
$$;

-- Saves the supplier's answers; with final = true every question must be answered and the company is told
CREATE FUNCTION public.vendor_review_submit(p_token TEXT, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE a grc.vendor_assessments; v_final BOOLEAN := coalesce((p_data->>'final')::boolean, false); v_missing INT; v_name TEXT;
BEGIN
  IF p_token IS NULL OR length(p_token) < 32 THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  SELECT * INTO a FROM grc.vendor_assessments WHERE token = p_token AND method = 'portal' FOR UPDATE;
  IF a.id IS NULL OR a.status = 'cancelled' THEN RAISE EXCEPTION 'This link isn''t valid any more. Ask the company for a new one.'; END IF;
  IF a.status = 'completed' THEN RAISE EXCEPTION 'Your answers have already been reviewed. Ask the company if something needs to change.'; END IF;
  IF length(coalesce(p_data->>'respondent', '')) > 160 THEN RAISE EXCEPTION 'Your name can be up to 160 characters'; END IF;
  IF jsonb_array_length(coalesce(p_data->'answers', '[]'::jsonb)) > 300 THEN RAISE EXCEPTION 'Too many answers'; END IF;
  PERFORM grc.vendor_write_answers(a.id, p_data->'answers');
  IF v_final THEN
    IF btrim(coalesce(p_data->>'respondent', '')) = '' THEN RAISE EXCEPTION 'Add your name before you send'; END IF;
    SELECT count(*) INTO v_missing FROM grc.vendor_answers WHERE assessment_id = a.id AND answer IS NULL;
    IF v_missing > 0 THEN RAISE EXCEPTION 'Answer every question before you send (% left)', v_missing; END IF;
  END IF;
  UPDATE grc.vendor_assessments SET respondent = btrim(coalesce(p_data->>'respondent', respondent)),
    status = CASE WHEN v_final THEN 'submitted' ELSE status END,
    submitted_at = CASE WHEN v_final THEN now() ELSE submitted_at END, updated_at = now()
  WHERE id = a.id;
  IF v_final THEN
    SELECT v.name INTO v_name FROM grc.vendor_profiles p JOIN accounting.vendors v ON v.id = p.vendor_id WHERE p.id = a.profile_id;
    PERFORM grc.vendor_notify(a.profile_id, 'Security questionnaire answered: ' || coalesce(v_name, 'supplier'),
      left(a.title, 150) || '. Check the answers and complete the review.', 'vendor-submitted:' || a.id || ':' || extract(epoch FROM now())::bigint, a.created_by);
  END IF;
END;
$$;

-- ============================================================ daily bell alerts
CREATE FUNCTION grc.vendor_risk_alerts()
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r RECORD;
BEGIN
  -- Reviews due in the next 14 days, or overdue
  FOR r IN SELECT p.id, p.next_review_on, v.name FROM grc.vendor_profiles p JOIN accounting.vendors v ON v.id = p.vendor_id
      WHERE p.status = 'active' AND p.next_review_on <= current_date + 14 LOOP
    PERFORM grc.vendor_notify(r.id,
      CASE WHEN r.next_review_on < current_date THEN 'Supplier review overdue: ' ELSE 'Supplier review due: ' END || r.name,
      'Security review due ' || to_char(r.next_review_on, 'DD Mon YYYY') || '.',
      'vendor-review:' || r.id || ':' || r.next_review_on || ':' || CASE WHEN r.next_review_on < current_date THEN 'late' ELSE 'soon' END);
  END LOOP;
  -- Evidence expiring in the next 30 days, or expired (once each)
  FOR r IN SELECT e.id, e.profile_id, e.kind, e.title, e.expires_on, v.name FROM grc.vendor_evidence e
      JOIN grc.vendor_profiles p ON p.id = e.profile_id JOIN accounting.vendors v ON v.id = p.vendor_id
      WHERE p.status = 'active' AND e.expires_on IS NOT NULL AND e.expires_on <= current_date + 30 AND e.expires_on >= current_date - 7 LOOP
    PERFORM grc.vendor_notify(r.profile_id,
      CASE WHEN r.expires_on < current_date THEN 'Supplier evidence expired: ' ELSE 'Supplier evidence expiring: ' END || r.name,
      coalesce(nullif(r.title, ''), CASE r.kind WHEN 'soc2_type1' THEN 'SOC 2 Type I report' WHEN 'soc2_type2' THEN 'SOC 2 Type II report'
        WHEN 'iso27001' THEN 'ISO 27001 certificate' WHEN 'dpa' THEN 'Data processing agreement' WHEN 'pen_test' THEN 'Penetration test'
        WHEN 'insurance' THEN 'Insurance certificate' ELSE 'Evidence' END) || ' expires ' || to_char(r.expires_on, 'DD Mon YYYY') || '. Ask for a new one.',
      'vendor-evidence:' || r.id || ':' || r.expires_on || ':' || CASE WHEN r.expires_on < current_date THEN 'late' ELSE 'soon' END);
  END LOOP;
  -- Remediation actions overdue: tell the action owner
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT a.tenant_id, a.owner_id, 'Supplier action overdue: ' || left(v.name, 120), left(a.title, 1000),
    '/saas/governance/vendor-risk?id=' || f.profile_id, 'vendor-action:' || a.id || ':' || a.due_on
  FROM grc.vendor_actions a JOIN grc.vendor_findings f ON f.id = a.finding_id JOIN grc.vendor_profiles p ON p.id = f.profile_id
  JOIN accounting.vendors v ON v.id = p.vendor_id
  WHERE a.status <> 'done' AND a.owner_id IS NOT NULL AND a.due_on < current_date
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = a.tenant_id AND m.user_id = a.owner_id)
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
END;
$$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION grc.can_use_vendor_file(TEXT, BOOLEAN), grc.vendor_tier(TEXT, TEXT), grc.vendor_review_months(TEXT, TEXT, TEXT, SMALLINT),
  grc.vendor_rating_of(NUMERIC), grc.vendor_score(UUID), grc.vendor_set_next_review(UUID), grc.vendor_notify(UUID, TEXT, TEXT, TEXT, UUID),
  grc.vendor_starter_template(UUID), grc.vendor_people_name(UUID), grc.vendor_risk(UUID), grc.vendor_risk_detail(UUID, UUID),
  grc.save_vendor_profile(UUID, UUID, JSONB), grc.review_vendor(UUID, UUID, TEXT), grc.raise_vendor_risk(UUID, UUID),
  grc.link_vendor_processing(UUID, UUID, UUID), grc.add_vendor_starter_template(UUID), grc.save_vendor_template(UUID, UUID, JSONB),
  grc.start_vendor_assessment(UUID, UUID, JSONB), grc.vendor_write_answers(UUID, JSONB), grc.save_vendor_answers(UUID, UUID, JSONB),
  grc.complete_vendor_assessment(UUID, UUID, TEXT, TEXT), grc.cancel_vendor_assessment(UUID, UUID),
  grc.save_vendor_evidence(UUID, UUID, JSONB), grc.save_vendor_finding(UUID, UUID, JSONB), grc.save_vendor_action(UUID, UUID, JSONB),
  grc.delete_vendor_record(UUID, TEXT, UUID), grc.vendor_risk_alerts(), public.vendor_review(TEXT), public.vendor_review_submit(TEXT, JSONB)
  FROM PUBLIC, anon, authenticated;
-- Storage policies call the file check, so signed-in users need it
GRANT EXECUTE ON FUNCTION grc.can_use_vendor_file(TEXT, BOOLEAN), grc.vendor_risk(UUID), grc.vendor_risk_detail(UUID, UUID),
  grc.save_vendor_profile(UUID, UUID, JSONB), grc.review_vendor(UUID, UUID, TEXT), grc.raise_vendor_risk(UUID, UUID),
  grc.link_vendor_processing(UUID, UUID, UUID), grc.add_vendor_starter_template(UUID), grc.save_vendor_template(UUID, UUID, JSONB),
  grc.start_vendor_assessment(UUID, UUID, JSONB), grc.save_vendor_answers(UUID, UUID, JSONB),
  grc.complete_vendor_assessment(UUID, UUID, TEXT, TEXT), grc.cancel_vendor_assessment(UUID, UUID),
  grc.save_vendor_evidence(UUID, UUID, JSONB), grc.save_vendor_finding(UUID, UUID, JSONB), grc.save_vendor_action(UUID, UUID, JSONB),
  grc.delete_vendor_record(UUID, TEXT, UUID)
  TO authenticated;
-- The supplier portal: only these two, for anyone holding a link
GRANT EXECUTE ON FUNCTION public.vendor_review(TEXT), public.vendor_review_submit(TEXT, JSONB) TO anon, authenticated;

SELECT cron.schedule('vendor-risk-alerts', '55 6 * * *', 'SELECT grc.vendor_risk_alerts()');
SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
