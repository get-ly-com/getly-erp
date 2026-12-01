-- 3102: Zero-trust security, part 3 of 7: fraud detection rules, suspicious activity and per-user risk.
-- Re-does old 1663 (reverted). No RLS policies and no client grants: the old build let any member UPDATE
-- user_fraud_risk, so a flagged user could reset their own score. Now only security.record_fraud_event
-- (server side) and owner/admin functions in grc.zt_* (3105) write here.
-- Additive only. Undo: supabase/rollback/3100_3106_zero_trust_down.sql

create table if not exists security.fraud_detection_rule (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  rule_name text not null,
  description text,
  pattern_type text not null check (pattern_type in (
    'login_new_location', 'login_new_device', 'bulk_export', 'permission_escalation',
    'failed_login_attempts', 'unusual_time_access', 'mass_data_access', 'api_rate_spike'
  )),
  threshold_value int,
  threshold_time_window_seconds int,
  risk_score_points int not null default 25 check (risk_score_points between 0 and 100),
  action text not null check (action in ('log', 'alert', 'mfa_required', 'block')),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (tenant_id, pattern_type)
);

create table if not exists security.suspicious_activity (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  rule_id bigint references security.fraud_detection_rule(id) on delete set null,
  pattern_type text not null,
  risk_score int not null default 0 check (risk_score between 0 and 100),
  evidence jsonb not null default '{}'::jsonb,
  action_taken text check (action_taken in ('logged', 'alerted', 'mfa_required', 'blocked')),
  user_response text check (user_response in ('confirmed', 'disputed')),
  resolved_by uuid references auth.users(id) on delete set null,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists suspicious_activity_tenant_time on security.suspicious_activity (tenant_id, created_at desc);
create index if not exists suspicious_activity_user_time on security.suspicious_activity (tenant_id, user_id, created_at desc);

-- One row per user: the 24-hour score at the last incident, plus the MFA and review flags.
-- Screens recompute the live 24-hour score from suspicious_activity, so old incidents age out.
create table if not exists security.user_fraud_risk (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  total_risk_score int not null default 0,
  incident_count int not null default 0,
  last_incident_at timestamptz,
  mfa_required_until timestamptz,
  is_flagged boolean not null default false,
  flagged_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, user_id)
);

alter table security.fraud_detection_rule enable row level security;
alter table security.suspicious_activity enable row level security;
alter table security.user_fraud_risk enable row level security;
revoke all on security.fraud_detection_rule, security.suspicious_activity, security.user_fraud_risk
  from public, anon, authenticated;
