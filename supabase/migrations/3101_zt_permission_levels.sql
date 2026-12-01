-- 3101: Zero-trust security, part 2 of 7: READ / PREPARE / EXECUTE / APPROVE permission levels and approval chains.
-- Re-does old 1662 (reverted). No RLS policies: the tables are reachable only through grc.zt_* (3105).
-- resource_id null means every record of that type; "nulls not distinct" stops two blanket rows for the same
-- user and type (the old plain UNIQUE let duplicates in, because null never equals null).
-- Additive only. Undo: supabase/rollback/3100_3106_zero_trust_down.sql

create table if not exists security.permission_level (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  resource_type text not null,
  resource_id bigint,
  read_permission boolean not null default false,
  prepare_permission boolean not null default false,
  execute_permission boolean not null default false,
  approve_permission boolean not null default false,
  approval_requires_separate_user boolean not null default false,
  approval_requires_mfa boolean not null default false,
  approval_limit_amount numeric(15, 2),
  approval_limit_count int,
  granted_by uuid references auth.users(id) on delete set null,
  granted_at timestamptz not null default now(),
  expires_at timestamptz,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint permission_level_one_row unique nulls not distinct (tenant_id, user_id, resource_type, resource_id)
);

create table if not exists security.approval_chain (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  resource_type text not null,
  level text not null check (level in ('prepare', 'execute', 'approve')),
  required_role text not null,
  min_approval_count int not null default 1 check (min_approval_count >= 1),
  can_self_approve boolean not null default false,
  time_limit_hours int,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (tenant_id, resource_type, level, required_role)
);

create table if not exists security.permission_change_audit (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  modified_user_id uuid not null references auth.users(id) on delete cascade,
  modified_by uuid references auth.users(id) on delete set null,
  resource_type text not null,
  old_permission_level jsonb,
  new_permission_level jsonb,
  change_reason text,
  created_at timestamptz not null default now()
);

alter table security.permission_level enable row level security;
alter table security.approval_chain enable row level security;
alter table security.permission_change_audit enable row level security;
revoke all on security.permission_level, security.approval_chain, security.permission_change_audit
  from public, anon, authenticated;
