-- Run after supabase-migration-062a.
-- Governance: compliance, audit, board and entities, and sustainability, in the grc schema.
-- * Compliance: frameworks are data (SOC 2 trust services criteria, ISO/IEC 27001:2022 Annex A,
--   and personal data basics for the Saudi PDPL and GDPR). A company adopts a framework, maps its
--   own controls to the items, keeps evidence (files in Documents, links, notes) with review dates,
--   records tests, and gets automatic evidence where Get-ly already knows the answer (audit trail,
--   user roles, segregation of duties, period lock, two-step sign-in, policy sign-off, leavers).
--   Readiness per framework = applicable items with at least one control in good order.
-- * Policies: versioned, with staff sign-off (people sign in themselves, or a manager records it).
-- * Audit: plans, requests (PBC list) with owners and due dates, findings with severity, root
--   cause, action plan and re-test, and a read-only guest link for the auditor.
-- * Governance: entities register with directors and shareholders, boards and committees,
--   meetings with agenda, minutes, resolutions with votes and action items, and key statutory
--   dates with in-app alerts (crm.notifications, which the bell reads).
-- * Sustainability: Scope 1 and 2 from activity data and Scope 3 from bills and expenses by
--   vendor, category or account, using published factors the company can edit.
--     US EPA GHG Emission Factors Hub 2025 (January 2025): diesel and petrol (mobile combustion,
--     CO2), natural gas (stationary combustion), US average grid electricity from eGRID2023.
--     US EPA Supply Chain GHG Emission Factors v1.3, by 2017 NAICS-6, kg CO2e per 2022 US dollar,
--     purchaser price (with margins).
-- Older empty tables in grc from an earlier attempt (risks, incidents, controls, frameworks, ...)
-- are left as they are; nothing here reads or changes them.

-- ============================================================ library, shared by every company
CREATE TABLE grc.framework_library (
  key TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  publisher TEXT NOT NULL,
  about TEXT NOT NULL,
  source_url TEXT NOT NULL,
  sort INT NOT NULL DEFAULT 0
);

CREATE TABLE grc.framework_library_items (
  framework_key TEXT NOT NULL REFERENCES grc.framework_library(key) ON DELETE CASCADE,
  ref TEXT NOT NULL,
  section TEXT NOT NULL,
  title TEXT NOT NULL,
  sort INT NOT NULL,
  -- An automatic check that answers this item, if Get-ly can tell
  auto_hint TEXT,
  PRIMARY KEY (framework_key, ref)
);

CREATE TABLE grc.factor_library (
  key TEXT PRIMARY KEY,
  scope SMALLINT NOT NULL CHECK (scope IN (1, 2, 3)),
  kind TEXT NOT NULL CHECK (kind IN ('activity', 'spend')),
  category TEXT NOT NULL,
  name TEXT NOT NULL,
  unit TEXT NOT NULL,
  kg_per_unit NUMERIC NOT NULL CHECK (kg_per_unit >= 0),
  code TEXT,
  source TEXT NOT NULL,
  source_year INT NOT NULL,
  source_url TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  sort INT NOT NULL DEFAULT 0
);

ALTER TABLE grc.framework_library ENABLE ROW LEVEL SECURITY;
ALTER TABLE grc.framework_library_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE grc.factor_library ENABLE ROW LEVEL SECURITY;
CREATE POLICY everyone_reads ON grc.framework_library FOR SELECT TO authenticated USING (true);
CREATE POLICY everyone_reads ON grc.framework_library_items FOR SELECT TO authenticated USING (true);
CREATE POLICY everyone_reads ON grc.factor_library FOR SELECT TO authenticated USING (true);
GRANT SELECT ON grc.framework_library, grc.framework_library_items, grc.factor_library TO authenticated;

-- ============================================================ compliance
CREATE TABLE grc.company_frameworks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  library_key TEXT REFERENCES grc.framework_library(key) ON DELETE SET NULL,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  about TEXT NOT NULL DEFAULT '' CHECK (length(about) <= 2000),
  target_date DATE,
  adopted_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  adopted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, library_key)
);

CREATE TABLE grc.framework_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  framework_id UUID NOT NULL REFERENCES grc.company_frameworks(id) ON DELETE CASCADE,
  ref TEXT NOT NULL CHECK (length(btrim(ref)) BETWEEN 1 AND 20),
  section TEXT NOT NULL DEFAULT '',
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 300),
  sort INT NOT NULL DEFAULT 0,
  applicable BOOLEAN NOT NULL DEFAULT true,
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 1000),
  UNIQUE (framework_id, ref)
);
CREATE INDEX idx_grc_items_tenant ON grc.framework_items (tenant_id, framework_id, sort);

CREATE TABLE grc.compliance_controls (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  ref INT NOT NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  description TEXT NOT NULL DEFAULT '' CHECK (length(description) <= 4000),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  frequency TEXT NOT NULL DEFAULT 'quarterly' CHECK (frequency IN ('monthly', 'quarterly', 'half_yearly', 'yearly')),
  auto_check TEXT CHECK (auto_check IN ('audit_log', 'user_roles', 'segregation', 'period_lock', 'two_step', 'policy_acks', 'leavers')),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'retired')),
  last_tested_on DATE,
  last_result TEXT CHECK (last_result IN ('pass', 'fail')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, ref)
);
CREATE UNIQUE INDEX idx_grc_controls_auto ON grc.compliance_controls (tenant_id, auto_check) WHERE auto_check IS NOT NULL;

CREATE TABLE grc.control_items (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  control_id UUID NOT NULL REFERENCES grc.compliance_controls(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES grc.framework_items(id) ON DELETE CASCADE,
  PRIMARY KEY (control_id, item_id)
);
CREATE INDEX idx_grc_control_items_item ON grc.control_items (item_id);

CREATE TABLE grc.control_evidence (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  control_id UUID NOT NULL REFERENCES grc.compliance_controls(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('file', 'link', 'note', 'auto')),
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  url TEXT CHECK (url IS NULL OR (url ~* '^https?://' AND length(url) <= 1000)),
  document_id UUID REFERENCES docs.documents(id) ON DELETE SET NULL,
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 2000),
  result JSONB,
  collected_on DATE NOT NULL DEFAULT current_date,
  review_by DATE,
  added_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_grc_evidence_control ON grc.control_evidence (control_id, collected_on DESC);
CREATE INDEX idx_grc_evidence_tenant ON grc.control_evidence (tenant_id);

CREATE TABLE grc.control_reviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  control_id UUID NOT NULL REFERENCES grc.compliance_controls(id) ON DELETE CASCADE,
  tested_on DATE NOT NULL,
  result TEXT NOT NULL CHECK (result IN ('pass', 'fail')),
  notes TEXT NOT NULL DEFAULT '' CHECK (length(notes) <= 4000),
  tested_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_grc_reviews_control ON grc.control_reviews (control_id, tested_on DESC);

CREATE TABLE grc.policy_docs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  category TEXT NOT NULL DEFAULT 'other' CHECK (category IN ('security', 'privacy', 'it', 'hr', 'finance', 'conduct', 'health_safety', 'other')),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'published', 'retired')),
  current_version INT NOT NULL DEFAULT 0,
  draft_body TEXT NOT NULL DEFAULT '' CHECK (length(draft_body) <= 100000),
  requires_ack BOOLEAN NOT NULL DEFAULT true,
  review_on DATE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE grc.policy_doc_versions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  policy_id UUID NOT NULL REFERENCES grc.policy_docs(id) ON DELETE CASCADE,
  version INT NOT NULL CHECK (version > 0),
  body TEXT NOT NULL CHECK (length(body) BETWEEN 1 AND 100000),
  change_note TEXT NOT NULL DEFAULT '' CHECK (length(change_note) <= 500),
  published_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  published_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (policy_id, version)
);

-- Signed by the person in the app, or recorded by a manager for staff without a login
CREATE TABLE grc.policy_doc_acks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  policy_id UUID NOT NULL REFERENCES grc.policy_docs(id) ON DELETE CASCADE,
  version INT NOT NULL,
  user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
  employee_id UUID REFERENCES hr.employees(id) ON DELETE CASCADE,
  method TEXT NOT NULL DEFAULT 'self' CHECK (method IN ('self', 'recorded')),
  recorded_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  acknowledged_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (user_id IS NOT NULL OR employee_id IS NOT NULL)
);
CREATE UNIQUE INDEX idx_grc_acks_user ON grc.policy_doc_acks (policy_id, version, user_id) WHERE user_id IS NOT NULL;
CREATE UNIQUE INDEX idx_grc_acks_employee ON grc.policy_doc_acks (policy_id, version, employee_id) WHERE employee_id IS NOT NULL;

-- ============================================================ audit
CREATE TABLE grc.audits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  ref INT NOT NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  kind TEXT NOT NULL DEFAULT 'internal' CHECK (kind IN ('internal', 'external')),
  framework_id UUID REFERENCES grc.company_frameworks(id) ON DELETE SET NULL,
  auditor TEXT NOT NULL DEFAULT '' CHECK (length(auditor) <= 200),
  lead_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  scope TEXT NOT NULL DEFAULT '' CHECK (length(scope) <= 4000),
  period_start DATE,
  period_end DATE,
  starts_on DATE,
  ends_on DATE,
  status TEXT NOT NULL DEFAULT 'planning' CHECK (status IN ('planning', 'fieldwork', 'reporting', 'closed')),
  conclusion TEXT NOT NULL DEFAULT '' CHECK (length(conclusion) <= 4000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, ref),
  CHECK (period_end IS NULL OR period_start IS NULL OR period_end >= period_start),
  CHECK (ends_on IS NULL OR starts_on IS NULL OR ends_on >= starts_on)
);

CREATE TABLE grc.audit_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  audit_id UUID NOT NULL REFERENCES grc.audits(id) ON DELETE CASCADE,
  ref INT NOT NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  details TEXT NOT NULL DEFAULT '' CHECK (length(details) <= 4000),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  due_on DATE,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'submitted', 'accepted', 'returned')),
  control_id UUID REFERENCES grc.compliance_controls(id) ON DELETE SET NULL,
  response TEXT NOT NULL DEFAULT '' CHECK (length(response) <= 4000),
  auditor_note TEXT NOT NULL DEFAULT '' CHECK (length(auditor_note) <= 2000),
  submitted_at TIMESTAMPTZ,
  accepted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (audit_id, ref)
);
CREATE INDEX idx_grc_requests_tenant ON grc.audit_requests (tenant_id, status, due_on);

CREATE TABLE grc.audit_request_files (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  request_id UUID NOT NULL REFERENCES grc.audit_requests(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  url TEXT CHECK (url IS NULL OR (url ~* '^https?://' AND length(url) <= 1000)),
  document_id UUID REFERENCES docs.documents(id) ON DELETE SET NULL,
  evidence_id UUID REFERENCES grc.control_evidence(id) ON DELETE SET NULL,
  added_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_grc_request_files ON grc.audit_request_files (request_id);

CREATE TABLE grc.audit_findings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  audit_id UUID NOT NULL REFERENCES grc.audits(id) ON DELETE CASCADE,
  ref INT NOT NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  detail TEXT NOT NULL DEFAULT '' CHECK (length(detail) <= 4000),
  severity TEXT NOT NULL DEFAULT 'medium' CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  root_cause TEXT NOT NULL DEFAULT '' CHECK (length(root_cause) <= 2000),
  action_plan TEXT NOT NULL DEFAULT '' CHECK (length(action_plan) <= 2000),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  due_on DATE,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'in_progress', 'retest', 'closed')),
  control_id UUID REFERENCES grc.compliance_controls(id) ON DELETE SET NULL,
  retest_on DATE,
  retest_result TEXT CHECK (retest_result IN ('pass', 'fail')),
  retest_note TEXT NOT NULL DEFAULT '' CHECK (length(retest_note) <= 2000),
  closed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (audit_id, ref)
);
CREATE INDEX idx_grc_findings_tenant ON grc.audit_findings (tenant_id, status);

-- The token itself is shown once; only its SHA-256 is kept
CREATE TABLE grc.audit_guest_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  audit_id UUID NOT NULL REFERENCES grc.audits(id) ON DELETE CASCADE,
  label TEXT NOT NULL CHECK (length(btrim(label)) BETWEEN 1 AND 120),
  token_hash TEXT NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  expires_on DATE NOT NULL,
  revoked_at TIMESTAMPTZ,
  opened INT NOT NULL DEFAULT 0,
  last_opened_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ============================================================ governance
CREATE TABLE grc.entities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  legal_form TEXT NOT NULL DEFAULT '' CHECK (length(legal_form) <= 80),
  country TEXT NOT NULL CHECK (country ~ '^[A-Z]{2}$'),
  registration_no TEXT NOT NULL DEFAULT '' CHECK (length(registration_no) <= 60),
  tax_id TEXT NOT NULL DEFAULT '' CHECK (length(tax_id) <= 60),
  incorporated_on DATE,
  address TEXT NOT NULL DEFAULT '' CHECK (length(address) <= 500),
  year_end TEXT NOT NULL DEFAULT '12-31' CHECK (year_end ~ '^(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$'),
  parent_id UUID REFERENCES grc.entities(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'dormant', 'dissolved')),
  notes TEXT NOT NULL DEFAULT '' CHECK (length(notes) <= 2000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (parent_id IS DISTINCT FROM id)
);

CREATE TABLE grc.entity_officers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  entity_id UUID NOT NULL REFERENCES grc.entities(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  role TEXT NOT NULL DEFAULT 'director' CHECK (role IN ('director', 'chair', 'secretary', 'ceo', 'cfo', 'other')),
  email TEXT NOT NULL DEFAULT '' CHECK (email = '' OR email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  appointed_on DATE,
  ceased_on DATE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (ceased_on IS NULL OR appointed_on IS NULL OR ceased_on >= appointed_on)
);
CREATE INDEX idx_grc_officers_entity ON grc.entity_officers (entity_id);

CREATE TABLE grc.entity_shareholders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  entity_id UUID NOT NULL REFERENCES grc.entities(id) ON DELETE CASCADE,
  holder TEXT NOT NULL CHECK (length(btrim(holder)) BETWEEN 1 AND 200),
  holder_entity_id UUID REFERENCES grc.entities(id) ON DELETE SET NULL,
  share_class TEXT NOT NULL DEFAULT 'Ordinary' CHECK (length(btrim(share_class)) BETWEEN 1 AND 60),
  shares NUMERIC NOT NULL CHECK (shares > 0 AND shares < 1e15),
  since DATE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (holder_entity_id IS DISTINCT FROM entity_id)
);
CREATE INDEX idx_grc_shareholders_entity ON grc.entity_shareholders (entity_id);

CREATE TABLE grc.boards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  entity_id UUID REFERENCES grc.entities(id) ON DELETE SET NULL,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  kind TEXT NOT NULL DEFAULT 'board' CHECK (kind IN ('board', 'committee')),
  purpose TEXT NOT NULL DEFAULT '' CHECK (length(purpose) <= 1000),
  quorum INT NOT NULL DEFAULT 2 CHECK (quorum BETWEEN 1 AND 50),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE grc.board_members (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  board_id UUID NOT NULL REFERENCES grc.boards(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  role TEXT NOT NULL DEFAULT 'member' CHECK (role IN ('chair', 'member', 'secretary', 'observer')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (board_id, name)
);

CREATE TABLE grc.meetings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  board_id UUID NOT NULL REFERENCES grc.boards(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  starts_at TIMESTAMPTZ NOT NULL,
  location TEXT NOT NULL DEFAULT '' CHECK (length(location) <= 200),
  status TEXT NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'held', 'cancelled')),
  attendees TEXT[] NOT NULL DEFAULT '{}',
  minutes TEXT NOT NULL DEFAULT '' CHECK (length(minutes) <= 50000),
  minutes_approved_on DATE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_grc_meetings_tenant ON grc.meetings (tenant_id, starts_at);

CREATE TABLE grc.agenda_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  meeting_id UUID NOT NULL REFERENCES grc.meetings(id) ON DELETE CASCADE,
  sort INT NOT NULL DEFAULT 0,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  presenter TEXT NOT NULL DEFAULT '' CHECK (length(presenter) <= 120),
  notes TEXT NOT NULL DEFAULT '' CHECK (length(notes) <= 4000)
);
CREATE INDEX idx_grc_agenda_meeting ON grc.agenda_items (meeting_id, sort);

CREATE TABLE grc.resolutions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  meeting_id UUID REFERENCES grc.meetings(id) ON DELETE SET NULL,
  board_id UUID REFERENCES grc.boards(id) ON DELETE SET NULL,
  ref INT NOT NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  body TEXT NOT NULL DEFAULT '' CHECK (length(body) <= 10000),
  status TEXT NOT NULL DEFAULT 'proposed' CHECK (status IN ('proposed', 'passed', 'failed', 'withdrawn')),
  decided_on DATE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, ref)
);

CREATE TABLE grc.resolution_votes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  resolution_id UUID NOT NULL REFERENCES grc.resolutions(id) ON DELETE CASCADE,
  voter TEXT NOT NULL CHECK (length(btrim(voter)) BETWEEN 1 AND 120),
  vote TEXT NOT NULL CHECK (vote IN ('for', 'against', 'abstain')),
  UNIQUE (resolution_id, voter)
);

CREATE TABLE grc.board_actions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  meeting_id UUID NOT NULL REFERENCES grc.meetings(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 300),
  owner TEXT NOT NULL DEFAULT '' CHECK (length(owner) <= 120),
  due_on DATE,
  done_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_grc_actions_tenant ON grc.board_actions (tenant_id, done_at, due_on);

CREATE TABLE grc.key_dates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  entity_id UUID REFERENCES grc.entities(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  kind TEXT NOT NULL DEFAULT 'other' CHECK (kind IN ('annual_return', 'accounts', 'tax', 'agm', 'licence', 'other')),
  due_on DATE NOT NULL,
  repeats TEXT NOT NULL DEFAULT 'none' CHECK (repeats IN ('none', 'yearly')),
  remind_days INT NOT NULL DEFAULT 30 CHECK (remind_days BETWEEN 0 AND 180),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  done_on DATE,
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 1000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_grc_key_dates ON grc.key_dates (tenant_id, done_on, due_on);

-- ============================================================ sustainability
CREATE TABLE grc.carbon_factors (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  library_key TEXT,
  scope SMALLINT NOT NULL CHECK (scope IN (1, 2, 3)),
  kind TEXT NOT NULL CHECK (kind IN ('activity', 'spend')),
  category TEXT NOT NULL DEFAULT '' CHECK (length(category) <= 80),
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 160),
  unit TEXT NOT NULL CHECK (length(btrim(unit)) BETWEEN 1 AND 30),
  kg_per_unit NUMERIC NOT NULL CHECK (kg_per_unit >= 0 AND kg_per_unit <= 100000),
  code TEXT,
  source TEXT NOT NULL DEFAULT '' CHECK (length(source) <= 300),
  source_year INT CHECK (source_year BETWEEN 1990 AND 2100),
  source_url TEXT CHECK (source_url IS NULL OR source_url ~* '^https?://'),
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, library_key)
);

CREATE TABLE grc.carbon_activity (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  factor_id UUID NOT NULL REFERENCES grc.carbon_factors(id) ON DELETE RESTRICT,
  -- Saved as the 1st of the month. No check, because the demo reset moves dates forward by whole days.
  month DATE NOT NULL,
  quantity NUMERIC NOT NULL CHECK (quantity > 0 AND quantity < 1e10),
  site TEXT NOT NULL DEFAULT '' CHECK (length(site) <= 120),
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 500),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_grc_activity ON grc.carbon_activity (tenant_id, month);

-- Which factor bills and expenses use: by vendor first, then expense category, then account.
-- excluded: counted another way (for example fuel already entered in litres)
CREATE TABLE grc.carbon_spend_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  match_kind TEXT NOT NULL CHECK (match_kind IN ('vendor', 'category', 'account')),
  match_key TEXT NOT NULL CHECK (length(btrim(match_key)) BETWEEN 1 AND 120),
  label TEXT NOT NULL DEFAULT '' CHECK (length(label) <= 200),
  factor_id UUID REFERENCES grc.carbon_factors(id) ON DELETE CASCADE,
  excluded BOOLEAN NOT NULL DEFAULT false,
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 300),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (excluded OR factor_id IS NOT NULL),
  UNIQUE (tenant_id, match_kind, match_key)
);

CREATE TABLE grc.carbon_targets (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scope TEXT NOT NULL DEFAULT 'all' CHECK (scope IN ('all', '12', '3')),
  baseline_year INT NOT NULL CHECK (baseline_year BETWEEN 2000 AND 2100),
  target_year INT NOT NULL CHECK (target_year BETWEEN 2000 AND 2100),
  reduction_pct NUMERIC NOT NULL CHECK (reduction_pct > 0 AND reduction_pct <= 100),
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (target_year > baseline_year)
);

CREATE TABLE grc.esg_notes (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  year INT NOT NULL CHECK (year BETWEEN 2000 AND 2100),
  environment TEXT NOT NULL DEFAULT '' CHECK (length(environment) <= 4000),
  social TEXT NOT NULL DEFAULT '' CHECK (length(social) <= 4000),
  governance TEXT NOT NULL DEFAULT '' CHECK (length(governance) <= 4000),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, year)
);

-- ============================================================ row level security
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['company_frameworks', 'framework_items', 'compliance_controls', 'control_items', 'control_evidence',
      'control_reviews', 'policy_docs', 'policy_doc_versions', 'policy_doc_acks', 'audits', 'audit_requests', 'audit_request_files',
      'audit_findings', 'audit_guest_links', 'entities', 'entity_officers', 'entity_shareholders', 'boards', 'board_members',
      'meetings', 'agenda_items', 'resolutions', 'resolution_votes', 'board_actions', 'key_dates', 'carbon_factors',
      'carbon_activity', 'carbon_spend_rules', 'carbon_targets', 'esg_notes']
  LOOP
    EXECUTE format('ALTER TABLE grc.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON grc.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('GRANT SELECT ON grc.%I TO authenticated', t);
  END LOOP;
END;
$$;
-- The guest link's hash stays out of the API
REVOKE SELECT ON grc.audit_guest_links FROM authenticated;

-- Changes go into the accounting audit trail, so the record of who changed what covers this too
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['compliance_controls', 'control_evidence', 'control_reviews', 'policy_docs', 'audits', 'audit_findings',
      'audit_guest_links', 'entities', 'entity_officers', 'entity_shareholders', 'resolutions', 'carbon_factors', 'carbon_spend_rules']
  LOOP
    EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row()', t);
  END LOOP;
END;
$$;

-- ============================================================ helpers
CREATE FUNCTION grc.must_read(p_tenant UUID)
RETURNS TEXT
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN v_role;
END;
$$;

CREATE FUNCTION grc.uuid_or_null(p TEXT)
RETURNS UUID
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
BEGIN
  RETURN nullif(btrim(p), '')::uuid;
EXCEPTION WHEN invalid_text_representation THEN
  RETURN NULL;
END;
$$;

CREATE FUNCTION grc.date_or_null(p TEXT)
RETURNS DATE
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
BEGIN
  RETURN nullif(btrim(p), '')::date;
EXCEPTION WHEN others THEN
  RAISE EXCEPTION 'Enter dates as YYYY-MM-DD';
END;
$$;

-- An owner must be on the team
CREATE FUNCTION grc.team_user(p_tenant UUID, p_user UUID)
RETURNS UUID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF p_user IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user) THEN
    RAISE EXCEPTION 'Choose someone on your team';
  END IF;
  RETURN p_user;
END;
$$;

CREATE FUNCTION grc.person_name(p_user UUID)
RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), nullif(btrim(u.raw_user_meta_data->>'name'), ''), u.email)
  FROM auth.users u WHERE u.id = p_user;
$$;

CREATE FUNCTION grc.people(p_tenant UUID)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(json_agg(json_build_object('id', m.user_id, 'name', grc.person_name(m.user_id), 'email', u.email, 'role', m.role,
    'is_me', m.user_id = auth.uid()) ORDER BY grc.person_name(m.user_id)), '[]'::json)
  FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant;
$$;

CREATE FUNCTION grc.freq_interval(p_frequency TEXT)
RETURNS INTERVAL
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_frequency WHEN 'monthly' THEN interval '1 month' WHEN 'quarterly' THEN interval '3 months'
    WHEN 'half_yearly' THEN interval '6 months' ELSE interval '1 year' END;
$$;

-- Who is expected to sign policies: current staff in HR, plus team members who aren't in HR
CREATE FUNCTION grc.staff(p_tenant UUID)
RETURNS TABLE (employee_id UUID, user_id UUID, name TEXT, email TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT e.id, e.user_id, btrim(e.first_name || ' ' || coalesce(e.last_name, '')), e.email
  FROM hr.employees e
  WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
  UNION ALL
  SELECT NULL::uuid, m.user_id, grc.person_name(m.user_id), u.email
  FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id
  WHERE m.tenant_id = p_tenant
    AND NOT EXISTS (SELECT 1 FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.user_id = m.user_id
      AND (e.end_date IS NULL OR e.end_date >= current_date));
$$;

-- Each published policy that needs sign-off, with who has signed the current version
CREATE FUNCTION grc.policy_signoff(p_tenant UUID)
RETURNS TABLE (policy_id UUID, employee_id UUID, user_id UUID, name TEXT, signed_at TIMESTAMPTZ, method TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT p.id, s.employee_id, s.user_id, s.name, a.acknowledged_at, a.method
  FROM grc.policy_docs p
  CROSS JOIN grc.staff(p_tenant) s
  LEFT JOIN LATERAL (
    SELECT k.acknowledged_at, k.method FROM grc.policy_doc_acks k
    WHERE k.policy_id = p.id AND k.version = p.current_version
      AND ((s.employee_id IS NOT NULL AND k.employee_id = s.employee_id) OR (s.user_id IS NOT NULL AND k.user_id = s.user_id))
    ORDER BY k.acknowledged_at LIMIT 1
  ) a ON true
  WHERE p.tenant_id = p_tenant AND p.status = 'published' AND p.requires_ack AND p.current_version > 0;
$$;

-- ============================================================ automatic evidence
-- What Get-ly can see for itself. pass, a one-line summary, and the detail behind it.
CREATE FUNCTION grc.auto_check(p_tenant UUID, p_key TEXT)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
  m INT;
  k INT;
  v_last TIMESTAMP;
  v_limit NUMERIC;
  v_lock DATE;
  v_list JSONB;
BEGIN
  IF p_key = 'audit_log' THEN
    SELECT count(*) INTO m FROM pg_catalog.pg_trigger t
      JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid JOIN pg_catalog.pg_namespace s ON s.oid = c.relnamespace
      WHERE t.tgfoid = 'accounting.audit_row()'::regprocedure AND t.tgenabled <> 'D' AND s.nspname IN ('accounting', 'public', 'grc');
    SELECT count(*), max(created_at) INTO n, v_last FROM accounting.audit_log
      WHERE tenant_id = p_tenant AND created_at > now() - interval '90 days';
    RETURN jsonb_build_object('pass', m > 0,
      'summary', CASE WHEN m > 0 THEN format('The audit trail is on for %s kinds of record and can''t be edited. %s changes recorded in the last 90 days.', m, n)
        ELSE 'The audit trail is switched off.' END,
      'detail', jsonb_build_object('record_types', m, 'changes_90_days', n, 'latest_change', v_last));

  ELSIF p_key = 'user_roles' THEN
    SELECT count(*), count(*) FILTER (WHERE role IN ('owner', 'admin')),
      jsonb_agg(jsonb_build_object('name', grc.person_name(user_id), 'role', role) ORDER BY role, grc.person_name(user_id))
      INTO n, m, v_list FROM public.tenant_members WHERE tenant_id = p_tenant;
    RETURN jsonb_build_object('pass', m BETWEEN 1 AND greatest(2, ceil(n / 2.0)::int),
      'summary', format('%s %s on the team. %s with full access (owner or admin).', n, CASE WHEN n = 1 THEN 'person' ELSE 'people' END, m)
        || CASE WHEN m > greatest(2, ceil(n / 2.0)::int) THEN ' That is more than half the team, so access isn''t limited enough.' ELSE '' END,
      'detail', jsonb_build_object('people', coalesce(v_list, '[]'::jsonb)));

  ELSIF p_key = 'segregation' THEN
    SELECT bill_approval_limit INTO v_limit FROM accounting.settings WHERE tenant_id = p_tenant;
    -- Bills approved by the person who entered them, in the last 12 months
    SELECT count(*) INTO n FROM accounting.bills b
      WHERE b.tenant_id = p_tenant AND b.approved_by IS NOT NULL AND b.bill_date > current_date - 365
        AND b.approved_by = (SELECT g.user_id FROM accounting.audit_log g WHERE g.tenant_id = p_tenant AND g.table_name = 'bills'
          AND g.action = 'insert' AND g.row_id = b.id::text ORDER BY g.created_at LIMIT 1);
    RETURN jsonb_build_object('pass', v_limit IS NOT NULL AND n = 0,
      'summary', CASE WHEN v_limit IS NULL THEN 'No bill approval limit is set, so whoever enters a bill can also approve it. Set one in Accounting, Controls.'
        WHEN n > 0 THEN format('%s bills in the last 12 months were approved by the person who entered them.', n)
        ELSE format('Bills over %s need an owner or admin, and nobody approved their own bill in the last 12 months.', to_char(v_limit, 'FM999,999,999,990.00')) END,
      'detail', jsonb_build_object('approval_limit', v_limit, 'self_approved_bills', n));

  ELSIF p_key = 'period_lock' THEN
    SELECT lock_date INTO v_lock FROM accounting.settings WHERE tenant_id = p_tenant;
    RETURN jsonb_build_object('pass', v_lock IS NOT NULL AND v_lock >= (date_trunc('month', current_date) - interval '3 months')::date - 1,
      'summary', CASE WHEN v_lock IS NULL THEN 'No accounting period is locked, so old entries can still be changed.'
        WHEN v_lock < (date_trunc('month', current_date) - interval '3 months')::date - 1 THEN format('Books are locked only up to %s. Lock each finished month or quarter.', to_char(v_lock, 'FMDD Mon YYYY'))
        ELSE format('Books are locked up to %s, so finished periods can''t be changed.', to_char(v_lock, 'FMDD Mon YYYY')) END,
      'detail', jsonb_build_object('lock_date', v_lock));

  ELSIF p_key = 'two_step' THEN
    SELECT count(*), count(*) FILTER (WHERE EXISTS (SELECT 1 FROM auth.mfa_factors f WHERE f.user_id = m2.user_id AND f.status = 'verified')),
      jsonb_agg(jsonb_build_object('name', grc.person_name(m2.user_id), 'role', m2.role,
        'two_step', EXISTS (SELECT 1 FROM auth.mfa_factors f WHERE f.user_id = m2.user_id AND f.status = 'verified')))
      INTO n, k, v_list FROM public.tenant_members m2 WHERE m2.tenant_id = p_tenant AND m2.role IN ('owner', 'admin');
    RETURN jsonb_build_object('pass', n > 0 AND k = n,
      'summary', format('%s of %s people with full access sign in with a second step.', k, n),
      'detail', jsonb_build_object('people', coalesce(v_list, '[]'::jsonb)));

  ELSIF p_key = 'policy_acks' THEN
    SELECT count(*), count(signed_at) INTO n, k FROM grc.policy_signoff(p_tenant);
    SELECT count(*) INTO m FROM grc.policy_docs WHERE tenant_id = p_tenant AND status = 'published' AND requires_ack;
    RETURN jsonb_build_object('pass', m > 0 AND n > 0 AND k::numeric / n >= 0.95,
      'summary', CASE WHEN m = 0 THEN 'No published policies need signing yet.'
        ELSE format('%s of %s sign-offs done across %s %s (%s%%).', k, n, m, CASE WHEN m = 1 THEN 'policy' ELSE 'policies' END,
          CASE WHEN n = 0 THEN 0 ELSE round(k * 100.0 / n) END) END,
      'detail', jsonb_build_object('policies', m, 'needed', n, 'signed', k));

  ELSIF p_key = 'leavers' THEN
    SELECT count(*), jsonb_agg(jsonb_build_object('name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'left_on', e.end_date))
      INTO n, v_list FROM hr.employees e
      WHERE e.tenant_id = p_tenant AND e.end_date < current_date AND e.user_id IS NOT NULL
        AND EXISTS (SELECT 1 FROM public.tenant_members m3 WHERE m3.tenant_id = p_tenant AND m3.user_id = e.user_id);
    SELECT count(*) INTO k FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.end_date < current_date;
    RETURN jsonb_build_object('pass', n = 0,
      'summary', CASE WHEN n = 0 THEN format('Nobody who has left still has access. %s %s checked.', k, CASE WHEN k = 1 THEN 'leaver' ELSE 'leavers' END)
        ELSE format('%s %s left but can still sign in.', n, CASE WHEN n = 1 THEN 'person has' ELSE 'people have' END) END,
      'detail', jsonb_build_object('leavers_checked', k, 'still_have_access', coalesce(v_list, '[]'::jsonb)));
  END IF;
  RETURN NULL;
END;
$$;

CREATE FUNCTION grc.auto_check_name(p_key TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_key
    WHEN 'audit_log' THEN 'Audit trail is on'
    WHEN 'user_roles' THEN 'Access is limited by role'
    WHEN 'segregation' THEN 'Bills need someone else to approve them'
    WHEN 'period_lock' THEN 'Finished periods are locked'
    WHEN 'two_step' THEN 'Full-access users sign in with two steps'
    WHEN 'policy_acks' THEN 'Staff have signed current policies'
    WHEN 'leavers' THEN 'Leavers lose access'
  END;
$$;

-- The state of every active control.
-- failing: an automatic check or the last test failed. no_evidence / evidence_expired: nothing current
-- to show. not_tested / test_overdue: a manual control nobody has tested in time. effective: fine.
CREATE FUNCTION grc.control_states(p_tenant UUID)
RETURNS TABLE (control_id UUID, state TEXT, auto JSONB, evidence_current INT, evidence_expired INT, next_test_on DATE)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH c AS (
    SELECT c.*, CASE WHEN c.auto_check IS NOT NULL THEN grc.auto_check(p_tenant, c.auto_check) END AS auto,
      (SELECT count(*) FROM grc.control_evidence e WHERE e.control_id = c.id AND (e.review_by IS NULL OR e.review_by >= current_date))::int AS ev_now,
      (SELECT count(*) FROM grc.control_evidence e WHERE e.control_id = c.id AND e.review_by < current_date)::int AS ev_old,
      (c.last_tested_on + grc.freq_interval(c.frequency))::date AS next_test
    FROM grc.compliance_controls c WHERE c.tenant_id = p_tenant AND c.status = 'active'
  )
  SELECT c.id,
    CASE
      WHEN c.auto IS NOT NULL AND NOT coalesce((c.auto->>'pass')::boolean, false) THEN 'failing'
      WHEN c.last_result = 'fail' THEN 'failing'
      WHEN c.auto IS NOT NULL THEN 'effective'
      WHEN c.ev_now = 0 AND c.ev_old > 0 THEN 'evidence_expired'
      WHEN c.ev_now = 0 THEN 'no_evidence'
      WHEN c.last_tested_on IS NULL THEN 'not_tested'
      WHEN c.next_test < current_date THEN 'test_overdue'
      ELSE 'effective'
    END,
    c.auto, c.ev_now, c.ev_old,
    CASE WHEN c.auto IS NOT NULL THEN NULL ELSE coalesce(c.next_test, current_date) END
  FROM c;
$$;

-- Readiness for each adopted framework
CREATE FUNCTION grc.readiness(p_tenant UUID)
RETURNS TABLE (framework_id UUID, name TEXT, library_key TEXT, items INT, applicable INT, met INT, partial INT, gaps INT, pct INT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH st AS (SELECT * FROM grc.control_states(p_tenant)),
  it AS (
    SELECT i.framework_id, i.applicable,
      EXISTS (SELECT 1 FROM grc.control_items ci JOIN st ON st.control_id = ci.control_id WHERE ci.item_id = i.id AND st.state = 'effective') AS met,
      EXISTS (SELECT 1 FROM grc.control_items ci JOIN st ON st.control_id = ci.control_id WHERE ci.item_id = i.id) AS mapped
    FROM grc.framework_items i WHERE i.tenant_id = p_tenant
  )
  SELECT f.id, f.name, f.library_key, count(it.framework_id)::int,
    count(*) FILTER (WHERE it.applicable)::int,
    count(*) FILTER (WHERE it.applicable AND it.met)::int,
    count(*) FILTER (WHERE it.applicable AND it.mapped AND NOT it.met)::int,
    count(*) FILTER (WHERE it.applicable AND NOT it.mapped)::int,
    CASE WHEN count(*) FILTER (WHERE it.applicable) = 0 THEN 0
      ELSE floor(count(*) FILTER (WHERE it.applicable AND it.met) * 100.0 / count(*) FILTER (WHERE it.applicable))::int END
  FROM grc.company_frameworks f LEFT JOIN it ON it.framework_id = f.id
  WHERE f.tenant_id = p_tenant
  GROUP BY f.id, f.name, f.library_key, f.adopted_at
  ORDER BY f.adopted_at;
$$;

-- ============================================================ compliance: reads
CREATE FUNCTION grc.compliance(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  WITH st AS (SELECT * FROM grc.control_states(p_tenant))
  SELECT json_build_object(
    'library', (SELECT coalesce(json_agg(json_build_object('key', l.key, 'name', l.name, 'publisher', l.publisher, 'about', l.about,
        'source_url', l.source_url, 'items', (SELECT count(*) FROM grc.framework_library_items x WHERE x.framework_key = l.key),
        'adopted', EXISTS (SELECT 1 FROM grc.company_frameworks f WHERE f.tenant_id = p_tenant AND f.library_key = l.key)) ORDER BY l.sort), '[]'::json)
      FROM grc.framework_library l),
    'frameworks', (SELECT coalesce(json_agg(json_build_object('id', r.framework_id, 'name', r.name, 'library_key', r.library_key,
        'items', r.items, 'applicable', r.applicable, 'met', r.met, 'partial', r.partial, 'gaps', r.gaps, 'pct', r.pct,
        'target_date', f.target_date, 'about', f.about, 'source_url', l.source_url, 'publisher', l.publisher)), '[]'::json)
      FROM grc.readiness(p_tenant) r JOIN grc.company_frameworks f ON f.id = r.framework_id LEFT JOIN grc.framework_library l ON l.key = f.library_key),
    'items', (SELECT coalesce(json_agg(json_build_object('id', i.id, 'framework_id', i.framework_id, 'ref', i.ref, 'section', i.section,
        'title', i.title, 'applicable', i.applicable, 'note', i.note,
        'controls', (SELECT coalesce(json_agg(ci.control_id), '[]'::json) FROM grc.control_items ci WHERE ci.item_id = i.id)) ORDER BY i.framework_id, i.sort), '[]'::json)
      FROM grc.framework_items i WHERE i.tenant_id = p_tenant),
    'controls', (SELECT coalesce(json_agg(json_build_object('id', c.id, 'ref', c.ref, 'title', c.title, 'description', c.description,
        'owner_id', c.owner_id, 'owner', grc.person_name(c.owner_id), 'frequency', c.frequency, 'auto_check', c.auto_check,
        'status', c.status, 'last_tested_on', c.last_tested_on, 'last_result', c.last_result,
        'state', coalesce(st.state, 'retired'), 'auto', st.auto, 'evidence_current', coalesce(st.evidence_current, 0),
        'evidence_expired', coalesce(st.evidence_expired, 0), 'next_test_on', st.next_test_on,
        'items', (SELECT coalesce(json_agg(ci.item_id), '[]'::json) FROM grc.control_items ci WHERE ci.control_id = c.id)) ORDER BY c.ref), '[]'::json)
      FROM grc.compliance_controls c LEFT JOIN st ON st.control_id = c.id WHERE c.tenant_id = p_tenant),
    'due', (SELECT coalesce(json_agg(d ORDER BY d.review_by), '[]'::json) FROM (
      SELECT e.id, e.control_id, c.ref, c.title AS control, e.title, e.review_by
      FROM grc.control_evidence e JOIN grc.compliance_controls c ON c.id = e.control_id
      WHERE e.tenant_id = p_tenant AND c.status = 'active' AND e.review_by IS NOT NULL AND e.review_by <= current_date + 30
        AND NOT EXISTS (SELECT 1 FROM grc.control_evidence n WHERE n.control_id = e.control_id AND n.collected_on > e.collected_on)
      LIMIT 50) d),
    'people', grc.people(p_tenant),
    'checks', (SELECT json_agg(json_build_object('key', k, 'name', grc.auto_check_name(k)))
      FROM unnest(ARRAY['audit_log', 'user_roles', 'segregation', 'period_lock', 'two_step', 'policy_acks', 'leavers']) k)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION grc.control_detail(p_tenant UUID, p_control UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.compliance_controls WHERE id = p_control AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT json_build_object(
    'evidence', (SELECT coalesce(json_agg(json_build_object('id', e.id, 'kind', e.kind, 'title', e.title, 'url', e.url, 'note', e.note,
        'document_id', e.document_id, 'file_name', d.name, 'file_path', CASE WHEN d.deleted_at IS NULL THEN d.storage_path END,
        'result', e.result, 'collected_on', e.collected_on, 'review_by', e.review_by,
        'expired', e.review_by < current_date, 'added_by', grc.person_name(e.added_by)) ORDER BY e.collected_on DESC, e.created_at DESC), '[]'::json)
      FROM grc.control_evidence e LEFT JOIN docs.documents d ON d.id = e.document_id WHERE e.control_id = p_control),
    'tests', (SELECT coalesce(json_agg(json_build_object('id', r.id, 'tested_on', r.tested_on, 'result', r.result, 'notes', r.notes,
        'tested_by', grc.person_name(r.tested_by)) ORDER BY r.tested_on DESC, r.created_at DESC), '[]'::json)
      FROM grc.control_reviews r WHERE r.control_id = p_control),
    'findings', (SELECT coalesce(json_agg(json_build_object('id', f.id, 'audit_id', f.audit_id, 'title', f.title, 'severity', f.severity, 'status', f.status)), '[]'::json)
      FROM grc.audit_findings f WHERE f.control_id = p_control AND f.status <> 'closed')
  ) INTO result;
  RETURN result;
END;
$$;

-- ============================================================ compliance: writes
CREATE FUNCTION grc.ensure_auto_control(p_tenant UUID, p_key TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
BEGIN
  SELECT id INTO v_id FROM grc.compliance_controls WHERE tenant_id = p_tenant AND auto_check = p_key;
  IF v_id IS NULL THEN
    INSERT INTO grc.compliance_controls (tenant_id, ref, title, description, owner_id, frequency, auto_check)
    VALUES (p_tenant, (SELECT coalesce(max(ref), 0) + 1 FROM grc.compliance_controls WHERE tenant_id = p_tenant),
      grc.auto_check_name(p_key), 'Checked by Get-ly from your own settings and records every time you open this page.',
      auth.uid(), 'monthly', p_key)
    RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.adopt_framework(p_tenant UUID, p_key TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_lib grc.framework_library;
  v_id UUID;
  r RECORD;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO v_lib FROM grc.framework_library WHERE key = p_key;
  IF NOT FOUND THEN RAISE EXCEPTION 'That framework isn''t in the library'; END IF;
  IF EXISTS (SELECT 1 FROM grc.company_frameworks WHERE tenant_id = p_tenant AND library_key = p_key) THEN
    RAISE EXCEPTION '% is already in your frameworks', v_lib.name;
  END IF;
  INSERT INTO grc.company_frameworks (tenant_id, library_key, name, about, adopted_by)
  VALUES (p_tenant, p_key, v_lib.name, v_lib.about, auth.uid()) RETURNING id INTO v_id;
  INSERT INTO grc.framework_items (tenant_id, framework_id, ref, section, title, sort)
  SELECT p_tenant, v_id, x.ref, x.section, x.title, x.sort FROM grc.framework_library_items x WHERE x.framework_key = p_key;
  -- Where Get-ly can answer an item itself, a control with automatic evidence is mapped to it
  FOR r IN
    SELECT i.id AS item_id, x.auto_hint FROM grc.framework_library_items x
    JOIN grc.framework_items i ON i.framework_id = v_id AND i.ref = x.ref
    WHERE x.framework_key = p_key AND x.auto_hint IS NOT NULL
  LOOP
    INSERT INTO grc.control_items (tenant_id, control_id, item_id)
    VALUES (p_tenant, grc.ensure_auto_control(p_tenant, r.auto_hint), r.item_id) ON CONFLICT DO NOTHING;
  END LOOP;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_framework(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE grc.company_frameworks SET target_date = grc.date_or_null(p_data->>'target_date'),
    about = left(coalesce(p_data->>'about', about), 2000)
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN p_id;
END;
$$;

CREATE FUNCTION grc.save_item(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_applicable BOOLEAN := coalesce((p_data->>'applicable')::boolean, true);
  v_note TEXT := btrim(coalesce(p_data->>'note', ''));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT v_applicable AND v_note = '' THEN
    RAISE EXCEPTION 'Say why this doesn''t apply. Auditors ask.';
  END IF;
  UPDATE grc.framework_items SET applicable = v_applicable, note = left(v_note, 1000) WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_data ? 'controls' THEN
    DELETE FROM grc.control_items WHERE item_id = p_id;
    INSERT INTO grc.control_items (tenant_id, control_id, item_id)
    SELECT p_tenant, c.id, p_id FROM grc.compliance_controls c
    WHERE c.tenant_id = p_tenant AND c.id IN (SELECT grc.uuid_or_null(x) FROM jsonb_array_elements_text(p_data->'controls') x);
  END IF;
END;
$$;

CREATE FUNCTION grc.save_control(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_freq TEXT := coalesce(nullif(p_data->>'frequency', ''), 'quarterly');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'active');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the control a short name'; END IF;
  IF v_freq NOT IN ('monthly', 'quarterly', 'half_yearly', 'yearly') THEN RAISE EXCEPTION 'Choose how often it is tested'; END IF;
  IF v_status NOT IN ('active', 'retired') THEN RAISE EXCEPTION 'Choose active or retired'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.compliance_controls (tenant_id, ref, title, description, owner_id, frequency, status)
    VALUES (p_tenant, (SELECT coalesce(max(ref), 0) + 1 FROM grc.compliance_controls WHERE tenant_id = p_tenant),
      v_title, left(coalesce(p_data->>'description', ''), 4000), v_owner, v_freq, v_status)
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.compliance_controls SET title = v_title, description = left(coalesce(p_data->>'description', ''), 4000),
      owner_id = v_owner, frequency = v_freq, status = v_status, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  IF p_data ? 'items' THEN
    DELETE FROM grc.control_items WHERE control_id = v_id;
    INSERT INTO grc.control_items (tenant_id, control_id, item_id)
    SELECT p_tenant, v_id, i.id FROM grc.framework_items i
    WHERE i.tenant_id = p_tenant AND i.id IN (SELECT grc.uuid_or_null(x) FROM jsonb_array_elements_text(p_data->'items') x);
  END IF;
  RETURN v_id;
END;
$$;

-- kind: file (document_id from Documents), link (url), note, or auto (a dated copy of the automatic check)
CREATE FUNCTION grc.add_evidence(p_tenant UUID, p_control UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_control grc.compliance_controls;
  v_kind TEXT := coalesce(p_data->>'kind', '');
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_url TEXT := nullif(btrim(coalesce(p_data->>'url', '')), '');
  v_doc UUID := grc.uuid_or_null(p_data->>'document_id');
  v_collected DATE := coalesce(grc.date_or_null(p_data->>'collected_on'), current_date);
  v_review DATE := grc.date_or_null(p_data->>'review_by');
  v_result JSONB;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_control FROM grc.compliance_controls WHERE id = p_control AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_kind NOT IN ('file', 'link', 'note', 'auto') THEN RAISE EXCEPTION 'Choose a file, a link or a note'; END IF;
  IF v_collected > current_date THEN RAISE EXCEPTION 'Evidence can''t be from the future'; END IF;
  IF v_kind = 'link' AND (v_url IS NULL OR v_url !~* '^https?://') THEN RAISE EXCEPTION 'Enter a link that starts with https://'; END IF;
  IF v_kind = 'file' AND (v_doc IS NULL OR NOT EXISTS (SELECT 1 FROM docs.documents WHERE id = v_doc AND tenant_id = p_tenant AND deleted_at IS NULL)) THEN
    RAISE EXCEPTION 'That file wasn''t found in Documents';
  END IF;
  IF v_kind = 'note' AND btrim(coalesce(p_data->>'note', '')) = '' THEN RAISE EXCEPTION 'Write what was checked'; END IF;
  IF v_kind = 'auto' THEN
    IF v_control.auto_check IS NULL THEN RAISE EXCEPTION 'This control has no automatic check'; END IF;
    v_result := grc.auto_check(p_tenant, v_control.auto_check);
    v_title := 'Automatic check, ' || to_char(current_date, 'FMDD Mon YYYY');
    v_collected := current_date;
  END IF;
  IF v_kind = 'file' AND v_title = '' THEN v_title := (SELECT name FROM docs.documents WHERE id = v_doc); END IF;
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the evidence a short name'; END IF;
  IF v_review IS NULL THEN v_review := (v_collected + grc.freq_interval(v_control.frequency))::date; END IF;
  IF v_review < v_collected THEN RAISE EXCEPTION 'The review date must be after the date it was collected'; END IF;
  INSERT INTO grc.control_evidence (tenant_id, control_id, kind, title, url, document_id, note, result, collected_on, review_by, added_by)
  VALUES (p_tenant, p_control, v_kind, v_title, CASE WHEN v_kind = 'link' THEN v_url END, CASE WHEN v_kind = 'file' THEN v_doc END,
    left(coalesce(p_data->>'note', ''), 2000), v_result, v_collected, v_review, auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.record_test(p_tenant UUID, p_control UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_result TEXT := p_data->>'result';
  v_on DATE := coalesce(grc.date_or_null(p_data->>'tested_on'), current_date);
  v_notes TEXT := btrim(coalesce(p_data->>'notes', ''));
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.compliance_controls WHERE id = p_control AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_result NOT IN ('pass', 'fail') OR v_result IS NULL THEN RAISE EXCEPTION 'Choose passed or failed'; END IF;
  IF v_on > current_date THEN RAISE EXCEPTION 'A test can''t be dated in the future'; END IF;
  IF v_result = 'fail' AND v_notes = '' THEN RAISE EXCEPTION 'Say what went wrong, so it can be fixed'; END IF;
  INSERT INTO grc.control_reviews (tenant_id, control_id, tested_on, result, notes, tested_by)
  VALUES (p_tenant, p_control, v_on, v_result, left(v_notes, 4000), auth.uid()) RETURNING id INTO v_id;
  UPDATE grc.compliance_controls c SET (last_tested_on, last_result) = (
    SELECT r.tested_on, r.result FROM grc.control_reviews r WHERE r.control_id = p_control ORDER BY r.tested_on DESC, r.created_at DESC LIMIT 1),
    updated_at = now()
  WHERE c.id = p_control;
  RETURN v_id;
END;
$$;

-- ============================================================ policies
CREATE FUNCTION grc.policies(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  WITH so AS (SELECT * FROM grc.policy_signoff(p_tenant))
  SELECT json_build_object(
    'policies', (SELECT coalesce(json_agg(json_build_object('id', p.id, 'title', p.title, 'category', p.category,
        'owner_id', p.owner_id, 'owner', grc.person_name(p.owner_id), 'status', p.status, 'current_version', p.current_version,
        'requires_ack', p.requires_ack, 'review_on', p.review_on, 'updated_at', p.updated_at,
        'has_draft', p.draft_body <> '' AND p.draft_body IS DISTINCT FROM (SELECT v.body FROM grc.policy_doc_versions v WHERE v.policy_id = p.id AND v.version = p.current_version),
        'published_at', (SELECT v.published_at FROM grc.policy_doc_versions v WHERE v.policy_id = p.id AND v.version = p.current_version),
        'needed', (SELECT count(*) FROM so WHERE so.policy_id = p.id),
        'signed', (SELECT count(signed_at) FROM so WHERE so.policy_id = p.id),
        'mine', CASE WHEN p.status = 'published' AND p.requires_ack THEN
          EXISTS (SELECT 1 FROM grc.policy_doc_acks k WHERE k.policy_id = p.id AND k.version = p.current_version
            AND (k.user_id = auth.uid() OR k.employee_id IN (SELECT e.id FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.user_id = auth.uid()))) END
      ) ORDER BY p.status = 'retired', p.title), '[]'::json)
      FROM grc.policy_docs p WHERE p.tenant_id = p_tenant),
    'people', grc.people(p_tenant)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION grc.policy_detail(p_tenant UUID, p_policy UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role TEXT := grc.must_read(p_tenant);
  result JSON;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM grc.policy_docs WHERE id = p_policy AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT json_build_object(
    'draft_body', CASE WHEN v_role <> 'viewer' THEN p.draft_body END,
    'versions', (SELECT coalesce(json_agg(json_build_object('version', v.version, 'body', v.body, 'change_note', v.change_note,
        'published_by', grc.person_name(v.published_by), 'published_at', v.published_at,
        'signed', (SELECT count(*) FROM grc.policy_doc_acks k WHERE k.policy_id = p.id AND k.version = v.version)) ORDER BY v.version DESC), '[]'::json)
      FROM grc.policy_doc_versions v WHERE v.policy_id = p.id),
    'signoff', (SELECT coalesce(json_agg(json_build_object('employee_id', s.employee_id, 'user_id', s.user_id, 'name', s.name,
        'signed_at', s.signed_at, 'method', s.method) ORDER BY s.signed_at IS NOT NULL, s.name), '[]'::json)
      FROM grc.policy_signoff(p_tenant) s WHERE s.policy_id = p.id)
  ) INTO result FROM grc.policy_docs p WHERE p.id = p_policy;
  RETURN result;
END;
$$;

CREATE FUNCTION grc.save_policy(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_cat TEXT := coalesce(nullif(p_data->>'category', ''), 'other');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the policy a title'; END IF;
  IF v_cat NOT IN ('security', 'privacy', 'it', 'hr', 'finance', 'conduct', 'health_safety', 'other') THEN RAISE EXCEPTION 'Choose a category'; END IF;
  IF length(coalesce(p_data->>'draft_body', '')) > 100000 THEN RAISE EXCEPTION 'A policy can be up to 100,000 characters'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.policy_docs (tenant_id, title, category, owner_id, draft_body, requires_ack, review_on)
    VALUES (p_tenant, v_title, v_cat, v_owner, coalesce(p_data->>'draft_body', ''), coalesce((p_data->>'requires_ack')::boolean, true),
      grc.date_or_null(p_data->>'review_on'))
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.policy_docs SET title = v_title, category = v_cat, owner_id = v_owner,
      draft_body = coalesce(p_data->>'draft_body', draft_body),
      requires_ack = coalesce((p_data->>'requires_ack')::boolean, requires_ack),
      review_on = grc.date_or_null(p_data->>'review_on'),
      status = CASE WHEN p_data->>'status' = 'retired' THEN 'retired'
        WHEN p_data->>'status' = 'published' AND current_version > 0 THEN 'published' ELSE status END,
      updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- The draft becomes the next version. Everyone signs the new version again.
CREATE FUNCTION grc.publish_policy(p_tenant UUID, p_policy UUID, p_note TEXT)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_policy grc.policy_docs;
  v_version INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_policy FROM grc.policy_docs WHERE id = p_policy AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF btrim(v_policy.draft_body) = '' THEN RAISE EXCEPTION 'Write the policy before publishing it'; END IF;
  IF v_policy.draft_body = (SELECT body FROM grc.policy_doc_versions WHERE policy_id = p_policy AND version = v_policy.current_version) THEN
    RAISE EXCEPTION 'Nothing has changed since version %', v_policy.current_version;
  END IF;
  v_version := v_policy.current_version + 1;
  INSERT INTO grc.policy_doc_versions (tenant_id, policy_id, version, body, change_note, published_by)
  VALUES (p_tenant, p_policy, v_version, v_policy.draft_body, left(btrim(coalesce(p_note, '')), 500), auth.uid());
  UPDATE grc.policy_docs SET current_version = v_version, status = 'published', updated_at = now(),
    review_on = coalesce(CASE WHEN review_on > current_date THEN review_on END, current_date + 365)
  WHERE id = p_policy;
  RETURN v_version;
END;
$$;

-- I have read it. Viewers can sign too: it is their own sign-off, not a change to the company.
-- p_employee: a manager recording sign-off for someone without a login
CREATE FUNCTION grc.acknowledge_policy(p_tenant UUID, p_policy UUID, p_employee UUID DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_policy grc.policy_docs;
  v_role TEXT := grc.must_read(p_tenant);
  v_emp UUID;
BEGIN
  SELECT * INTO v_policy FROM grc.policy_docs WHERE id = p_policy AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_policy.status <> 'published' OR v_policy.current_version = 0 THEN RAISE EXCEPTION 'This policy isn''t published'; END IF;
  IF p_employee IS NULL THEN
    SELECT id INTO v_emp FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() AND (end_date IS NULL OR end_date >= current_date) LIMIT 1;
    INSERT INTO grc.policy_doc_acks (tenant_id, policy_id, version, user_id, employee_id, method)
    VALUES (p_tenant, p_policy, v_policy.current_version, auth.uid(), v_emp, 'self')
    ON CONFLICT DO NOTHING;
  ELSE
    IF v_role NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can record sign-off for someone else'; END IF;
    IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    INSERT INTO grc.policy_doc_acks (tenant_id, policy_id, version, employee_id, user_id, method, recorded_by)
    VALUES (p_tenant, p_policy, v_policy.current_version, p_employee,
      (SELECT user_id FROM hr.employees WHERE id = p_employee), 'recorded', auth.uid())
    ON CONFLICT DO NOTHING;
  END IF;
END;
$$;

-- ============================================================ audit
CREATE FUNCTION grc.audits(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  SELECT json_build_object(
    'audits', (SELECT coalesce(json_agg(json_build_object('id', a.id, 'ref', a.ref, 'title', a.title, 'kind', a.kind, 'auditor', a.auditor,
        'lead', grc.person_name(a.lead_id), 'status', a.status, 'starts_on', a.starts_on, 'ends_on', a.ends_on,
        'period_start', a.period_start, 'period_end', a.period_end, 'framework', f.name,
        'requests', (SELECT count(*) FROM grc.audit_requests r WHERE r.audit_id = a.id),
        'requests_done', (SELECT count(*) FROM grc.audit_requests r WHERE r.audit_id = a.id AND r.status = 'accepted'),
        'requests_late', (SELECT count(*) FROM grc.audit_requests r WHERE r.audit_id = a.id AND r.status IN ('open', 'returned') AND r.due_on < current_date),
        'findings_open', (SELECT count(*) FROM grc.audit_findings x WHERE x.audit_id = a.id AND x.status <> 'closed')
      ) ORDER BY a.status = 'closed', coalesce(a.starts_on, a.created_at::date) DESC), '[]'::json)
      FROM grc.audits a LEFT JOIN grc.company_frameworks f ON f.id = a.framework_id WHERE a.tenant_id = p_tenant),
    'findings', (SELECT coalesce(json_agg(json_build_object('id', x.id, 'audit_id', x.audit_id, 'audit', a.title, 'ref', x.ref, 'title', x.title,
        'severity', x.severity, 'status', x.status, 'owner', grc.person_name(x.owner_id), 'due_on', x.due_on)
        ORDER BY CASE x.severity WHEN 'critical' THEN 1 WHEN 'high' THEN 2 WHEN 'medium' THEN 3 ELSE 4 END, x.due_on NULLS LAST), '[]'::json)
      FROM grc.audit_findings x JOIN grc.audits a ON a.id = x.audit_id WHERE x.tenant_id = p_tenant AND x.status <> 'closed'),
    'frameworks', (SELECT coalesce(json_agg(json_build_object('id', f.id, 'name', f.name)), '[]'::json) FROM grc.company_frameworks f WHERE f.tenant_id = p_tenant),
    'people', grc.people(p_tenant)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION grc.audit_detail(p_tenant UUID, p_audit UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role TEXT := grc.must_read(p_tenant);
  result JSON;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM grc.audits WHERE id = p_audit AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT json_build_object(
    'audit', json_build_object('id', a.id, 'ref', a.ref, 'title', a.title, 'kind', a.kind, 'framework_id', a.framework_id, 'framework', f.name,
      'auditor', a.auditor, 'lead_id', a.lead_id, 'lead', grc.person_name(a.lead_id), 'scope', a.scope, 'period_start', a.period_start,
      'period_end', a.period_end, 'starts_on', a.starts_on, 'ends_on', a.ends_on, 'status', a.status, 'conclusion', a.conclusion),
    'requests', (SELECT coalesce(json_agg(json_build_object('id', r.id, 'ref', r.ref, 'title', r.title, 'details', r.details,
        'owner_id', r.owner_id, 'owner', grc.person_name(r.owner_id), 'due_on', r.due_on, 'status', r.status,
        'control_id', r.control_id, 'control', c.title, 'response', r.response, 'auditor_note', r.auditor_note,
        'submitted_at', r.submitted_at, 'accepted_at', r.accepted_at,
        'files', (SELECT coalesce(json_agg(json_build_object('id', x.id, 'title', x.title, 'url', coalesce(x.url, e.url),
            'file_name', coalesce(d.name, ed.name), 'file_path', coalesce(CASE WHEN d.deleted_at IS NULL THEN d.storage_path END, CASE WHEN ed.deleted_at IS NULL THEN ed.storage_path END),
            'evidence_id', x.evidence_id, 'created_at', x.created_at) ORDER BY x.created_at), '[]'::json)
          FROM grc.audit_request_files x
          LEFT JOIN docs.documents d ON d.id = x.document_id
          LEFT JOIN grc.control_evidence e ON e.id = x.evidence_id
          LEFT JOIN docs.documents ed ON ed.id = e.document_id
          WHERE x.request_id = r.id)
      ) ORDER BY r.ref), '[]'::json)
      FROM grc.audit_requests r LEFT JOIN grc.compliance_controls c ON c.id = r.control_id WHERE r.audit_id = a.id),
    'findings', (SELECT coalesce(json_agg(json_build_object('id', x.id, 'ref', x.ref, 'title', x.title, 'detail', x.detail, 'severity', x.severity,
        'root_cause', x.root_cause, 'action_plan', x.action_plan, 'owner_id', x.owner_id, 'owner', grc.person_name(x.owner_id),
        'due_on', x.due_on, 'status', x.status, 'control_id', x.control_id, 'control', c.title, 'retest_on', x.retest_on,
        'retest_result', x.retest_result, 'retest_note', x.retest_note, 'closed_at', x.closed_at) ORDER BY x.ref), '[]'::json)
      FROM grc.audit_findings x LEFT JOIN grc.compliance_controls c ON c.id = x.control_id WHERE x.audit_id = a.id),
    'links', CASE WHEN v_role IN ('owner', 'admin') THEN (SELECT coalesce(json_agg(json_build_object('id', l.id, 'label', l.label,
        'expires_on', l.expires_on, 'revoked', l.revoked_at IS NOT NULL, 'active', l.revoked_at IS NULL AND l.expires_on >= current_date,
        'opened', l.opened, 'last_opened_at', l.last_opened_at, 'created_at', l.created_at) ORDER BY l.created_at DESC), '[]'::json)
      FROM grc.audit_guest_links l WHERE l.audit_id = a.id) ELSE '[]'::json END,
    'controls', (SELECT coalesce(json_agg(json_build_object('id', c.id, 'ref', c.ref, 'title', c.title) ORDER BY c.ref), '[]'::json)
      FROM grc.compliance_controls c WHERE c.tenant_id = p_tenant AND c.status = 'active'),
    'evidence', (SELECT coalesce(json_agg(json_build_object('id', e.id, 'title', e.title, 'control', c.title, 'kind', e.kind, 'collected_on', e.collected_on)
        ORDER BY c.ref, e.collected_on DESC), '[]'::json)
      FROM grc.control_evidence e JOIN grc.compliance_controls c ON c.id = e.control_id WHERE e.tenant_id = p_tenant AND e.kind <> 'auto'),
    'people', grc.people(p_tenant),
    'frameworks', (SELECT coalesce(json_agg(json_build_object('id', fw.id, 'name', fw.name)), '[]'::json) FROM grc.company_frameworks fw WHERE fw.tenant_id = p_tenant)
  ) INTO result
  FROM grc.audits a LEFT JOIN grc.company_frameworks f ON f.id = a.framework_id WHERE a.id = p_audit;
  RETURN result;
END;
$$;

CREATE FUNCTION grc.save_audit(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'internal');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'planning');
  v_fw UUID := grc.uuid_or_null(p_data->>'framework_id');
  v_lead UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'lead_id'));
  v_ps DATE := grc.date_or_null(p_data->>'period_start');
  v_pe DATE := grc.date_or_null(p_data->>'period_end');
  v_s DATE := grc.date_or_null(p_data->>'starts_on');
  v_e DATE := grc.date_or_null(p_data->>'ends_on');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the audit a name'; END IF;
  IF v_kind NOT IN ('internal', 'external') THEN RAISE EXCEPTION 'Choose internal or external'; END IF;
  IF v_status NOT IN ('planning', 'fieldwork', 'reporting', 'closed') THEN RAISE EXCEPTION 'Choose a stage'; END IF;
  IF v_pe < v_ps THEN RAISE EXCEPTION 'The period must end after it starts'; END IF;
  IF v_e < v_s THEN RAISE EXCEPTION 'The audit must end after it starts'; END IF;
  IF v_fw IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.company_frameworks WHERE id = v_fw AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.audits (tenant_id, ref, title, kind, framework_id, auditor, lead_id, scope, period_start, period_end, starts_on, ends_on, status, conclusion)
    VALUES (p_tenant, (SELECT coalesce(max(ref), 0) + 1 FROM grc.audits WHERE tenant_id = p_tenant), v_title, v_kind, v_fw,
      left(btrim(coalesce(p_data->>'auditor', '')), 200), v_lead, left(coalesce(p_data->>'scope', ''), 4000), v_ps, v_pe, v_s, v_e, v_status,
      left(coalesce(p_data->>'conclusion', ''), 4000))
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.audits SET title = v_title, kind = v_kind, framework_id = v_fw, auditor = left(btrim(coalesce(p_data->>'auditor', '')), 200),
      lead_id = v_lead, scope = left(coalesce(p_data->>'scope', ''), 4000), period_start = v_ps, period_end = v_pe, starts_on = v_s, ends_on = v_e,
      status = v_status, conclusion = left(coalesce(p_data->>'conclusion', ''), 4000), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_request(p_tenant UUID, p_audit UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_control UUID := grc.uuid_or_null(p_data->>'control_id');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.audits WHERE id = p_audit AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Say what the auditor asked for'; END IF;
  IF v_control IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.compliance_controls WHERE id = v_control AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.audit_requests (tenant_id, audit_id, ref, title, details, owner_id, due_on, control_id, response)
    VALUES (p_tenant, p_audit, (SELECT coalesce(max(ref), 0) + 1 FROM grc.audit_requests WHERE audit_id = p_audit), v_title,
      left(coalesce(p_data->>'details', ''), 4000), v_owner, grc.date_or_null(p_data->>'due_on'), v_control, left(coalesce(p_data->>'response', ''), 4000))
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.audit_requests SET title = v_title, details = left(coalesce(p_data->>'details', ''), 4000), owner_id = v_owner,
      due_on = grc.date_or_null(p_data->>'due_on'), control_id = v_control, response = left(coalesce(p_data->>'response', response), 4000), updated_at = now()
    WHERE id = p_id AND audit_id = p_audit AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- submitted: sent to the auditor. accepted / returned: what the auditor said, recorded by the team.
CREATE FUNCTION grc.set_request_status(p_tenant UUID, p_id UUID, p_status TEXT, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_req grc.audit_requests;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_req FROM grc.audit_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_status NOT IN ('open', 'submitted', 'accepted', 'returned') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF p_status = 'submitted' AND btrim(v_req.response) = '' AND NOT EXISTS (SELECT 1 FROM grc.audit_request_files WHERE request_id = p_id) THEN
    RAISE EXCEPTION 'Add a file, a link or an answer before sending it to the auditor';
  END IF;
  IF p_status = 'returned' AND btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Say what the auditor still needs'; END IF;
  UPDATE grc.audit_requests SET status = p_status, updated_at = now(),
    submitted_at = CASE WHEN p_status = 'submitted' THEN now() ELSE submitted_at END,
    accepted_at = CASE WHEN p_status = 'accepted' THEN now() WHEN p_status <> 'accepted' THEN NULL END,
    auditor_note = CASE WHEN btrim(coalesce(p_note, '')) <> '' THEN left(btrim(p_note), 2000) ELSE auditor_note END
  WHERE id = p_id;
END;
$$;

CREATE FUNCTION grc.add_request_file(p_tenant UUID, p_request UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_url TEXT := nullif(btrim(coalesce(p_data->>'url', '')), '');
  v_doc UUID := grc.uuid_or_null(p_data->>'document_id');
  v_ev UUID := grc.uuid_or_null(p_data->>'evidence_id');
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.audit_requests WHERE id = p_request AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF num_nonnulls(v_url, v_doc, v_ev) <> 1 THEN RAISE EXCEPTION 'Add one file, link or piece of evidence at a time'; END IF;
  IF v_url IS NOT NULL AND v_url !~* '^https?://' THEN RAISE EXCEPTION 'Enter a link that starts with https://'; END IF;
  IF v_doc IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM docs.documents WHERE id = v_doc AND tenant_id = p_tenant AND deleted_at IS NULL) THEN RAISE EXCEPTION 'That file wasn''t found in Documents'; END IF;
    IF v_title = '' THEN v_title := (SELECT name FROM docs.documents WHERE id = v_doc); END IF;
  END IF;
  IF v_ev IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM grc.control_evidence WHERE id = v_ev AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    IF v_title = '' THEN v_title := (SELECT title FROM grc.control_evidence WHERE id = v_ev); END IF;
  END IF;
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give it a short name'; END IF;
  INSERT INTO grc.audit_request_files (tenant_id, request_id, title, url, document_id, evidence_id, added_by)
  VALUES (p_tenant, p_request, v_title, v_url, v_doc, v_ev, auth.uid()) RETURNING id INTO v_id;
  UPDATE grc.audit_requests SET updated_at = now() WHERE id = p_request;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_finding(p_tenant UUID, p_audit UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_sev TEXT := coalesce(nullif(p_data->>'severity', ''), 'medium');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'open');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_control UUID := grc.uuid_or_null(p_data->>'control_id');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.audits WHERE id = p_audit AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the finding a short title'; END IF;
  IF v_sev NOT IN ('low', 'medium', 'high', 'critical') THEN RAISE EXCEPTION 'Choose a severity'; END IF;
  -- Closing goes through a passed re-test
  IF v_status NOT IN ('open', 'in_progress', 'retest') THEN RAISE EXCEPTION 'A finding closes when its re-test passes'; END IF;
  IF v_status = 'retest' AND btrim(coalesce(p_data->>'action_plan', '')) = '' THEN RAISE EXCEPTION 'Write the action plan before asking for a re-test'; END IF;
  IF v_control IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.compliance_controls WHERE id = v_control AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.audit_findings (tenant_id, audit_id, ref, title, detail, severity, root_cause, action_plan, owner_id, due_on, status, control_id)
    VALUES (p_tenant, p_audit, (SELECT coalesce(max(ref), 0) + 1 FROM grc.audit_findings WHERE audit_id = p_audit), v_title,
      left(coalesce(p_data->>'detail', ''), 4000), v_sev, left(coalesce(p_data->>'root_cause', ''), 2000), left(coalesce(p_data->>'action_plan', ''), 2000),
      v_owner, grc.date_or_null(p_data->>'due_on'), v_status, v_control)
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.audit_findings SET title = v_title, detail = left(coalesce(p_data->>'detail', ''), 4000), severity = v_sev,
      root_cause = left(coalesce(p_data->>'root_cause', ''), 2000), action_plan = left(coalesce(p_data->>'action_plan', ''), 2000),
      owner_id = v_owner, due_on = grc.date_or_null(p_data->>'due_on'), control_id = v_control,
      status = CASE WHEN status = 'closed' THEN status ELSE v_status END, updated_at = now()
    WHERE id = p_id AND audit_id = p_audit AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- A pass closes the finding; a fail sends it back to open with the note
CREATE FUNCTION grc.retest_finding(p_tenant UUID, p_id UUID, p_result TEXT, p_note TEXT, p_on DATE DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_on DATE := coalesce(p_on, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_result NOT IN ('pass', 'fail') OR p_result IS NULL THEN RAISE EXCEPTION 'Choose passed or failed'; END IF;
  IF v_on > current_date THEN RAISE EXCEPTION 'A re-test can''t be dated in the future'; END IF;
  IF p_result = 'fail' AND btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Say what is still wrong'; END IF;
  UPDATE grc.audit_findings SET retest_on = v_on, retest_result = p_result, retest_note = left(btrim(coalesce(p_note, '')), 2000),
    status = CASE WHEN p_result = 'pass' THEN 'closed' ELSE 'open' END,
    closed_at = CASE WHEN p_result = 'pass' THEN now() END, updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant AND status <> 'closed';
  IF NOT FOUND THEN RAISE EXCEPTION 'This finding is already closed'; END IF;
END;
$$;

-- Returns the token once. The auditor sees the requests and what was sent for them, nothing else.
CREATE FUNCTION grc.create_guest_link(p_tenant UUID, p_audit UUID, p_label TEXT, p_days INT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_token TEXT := encode(extensions.gen_random_bytes(32), 'hex');
  v_label TEXT := btrim(coalesce(p_label, ''));
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.audits WHERE id = p_audit AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(v_label) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Say who the link is for'; END IF;
  IF p_days IS NULL OR p_days NOT BETWEEN 1 AND 90 THEN RAISE EXCEPTION 'A link can last from 1 to 90 days'; END IF;
  IF (SELECT count(*) FROM grc.audit_guest_links WHERE audit_id = p_audit AND revoked_at IS NULL AND expires_on >= current_date) >= 5 THEN
    RAISE EXCEPTION 'This audit already has 5 open links. Turn one off first.';
  END IF;
  INSERT INTO grc.audit_guest_links (tenant_id, audit_id, label, token_hash, expires_on, created_by)
  VALUES (p_tenant, p_audit, v_label, encode(extensions.digest(v_token, 'sha256'), 'hex'), current_date + p_days, auth.uid())
  RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id, 'token', v_token, 'expires_on', current_date + p_days);
END;
$$;

CREATE FUNCTION grc.revoke_guest_link(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE grc.audit_guest_links SET revoked_at = now() WHERE id = p_id AND tenant_id = p_tenant AND revoked_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- Public, for the auditor's link. Read only. Nothing about the company beyond this audit's requests.
CREATE FUNCTION public.grc_audit_guest(p_token TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_link grc.audit_guest_links;
  result JSON;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO v_link FROM grc.audit_guest_links
  WHERE token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') AND revoked_at IS NULL AND expires_on >= current_date;
  IF NOT FOUND THEN RETURN NULL; END IF;
  UPDATE grc.audit_guest_links SET opened = opened + 1, last_opened_at = now() WHERE id = v_link.id;
  SELECT json_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = a.tenant_id),
    'label', v_link.label,
    'expires_on', v_link.expires_on,
    'audit', json_build_object('title', a.title, 'kind', a.kind, 'auditor', a.auditor, 'scope', a.scope, 'status', a.status,
      'period_start', a.period_start, 'period_end', a.period_end, 'starts_on', a.starts_on, 'ends_on', a.ends_on,
      'lead', grc.person_name(a.lead_id)),
    'requests', (SELECT coalesce(json_agg(json_build_object('ref', r.ref, 'title', r.title, 'details', r.details, 'due_on', r.due_on,
        'status', r.status, 'owner', grc.person_name(r.owner_id),
        'response', CASE WHEN r.status IN ('submitted', 'accepted', 'returned') THEN r.response END,
        'auditor_note', r.auditor_note, 'submitted_at', r.submitted_at, 'accepted_at', r.accepted_at,
        'files', CASE WHEN r.status IN ('submitted', 'accepted', 'returned') THEN (SELECT coalesce(json_agg(json_build_object('title', x.title,
            'url', coalesce(x.url, e.url), 'file_name', coalesce(d.name, ed.name), 'size_bytes', coalesce(d.size_bytes, ed.size_bytes),
            'sha256', coalesce(d.sha256, ed.sha256), 'note', e.note, 'collected_on', e.collected_on, 'result', e.result) ORDER BY x.created_at), '[]'::json)
          FROM grc.audit_request_files x
          LEFT JOIN docs.documents d ON d.id = x.document_id
          LEFT JOIN grc.control_evidence e ON e.id = x.evidence_id
          LEFT JOIN docs.documents ed ON ed.id = e.document_id
          WHERE x.request_id = r.id) ELSE '[]'::json END
      ) ORDER BY r.ref), '[]'::json) FROM grc.audit_requests r WHERE r.audit_id = a.id)
  ) INTO result FROM grc.audits a WHERE a.id = v_link.audit_id;
  RETURN result;
END;
$$;

-- ============================================================ governance
CREATE FUNCTION grc.governance(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  SELECT json_build_object(
    'entities', (SELECT coalesce(json_agg(json_build_object('id', e.id, 'name', e.name, 'legal_form', e.legal_form, 'country', e.country,
        'registration_no', e.registration_no, 'tax_id', e.tax_id, 'incorporated_on', e.incorporated_on, 'address', e.address,
        'year_end', e.year_end, 'parent_id', e.parent_id, 'parent', p.name, 'status', e.status, 'notes', e.notes,
        'officers', (SELECT coalesce(json_agg(json_build_object('id', o.id, 'name', o.name, 'role', o.role, 'email', o.email,
            'appointed_on', o.appointed_on, 'ceased_on', o.ceased_on, 'current', o.ceased_on IS NULL OR o.ceased_on > current_date)
            ORDER BY o.ceased_on IS NOT NULL, o.appointed_on), '[]'::json) FROM grc.entity_officers o WHERE o.entity_id = e.id),
        'shareholders', (SELECT coalesce(json_agg(json_build_object('id', s.id, 'holder', s.holder, 'holder_entity_id', s.holder_entity_id,
            'share_class', s.share_class, 'shares', s.shares, 'since', s.since,
            'pct', round(s.shares * 100 / nullif((SELECT sum(z.shares) FROM grc.entity_shareholders z WHERE z.entity_id = e.id), 0), 2))
            ORDER BY s.shares DESC), '[]'::json)
          FROM grc.entity_shareholders s WHERE s.entity_id = e.id)
      ) ORDER BY e.parent_id IS NOT NULL, e.name), '[]'::json)
      FROM grc.entities e LEFT JOIN grc.entities p ON p.id = e.parent_id WHERE e.tenant_id = p_tenant),
    'boards', (SELECT coalesce(json_agg(json_build_object('id', b.id, 'name', b.name, 'kind', b.kind, 'purpose', b.purpose, 'quorum', b.quorum,
        'entity_id', b.entity_id, 'entity', e.name,
        'members', (SELECT coalesce(json_agg(json_build_object('id', m.id, 'name', m.name, 'role', m.role)
            ORDER BY CASE m.role WHEN 'chair' THEN 1 WHEN 'member' THEN 2 WHEN 'secretary' THEN 3 ELSE 4 END, m.name), '[]'::json)
          FROM grc.board_members m WHERE m.board_id = b.id),
        'next_meeting', (SELECT min(x.starts_at) FROM grc.meetings x WHERE x.board_id = b.id AND x.status = 'scheduled' AND x.starts_at >= now() - interval '1 day')
      ) ORDER BY b.kind, b.name), '[]'::json)
      FROM grc.boards b LEFT JOIN grc.entities e ON e.id = b.entity_id WHERE b.tenant_id = p_tenant),
    'meetings', (SELECT coalesce(json_agg(json_build_object('id', x.id, 'board_id', x.board_id, 'board', b.name, 'title', x.title,
        'starts_at', x.starts_at, 'location', x.location, 'status', x.status, 'minutes_done', btrim(x.minutes) <> '',
        'minutes_approved_on', x.minutes_approved_on,
        'agenda', (SELECT count(*) FROM grc.agenda_items g WHERE g.meeting_id = x.id),
        'resolutions', (SELECT count(*) FROM grc.resolutions r WHERE r.meeting_id = x.id),
        'actions_open', (SELECT count(*) FROM grc.board_actions t WHERE t.meeting_id = x.id AND t.done_at IS NULL)
      ) ORDER BY x.starts_at DESC), '[]'::json)
      FROM grc.meetings x JOIN grc.boards b ON b.id = x.board_id WHERE x.tenant_id = p_tenant),
    'actions', (SELECT coalesce(json_agg(json_build_object('id', t.id, 'meeting_id', t.meeting_id, 'meeting', x.title, 'title', t.title,
        'owner', t.owner, 'due_on', t.due_on) ORDER BY t.due_on NULLS LAST), '[]'::json)
      FROM grc.board_actions t JOIN grc.meetings x ON x.id = t.meeting_id WHERE t.tenant_id = p_tenant AND t.done_at IS NULL),
    'dates', (SELECT coalesce(json_agg(json_build_object('id', d.id, 'entity_id', d.entity_id, 'entity', e.name, 'title', d.title, 'kind', d.kind,
        'due_on', d.due_on, 'repeats', d.repeats, 'remind_days', d.remind_days, 'owner_id', d.owner_id, 'owner', grc.person_name(d.owner_id),
        'done_on', d.done_on, 'note', d.note) ORDER BY d.done_on IS NOT NULL, d.due_on), '[]'::json)
      FROM grc.key_dates d LEFT JOIN grc.entities e ON e.id = d.entity_id
      WHERE d.tenant_id = p_tenant AND (d.done_on IS NULL OR d.done_on > current_date - 365)),
    'people', grc.people(p_tenant)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION grc.save_entity(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_country TEXT := upper(btrim(coalesce(p_data->>'country', '')));
  v_ye TEXT := coalesce(nullif(btrim(p_data->>'year_end'), ''), '12-31');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'active');
  v_parent UUID := grc.uuid_or_null(p_data->>'parent_id');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Enter the legal name'; END IF;
  IF v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Choose the country it is registered in'; END IF;
  IF v_ye !~ '^(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$' THEN RAISE EXCEPTION 'Enter the year end as MM-DD, for example 12-31'; END IF;
  IF v_status NOT IN ('active', 'dormant', 'dissolved') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF v_parent IS NOT NULL AND (v_parent = p_id OR NOT EXISTS (SELECT 1 FROM grc.entities WHERE id = v_parent AND tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Choose a different parent company';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.entities (tenant_id, name, legal_form, country, registration_no, tax_id, incorporated_on, address, year_end, parent_id, status, notes)
    VALUES (p_tenant, v_name, left(btrim(coalesce(p_data->>'legal_form', '')), 80), v_country, left(btrim(coalesce(p_data->>'registration_no', '')), 60),
      left(btrim(coalesce(p_data->>'tax_id', '')), 60), grc.date_or_null(p_data->>'incorporated_on'), left(coalesce(p_data->>'address', ''), 500),
      v_ye, v_parent, v_status, left(coalesce(p_data->>'notes', ''), 2000))
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.entities SET name = v_name, legal_form = left(btrim(coalesce(p_data->>'legal_form', '')), 80), country = v_country,
      registration_no = left(btrim(coalesce(p_data->>'registration_no', '')), 60), tax_id = left(btrim(coalesce(p_data->>'tax_id', '')), 60),
      incorporated_on = grc.date_or_null(p_data->>'incorporated_on'), address = left(coalesce(p_data->>'address', ''), 500), year_end = v_ye,
      parent_id = v_parent, status = v_status, notes = left(coalesce(p_data->>'notes', ''), 2000), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_officer(p_tenant UUID, p_entity UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_role TEXT := coalesce(nullif(p_data->>'role', ''), 'director');
  v_email TEXT := btrim(coalesce(p_data->>'email', ''));
  v_from DATE := grc.date_or_null(p_data->>'appointed_on');
  v_to DATE := grc.date_or_null(p_data->>'ceased_on');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.entities WHERE id = p_entity AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(v_name) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Enter their name'; END IF;
  IF v_role NOT IN ('director', 'chair', 'secretary', 'ceo', 'cfo', 'other') THEN RAISE EXCEPTION 'Choose a role'; END IF;
  IF v_email <> '' AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF v_to < v_from THEN RAISE EXCEPTION 'They must leave after they were appointed'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.entity_officers (tenant_id, entity_id, name, role, email, appointed_on, ceased_on)
    VALUES (p_tenant, p_entity, v_name, v_role, v_email, v_from, v_to) RETURNING id INTO v_id;
  ELSE
    UPDATE grc.entity_officers SET name = v_name, role = v_role, email = v_email, appointed_on = v_from, ceased_on = v_to
    WHERE id = p_id AND entity_id = p_entity AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_shareholder(p_tenant UUID, p_entity UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_holder TEXT := btrim(coalesce(p_data->>'holder', ''));
  v_holder_entity UUID := grc.uuid_or_null(p_data->>'holder_entity_id');
  v_class TEXT := coalesce(nullif(btrim(p_data->>'share_class'), ''), 'Ordinary');
  v_shares NUMERIC;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.entities WHERE id = p_entity AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  BEGIN
    v_shares := nullif(btrim(p_data->>'shares'), '')::numeric;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter the number of shares';
  END;
  IF v_shares IS NULL OR v_shares <= 0 OR v_shares >= 1e15 THEN RAISE EXCEPTION 'Enter the number of shares'; END IF;
  IF v_holder_entity IS NOT NULL THEN
    IF v_holder_entity = p_entity OR NOT EXISTS (SELECT 1 FROM grc.entities WHERE id = v_holder_entity AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'A company can''t hold its own shares here';
    END IF;
    IF v_holder = '' THEN v_holder := (SELECT name FROM grc.entities WHERE id = v_holder_entity); END IF;
  END IF;
  IF length(v_holder) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Enter who holds the shares'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.entity_shareholders (tenant_id, entity_id, holder, holder_entity_id, share_class, shares, since)
    VALUES (p_tenant, p_entity, v_holder, v_holder_entity, left(v_class, 60), v_shares, grc.date_or_null(p_data->>'since')) RETURNING id INTO v_id;
  ELSE
    UPDATE grc.entity_shareholders SET holder = v_holder, holder_entity_id = v_holder_entity, share_class = left(v_class, 60), shares = v_shares,
      since = grc.date_or_null(p_data->>'since')
    WHERE id = p_id AND entity_id = p_entity AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- members: [{name, role}] replaces the list
CREATE FUNCTION grc.save_board(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'board');
  v_entity UUID := grc.uuid_or_null(p_data->>'entity_id');
  v_quorum INT := coalesce(nullif(p_data->>'quorum', '')::int, 2);
  v_id UUID;
  m JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Give the board or committee a name'; END IF;
  IF v_kind NOT IN ('board', 'committee') THEN RAISE EXCEPTION 'Choose board or committee'; END IF;
  IF v_quorum NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'Quorum is between 1 and 50 people'; END IF;
  IF v_entity IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.entities WHERE id = v_entity AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.boards (tenant_id, entity_id, name, kind, purpose, quorum)
    VALUES (p_tenant, v_entity, v_name, v_kind, left(coalesce(p_data->>'purpose', ''), 1000), v_quorum) RETURNING id INTO v_id;
  ELSE
    UPDATE grc.boards SET entity_id = v_entity, name = v_name, kind = v_kind, purpose = left(coalesce(p_data->>'purpose', ''), 1000), quorum = v_quorum
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  IF jsonb_typeof(p_data->'members') = 'array' THEN
    DELETE FROM grc.board_members WHERE board_id = v_id;
    FOR m IN SELECT * FROM jsonb_array_elements(p_data->'members') LOOP
      CONTINUE WHEN btrim(coalesce(m->>'name', '')) = '';
      IF coalesce(m->>'role', 'member') NOT IN ('chair', 'member', 'secretary', 'observer') THEN RAISE EXCEPTION 'Choose a role for each member'; END IF;
      INSERT INTO grc.board_members (tenant_id, board_id, name, role)
      VALUES (p_tenant, v_id, left(btrim(m->>'name'), 120), coalesce(m->>'role', 'member')) ON CONFLICT (board_id, name) DO NOTHING;
    END LOOP;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.meeting_detail(p_tenant UUID, p_meeting UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  SELECT json_build_object(
    'meeting', json_build_object('id', x.id, 'board_id', x.board_id, 'board', b.name, 'quorum', b.quorum, 'title', x.title, 'starts_at', x.starts_at,
      'location', x.location, 'status', x.status, 'attendees', x.attendees, 'minutes', x.minutes, 'minutes_approved_on', x.minutes_approved_on),
    'members', (SELECT coalesce(json_agg(json_build_object('name', m.name, 'role', m.role) ORDER BY m.name), '[]'::json) FROM grc.board_members m WHERE m.board_id = x.board_id),
    'agenda', (SELECT coalesce(json_agg(json_build_object('id', g.id, 'title', g.title, 'presenter', g.presenter, 'notes', g.notes) ORDER BY g.sort), '[]'::json)
      FROM grc.agenda_items g WHERE g.meeting_id = x.id),
    'resolutions', (SELECT coalesce(json_agg(json_build_object('id', r.id, 'ref', r.ref, 'title', r.title, 'body', r.body, 'status', r.status,
        'decided_on', r.decided_on,
        'votes', (SELECT coalesce(json_agg(json_build_object('voter', v.voter, 'vote', v.vote) ORDER BY v.voter), '[]'::json) FROM grc.resolution_votes v WHERE v.resolution_id = r.id)
      ) ORDER BY r.ref), '[]'::json) FROM grc.resolutions r WHERE r.meeting_id = x.id),
    'actions', (SELECT coalesce(json_agg(json_build_object('id', t.id, 'title', t.title, 'owner', t.owner, 'due_on', t.due_on, 'done_at', t.done_at)
        ORDER BY t.done_at IS NOT NULL, t.due_on NULLS LAST), '[]'::json) FROM grc.board_actions t WHERE t.meeting_id = x.id)
  ) INTO result FROM grc.meetings x JOIN grc.boards b ON b.id = x.board_id WHERE x.id = p_meeting AND x.tenant_id = p_tenant;
  IF result IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN result;
END;
$$;

-- agenda: [{title, presenter, notes}] replaces the list when given
CREATE FUNCTION grc.save_meeting(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_board UUID := grc.uuid_or_null(p_data->>'board_id');
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'scheduled');
  v_starts TIMESTAMPTZ;
  v_approved DATE := grc.date_or_null(p_data->>'minutes_approved_on');
  v_id UUID;
  g JSONB;
  n INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.boards WHERE id = v_board AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the board or committee'; END IF;
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the meeting a name'; END IF;
  IF v_status NOT IN ('scheduled', 'held', 'cancelled') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  BEGIN
    v_starts := (p_data->>'starts_at')::timestamptz;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Choose when the meeting starts';
  END;
  IF v_starts IS NULL THEN RAISE EXCEPTION 'Choose when the meeting starts'; END IF;
  IF v_status = 'held' AND v_starts > now() + interval '1 day' THEN RAISE EXCEPTION 'A meeting in the future can''t be marked as held'; END IF;
  IF v_approved IS NOT NULL AND btrim(coalesce(p_data->>'minutes', '')) = '' THEN RAISE EXCEPTION 'Write the minutes before approving them'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.meetings (tenant_id, board_id, title, starts_at, location, status, attendees, minutes, minutes_approved_on)
    VALUES (p_tenant, v_board, v_title, v_starts, left(btrim(coalesce(p_data->>'location', '')), 200), v_status,
      ARRAY(SELECT left(btrim(a), 120) FROM jsonb_array_elements_text(coalesce(p_data->'attendees', '[]'::jsonb)) a WHERE btrim(a) <> ''),
      left(coalesce(p_data->>'minutes', ''), 50000), v_approved)
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.meetings SET board_id = v_board, title = v_title, starts_at = v_starts, location = left(btrim(coalesce(p_data->>'location', '')), 200),
      status = v_status,
      attendees = ARRAY(SELECT left(btrim(a), 120) FROM jsonb_array_elements_text(coalesce(p_data->'attendees', '[]'::jsonb)) a WHERE btrim(a) <> ''),
      minutes = left(coalesce(p_data->>'minutes', ''), 50000), minutes_approved_on = v_approved, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  IF jsonb_typeof(p_data->'agenda') = 'array' THEN
    DELETE FROM grc.agenda_items WHERE meeting_id = v_id;
    FOR g IN SELECT * FROM jsonb_array_elements(p_data->'agenda') LOOP
      CONTINUE WHEN btrim(coalesce(g->>'title', '')) = '';
      n := n + 1;
      INSERT INTO grc.agenda_items (tenant_id, meeting_id, sort, title, presenter, notes)
      VALUES (p_tenant, v_id, n, left(btrim(g->>'title'), 200), left(btrim(coalesce(g->>'presenter', '')), 120), left(coalesce(g->>'notes', ''), 4000));
    END LOOP;
  END IF;
  RETURN v_id;
END;
$$;

-- votes: [{voter, vote}] replaces the list. With votes and no status given, the majority decides.
CREATE FUNCTION grc.save_resolution(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_meeting UUID := grc.uuid_or_null(p_data->>'meeting_id');
  v_board UUID := grc.uuid_or_null(p_data->>'board_id');
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_status TEXT := nullif(p_data->>'status', '');
  v_decided DATE := grc.date_or_null(p_data->>'decided_on');
  v_for INT;
  v_against INT;
  v_id UUID;
  v JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_meeting IS NOT NULL THEN
    SELECT board_id INTO v_board FROM grc.meetings WHERE id = v_meeting AND tenant_id = p_tenant;
    IF v_board IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  ELSIF v_board IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.boards WHERE id = v_board AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the resolution a short title'; END IF;
  IF jsonb_typeof(p_data->'votes') = 'array' THEN
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_data->'votes') x WHERE coalesce(x->>'vote', '') NOT IN ('for', 'against', 'abstain')) THEN
      RAISE EXCEPTION 'Each vote is for, against or abstain';
    END IF;
    SELECT count(*) FILTER (WHERE x->>'vote' = 'for'), count(*) FILTER (WHERE x->>'vote' = 'against') INTO v_for, v_against
    FROM jsonb_array_elements(p_data->'votes') x WHERE btrim(coalesce(x->>'voter', '')) <> '';
    IF v_status IS NULL AND v_for + v_against > 0 THEN
      v_status := CASE WHEN v_for > v_against THEN 'passed' ELSE 'failed' END;
    END IF;
  END IF;
  v_status := coalesce(v_status, 'proposed');
  IF v_status NOT IN ('proposed', 'passed', 'failed', 'withdrawn') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF v_status IN ('passed', 'failed') AND v_decided IS NULL THEN
    v_decided := coalesce((SELECT starts_at::date FROM grc.meetings WHERE id = v_meeting), current_date);
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.resolutions (tenant_id, meeting_id, board_id, ref, title, body, status, decided_on)
    VALUES (p_tenant, v_meeting, v_board, (SELECT coalesce(max(ref), 0) + 1 FROM grc.resolutions WHERE tenant_id = p_tenant), v_title,
      left(coalesce(p_data->>'body', ''), 10000), v_status, CASE WHEN v_status IN ('passed', 'failed') THEN v_decided END)
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.resolutions SET meeting_id = v_meeting, board_id = v_board, title = v_title, body = left(coalesce(p_data->>'body', ''), 10000),
      status = v_status, decided_on = CASE WHEN v_status IN ('passed', 'failed') THEN v_decided END
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  IF jsonb_typeof(p_data->'votes') = 'array' THEN
    DELETE FROM grc.resolution_votes WHERE resolution_id = v_id;
    FOR v IN SELECT * FROM jsonb_array_elements(p_data->'votes') LOOP
      CONTINUE WHEN btrim(coalesce(v->>'voter', '')) = '';
      INSERT INTO grc.resolution_votes (tenant_id, resolution_id, voter, vote)
      VALUES (p_tenant, v_id, left(btrim(v->>'voter'), 120), v->>'vote') ON CONFLICT (resolution_id, voter) DO UPDATE SET vote = excluded.vote;
    END LOOP;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_action(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_meeting UUID := grc.uuid_or_null(p_data->>'meeting_id');
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'Say what needs doing'; END IF;
  IF p_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM grc.meetings WHERE id = v_meeting AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    INSERT INTO grc.board_actions (tenant_id, meeting_id, title, owner, due_on)
    VALUES (p_tenant, v_meeting, v_title, left(btrim(coalesce(p_data->>'owner', '')), 120), grc.date_or_null(p_data->>'due_on')) RETURNING id INTO v_id;
  ELSE
    UPDATE grc.board_actions SET title = v_title, owner = left(btrim(coalesce(p_data->>'owner', '')), 120), due_on = grc.date_or_null(p_data->>'due_on'),
      done_at = CASE WHEN (p_data->>'done')::boolean IS TRUE THEN coalesce(done_at, now()) WHEN (p_data->>'done')::boolean IS FALSE THEN NULL ELSE done_at END
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_key_date(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'other');
  v_due DATE := grc.date_or_null(p_data->>'due_on');
  v_repeats TEXT := coalesce(nullif(p_data->>'repeats', ''), 'none');
  v_remind INT := coalesce(nullif(p_data->>'remind_days', '')::int, 30);
  v_entity UUID := grc.uuid_or_null(p_data->>'entity_id');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Say what is due'; END IF;
  IF v_kind NOT IN ('annual_return', 'accounts', 'tax', 'agm', 'licence', 'other') THEN RAISE EXCEPTION 'Choose a type'; END IF;
  IF v_due IS NULL THEN RAISE EXCEPTION 'Choose the due date'; END IF;
  IF v_repeats NOT IN ('none', 'yearly') THEN RAISE EXCEPTION 'Choose whether it repeats'; END IF;
  IF v_remind NOT BETWEEN 0 AND 180 THEN RAISE EXCEPTION 'Remind between 0 and 180 days before'; END IF;
  IF v_entity IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.entities WHERE id = v_entity AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.key_dates (tenant_id, entity_id, title, kind, due_on, repeats, remind_days, owner_id, note)
    VALUES (p_tenant, v_entity, v_title, v_kind, v_due, v_repeats, v_remind, v_owner, left(coalesce(p_data->>'note', ''), 1000)) RETURNING id INTO v_id;
  ELSE
    UPDATE grc.key_dates SET entity_id = v_entity, title = v_title, kind = v_kind, due_on = v_due, repeats = v_repeats, remind_days = v_remind,
      owner_id = v_owner, note = left(coalesce(p_data->>'note', ''), 1000)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- Done. A yearly date gets next year's due date added.
CREATE FUNCTION grc.complete_key_date(p_tenant UUID, p_id UUID, p_done_on DATE DEFAULT NULL)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_date grc.key_dates;
  v_next UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_date FROM grc.key_dates WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_date.done_on IS NOT NULL THEN RAISE EXCEPTION 'This is already done'; END IF;
  IF coalesce(p_done_on, current_date) > current_date THEN RAISE EXCEPTION 'It can''t be done in the future'; END IF;
  UPDATE grc.key_dates SET done_on = coalesce(p_done_on, current_date) WHERE id = p_id;
  IF v_date.repeats = 'yearly' THEN
    INSERT INTO grc.key_dates (tenant_id, entity_id, title, kind, due_on, repeats, remind_days, owner_id, note)
    VALUES (p_tenant, v_date.entity_id, v_date.title, v_date.kind, (v_date.due_on + interval '1 year')::date, 'yearly', v_date.remind_days, v_date.owner_id, v_date.note)
    RETURNING id INTO v_next;
  END IF;
  RETURN v_next;
END;
$$;

-- ============================================================ sustainability
-- Copies the published factors to the company the first time, so it can edit its own
CREATE FUNCTION grc.carbon_ensure(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  INSERT INTO grc.carbon_factors (tenant_id, library_key, scope, kind, category, name, unit, kg_per_unit, code, source, source_year, source_url, note)
  SELECT p_tenant, l.key, l.scope, l.kind, l.category, l.name, l.unit, l.kg_per_unit, l.code, l.source, l.source_year, l.source_url, l.note
  FROM grc.factor_library l
  ON CONFLICT (tenant_id, library_key) DO NOTHING;
END;
$$;

-- Every bill line and expense in a period, with the rule and factor that apply.
-- Amounts are in the company's base currency. Vendor rules win over category, category over account.
CREATE FUNCTION grc.spend_lines(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS TABLE (source TEXT, source_id UUID, ref TEXT, day DATE, vendor_id UUID, vendor TEXT, category TEXT, account_id UUID, account TEXT,
  description TEXT, amount NUMERIC, rule_id UUID, match_kind TEXT, factor_id UUID, excluded BOOLEAN, kg NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH lines AS (
    SELECT 'bill'::text AS source, b.id AS source_id, b.bill_number AS ref, b.bill_date AS day, b.vendor_id, v.name AS vendor, NULL::text AS category,
      grc.uuid_or_null(li->>'account_id') AS account_id, coalesce(li->>'description', '') AS description,
      round(coalesce(nullif(li->>'amount', '')::numeric, 0) * coalesce(nullif(b.exchange_rate, 0), 1), 2) AS amount
    FROM accounting.bills b
    CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(b.line_items) = 'array' THEN b.line_items ELSE '[]'::jsonb END) li
    LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
    WHERE b.tenant_id = p_tenant AND b.bill_date BETWEEN p_from AND p_to AND b.status NOT IN ('draft', 'void', 'cancelled')
    UNION ALL
    SELECT 'expense', e.id, NULL, e.expense_date, NULL, NULL, nullif(btrim(e.category), ''), e.account_id, coalesce(e.description, ''), e.amount
    FROM accounting.expenses e WHERE e.tenant_id = p_tenant AND e.expense_date BETWEEN p_from AND p_to
  )
  SELECT l.source, l.source_id, l.ref, l.day, l.vendor_id, l.vendor, l.category, l.account_id, a.name, l.description, l.amount,
    r.id, r.match_kind, r.factor_id, coalesce(r.excluded, false),
    CASE WHEN r.id IS NULL THEN NULL WHEN r.excluded THEN 0 ELSE round(l.amount * f.kg_per_unit, 3) END
  FROM lines l
  LEFT JOIN accounting.accounts a ON a.id = l.account_id
  LEFT JOIN LATERAL (
    SELECT x.id, x.match_kind, x.factor_id, x.excluded FROM grc.carbon_spend_rules x
    WHERE x.tenant_id = p_tenant AND (
      (x.match_kind = 'vendor' AND x.match_key = l.vendor_id::text)
      OR (x.match_kind = 'category' AND lower(x.match_key) = lower(l.category))
      OR (x.match_kind = 'account' AND x.match_key = l.account_id::text))
    ORDER BY CASE x.match_kind WHEN 'vendor' THEN 1 WHEN 'category' THEN 2 ELSE 3 END
    LIMIT 1
  ) r ON true
  LEFT JOIN grc.carbon_factors f ON f.id = r.factor_id;
$$;

-- kg CO2e by month and scope, from activity data and spend
CREATE FUNCTION grc.emissions(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS TABLE (month DATE, scope SMALLINT, source TEXT, factor_id UUID, kg NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT date_trunc('month', a.month)::date, f.scope, 'activity'::text, f.id, sum(a.quantity * f.kg_per_unit)
  FROM grc.carbon_activity a JOIN grc.carbon_factors f ON f.id = a.factor_id
  WHERE a.tenant_id = p_tenant AND a.month BETWEEN date_trunc('month', p_from)::date AND p_to
  GROUP BY 1, 2, 4
  UNION ALL
  SELECT date_trunc('month', s.day)::date, f.scope, 'spend', f.id, sum(s.kg)
  FROM grc.spend_lines(p_tenant, p_from, p_to) s JOIN grc.carbon_factors f ON f.id = s.factor_id
  WHERE NOT s.excluded
  GROUP BY 1, 2, 4;
$$;

CREATE FUNCTION grc.revenue(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(sum(coalesce(i.base_amount, i.amount)), 0) FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND coalesce(i.invoice_date, i.created_at::date) BETWEEN p_from AND p_to;
$$;

-- Target progress. The current year is annualised from the months that have data so far.
CREATE FUNCTION grc.target_progress(p_tenant UUID)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH y AS (SELECT extract(year FROM current_date)::int AS now_year),
  t AS (
    SELECT t.*, (SELECT coalesce(sum(e.kg), 0) FROM grc.emissions(p_tenant, make_date(t.baseline_year, 1, 1), make_date(t.baseline_year, 12, 31)) e
        WHERE t.scope = 'all' OR (t.scope = '12' AND e.scope IN (1, 2)) OR (t.scope = '3' AND e.scope = 3)) AS baseline_kg,
      (SELECT coalesce(sum(e.kg), 0) FROM grc.emissions(p_tenant, make_date(y.now_year, 1, 1), current_date) e
        WHERE t.scope = 'all' OR (t.scope = '12' AND e.scope IN (1, 2)) OR (t.scope = '3' AND e.scope = 3)) AS ytd_kg,
      (SELECT count(DISTINCT e.month) FROM grc.emissions(p_tenant, make_date(y.now_year, 1, 1), current_date) e
        WHERE t.scope = 'all' OR (t.scope = '12' AND e.scope IN (1, 2)) OR (t.scope = '3' AND e.scope = 3)) AS months,
      y.now_year
    FROM grc.carbon_targets t CROSS JOIN y WHERE t.tenant_id = p_tenant
  )
  SELECT coalesce(json_agg(json_build_object('id', t.id, 'scope', t.scope, 'baseline_year', t.baseline_year, 'target_year', t.target_year,
    'reduction_pct', t.reduction_pct, 'note', t.note, 'baseline_kg', round(t.baseline_kg, 1),
    'target_kg', round(t.baseline_kg * (1 - t.reduction_pct / 100), 1),
    'expected_kg', round(CASE WHEN t.now_year <= t.baseline_year THEN t.baseline_kg
      ELSE t.baseline_kg * (1 - t.reduction_pct / 100 * least(1, (t.now_year - t.baseline_year)::numeric / (t.target_year - t.baseline_year))) END, 1),
    'this_year_kg', CASE WHEN t.months > 0 THEN round(t.ytd_kg * 12 / t.months, 1) END,
    'months', t.months) ORDER BY t.target_year), '[]'::json)
  FROM t;
$$;

CREATE FUNCTION grc.carbon(p_tenant UUID, p_year INT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_from DATE := make_date(p_year, 1, 1);
  v_to DATE := make_date(p_year, 12, 31);
  v_rev NUMERIC;
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  IF p_year NOT BETWEEN 2000 AND 2100 THEN RAISE EXCEPTION 'Choose a year'; END IF;
  PERFORM grc.carbon_ensure(p_tenant);
  v_rev := grc.revenue(p_tenant, v_from, v_to);
  WITH em AS (SELECT * FROM grc.emissions(p_tenant, v_from, v_to)),
  sl AS (SELECT * FROM grc.spend_lines(p_tenant, v_from, v_to))
  SELECT json_build_object(
    'year', p_year,
    'base', accounting.base_currency(p_tenant),
    'revenue', v_rev,
    'totals', (SELECT json_build_object('s1', coalesce(sum(kg) FILTER (WHERE scope = 1), 0), 's2', coalesce(sum(kg) FILTER (WHERE scope = 2), 0),
        's3', coalesce(sum(kg) FILTER (WHERE scope = 3), 0), 'all', coalesce(sum(kg), 0)) FROM em),
    'last_year', (SELECT json_build_object('all', coalesce(sum(kg), 0), 's1', coalesce(sum(kg) FILTER (WHERE scope = 1), 0),
        's2', coalesce(sum(kg) FILTER (WHERE scope = 2), 0), 's3', coalesce(sum(kg) FILTER (WHERE scope = 3), 0))
      FROM grc.emissions(p_tenant, make_date(p_year - 1, 1, 1), make_date(p_year - 1, 12, 31))),
    'months', (SELECT json_agg(json_build_object('month', m::date,
        's1', coalesce((SELECT sum(kg) FROM em WHERE em.month = m::date AND scope = 1), 0),
        's2', coalesce((SELECT sum(kg) FROM em WHERE em.month = m::date AND scope = 2), 0),
        's3', coalesce((SELECT sum(kg) FROM em WHERE em.month = m::date AND scope = 3), 0)) ORDER BY m)
      FROM generate_series(v_from, make_date(p_year, 12, 1), interval '1 month') m),
    'sources', (SELECT coalesce(json_agg(json_build_object('factor_id', f.id, 'name', f.name, 'scope', f.scope, 'kind', f.kind, 'category', f.category,
        'kg', x.kg) ORDER BY x.kg DESC), '[]'::json)
      FROM (SELECT factor_id, sum(kg) AS kg FROM em GROUP BY 1) x JOIN grc.carbon_factors f ON f.id = x.factor_id),
    'factors', (SELECT coalesce(json_agg(json_build_object('id', f.id, 'library_key', f.library_key, 'scope', f.scope, 'kind', f.kind, 'category', f.category,
        'name', f.name, 'unit', f.unit, 'kg_per_unit', f.kg_per_unit, 'code', f.code, 'source', f.source, 'source_year', f.source_year,
        'source_url', f.source_url, 'note', f.note,
        'library_value', (SELECT l.kg_per_unit FROM grc.factor_library l WHERE l.key = f.library_key),
        'used', EXISTS (SELECT 1 FROM grc.carbon_activity a WHERE a.factor_id = f.id) OR EXISTS (SELECT 1 FROM grc.carbon_spend_rules r WHERE r.factor_id = f.id))
        ORDER BY f.scope, f.kind, f.category, f.name), '[]'::json)
      FROM grc.carbon_factors f WHERE f.tenant_id = p_tenant),
    'activity', (SELECT coalesce(json_agg(json_build_object('id', a.id, 'factor_id', a.factor_id, 'factor', f.name, 'unit', f.unit, 'scope', f.scope,
        'month', a.month, 'quantity', a.quantity, 'site', a.site, 'note', a.note, 'kg', round(a.quantity * f.kg_per_unit, 3)) ORDER BY a.month DESC, f.scope, f.name), '[]'::json)
      FROM grc.carbon_activity a JOIN grc.carbon_factors f ON f.id = a.factor_id
      WHERE a.tenant_id = p_tenant AND a.month BETWEEN v_from AND v_to),
    -- Spend grouped by what decides its factor, so each group can be mapped once
    'spend', (SELECT coalesce(json_agg(g ORDER BY g.amount DESC), '[]'::json) FROM (
      SELECT CASE WHEN sl.vendor_id IS NOT NULL THEN 'vendor' WHEN sl.category IS NOT NULL THEN 'category' ELSE 'account' END AS group_kind,
        coalesce(sl.vendor_id::text, lower(sl.category), sl.account_id::text, '') AS group_key,
        min(coalesce(sl.vendor, sl.category, sl.account, 'No account')) AS label,
        min(sl.account) AS account, min(sl.account_id::text) AS account_id,
        count(*) AS lines, sum(sl.amount) AS amount, sum(sl.kg) AS kg,
        (array_agg(sl.rule_id) FILTER (WHERE sl.rule_id IS NOT NULL))[1] AS rule_id,
        (array_agg(sl.match_kind) FILTER (WHERE sl.rule_id IS NOT NULL))[1] AS match_kind,
        (array_agg(sl.factor_id::text) FILTER (WHERE sl.factor_id IS NOT NULL))[1] AS factor_id,
        bool_or(sl.excluded) AS excluded,
        count(*) FILTER (WHERE sl.rule_id IS NULL) AS unmapped_lines
      FROM sl GROUP BY 1, 2) g),
    'rules', (SELECT coalesce(json_agg(json_build_object('id', r.id, 'match_kind', r.match_kind, 'match_key', r.match_key, 'label', r.label,
        'factor_id', r.factor_id, 'factor', f.name, 'excluded', r.excluded, 'note', r.note) ORDER BY r.match_kind, r.label), '[]'::json)
      FROM grc.carbon_spend_rules r LEFT JOIN grc.carbon_factors f ON f.id = r.factor_id WHERE r.tenant_id = p_tenant),
    'spend_total', (SELECT coalesce(sum(amount), 0) FROM sl),
    'spend_counted', (SELECT coalesce(sum(amount), 0) FROM sl WHERE rule_id IS NOT NULL AND NOT excluded),
    'spend_unmapped', (SELECT coalesce(sum(amount), 0) FROM sl WHERE rule_id IS NULL),
    'targets', grc.target_progress(p_tenant),
    'years', (SELECT coalesce(json_agg(DISTINCT y ORDER BY y DESC), '[]'::json) FROM (
      SELECT extract(year FROM month)::int AS y FROM grc.carbon_activity WHERE tenant_id = p_tenant
      UNION SELECT extract(year FROM bill_date)::int FROM accounting.bills WHERE tenant_id = p_tenant
      UNION SELECT extract(year FROM expense_date)::int FROM accounting.expenses WHERE tenant_id = p_tenant AND expense_date IS NOT NULL
      UNION SELECT extract(year FROM current_date)::int) ys)
  ) INTO result;
  RETURN result;
END;
$$;

-- The bill and expense lines behind one spend group
CREATE FUNCTION grc.spend_detail(p_tenant UUID, p_year INT, p_kind TEXT, p_key TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM grc.must_read(p_tenant);
  RETURN (SELECT coalesce(json_agg(json_build_object('source', s.source, 'ref', s.ref, 'day', s.day, 'description', s.description, 'account', s.account,
      'amount', s.amount, 'kg', s.kg, 'factor', f.name, 'kg_per_unit', f.kg_per_unit) ORDER BY s.day DESC), '[]'::json)
    FROM grc.spend_lines(p_tenant, make_date(p_year, 1, 1), make_date(p_year, 12, 31)) s
    LEFT JOIN grc.carbon_factors f ON f.id = s.factor_id
    WHERE CASE p_kind WHEN 'vendor' THEN s.vendor_id::text = p_key
      WHEN 'category' THEN s.vendor_id IS NULL AND lower(s.category) = lower(p_key)
      ELSE s.vendor_id IS NULL AND s.category IS NULL AND coalesce(s.account_id::text, '') = p_key END);
END;
$$;

CREATE FUNCTION grc.save_factor(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_unit TEXT := btrim(coalesce(p_data->>'unit', ''));
  v_scope INT;
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'activity');
  v_value NUMERIC;
  v_year INT;
  v_url TEXT := nullif(btrim(coalesce(p_data->>'source_url', '')), '');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  BEGIN
    v_scope := (p_data->>'scope')::int;
    v_value := (p_data->>'kg_per_unit')::numeric;
    v_year := nullif(p_data->>'source_year', '')::int;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter the factor as a number';
  END;
  IF length(v_name) NOT BETWEEN 1 AND 160 THEN RAISE EXCEPTION 'Give the factor a name'; END IF;
  IF length(v_unit) NOT BETWEEN 1 AND 30 THEN RAISE EXCEPTION 'Say what unit it is per, for example kWh or litre'; END IF;
  IF v_scope NOT IN (1, 2, 3) OR v_scope IS NULL THEN RAISE EXCEPTION 'Choose scope 1, 2 or 3'; END IF;
  IF v_kind NOT IN ('activity', 'spend') THEN RAISE EXCEPTION 'Choose activity or spend'; END IF;
  IF v_value IS NULL OR v_value < 0 OR v_value > 100000 THEN RAISE EXCEPTION 'Enter kg CO2e per unit, between 0 and 100,000'; END IF;
  IF v_url IS NOT NULL AND v_url !~* '^https?://' THEN RAISE EXCEPTION 'Enter a source link that starts with https://'; END IF;
  IF v_year IS NOT NULL AND v_year NOT BETWEEN 1990 AND 2100 THEN RAISE EXCEPTION 'Enter the year the factor was published'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.carbon_factors (tenant_id, scope, kind, category, name, unit, kg_per_unit, code, source, source_year, source_url, note)
    VALUES (p_tenant, v_scope, v_kind, left(btrim(coalesce(p_data->>'category', '')), 80), v_name, v_unit, v_value, nullif(btrim(coalesce(p_data->>'code', '')), ''),
      left(btrim(coalesce(p_data->>'source', '')), 300), v_year, v_url, left(coalesce(p_data->>'note', ''), 500))
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.carbon_factors SET scope = v_scope, kind = v_kind, category = left(btrim(coalesce(p_data->>'category', '')), 80), name = v_name, unit = v_unit,
      kg_per_unit = v_value, code = nullif(btrim(coalesce(p_data->>'code', '')), ''), source = left(btrim(coalesce(p_data->>'source', '')), 300),
      source_year = v_year, source_url = v_url, note = left(coalesce(p_data->>'note', ''), 500), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_activity(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_factor UUID := grc.uuid_or_null(p_data->>'factor_id');
  v_month DATE;
  v_qty NUMERIC;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.carbon_factors WHERE id = v_factor AND tenant_id = p_tenant AND kind = 'activity') THEN
    RAISE EXCEPTION 'Choose what was used, for example electricity or diesel';
  END IF;
  BEGIN
    v_month := date_trunc('month', (CASE WHEN length(p_data->>'month') = 7 THEN (p_data->>'month') || '-01' ELSE p_data->>'month' END)::date)::date;
    v_qty := (p_data->>'quantity')::numeric;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter the month and the amount used';
  END;
  IF v_month IS NULL OR v_month > current_date THEN RAISE EXCEPTION 'Choose a month that has started'; END IF;
  IF v_qty IS NULL OR v_qty <= 0 OR v_qty >= 1e10 THEN RAISE EXCEPTION 'Enter the amount used'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.carbon_activity (tenant_id, factor_id, month, quantity, site, note, created_by)
    VALUES (p_tenant, v_factor, v_month, v_qty, left(btrim(coalesce(p_data->>'site', '')), 120), left(coalesce(p_data->>'note', ''), 500), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.carbon_activity SET factor_id = v_factor, month = v_month, quantity = v_qty, site = left(btrim(coalesce(p_data->>'site', '')), 120),
      note = left(coalesce(p_data->>'note', ''), 500)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- Maps a vendor, expense category or account to a factor, or marks it as counted elsewhere.
-- No factor and not excluded removes the rule.
CREATE FUNCTION grc.save_spend_rule(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_kind TEXT := p_data->>'match_kind';
  v_key TEXT := btrim(coalesce(p_data->>'match_key', ''));
  v_factor UUID := grc.uuid_or_null(p_data->>'factor_id');
  v_excluded BOOLEAN := coalesce((p_data->>'excluded')::boolean, false);
  v_label TEXT := left(btrim(coalesce(p_data->>'label', '')), 200);
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_kind NOT IN ('vendor', 'category', 'account') OR v_kind IS NULL THEN RAISE EXCEPTION 'Choose a vendor, category or account'; END IF;
  IF v_key = '' THEN RAISE EXCEPTION 'Choose a vendor, category or account'; END IF;
  IF v_kind = 'vendor' AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = grc.uuid_or_null(v_key) AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_kind = 'account' AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = grc.uuid_or_null(v_key) AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_kind = 'category' THEN v_key := lower(v_key); END IF;
  IF v_factor IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.carbon_factors WHERE id = v_factor AND tenant_id = p_tenant AND kind = 'spend') THEN
    RAISE EXCEPTION 'Choose a spend-based factor';
  END IF;
  IF v_factor IS NULL AND NOT v_excluded THEN
    DELETE FROM grc.carbon_spend_rules WHERE tenant_id = p_tenant AND match_kind = v_kind AND match_key = v_key;
    RETURN NULL;
  END IF;
  INSERT INTO grc.carbon_spend_rules (tenant_id, match_kind, match_key, label, factor_id, excluded, note)
  VALUES (p_tenant, v_kind, v_key, v_label, CASE WHEN v_excluded THEN NULL ELSE v_factor END, v_excluded, left(coalesce(p_data->>'note', ''), 300))
  ON CONFLICT (tenant_id, match_kind, match_key) DO UPDATE SET label = CASE WHEN excluded.label <> '' THEN excluded.label ELSE grc.carbon_spend_rules.label END,
    factor_id = excluded.factor_id, excluded = excluded.excluded, note = excluded.note, updated_at = now()
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE FUNCTION grc.save_target(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_scope TEXT := coalesce(nullif(p_data->>'scope', ''), 'all');
  v_base INT;
  v_target INT;
  v_pct NUMERIC;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  BEGIN
    v_base := (p_data->>'baseline_year')::int;
    v_target := (p_data->>'target_year')::int;
    v_pct := (p_data->>'reduction_pct')::numeric;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter the years and the cut as numbers';
  END;
  IF v_scope NOT IN ('all', '12', '3') THEN RAISE EXCEPTION 'Choose which emissions the target covers'; END IF;
  IF v_base NOT BETWEEN 2000 AND 2100 OR v_target NOT BETWEEN 2000 AND 2100 OR v_base IS NULL OR v_target IS NULL THEN RAISE EXCEPTION 'Enter the years as four digits'; END IF;
  IF v_target <= v_base THEN RAISE EXCEPTION 'The target year must be after the base year'; END IF;
  IF v_pct IS NULL OR v_pct <= 0 OR v_pct > 100 THEN RAISE EXCEPTION 'Enter a cut between 1 and 100 percent'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.carbon_targets (tenant_id, scope, baseline_year, target_year, reduction_pct, note)
    VALUES (p_tenant, v_scope, v_base, v_target, v_pct, left(coalesce(p_data->>'note', ''), 500)) RETURNING id INTO v_id;
  ELSE
    UPDATE grc.carbon_targets SET scope = v_scope, baseline_year = v_base, target_year = v_target, reduction_pct = v_pct, note = left(coalesce(p_data->>'note', ''), 500)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- ============================================================ ESG report
CREATE FUNCTION grc.esg_report(p_tenant UUID, p_year INT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_from DATE := make_date(p_year, 1, 1);
  v_to DATE := least(make_date(p_year, 12, 31), current_date);
  v_end DATE := make_date(p_year, 12, 31);
  v_rev NUMERIC;
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  IF p_year NOT BETWEEN 2000 AND 2100 THEN RAISE EXCEPTION 'Choose a year'; END IF;
  PERFORM grc.carbon_ensure(p_tenant);
  v_rev := grc.revenue(p_tenant, v_from, v_end);
  WITH em AS (SELECT * FROM grc.emissions(p_tenant, v_from, v_end)),
  emp AS (SELECT * FROM hr.employees WHERE tenant_id = p_tenant),
  rd AS (SELECT * FROM grc.readiness(p_tenant)),
  st AS (SELECT * FROM grc.control_states(p_tenant))
  SELECT json_build_object(
    'year', p_year, 'company', (SELECT name FROM public.tenants WHERE id = p_tenant), 'base', accounting.base_currency(p_tenant),
    'notes', (SELECT row_to_json(n) FROM (SELECT environment, social, governance, updated_at FROM grc.esg_notes WHERE tenant_id = p_tenant AND year = p_year) n),
    'environment', json_build_object(
      's1', (SELECT coalesce(sum(kg), 0) FROM em WHERE scope = 1), 's2', (SELECT coalesce(sum(kg), 0) FROM em WHERE scope = 2),
      's3', (SELECT coalesce(sum(kg), 0) FROM em WHERE scope = 3), 'total', (SELECT coalesce(sum(kg), 0) FROM em),
      'last_year', (SELECT coalesce(sum(kg), 0) FROM grc.emissions(p_tenant, make_date(p_year - 1, 1, 1), make_date(p_year - 1, 12, 31))),
      'revenue', v_rev,
      'months', (SELECT count(DISTINCT month) FROM em),
      'top', (SELECT coalesce(json_agg(json_build_object('name', f.name, 'scope', f.scope, 'kg', x.kg) ORDER BY x.kg DESC), '[]'::json)
        FROM (SELECT factor_id, sum(kg) AS kg FROM em GROUP BY 1 ORDER BY 2 DESC LIMIT 5) x JOIN grc.carbon_factors f ON f.id = x.factor_id),
      'electricity_kwh', (SELECT coalesce(sum(a.quantity), 0) FROM grc.carbon_activity a JOIN grc.carbon_factors f ON f.id = a.factor_id
        WHERE a.tenant_id = p_tenant AND f.unit = 'kWh' AND a.month BETWEEN v_from AND v_end),
      'sources', (SELECT coalesce(json_agg(DISTINCT f.source || CASE WHEN f.source_year IS NOT NULL THEN ' (' || f.source_year || ')' ELSE '' END), '[]'::json)
        FROM em JOIN grc.carbon_factors f ON f.id = em.factor_id WHERE f.source <> ''),
      'targets', grc.target_progress(p_tenant)),
    'social', json_build_object(
      'headcount', (SELECT count(*) FROM emp WHERE start_date <= v_to AND (end_date IS NULL OR end_date > v_to)),
      'headcount_start', (SELECT count(*) FROM emp WHERE start_date < v_from AND (end_date IS NULL OR end_date >= v_from)),
      'joiners', (SELECT count(*) FROM emp WHERE start_date BETWEEN v_from AND v_to),
      'leavers', (SELECT count(*) FROM emp WHERE end_date BETWEEN v_from AND v_to),
      'by_type', (SELECT coalesce(json_object_agg(t, n), '{}'::json) FROM (SELECT coalesce(employment_type, 'other') AS t, count(*) AS n FROM emp
        WHERE start_date <= v_to AND (end_date IS NULL OR end_date > v_to) GROUP BY 1) x),
      'by_department', (SELECT coalesce(json_agg(json_build_object('name', coalesce(d.name, 'No department'), 'count', x.n) ORDER BY x.n DESC), '[]'::json)
        FROM (SELECT department_id, count(*) AS n FROM emp WHERE start_date <= v_to AND (end_date IS NULL OR end_date > v_to) GROUP BY 1) x
        LEFT JOIN hr.departments d ON d.id = x.department_id),
      'gender_recorded', false,
      'policy_signoff', (SELECT json_build_object('needed', count(*), 'signed', count(signed_at)) FROM grc.policy_signoff(p_tenant))),
    'governance', json_build_object(
      'entities', (SELECT count(*) FROM grc.entities WHERE tenant_id = p_tenant AND status <> 'dissolved'),
      'directors', (SELECT count(DISTINCT lower(o.name)) FROM grc.entity_officers o WHERE o.tenant_id = p_tenant AND o.role IN ('director', 'chair')
        AND (o.ceased_on IS NULL OR o.ceased_on > v_to)),
      'meetings_held', (SELECT count(*) FROM grc.meetings WHERE tenant_id = p_tenant AND status = 'held' AND starts_at::date BETWEEN v_from AND v_end),
      'resolutions_passed', (SELECT count(*) FROM grc.resolutions WHERE tenant_id = p_tenant AND status = 'passed' AND decided_on BETWEEN v_from AND v_end),
      'policies', (SELECT count(*) FROM grc.policy_docs WHERE tenant_id = p_tenant AND status = 'published'),
      'controls', (SELECT count(*) FROM st), 'controls_effective', (SELECT count(*) FROM st WHERE state = 'effective'),
      'frameworks', (SELECT coalesce(json_agg(json_build_object('name', name, 'pct', pct)), '[]'::json) FROM rd),
      'audits', (SELECT count(*) FROM grc.audits WHERE tenant_id = p_tenant AND coalesce(starts_on, created_at::date) BETWEEN v_from AND v_end),
      'findings_open', (SELECT json_build_object('critical', count(*) FILTER (WHERE severity = 'critical'), 'high', count(*) FILTER (WHERE severity = 'high'),
        'medium', count(*) FILTER (WHERE severity = 'medium'), 'low', count(*) FILTER (WHERE severity = 'low'))
        FROM grc.audit_findings WHERE tenant_id = p_tenant AND status <> 'closed'),
      'findings_closed', (SELECT count(*) FROM grc.audit_findings WHERE tenant_id = p_tenant AND closed_at::date BETWEEN v_from AND v_end),
      'key_dates_late', (SELECT count(*) FROM grc.key_dates WHERE tenant_id = p_tenant AND done_on IS NULL AND due_on < current_date))
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION grc.save_esg_notes(p_tenant UUID, p_year INT, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_year NOT BETWEEN 2000 AND 2100 THEN RAISE EXCEPTION 'Choose a year'; END IF;
  INSERT INTO grc.esg_notes (tenant_id, year, environment, social, governance, updated_by)
  VALUES (p_tenant, p_year, left(coalesce(p_data->>'environment', ''), 4000), left(coalesce(p_data->>'social', ''), 4000),
    left(coalesce(p_data->>'governance', ''), 4000), auth.uid())
  ON CONFLICT (tenant_id, year) DO UPDATE SET environment = excluded.environment, social = excluded.social, governance = excluded.governance,
    updated_by = auth.uid(), updated_at = now();
END;
$$;

-- ============================================================ overview
CREATE FUNCTION grc.home(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_year INT := extract(year FROM current_date)::int;
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  PERFORM grc.carbon_ensure(p_tenant);
  WITH st AS (SELECT * FROM grc.control_states(p_tenant)),
  em AS (SELECT * FROM grc.emissions(p_tenant, make_date(v_year, 1, 1), current_date))
  SELECT json_build_object(
    'base', accounting.base_currency(p_tenant),
    'frameworks', (SELECT coalesce(json_agg(json_build_object('id', framework_id, 'name', name, 'pct', pct, 'met', met, 'applicable', applicable,
        'partial', partial, 'gaps', gaps)), '[]'::json) FROM grc.readiness(p_tenant)),
    'controls', (SELECT json_build_object('total', count(*), 'effective', count(*) FILTER (WHERE state = 'effective'),
        'failing', count(*) FILTER (WHERE state = 'failing'),
        'attention', count(*) FILTER (WHERE state IN ('no_evidence', 'evidence_expired', 'not_tested', 'test_overdue'))) FROM st),
    'failing', (SELECT coalesce(json_agg(json_build_object('id', c.id, 'ref', c.ref, 'title', c.title, 'summary', st.auto->>'summary')), '[]'::json)
      FROM st JOIN grc.compliance_controls c ON c.id = st.control_id WHERE st.state = 'failing'),
    'findings', (SELECT coalesce(json_agg(json_build_object('id', x.id, 'audit_id', x.audit_id, 'title', x.title, 'severity', x.severity, 'status', x.status,
        'due_on', x.due_on, 'owner', grc.person_name(x.owner_id))
        ORDER BY CASE x.severity WHEN 'critical' THEN 1 WHEN 'high' THEN 2 WHEN 'medium' THEN 3 ELSE 4 END, x.due_on NULLS LAST), '[]'::json)
      FROM grc.audit_findings x WHERE x.tenant_id = p_tenant AND x.status <> 'closed'),
    'requests', (SELECT json_build_object('open', count(*) FILTER (WHERE r.status IN ('open', 'returned')),
        'late', count(*) FILTER (WHERE r.status IN ('open', 'returned') AND r.due_on < current_date),
        'waiting', count(*) FILTER (WHERE r.status = 'submitted'))
      FROM grc.audit_requests r JOIN grc.audits a ON a.id = r.audit_id WHERE r.tenant_id = p_tenant AND a.status <> 'closed'),
    'audits', (SELECT coalesce(json_agg(json_build_object('id', a.id, 'title', a.title, 'status', a.status, 'kind', a.kind, 'ends_on', a.ends_on)
        ORDER BY a.starts_on NULLS LAST), '[]'::json) FROM grc.audits a WHERE a.tenant_id = p_tenant AND a.status <> 'closed'),
    'meetings', (SELECT coalesce(json_agg(json_build_object('id', x.id, 'title', x.title, 'board', b.name, 'starts_at', x.starts_at, 'location', x.location)
        ORDER BY x.starts_at), '[]'::json)
      FROM grc.meetings x JOIN grc.boards b ON b.id = x.board_id
      WHERE x.tenant_id = p_tenant AND x.status = 'scheduled' AND x.starts_at >= now() - interval '1 day' AND x.starts_at < now() + interval '120 days'),
    'dates', (SELECT coalesce(json_agg(json_build_object('id', d.id, 'title', d.title, 'entity', e.name, 'due_on', d.due_on, 'kind', d.kind) ORDER BY d.due_on), '[]'::json)
      FROM grc.key_dates d LEFT JOIN grc.entities e ON e.id = d.entity_id
      WHERE d.tenant_id = p_tenant AND d.done_on IS NULL AND d.due_on < current_date + 90),
    'policies', (SELECT json_build_object('published', count(*) FILTER (WHERE status = 'published'),
        'review_due', count(*) FILTER (WHERE status = 'published' AND review_on <= current_date + 30),
        'mine', (SELECT count(*) FROM grc.policy_docs p WHERE p.tenant_id = p_tenant AND p.status = 'published' AND p.requires_ack
          AND NOT EXISTS (SELECT 1 FROM grc.policy_doc_acks k WHERE k.policy_id = p.id AND k.version = p.current_version
            AND (k.user_id = auth.uid() OR k.employee_id IN (SELECT e.id FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.user_id = auth.uid())))))
      FROM grc.policy_docs WHERE tenant_id = p_tenant),
    'emissions', json_build_object('year', v_year,
      's1', (SELECT coalesce(sum(kg), 0) FROM em WHERE scope = 1), 's2', (SELECT coalesce(sum(kg), 0) FROM em WHERE scope = 2),
      's3', (SELECT coalesce(sum(kg), 0) FROM em WHERE scope = 3), 'total', (SELECT coalesce(sum(kg), 0) FROM em),
      'same_time_last_year', (SELECT coalesce(sum(kg), 0) FROM grc.emissions(p_tenant, make_date(v_year - 1, 1, 1), (current_date - interval '1 year')::date)),
      'revenue', grc.revenue(p_tenant, make_date(v_year, 1, 1), current_date),
      'months', (SELECT json_agg(json_build_object('month', m::date, 'kg', coalesce((SELECT sum(kg) FROM em WHERE em.month = m::date), 0)) ORDER BY m)
        FROM generate_series(make_date(v_year, 1, 1), date_trunc('month', current_date), interval '1 month') m)),
    'entities', (SELECT count(*) FROM grc.entities WHERE tenant_id = p_tenant AND status <> 'dissolved')
  ) INTO result;
  RETURN result;
END;
$$;

-- ============================================================ deleting
-- One place to remove things. Frameworks, audits, entities and boards take an owner or admin.
CREATE FUNCTION grc.delete_record(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_table TEXT;
  v_manager BOOLEAN := false;
  n INT;
BEGIN
  v_table := CASE p_kind
    WHEN 'framework' THEN 'company_frameworks' WHEN 'control' THEN 'compliance_controls' WHEN 'evidence' THEN 'control_evidence'
    WHEN 'test' THEN 'control_reviews' WHEN 'policy' THEN 'policy_docs' WHEN 'audit' THEN 'audits' WHEN 'request' THEN 'audit_requests'
    WHEN 'request_file' THEN 'audit_request_files' WHEN 'finding' THEN 'audit_findings' WHEN 'entity' THEN 'entities'
    WHEN 'officer' THEN 'entity_officers' WHEN 'shareholder' THEN 'entity_shareholders' WHEN 'board' THEN 'boards'
    WHEN 'meeting' THEN 'meetings' WHEN 'resolution' THEN 'resolutions' WHEN 'action' THEN 'board_actions'
    WHEN 'key_date' THEN 'key_dates' WHEN 'factor' THEN 'carbon_factors' WHEN 'activity' THEN 'carbon_activity'
    WHEN 'target' THEN 'carbon_targets' WHEN 'spend_rule' THEN 'carbon_spend_rules' END;
  IF v_table IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  v_manager := p_kind IN ('framework', 'audit', 'entity', 'board', 'policy');
  IF v_manager THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF;
  IF p_kind = 'factor' AND (EXISTS (SELECT 1 FROM grc.carbon_activity WHERE factor_id = p_id) OR EXISTS (SELECT 1 FROM grc.carbon_spend_rules WHERE factor_id = p_id)) THEN
    RAISE EXCEPTION 'This factor is in use. Change the entries and mappings that use it first.';
  END IF;
  IF p_kind = 'test' THEN
    -- The control's last test moves back to the one before
    DELETE FROM grc.control_reviews WHERE id = p_id AND tenant_id = p_tenant;
    GET DIAGNOSTICS n = ROW_COUNT;
    UPDATE grc.compliance_controls c SET last_tested_on = r.tested_on, last_result = r.result
    FROM (SELECT DISTINCT ON (x.control_id) x.control_id, x.tested_on, x.result FROM grc.control_reviews x WHERE x.tenant_id = p_tenant
      ORDER BY x.control_id, x.tested_on DESC, x.created_at DESC) r
    WHERE c.id = r.control_id AND c.tenant_id = p_tenant;
    UPDATE grc.compliance_controls c SET last_tested_on = NULL, last_result = NULL
    WHERE c.tenant_id = p_tenant AND c.last_tested_on IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.control_reviews x WHERE x.control_id = c.id);
  ELSE
    EXECUTE format('DELETE FROM grc.%I WHERE id = $1 AND tenant_id = $2', v_table) USING p_id, p_tenant;
    GET DIAGNOSTICS n = ROW_COUNT;
  END IF;
  IF n = 0 THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- ============================================================ alerts in the bell, every morning
CREATE FUNCTION grc.notify(p_tenant UUID, p_user UUID, p_title TEXT, p_body TEXT, p_link TEXT, p_key TEXT)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  -- p_user null: owners and admins
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p_tenant, m.user_id, left(p_title, 200), left(p_body, 1000), p_link, p_key
  FROM public.tenant_members m
  WHERE m.tenant_id = p_tenant AND (m.user_id = p_user OR (p_user IS NULL AND m.role IN ('owner', 'admin')))
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

CREATE FUNCTION grc.send_alerts()
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r RECORD;
  n INT := 0;
BEGIN
  -- Statutory dates inside their reminder window, and again on the day and when late
  FOR r IN
    SELECT d.*, e.name AS entity FROM grc.key_dates d LEFT JOIN grc.entities e ON e.id = d.entity_id
    WHERE d.done_on IS NULL AND d.due_on - d.remind_days <= current_date AND d.due_on >= current_date - 30
  LOOP
    PERFORM grc.notify(r.tenant_id, r.owner_id,
      CASE WHEN r.due_on < current_date THEN 'Late: ' || r.title WHEN r.due_on = current_date THEN 'Due today: ' || r.title ELSE 'Coming up: ' || r.title END,
      coalesce(r.entity || ', ', '') || 'due ' || to_char(r.due_on, 'FMDD Mon YYYY'), '/saas/governance/dates',
      'grc:date:' || r.id || ':' || CASE WHEN r.due_on < current_date THEN 'late' WHEN r.due_on = current_date THEN 'today' ELSE 'soon' END);
    IF r.owner_id IS NOT NULL THEN
      PERFORM grc.notify(r.tenant_id, NULL,
        CASE WHEN r.due_on < current_date THEN 'Late: ' || r.title WHEN r.due_on = current_date THEN 'Due today: ' || r.title ELSE 'Coming up: ' || r.title END,
        coalesce(r.entity || ', ', '') || 'due ' || to_char(r.due_on, 'FMDD Mon YYYY'), '/saas/governance/dates',
        'grc:date:' || r.id || ':' || CASE WHEN r.due_on < current_date THEN 'late' WHEN r.due_on = current_date THEN 'today' ELSE 'soon' END);
    END IF;
    n := n + 1;
  END LOOP;

  -- Audit requests due in 3 days or late, to their owner
  FOR r IN
    SELECT q.*, a.title AS audit FROM grc.audit_requests q JOIN grc.audits a ON a.id = q.audit_id
    WHERE q.status IN ('open', 'returned') AND a.status <> 'closed' AND q.due_on <= current_date + 3 AND q.owner_id IS NOT NULL
  LOOP
    PERFORM grc.notify(r.tenant_id, r.owner_id,
      CASE WHEN r.due_on < current_date THEN 'Audit request late: ' ELSE 'Audit request due soon: ' END || r.title,
      r.audit || ', due ' || to_char(r.due_on, 'FMDD Mon'), '/saas/governance/audits?id=' || r.audit_id,
      'grc:request:' || r.id || ':' || CASE WHEN r.due_on < current_date THEN 'late' ELSE 'soon' END);
    n := n + 1;
  END LOOP;

  -- Findings past their due date
  FOR r IN
    SELECT f.* FROM grc.audit_findings f WHERE f.status IN ('open', 'in_progress') AND f.due_on < current_date
  LOOP
    PERFORM grc.notify(r.tenant_id, coalesce(r.owner_id, (SELECT m.user_id FROM public.tenant_members m WHERE m.tenant_id = r.tenant_id AND m.role = 'owner' LIMIT 1)),
      'Finding past its date: ' || r.title, initcap(r.severity) || ' finding, due ' || to_char(r.due_on, 'FMDD Mon'),
      '/saas/governance/audits?id=' || r.audit_id, 'grc:finding:' || r.id || ':' || r.due_on);
    n := n + 1;
  END LOOP;

  -- Board and committee meetings in the next 7 days
  FOR r IN
    SELECT x.*, b.name AS board FROM grc.meetings x JOIN grc.boards b ON b.id = x.board_id
    WHERE x.status = 'scheduled' AND x.starts_at BETWEEN now() AND now() + interval '7 days'
  LOOP
    PERFORM grc.notify(r.tenant_id, NULL, 'Meeting this week: ' || r.title, r.board || ', ' || to_char(r.starts_at AT TIME ZONE 'UTC', 'FMDy DD Mon HH24:MI') || ' UTC',
      '/saas/governance/board?meeting=' || r.id, 'grc:meeting:' || r.id || ':' || r.starts_at::date);
    n := n + 1;
  END LOOP;

  -- Evidence that needs collecting again, to the control's owner
  FOR r IN
    SELECT DISTINCT ON (e.control_id) e.*, c.title AS control, c.owner_id FROM grc.control_evidence e
    JOIN grc.compliance_controls c ON c.id = e.control_id
    WHERE c.status = 'active' AND c.auto_check IS NULL AND e.review_by BETWEEN current_date - 30 AND current_date + 7
    ORDER BY e.control_id, e.collected_on DESC
  LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM grc.control_evidence n2 WHERE n2.control_id = r.control_id AND n2.collected_on > r.collected_on);
    PERFORM grc.notify(r.tenant_id, r.owner_id, 'Evidence due for review: ' || r.control, r.title || ', review by ' || to_char(r.review_by, 'FMDD Mon'),
      '/saas/governance/controls?id=' || r.control_id, 'grc:evidence:' || r.id);
    n := n + 1;
  END LOOP;

  -- Policies due for their yearly review
  FOR r IN
    SELECT p.* FROM grc.policy_docs p WHERE p.status = 'published' AND p.review_on BETWEEN current_date AND current_date + 14
  LOOP
    PERFORM grc.notify(r.tenant_id, r.owner_id, 'Policy review due: ' || r.title, 'Review by ' || to_char(r.review_on, 'FMDD Mon YYYY'),
      '/saas/governance/policies?id=' || r.id, 'grc:policy:' || r.id || ':' || r.review_on);
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;

-- ============================================================ library data
INSERT INTO grc.framework_library (key, name, publisher, about, source_url, sort) VALUES
('soc2', 'SOC 2', 'AICPA', 'The trust services criteria (2017, points of focus revised 2022): the common criteria for security, plus availability and confidentiality. Titles here are short summaries; read the AICPA text for the full criteria.', 'https://www.aicpa-cima.com/resources/download/2017-trust-services-criteria-with-revised-points-of-focus-2022', 1),
('iso27001', 'ISO/IEC 27001:2022', 'ISO and IEC', 'The 93 Annex A controls in four themes: organizational, people, physical and technological. Control titles only; the standard itself is sold by ISO.', 'https://www.iso.org/standard/27001', 2),
('pdpl_gdpr', 'Saudi PDPL and GDPR basics', 'Get-ly', 'A short checklist of what personal data laws ask for, with the GDPR articles behind each line and a line for the Saudi Personal Data Protection Law. A starting point, not legal advice.', 'https://eur-lex.europa.eu/eli/reg/2016/679/oj', 3);

INSERT INTO grc.framework_library_items (framework_key, ref, section, title, sort, auto_hint) VALUES
('iso27001', '5.1', 'Organizational controls', 'Policies for information security', 1, 'policy_acks'),
('iso27001', '5.2', 'Organizational controls', 'Information security roles and responsibilities', 2, NULL),
('iso27001', '5.3', 'Organizational controls', 'Segregation of duties', 3, 'segregation'),
('iso27001', '5.4', 'Organizational controls', 'Management responsibilities', 4, NULL),
('iso27001', '5.5', 'Organizational controls', 'Contact with authorities', 5, NULL),
('iso27001', '5.6', 'Organizational controls', 'Contact with special interest groups', 6, NULL),
('iso27001', '5.7', 'Organizational controls', 'Threat intelligence', 7, NULL),
('iso27001', '5.8', 'Organizational controls', 'Information security in project management', 8, NULL),
('iso27001', '5.9', 'Organizational controls', 'Inventory of information and other associated assets', 9, NULL),
('iso27001', '5.10', 'Organizational controls', 'Acceptable use of information and other associated assets', 10, NULL),
('iso27001', '5.11', 'Organizational controls', 'Return of assets', 11, NULL),
('iso27001', '5.12', 'Organizational controls', 'Classification of information', 12, NULL),
('iso27001', '5.13', 'Organizational controls', 'Labelling of information', 13, NULL),
('iso27001', '5.14', 'Organizational controls', 'Information transfer', 14, NULL),
('iso27001', '5.15', 'Organizational controls', 'Access control', 15, 'user_roles'),
('iso27001', '5.16', 'Organizational controls', 'Identity management', 16, NULL),
('iso27001', '5.17', 'Organizational controls', 'Authentication information', 17, NULL),
('iso27001', '5.18', 'Organizational controls', 'Access rights', 18, 'user_roles'),
('iso27001', '5.19', 'Organizational controls', 'Information security in supplier relationships', 19, NULL),
('iso27001', '5.20', 'Organizational controls', 'Addressing information security within supplier agreements', 20, NULL),
('iso27001', '5.21', 'Organizational controls', 'Managing information security in the ICT supply chain', 21, NULL),
('iso27001', '5.22', 'Organizational controls', 'Monitoring, review and change management of supplier services', 22, NULL),
('iso27001', '5.23', 'Organizational controls', 'Information security for use of cloud services', 23, NULL),
('iso27001', '5.24', 'Organizational controls', 'Information security incident management planning and preparation', 24, NULL),
('iso27001', '5.25', 'Organizational controls', 'Assessment and decision on information security events', 25, NULL),
('iso27001', '5.26', 'Organizational controls', 'Response to information security incidents', 26, NULL),
('iso27001', '5.27', 'Organizational controls', 'Learning from information security incidents', 27, NULL),
('iso27001', '5.28', 'Organizational controls', 'Collection of evidence', 28, NULL),
('iso27001', '5.29', 'Organizational controls', 'Information security during disruption', 29, NULL),
('iso27001', '5.30', 'Organizational controls', 'ICT readiness for business continuity', 30, NULL),
('iso27001', '5.31', 'Organizational controls', 'Legal, statutory, regulatory and contractual requirements', 31, NULL),
('iso27001', '5.32', 'Organizational controls', 'Intellectual property rights', 32, NULL),
('iso27001', '5.33', 'Organizational controls', 'Protection of records', 33, 'period_lock'),
('iso27001', '5.34', 'Organizational controls', 'Privacy and protection of PII', 34, NULL),
('iso27001', '5.35', 'Organizational controls', 'Independent review of information security', 35, NULL),
('iso27001', '5.36', 'Organizational controls', 'Compliance with policies, rules and standards for information security', 36, NULL),
('iso27001', '5.37', 'Organizational controls', 'Documented operating procedures', 37, NULL),
('iso27001', '6.1', 'People controls', 'Screening', 38, NULL),
('iso27001', '6.2', 'People controls', 'Terms and conditions of employment', 39, NULL),
('iso27001', '6.3', 'People controls', 'Information security awareness, education and training', 40, 'policy_acks'),
('iso27001', '6.4', 'People controls', 'Disciplinary process', 41, NULL),
('iso27001', '6.5', 'People controls', 'Responsibilities after termination or change of employment', 42, 'leavers'),
('iso27001', '6.6', 'People controls', 'Confidentiality or non-disclosure agreements', 43, NULL),
('iso27001', '6.7', 'People controls', 'Remote working', 44, NULL),
('iso27001', '6.8', 'People controls', 'Information security event reporting', 45, NULL),
('iso27001', '7.1', 'Physical controls', 'Physical security perimeters', 46, NULL),
('iso27001', '7.2', 'Physical controls', 'Physical entry', 47, NULL),
('iso27001', '7.3', 'Physical controls', 'Securing offices, rooms and facilities', 48, NULL),
('iso27001', '7.4', 'Physical controls', 'Physical security monitoring', 49, NULL),
('iso27001', '7.5', 'Physical controls', 'Protecting against physical and environmental threats', 50, NULL),
('iso27001', '7.6', 'Physical controls', 'Working in secure areas', 51, NULL),
('iso27001', '7.7', 'Physical controls', 'Clear desk and clear screen', 52, NULL),
('iso27001', '7.8', 'Physical controls', 'Equipment siting and protection', 53, NULL),
('iso27001', '7.9', 'Physical controls', 'Security of assets off-premises', 54, NULL),
('iso27001', '7.10', 'Physical controls', 'Storage media', 55, NULL),
('iso27001', '7.11', 'Physical controls', 'Supporting utilities', 56, NULL),
('iso27001', '7.12', 'Physical controls', 'Cabling security', 57, NULL),
('iso27001', '7.13', 'Physical controls', 'Equipment maintenance', 58, NULL),
('iso27001', '7.14', 'Physical controls', 'Secure disposal or re-use of equipment', 59, NULL),
('iso27001', '8.1', 'Technological controls', 'User endpoint devices', 60, NULL),
('iso27001', '8.2', 'Technological controls', 'Privileged access rights', 61, 'user_roles'),
('iso27001', '8.3', 'Technological controls', 'Information access restriction', 62, NULL),
('iso27001', '8.4', 'Technological controls', 'Access to source code', 63, NULL),
('iso27001', '8.5', 'Technological controls', 'Secure authentication', 64, 'two_step'),
('iso27001', '8.6', 'Technological controls', 'Capacity management', 65, NULL),
('iso27001', '8.7', 'Technological controls', 'Protection against malware', 66, NULL),
('iso27001', '8.8', 'Technological controls', 'Management of technical vulnerabilities', 67, NULL),
('iso27001', '8.9', 'Technological controls', 'Configuration management', 68, NULL),
('iso27001', '8.10', 'Technological controls', 'Information deletion', 69, NULL),
('iso27001', '8.11', 'Technological controls', 'Data masking', 70, NULL),
('iso27001', '8.12', 'Technological controls', 'Data leakage prevention', 71, NULL),
('iso27001', '8.13', 'Technological controls', 'Information backup', 72, NULL),
('iso27001', '8.14', 'Technological controls', 'Redundancy of information processing facilities', 73, NULL),
('iso27001', '8.15', 'Technological controls', 'Logging', 74, 'audit_log'),
('iso27001', '8.16', 'Technological controls', 'Monitoring activities', 75, NULL),
('iso27001', '8.17', 'Technological controls', 'Clock synchronization', 76, NULL),
('iso27001', '8.18', 'Technological controls', 'Use of privileged utility programs', 77, NULL),
('iso27001', '8.19', 'Technological controls', 'Installation of software on operational systems', 78, NULL),
('iso27001', '8.20', 'Technological controls', 'Networks security', 79, NULL),
('iso27001', '8.21', 'Technological controls', 'Security of network services', 80, NULL),
('iso27001', '8.22', 'Technological controls', 'Segregation of networks', 81, NULL),
('iso27001', '8.23', 'Technological controls', 'Web filtering', 82, NULL),
('iso27001', '8.24', 'Technological controls', 'Use of cryptography', 83, NULL),
('iso27001', '8.25', 'Technological controls', 'Secure development life cycle', 84, NULL),
('iso27001', '8.26', 'Technological controls', 'Application security requirements', 85, NULL),
('iso27001', '8.27', 'Technological controls', 'Secure system architecture and engineering principles', 86, NULL),
('iso27001', '8.28', 'Technological controls', 'Secure coding', 87, NULL),
('iso27001', '8.29', 'Technological controls', 'Security testing in development and acceptance', 88, NULL),
('iso27001', '8.30', 'Technological controls', 'Outsourced development', 89, NULL),
('iso27001', '8.31', 'Technological controls', 'Separation of development, test and production environments', 90, NULL),
('iso27001', '8.32', 'Technological controls', 'Change management', 91, NULL),
('iso27001', '8.33', 'Technological controls', 'Test information', 92, NULL),
('iso27001', '8.34', 'Technological controls', 'Protection of information systems during audit testing', 93, NULL),
('soc2', 'CC1.1', 'Control environment', 'Commitment to integrity and ethical values', 1, NULL),
('soc2', 'CC1.2', 'Control environment', 'Board independence and oversight of internal control', 2, NULL),
('soc2', 'CC1.3', 'Control environment', 'Structures, reporting lines, authorities and responsibilities', 3, NULL),
('soc2', 'CC1.4', 'Control environment', 'Attracting, developing and keeping competent people', 4, NULL),
('soc2', 'CC1.5', 'Control environment', 'Holding people accountable for internal control', 5, NULL),
('soc2', 'CC2.1', 'Communication and information', 'Using relevant, good quality information', 6, NULL),
('soc2', 'CC2.2', 'Communication and information', 'Communicating internal control responsibilities to staff', 7, 'policy_acks'),
('soc2', 'CC2.3', 'Communication and information', 'Communicating with outside parties', 8, NULL),
('soc2', 'CC3.1', 'Risk assessment', 'Setting clear objectives', 9, NULL),
('soc2', 'CC3.2', 'Risk assessment', 'Identifying and analysing risks', 10, NULL),
('soc2', 'CC3.3', 'Risk assessment', 'Considering the potential for fraud', 11, NULL),
('soc2', 'CC3.4', 'Risk assessment', 'Identifying and assessing significant change', 12, NULL),
('soc2', 'CC4.1', 'Monitoring activities', 'Ongoing and separate evaluations of controls', 13, 'audit_log'),
('soc2', 'CC4.2', 'Monitoring activities', 'Evaluating and communicating deficiencies', 14, NULL),
('soc2', 'CC5.1', 'Control activities', 'Choosing and building control activities', 15, 'segregation'),
('soc2', 'CC5.2', 'Control activities', 'General controls over technology', 16, NULL),
('soc2', 'CC5.3', 'Control activities', 'Putting controls in place through policies and procedures', 17, NULL),
('soc2', 'CC6.1', 'Logical and physical access controls', 'Logical access security over software, infrastructure and data', 18, 'two_step'),
('soc2', 'CC6.2', 'Logical and physical access controls', 'Registering, authorising and removing users', 19, 'leavers'),
('soc2', 'CC6.3', 'Logical and physical access controls', 'Role-based access, least privilege and segregation of duties', 20, 'user_roles'),
('soc2', 'CC6.4', 'Logical and physical access controls', 'Restricting physical access', 21, NULL),
('soc2', 'CC6.5', 'Logical and physical access controls', 'Disposing of assets and data safely', 22, NULL),
('soc2', 'CC6.6', 'Logical and physical access controls', 'Protection against threats from outside the system', 23, NULL),
('soc2', 'CC6.7', 'Logical and physical access controls', 'Restricting how information is moved and removed', 24, NULL),
('soc2', 'CC6.8', 'Logical and physical access controls', 'Preventing or detecting unauthorised or malicious software', 25, NULL),
('soc2', 'CC7.1', 'System operations', 'Detecting configuration changes and new vulnerabilities', 26, NULL),
('soc2', 'CC7.2', 'System operations', 'Monitoring systems for unusual activity', 27, 'audit_log'),
('soc2', 'CC7.3', 'System operations', 'Evaluating security events', 28, NULL),
('soc2', 'CC7.4', 'System operations', 'Responding to security incidents', 29, NULL),
('soc2', 'CC7.5', 'System operations', 'Recovering from security incidents', 30, NULL),
('soc2', 'CC8.1', 'Change management', 'Authorising, testing and approving changes', 31, 'period_lock'),
('soc2', 'CC9.1', 'Risk mitigation', 'Managing the risk of business disruption', 32, NULL),
('soc2', 'CC9.2', 'Risk mitigation', 'Managing vendor and business partner risk', 33, NULL),
('soc2', 'A1.1', 'Availability', 'Planning capacity', 34, NULL),
('soc2', 'A1.2', 'Availability', 'Environmental protection, backup and recovery', 35, NULL),
('soc2', 'A1.3', 'Availability', 'Testing recovery plans', 36, NULL),
('soc2', 'C1.1', 'Confidentiality', 'Identifying and protecting confidential information', 37, NULL),
('soc2', 'C1.2', 'Confidentiality', 'Disposing of confidential information', 38, NULL),
('pdpl_gdpr', 'P1', 'Lawful use', 'A lawful reason is recorded for each use of personal data (GDPR Art. 6)', 1, NULL),
('pdpl_gdpr', 'P2', 'Lawful use', 'Consent is clear, recorded and can be withdrawn (GDPR Art. 7)', 2, NULL),
('pdpl_gdpr', 'P3', 'Transparency', 'People are told how their data is used when it is collected (GDPR Art. 13 and 14)', 3, NULL),
('pdpl_gdpr', 'P4', 'Transparency', 'A record of processing activities is kept up to date (GDPR Art. 30)', 4, NULL),
('pdpl_gdpr', 'P5', 'Data subject rights', 'Requests to see, correct or delete data are answered on time (GDPR Art. 15 to 17)', 5, NULL),
('pdpl_gdpr', 'P6', 'Data minimisation', 'Only the data needed is collected and it is not kept longer than needed (GDPR Art. 5)', 6, NULL),
('pdpl_gdpr', 'P7', 'Security', 'Personal data is protected with suitable security measures (GDPR Art. 32)', 7, 'two_step'),
('pdpl_gdpr', 'P8', 'Security', 'Only people who need personal data can see it', 8, 'user_roles'),
('pdpl_gdpr', 'P9', 'Breaches', 'Personal data breaches are reported to the regulator within 72 hours where required (GDPR Art. 33)', 9, NULL),
('pdpl_gdpr', 'P10', 'Breaches', 'People are told about a breach that puts them at high risk (GDPR Art. 34)', 10, NULL),
('pdpl_gdpr', 'P11', 'Processors', 'Service providers that handle personal data have a written contract (GDPR Art. 28)', 11, NULL),
('pdpl_gdpr', 'P12', 'Transfers', 'Transfers of personal data outside the country follow the rules (GDPR Chapter V)', 12, NULL),
('pdpl_gdpr', 'P13', 'Accountability', 'High-risk processing has a data protection impact assessment (GDPR Art. 35)', 13, NULL),
('pdpl_gdpr', 'P14', 'Accountability', 'A data protection officer or privacy lead is named where required (GDPR Art. 37)', 14, NULL),
('pdpl_gdpr', 'P15', 'Accountability', 'Staff are trained on handling personal data', 15, 'policy_acks'),
('pdpl_gdpr', 'P16', 'Saudi PDPL', 'Processing in Saudi Arabia follows the Personal Data Protection Law and its implementing regulations (SDAIA)', 16, NULL);

INSERT INTO grc.factor_library (key, scope, kind, category, name, unit, kg_per_unit, code, source, source_year, source_url, note, sort) VALUES
('us_grid_electricity', 2, 'activity', 'Electricity', 'Grid electricity, US average (location-based)', 'kWh', 0.35163, NULL, 'US EPA GHG Emission Factors Hub 2025, Table 6, eGRID2023 US average', 2025, 'https://www.epa.gov/climateleadership/ghg-emission-factors-hub', '771.5 lb CO2, 0.057 lb CH4 and 0.008 lb N2O per MWh, converted with AR5 global warming potentials (28 and 265). Use your grid region or supplier factor if you have it.', 1),
('us_diesel_litre', 1, 'activity', 'Fuel', 'Diesel, vehicles', 'litre', 2.69720, NULL, 'US EPA GHG Emission Factors Hub 2025, Table 2', 2025, 'https://www.epa.gov/climateleadership/ghg-emission-factors-hub', '10.21 kg CO2 per US gallon. CO2 only: vehicle methane and nitrous oxide depend on miles driven.', 2),
('us_diesel_gallon', 1, 'activity', 'Fuel', 'Diesel, vehicles', 'US gallon', 10.21, NULL, 'US EPA GHG Emission Factors Hub 2025, Table 2', 2025, 'https://www.epa.gov/climateleadership/ghg-emission-factors-hub', 'CO2 only: vehicle methane and nitrous oxide depend on miles driven.', 3),
('us_petrol_litre', 1, 'activity', 'Fuel', 'Petrol (gasoline), vehicles', 'litre', 2.31943, NULL, 'US EPA GHG Emission Factors Hub 2025, Table 2', 2025, 'https://www.epa.gov/climateleadership/ghg-emission-factors-hub', '8.78 kg CO2 per US gallon. CO2 only: vehicle methane and nitrous oxide depend on miles driven.', 4),
('us_petrol_gallon', 1, 'activity', 'Fuel', 'Petrol (gasoline), vehicles', 'US gallon', 8.78, NULL, 'US EPA GHG Emission Factors Hub 2025, Table 2', 2025, 'https://www.epa.gov/climateleadership/ghg-emission-factors-hub', 'CO2 only: vehicle methane and nitrous oxide depend on miles driven.', 5),
('us_natural_gas_therm', 1, 'activity', 'Heating', 'Natural gas, heating', 'therm', 5.31145, NULL, 'US EPA GHG Emission Factors Hub 2025, Table 1', 2025, 'https://www.epa.gov/climateleadership/ghg-emission-factors-hub', '53.06 kg CO2, 1.0 g CH4 and 0.10 g N2O per mmBtu with AR5 global warming potentials. 1 therm is 0.1 mmBtu.', 6),
('us_eeio_311920', 3, 'spend', 'Purchased goods', 'Coffee and tea', 'USD', 0.353, '311920', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 311920', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 100),
('us_eeio_424490', 3, 'spend', 'Purchased goods', 'Groceries bought from wholesalers', 'USD', 0.159, '424490', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 424490', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 101),
('us_eeio_322291', 3, 'spend', 'Purchased goods', 'Paper towels, napkins and tissue', 'USD', 0.340, '322291', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 322291', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 102),
('us_eeio_322299', 3, 'spend', 'Purchased goods', 'Paper cups, plates and other paper products', 'USD', 0.343, '322299', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 322299', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 103),
('us_eeio_322211', 3, 'spend', 'Purchased goods', 'Cardboard boxes and packaging', 'USD', 0.479, '322211', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 322211', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 104),
('us_eeio_326111', 3, 'spend', 'Purchased goods', 'Plastic bags and pouches', 'USD', 0.544, '326111', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 326111', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 105),
('us_eeio_325611', 3, 'spend', 'Purchased goods', 'Soap and cleaning products', 'USD', 0.355, '325611', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 325611', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 106),
('us_eeio_561720', 3, 'spend', 'Services', 'Cleaning services', 'USD', 0.214, '561720', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 561720', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 107),
('us_eeio_531120', 3, 'spend', 'Services', 'Renting offices, shops and warehouses', 'USD', 0.246, '531120', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 531120', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 108),
('us_eeio_511210', 3, 'spend', 'Services', 'Software', 'USD', 0.080, '511210', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 511210', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 109),
('us_eeio_541511', 3, 'spend', 'Services', 'Custom software and IT services', 'USD', 0.084, '541511', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 541511', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 110),
('us_eeio_517311', 3, 'spend', 'Services', 'Phone and internet', 'USD', 0.075, '517311', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 517311', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 111),
('us_eeio_541211', 3, 'spend', 'Services', 'Accountants', 'USD', 0.054, '541211', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 541211', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 112),
('us_eeio_811111', 3, 'spend', 'Services', 'Vehicle repair and servicing', 'USD', 0.103, '811111', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 811111', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 113),
('us_eeio_484110', 3, 'spend', 'Transport and travel', 'Local trucking and freight', 'USD', 0.595, '484110', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 484110', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 114),
('us_eeio_481111', 3, 'spend', 'Transport and travel', 'Flights', 'USD', 0.644, '481111', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 481111', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 115),
('us_eeio_721110', 3, 'spend', 'Transport and travel', 'Hotels', 'USD', 0.145, '721110', 'US EPA Supply Chain GHG Emission Factors v1.3, NAICS 721110', 2024, 'https://pasteur.epa.gov/uploads/10.23719/1531143/SupplyChainGHGEmissionFactors_v1.3.0_NAICS_CO2e_USD2022.csv', 'kg CO2e per 2022 US dollar, purchaser price, with margins. Spend from other years or in other currencies is used as it is.', 116);

-- ============================================================ grants
REVOKE ALL ON FUNCTION
  grc.must_read(UUID), grc.uuid_or_null(TEXT), grc.date_or_null(TEXT), grc.team_user(UUID, UUID), grc.person_name(UUID), grc.people(UUID),
  grc.freq_interval(TEXT), grc.staff(UUID), grc.policy_signoff(UUID), grc.auto_check(UUID, TEXT), grc.auto_check_name(TEXT),
  grc.control_states(UUID), grc.readiness(UUID), grc.compliance(UUID), grc.control_detail(UUID, UUID), grc.ensure_auto_control(UUID, TEXT),
  grc.adopt_framework(UUID, TEXT), grc.save_framework(UUID, UUID, JSONB), grc.save_item(UUID, UUID, JSONB), grc.save_control(UUID, UUID, JSONB),
  grc.add_evidence(UUID, UUID, JSONB), grc.record_test(UUID, UUID, JSONB), grc.policies(UUID), grc.policy_detail(UUID, UUID),
  grc.save_policy(UUID, UUID, JSONB), grc.publish_policy(UUID, UUID, TEXT), grc.acknowledge_policy(UUID, UUID, UUID),
  grc.audits(UUID), grc.audit_detail(UUID, UUID), grc.save_audit(UUID, UUID, JSONB), grc.save_request(UUID, UUID, UUID, JSONB),
  grc.set_request_status(UUID, UUID, TEXT, TEXT), grc.add_request_file(UUID, UUID, JSONB), grc.save_finding(UUID, UUID, UUID, JSONB),
  grc.retest_finding(UUID, UUID, TEXT, TEXT, DATE), grc.create_guest_link(UUID, UUID, TEXT, INT), grc.revoke_guest_link(UUID, UUID),
  public.grc_audit_guest(TEXT),
  grc.governance(UUID), grc.save_entity(UUID, UUID, JSONB), grc.save_officer(UUID, UUID, UUID, JSONB), grc.save_shareholder(UUID, UUID, UUID, JSONB),
  grc.save_board(UUID, UUID, JSONB), grc.meeting_detail(UUID, UUID), grc.save_meeting(UUID, UUID, JSONB), grc.save_resolution(UUID, UUID, JSONB),
  grc.save_action(UUID, UUID, JSONB), grc.save_key_date(UUID, UUID, JSONB), grc.complete_key_date(UUID, UUID, DATE),
  grc.carbon_ensure(UUID), grc.spend_lines(UUID, DATE, DATE), grc.emissions(UUID, DATE, DATE), grc.revenue(UUID, DATE, DATE),
  grc.target_progress(UUID), grc.carbon(UUID, INT), grc.spend_detail(UUID, INT, TEXT, TEXT), grc.save_factor(UUID, UUID, JSONB),
  grc.save_activity(UUID, UUID, JSONB), grc.save_spend_rule(UUID, JSONB), grc.save_target(UUID, UUID, JSONB),
  grc.esg_report(UUID, INT), grc.save_esg_notes(UUID, INT, JSONB), grc.home(UUID), grc.delete_record(UUID, TEXT, UUID),
  grc.notify(UUID, UUID, TEXT, TEXT, TEXT, TEXT), grc.send_alerts()
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
  grc.compliance(UUID), grc.control_detail(UUID, UUID), grc.adopt_framework(UUID, TEXT), grc.save_framework(UUID, UUID, JSONB),
  grc.save_item(UUID, UUID, JSONB), grc.save_control(UUID, UUID, JSONB), grc.add_evidence(UUID, UUID, JSONB), grc.record_test(UUID, UUID, JSONB),
  grc.policies(UUID), grc.policy_detail(UUID, UUID), grc.save_policy(UUID, UUID, JSONB), grc.publish_policy(UUID, UUID, TEXT),
  grc.acknowledge_policy(UUID, UUID, UUID),
  grc.audits(UUID), grc.audit_detail(UUID, UUID), grc.save_audit(UUID, UUID, JSONB), grc.save_request(UUID, UUID, UUID, JSONB),
  grc.set_request_status(UUID, UUID, TEXT, TEXT), grc.add_request_file(UUID, UUID, JSONB), grc.save_finding(UUID, UUID, UUID, JSONB),
  grc.retest_finding(UUID, UUID, TEXT, TEXT, DATE), grc.create_guest_link(UUID, UUID, TEXT, INT), grc.revoke_guest_link(UUID, UUID),
  grc.governance(UUID), grc.save_entity(UUID, UUID, JSONB), grc.save_officer(UUID, UUID, UUID, JSONB), grc.save_shareholder(UUID, UUID, UUID, JSONB),
  grc.save_board(UUID, UUID, JSONB), grc.meeting_detail(UUID, UUID), grc.save_meeting(UUID, UUID, JSONB), grc.save_resolution(UUID, UUID, JSONB),
  grc.save_action(UUID, UUID, JSONB), grc.save_key_date(UUID, UUID, JSONB), grc.complete_key_date(UUID, UUID, DATE),
  grc.carbon(UUID, INT), grc.spend_detail(UUID, INT, TEXT, TEXT), grc.save_factor(UUID, UUID, JSONB), grc.save_activity(UUID, UUID, JSONB),
  grc.save_spend_rule(UUID, JSONB), grc.save_target(UUID, UUID, JSONB), grc.esg_report(UUID, INT), grc.save_esg_notes(UUID, INT, JSONB),
  grc.home(UUID), grc.delete_record(UUID, TEXT, UUID)
  TO authenticated;
-- The auditor's page is opened without signing in
GRANT EXECUTE ON FUNCTION public.grc_audit_guest(TEXT) TO anon, authenticated;

SELECT cron.schedule('governance-alerts', '40 6 * * *', 'SELECT grc.send_alerts()');
NOTIFY pgrst, 'reload schema';
