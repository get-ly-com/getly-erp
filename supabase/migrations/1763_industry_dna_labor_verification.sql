-- 1763: Industry DNA - Labor Verification (Phase 5 Extension)
-- Child labor checks, wage audits, working conditions, supplier tier visibility
-- Focus: Fashion, Food, Electronics, Apparel, Agriculture

create table industry_dna.supplier_labor_audit (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  supplier_id text not null,

  -- Audit metadata
  audit_date date not null,
  audit_conducted_by text, -- Auditor name or company
  audit_type text not null, -- 'announced', 'unannounced', 'virtual'
  audit_country text, -- Where audit conducted
  audit_duration_days int,

  -- Child labor assessment
  child_labor_found boolean default false,
  child_labor_count int, -- Number of violations found
  child_labor_remediation_plan text,
  child_labor_remediation_deadline date,

  -- Wage & hours
  min_wage_compliant boolean,
  wage_in_local_currency text,
  wage_vs_living_wage_pct numeric(5,1), -- % of local living wage
  excessive_overtime boolean,
  weekly_hours_avg numeric(5,1),

  -- Working conditions
  working_conditions_safe boolean,
  health_safety_violations jsonb, -- {violation: count}
  ppe_provided boolean,
  accident_rate_per_1000_last_year numeric(5,2),

  -- Worker interviews
  workers_interviewed_count int,
  workers_able_to_speak_freely boolean,
  worker_complaints_documented int,
  worker_complaint_remediation_rate numeric(5,2), -- %

  -- Union & freedom of association
  union_present boolean,
  union_rep_interviewed boolean,
  freedom_of_association_compliant boolean,

  -- Certifications
  sa8000_certified boolean,
  fair_labor_association_member boolean,
  amfori_bsci_member boolean,

  -- Overall assessment
  audit_passed boolean,
  audit_score numeric(3,1), -- 0-100
  audit_grade text, -- 'A', 'B', 'C', 'D', 'F'
  audit_findings text,

  -- Follow-up
  remedial_action_required boolean,
  remedial_actions jsonb, -- [{action, deadline, responsible_party}]
  next_audit_date date,

  audit_report_url text,

  created_at timestamptz default now()
);
create index on industry_dna.supplier_labor_audit(supplier_id);
create index on industry_dna.supplier_labor_audit(audit_date);
create index on industry_dna.supplier_labor_audit(audit_passed);

-- Tier visibility by country (how deep supplier verification goes)
create table industry_dna.tier_visibility_requirements (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  industry_code text not null,
  country_code text not null,

  -- Visibility requirements
  tier_1_visibility boolean default true, -- Direct supplier
  tier_2_visibility boolean, -- Supplier's supplier
  tier_3_visibility boolean, -- Tier 2's supplier

  -- What must be verified at each tier
  tier_1_requirements text[],
  tier_2_requirements text[],
  tier_3_requirements text[],

  -- Traceability depth
  traceability_requirement text, -- 'tier_1_only', 'tier_1_2', 'full_chain'

  -- High-risk countries (require deeper verification)
  high_risk_countries text[],
  high_risk_verification_depth text,

  created_at timestamptz default now()
);
create index on industry_dna.tier_visibility_requirements(industry_code, country_code);

-- Supplier tier structure for verification
create table industry_dna.supplier_tier_mapping (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  supplier_id text not null,

  -- Tier level
  tier_level int not null, -- 1 (direct), 2 (direct's supplier), 3 (2's supplier)
  tier_role text, -- 'raw_material', 'component', 'asm', 'distribution'

  -- Parent relationship (for tier 2+)
  parent_supplier_id text references industry_dna.supplier_tier_mapping(supplier_id),

  -- Visibility to buyer
  visibility_level text, -- 'known', 'verified', 'hidden'
  verification_date date,
  verification_expires_date date,

  -- Audit status
  last_audit_date date,
  audit_score numeric(3,1),
  audit_compliant boolean,

  created_at timestamptz default now()
);
create index on industry_dna.supplier_tier_mapping(tenant_id, supplier_id);
create index on industry_dna.supplier_tier_mapping(tier_level);

-- Worker rights & protection tracking
create table industry_dna.worker_rights_verification (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  supplier_id text not null,

  verification_date date,
  verified_by_party text, -- 3rd-party auditor, internal

  -- Rights assessment
  collective_bargaining_allowed boolean,
  right_to_strike_protected boolean,
  forced_labor_absent boolean,
  child_labor_absent boolean,
  discrimination_absent boolean,
  harassment_absent boolean,

  -- Working conditions
  safe_working_hours boolean,
  living_wage_paid boolean,
  benefits_provided boolean,
  medical_coverage_provided boolean,

  -- Grievance mechanisms
  grievance_mechanism_exists boolean,
  grievance_resolution_days int,
  grievances_resolved_pct numeric(5,2),

  -- Verification confidence
  verification_confidence_pct numeric(3,1), -- 0-100
  verification_notes text,

  created_at timestamptz default now()
);
create index on industry_dna.worker_rights_verification(supplier_id);

-- Industry-specific labor requirements
create table industry_dna.industry_labor_requirements (
  id uuid primary key default gen_random_uuid(),
  industry_code text not null unique,

  -- High-risk indicators for industry
  high_risk_child_labor boolean,
  high_risk_forced_labor boolean,
  high_risk_excessive_hours boolean,
  high_risk_unsafe_conditions boolean,

  -- Standard requirements
  min_audit_frequency text, -- 'annually', 'biannually', 'quarterly'
  require_third_party_audit boolean,
  certifications_required text[],

  -- Wage standards
  wage_calculation_method text,
  benefits_required text[],

  -- Working hours
  max_weekly_hours int,
  overtime_premium_pct numeric(5,2),

  -- Tier visibility
  full_chain_visibility_required boolean,

  created_at timestamptz default now()
);
create index on industry_dna.industry_labor_requirements(industry_code);

-- Pre-built labor audit checklist by industry
create table industry_dna.labor_audit_checklist_template (
  id uuid primary key default gen_random_uuid(),
  industry_code text not null,

  checklist_name text,
  checklist_items jsonb, -- {section: [{item, required, risk_level}]}

  -- Question bank
  interview_questions text[],
  documentation_to_verify text[],

  created_at timestamptz default now()
);

grant select on all tables in schema industry_dna to anon, authenticated;
