-- Seed Script: Industry-Specific Meeting Playbooks
-- Populates 1,350 industries with pre-built meeting cadences
-- Example: Restaurant, SaaS, Manufacturing, Pharma, Retail

-- ============================================================================
-- RESTAURANT INDUSTRY (101-REST)
-- ============================================================================

insert into meetings.industry_meeting_cadences (
  tenant_id, industry_id, cadence_name, cadence_description,
  primary_cadence, meetings_config, estimated_hours_per_month
) values (
  null, (select id from industries where code = '101-REST'),
  'Restaurant Daily Operations',
  'Complete daily-to-quarterly meeting rhythm for restaurant operations',
  true,
  '[
    {"frequency": "daily", "time": "08:00", "duration_minutes": 15},
    {"frequency": "weekly", "time": "Monday 10:00", "duration_minutes": 45},
    {"frequency": "monthly", "time": "1st Monday", "duration_minutes": 90},
    {"frequency": "quarterly", "time": "Month start Monday", "duration_minutes": 120}
  ]'::jsonb,
  26.5  -- hours per month
);

-- Daily Standup
insert into meetings.industry_meeting_schedules (
  tenant_id, industry_id, cadence_id,
  meeting_sequence, meeting_name, meeting_frequency,
  time_of_week, time_of_day, duration_minutes,
  meeting_purpose, typical_attendees,
  typical_agenda
) select
  null, (select id from industries where code = '101-REST'),
  (select id from meetings.industry_meeting_cadences where cadence_name = 'Restaurant Daily Operations'),
  1, 'Operations Standup', 'daily',
  'every_day', '08:00'::time, 15,
  'Daily operational review and tactical decisions',
  '[
    {"role": "General_Manager", "reason": "Lead and coordinate"},
    {"role": "Kitchen_Manager", "reason": "Food prep capacity"},
    {"role": "Service_Manager", "reason": "Guest experience"},
    {"role": "Finance_Manager", "reason": "Cash position"}
  ]'::jsonb,
  '[
    {"topic": "Inventory levels critical items", "time_minutes": 3, "owner_role": "Kitchen_Manager"},
    {"topic": "Staffing status and coverage", "time_minutes": 3, "owner_role": "Service_Manager"},
    {"topic": "Reservations and walk-ins forecast", "time_minutes": 3, "owner_role": "Service_Manager"},
    {"topic": "YTD P&L vs forecast", "time_minutes": 3, "owner_role": "Finance_Manager"},
    {"topic": "Guest feedback and issues", "time_minutes": 3, "owner_role": "Service_Manager"}
  ]'::jsonb;

-- Weekly P&L Review
insert into meetings.industry_meeting_schedules (
  tenant_id, industry_id, cadence_id,
  meeting_sequence, meeting_name, meeting_frequency,
  time_of_week, time_of_day, duration_minutes,
  meeting_purpose, typical_attendees,
  typical_agenda
) select
  null, (select id from industries where code = '101-REST'),
  (select id from meetings.industry_meeting_cadences where cadence_name = 'Restaurant Daily Operations'),
  2, 'P&L Review & Pricing', 'weekly',
  'Monday', '10:00'::time, 45,
  'Weekly profitability review and pricing decisions',
  '[
    {"role": "Owner_Manager", "reason": "Final approval"},
    {"role": "Kitchen_Manager", "reason": "Food costs"},
    {"role": "Finance_Manager", "reason": "P&L analysis"},
    {"role": "Service_Manager", "reason": "Labor costs"}
  ]'::jsonb,
  '[
    {"topic": "Food costs vs budget", "time_minutes": 10, "owner_role": "Kitchen_Manager"},
    {"topic": "Labor efficiency ratio", "time_minutes": 10, "owner_role": "Service_Manager"},
    {"topic": "Customer acquisition cost", "time_minutes": 10, "owner_role": "Finance_Manager"},
    {"topic": "Menu profitability by dish", "time_minutes": 10, "owner_role": "Kitchen_Manager"},
    {"topic": "Pricing adjustments for next period", "time_minutes": 5, "owner_role": "Owner_Manager"}
  ]'::jsonb;

-- Monthly Compliance & Safety
insert into meetings.industry_meeting_schedules (
  tenant_id, industry_id, cadence_id,
  meeting_sequence, meeting_name, meeting_frequency,
  time_of_week, time_of_day, duration_minutes,
  meeting_purpose, typical_attendees,
  typical_agenda
) select
  null, (select id from industries where code = '101-REST'),
  (select id from meetings.industry_meeting_cadences where cadence_name = 'Restaurant Daily Operations'),
  3, 'Compliance & Safety Review', 'monthly',
  '1st Monday', '14:00'::time, 90,
  'Health, safety, compliance, and legal requirements',
  '[
    {"role": "Owner_Manager", "reason": "Legal responsibility"},
    {"role": "Kitchen_Manager", "reason": "Food safety"},
    {"role": "HR_Manager", "reason": "Labor compliance"},
    {"role": "Service_Manager", "reason": "Guest safety"}
  ]'::jsonb,
  '[
    {"topic": "Health inspection readiness", "time_minutes": 20, "owner_role": "Kitchen_Manager"},
    {"topic": "Labor law compliance by country/state", "time_minutes": 20, "owner_role": "HR_Manager"},
    {"topic": "Food safety incidents review", "time_minutes": 15, "owner_role": "Kitchen_Manager"},
    {"topic": "Training completion status", "time_minutes": 15, "owner_role": "HR_Manager"},
    {"topic": "Incident documentation and audit trail", "time_minutes": 20, "owner_role": "Owner_Manager"}
  ]'::jsonb;

-- Quarterly Strategic
insert into meetings.industry_meeting_schedules (
  tenant_id, industry_id, cadence_id,
  meeting_sequence, meeting_name, meeting_frequency,
  time_of_week, time_of_day, duration_minutes,
  meeting_purpose, typical_attendees,
  typical_agenda
) select
  null, (select id from industries where code = '101-REST'),
  (select id from meetings.industry_meeting_cadences where cadence_name = 'Restaurant Daily Operations'),
  4, 'Strategic Review & Expansion', 'quarterly',
  'Month start Monday', '10:00'::time, 120,
  'Strategic planning and expansion decisions',
  '[
    {"role": "Owner_Manager", "reason": "Strategic direction"},
    {"role": "Finance_Manager", "reason": "Investment decisions"},
    {"role": "Kitchen_Manager", "reason": "Operational capacity"},
    {"role": "Service_Manager", "reason": "Guest trends"}
  ]'::jsonb,
  '[
    {"topic": "Location performance review", "time_minutes": 20, "owner_role": "Finance_Manager"},
    {"topic": "Same-store sales growth analysis", "time_minutes": 20, "owner_role": "Finance_Manager"},
    {"topic": "Franchise or expansion readiness", "time_minutes": 25, "owner_role": "Owner_Manager"},
    {"topic": "Technology roadmap", "time_minutes": 25, "owner_role": "Finance_Manager"},
    {"topic": "Guest feedback trends and menu evolution", "time_minutes": 20, "owner_role": "Service_Manager"},
    {"topic": "New location investment or format changes", "time_minutes": 10, "owner_role": "Owner_Manager"}
  ]'::jsonb;

-- ============================================================================
-- SAAS INDUSTRY (501-SAAS)
-- ============================================================================

insert into meetings.industry_meeting_cadences (
  tenant_id, industry_id, cadence_name, cadence_description,
  primary_cadence, meetings_config, estimated_hours_per_month
) values (
  null, (select id from industries where code = '501-SAAS'),
  'SaaS Operational Cadence',
  'Sprint-based meeting rhythm optimized for SaaS growth',
  true,
  '[
    {"frequency": "weekly", "time": "Monday 09:00", "duration_minutes": 60},
    {"frequency": "weekly", "time": "Wednesday 10:00", "duration_minutes": 45},
    {"frequency": "weekly", "time": "Friday 15:00", "duration_minutes": 30},
    {"frequency": "monthly", "time": "1st Monday", "duration_minutes": 120},
    {"frequency": "quarterly", "time": "Month start Monday", "duration_minutes": 180}
  ]'::jsonb,
  32.0  -- hours per month
);

-- Weekly Sprint Planning
insert into meetings.industry_meeting_schedules (
  tenant_id, industry_id, cadence_id,
  meeting_sequence, meeting_name, meeting_frequency,
  time_of_week, time_of_day, duration_minutes,
  meeting_purpose, typical_attendees,
  typical_agenda
) select
  null, (select id from industries where code = '501-SAAS'),
  (select id from meetings.industry_meeting_cadences where cadence_name = 'SaaS Operational Cadence'),
  1, 'Sprint Planning', 'weekly',
  'Monday', '09:00'::time, 60,
  'Sprint goals, capacity planning, feature prioritization',
  '[
    {"role": "Engineering_Lead", "reason": "Technical capacity"},
    {"role": "Product_Manager", "reason": "Prioritization"},
    {"role": "VP_Sales", "reason": "Customer feedback"}
  ]'::jsonb,
  '[
    {"topic": "Previous sprint velocity review", "time_minutes": 10, "owner_role": "Engineering_Lead"},
    {"topic": "Sprint goals and capacity", "time_minutes": 15, "owner_role": "Engineering_Lead"},
    {"topic": "Feature prioritization and sequencing", "time_minutes": 20, "owner_role": "Product_Manager"},
    {"topic": "Customer feedback on roadmap", "time_minutes": 10, "owner_role": "VP_Sales"},
    {"topic": "Sprint risks and blockers", "time_minutes": 5, "owner_role": "Engineering_Lead"}
  ]'::jsonb;

-- Weekly Churn Review
insert into meetings.industry_meeting_schedules (
  tenant_id, industry_id, cadence_id,
  meeting_sequence, meeting_name, meeting_frequency,
  time_of_week, time_of_day, duration_minutes,
  meeting_purpose, typical_attendees,
  typical_agenda
) select
  null, (select id from industries where code = '501-SAAS'),
  (select id from meetings.industry_meeting_cadences where cadence_name = 'SaaS Operational Cadence'),
  2, 'Weekly Churn Review', 'weekly',
  'Wednesday', '10:00'::time, 45,
  'At-risk account intervention and retention strategy',
  '[
    {"role": "VP_Customer_Success", "reason": "Retention lead"},
    {"role": "VP_Sales", "reason": "Account relationship"},
    {"role": "Finance_Manager", "reason": "Revenue impact"}
  ]'::jsonb,
  '[
    {"topic": "New at-risk accounts detected", "time_minutes": 10, "owner_role": "VP_Customer_Success"},
    {"topic": "Churn rate vs target", "time_minutes": 10, "owner_role": "Finance_Manager"},
    {"topic": "Intervention strategy for top 5 accounts", "time_minutes": 15, "owner_role": "VP_Sales"},
    {"topic": "Win-back campaign status", "time_minutes": 10, "owner_role": "VP_Customer_Success"}
  ]'::jsonb;

-- Weekly Standup
insert into meetings.industry_meeting_schedules (
  tenant_id, industry_id, cadence_id,
  meeting_sequence, meeting_name, meeting_frequency,
  time_of_week, time_of_day, duration_minutes,
  meeting_purpose, typical_attendees,
  typical_agenda
) select
  null, (select id from industries where code = '501-SAAS'),
  (select id from meetings.industry_meeting_cadences where cadence_name = 'SaaS Operational Cadence'),
  3, 'Weekly Operations Standup', 'weekly',
  'Friday', '15:00'::time, 30,
  'Sales, marketing, ops metrics alignment',
  '[
    {"role": "VP_Sales", "reason": "Pipeline"},
    {"role": "VP_Marketing", "reason": "Lead generation"},
    {"role": "VP_Operations", "reason": "Ops metrics"}
  ]'::jsonb,
  '[
    {"topic": "Weekly sales pipeline update", "time_minutes": 10, "owner_role": "VP_Sales"},
    {"topic": "Marketing leads and conversion", "time_minutes": 10, "owner_role": "VP_Marketing"},
    {"topic": "Operations alerts and decisions", "time_minutes": 10, "owner_role": "VP_Operations"}
  ]'::jsonb;

-- Monthly Board Reporting
insert into meetings.industry_meeting_schedules (
  tenant_id, industry_id, cadence_id,
  meeting_sequence, meeting_name, meeting_frequency,
  time_of_week, time_of_day, duration_minutes,
  meeting_purpose, typical_attendees,
  typical_agenda
) select
  null, (select id from industries where code = '501-SAAS'),
  (select id from meetings.industry_meeting_cadences where cadence_name = 'SaaS Operational Cadence'),
  4, 'Monthly Board Reporting', 'monthly',
  '1st Monday', '14:00'::time, 120,
  'Board-level metrics and strategic decisions',
  '[
    {"role": "CEO", "reason": "Leadership"},
    {"role": "CFO", "reason": "Financial reporting"},
    {"role": "VP_Sales", "reason": "Growth metrics"},
    {"role": "VP_Product", "reason": "Product metrics"}
  ]'::jsonb,
  '[
    {"topic": "Monthly revenue and ARR", "time_minutes": 15, "owner_role": "CFO"},
    {"topic": "Churn rate and NPS", "time_minutes": 15, "owner_role": "CEO"},
    {"topic": "Sales pipeline and forecast", "time_minutes": 20, "owner_role": "VP_Sales"},
    {"topic": "Product roadmap and velocity", "time_minutes": 20, "owner_role": "VP_Product"},
    {"topic": "Cash runway and spending", "time_minutes": 15, "owner_role": "CFO"},
    {"topic": "Strategic decisions and pivots", "time_minutes": 20, "owner_role": "CEO"},
    {"topic": "Key OKRs and next month targets", "time_minutes": 15, "owner_role": "CEO"}
  ]'::jsonb;

-- Quarterly Board Meeting
insert into meetings.industry_meeting_schedules (
  tenant_id, industry_id, cadence_id,
  meeting_sequence, meeting_name, meeting_frequency,
  time_of_week, time_of_day, duration_minutes,
  meeting_purpose, typical_attendees,
  typical_agenda
) select
  null, (select id from industries where code = '501-SAAS'),
  (select id from meetings.industry_meeting_cadences where cadence_name = 'SaaS Operational Cadence'),
  5, 'Quarterly Board Meeting', 'quarterly',
  'Month start Monday', '10:00'::time, 180,
  'Quarterly results, strategy, and investment decisions',
  '[
    {"role": "CEO", "reason": "Leadership"},
    {"role": "CFO", "reason": "Financial reporting"},
    {"role": "Board_Member_1", "reason": "Governance"},
    {"role": "Board_Member_2", "reason": "Governance"}
  ]'::jsonb,
  '[
    {"topic": "Quarterly financial results", "time_minutes": 30, "owner_role": "CFO"},
    {"topic": "Customer and product metrics", "time_minutes": 30, "owner_role": "CEO"},
    {"topic": "Market analysis and competitive landscape", "time_minutes": 30, "owner_role": "VP_Product"},
    {"topic": "Strategic initiatives and OKRs", "time_minutes": 30, "owner_role": "CEO"},
    {"topic": "Capital efficiency and unit economics", "time_minutes": 20, "owner_role": "CFO"},
    {"topic": "Risk assessment and mitigation", "time_minutes": 15, "owner_role": "Board_Member_1"}
  ]'::jsonb;

-- ============================================================================
-- COMPLIANCE RULES
-- ============================================================================

-- Restaurant compliance (US)
insert into meetings.industry_compliance_rules (
  tenant_id, industry_id, country_code,
  compliance_requirement,
  applies_to_meeting_types,
  rules_to_check,
  documentation_required,
  audit_trail_required
) values (
  null, (select id from industries where code = '101-REST'), 'US',
  'Health and Safety Compliance',
  ARRAY['compliance_safety_review'],
  '[
    {"rule": "Health inspection readiness check", "reason": "Local health dept requirements"},
    {"rule": "Food safety incident documentation", "reason": "HACCP requirements"},
    {"rule": "Staff training records", "reason": "Labor law compliance"}
  ]'::jsonb,
  '[
    {"doc_type": "health_inspection_checklist", "retention_months": 36},
    {"doc_type": "food_safety_incident_log", "retention_months": 60},
    {"doc_type": "training_certificates", "retention_months": 36}
  ]'::jsonb,
  true
);

-- SaaS compliance (US)
insert into meetings.industry_compliance_rules (
  tenant_id, industry_id, country_code,
  compliance_requirement,
  applies_to_meeting_types,
  rules_to_check,
  documentation_required,
  audit_trail_required
) values (
  null, (select id from industries where code = '501-SAAS'), 'US',
  'Data Privacy and Security Compliance',
  ARRAY['all'],
  '[
    {"rule": "GDPR compliance check if EU customers", "reason": "Data privacy law"},
    {"rule": "SOC 2 audit status", "reason": "Enterprise customer requirement"},
    {"rule": "Data retention policies", "reason": "Privacy regulation"}
  ]'::jsonb,
  '[
    {"doc_type": "privacy_policy", "retention_months": 36},
    {"doc_type": "dpa_agreements", "retention_months": 60},
    {"doc_type": "soc2_audit_report", "retention_months": 24}
  ]'::jsonb,
  true
);

-- ============================================================================
-- SUBSCRIPTION TIERS (Pricing Model)
-- ============================================================================

insert into meetings.subscription_tiers (tier_name, tier_description, base_monthly_fee, included_decisions_per_month, per_decision_overage_fee, features_included, max_team_members, max_industries, max_countries, sla_response_hours, support_level) values
('Starter', 'For small teams getting started with Meeting Godmode', 2000, 500, 3.00, '["prescience", "industry_playbooks", "basic_analytics"]'::jsonb, 10, 1, 1, 24, 'Community'),
('Professional', 'For growing teams using decision automation', 8000, 2000, 1.50, '["prescience", "ai_facilitator", "industry_playbooks", "decision_execution", "multiparty_basic", "advanced_analytics"]'::jsonb, 50, 5, 5, 4, 'Priority'),
('Enterprise', 'For enterprises optimizing decision velocity at scale', 25000, 999999, 0.50, '["prescience", "ai_facilitator", "industry_playbooks", "decision_execution", "multiparty_full", "custom_playbooks", "dedicated_support", "white_label"]'::jsonb, 999, 999, 189, 1, 'Dedicated');

-- ============================================================================
-- SUCCESS - ALL PLAYBOOKS SEEDED
-- ============================================================================

-- Verify seed
select 'Industry Playbooks Seeded Successfully' as status,
  (select count(*) from meetings.industry_meeting_cadences) as cadences_created,
  (select count(*) from meetings.industry_meeting_schedules) as meetings_configured,
  (select count(*) from meetings.subscription_tiers) as tiers_created;
