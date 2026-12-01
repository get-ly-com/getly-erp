-- 3103: Zero-trust security, part 4 of 7: per-user behaviour baselines and anomaly events.
-- Re-does old 1664 (reverted). No client grants: the old build let any member UPDATE baselines, so a user could
-- raise their own "normal" export volume before a bulk export. samples counts the normal days folded into the
-- baseline; until it reaches 5 the baseline is still learning (see security.detect_behavior_anomaly, 3105).
-- Additive only. Undo: supabase/rollback/3100_3106_zero_trust_down.sql

create table if not exists security.user_behavior_baseline (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  action_type text not null check (action_type in (
    'read_records', 'export_data', 'write_record', 'api_call', 'login', 'permission_change', 'payment_approval'
  )),
  typical_daily_count int not null default 0,
  typical_daily_data_mb numeric(10, 2) not null default 0,
  typical_hour_start int check (typical_hour_start between 0 and 23),
  typical_hour_end int check (typical_hour_end between 1 and 24),
  typical_days text,
  std_dev_count int not null default 0,
  std_dev_hour int not null default 0,
  anomaly_threshold_multiplier numeric(3, 1) not null default 2.0 check (anomaly_threshold_multiplier > 1),
  samples int not null default 0,
  last_updated_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique (tenant_id, user_id, action_type)
);

create table if not exists security.user_behavior_anomaly (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  action_type text not null,
  baseline_typical_count int,
  actual_count int,
  deviation_percent int,
  expected_time_range text,
  actual_time timestamptz,
  is_outside_hours boolean,
  expected_data_size_mb numeric(10, 2),
  actual_data_size_mb numeric(10, 2),
  anomaly_score int not null default 0 check (anomaly_score between 0 and 100),
  anomaly_reason text,
  action_taken text check (action_taken in ('logged', 'alerted', 'blocked')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists user_behavior_anomaly_tenant_time on security.user_behavior_anomaly (tenant_id, created_at desc);

alter table security.user_behavior_baseline enable row level security;
alter table security.user_behavior_anomaly enable row level security;
revoke all on security.user_behavior_baseline, security.user_behavior_anomaly from public, anon, authenticated;
