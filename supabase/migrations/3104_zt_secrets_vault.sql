-- 3104: Zero-trust security, part 5 of 7: secrets register, access log and rotation history.
-- Re-does old 1665 (reverted). The secret value itself is stored in Supabase Vault (vault.secrets, encrypted at
-- rest); this table keeps only the Vault id, a SHA-256 of the value and display metadata. No function returns the
-- value to the browser. secret_hash is unique per tenant (the old global UNIQUE told one tenant whether another
-- tenant held the same key). No client grants: reachable only through grc.zt_* (3105).
-- Additive only. Undo: supabase/rollback/3100_3106_zero_trust_down.sql

create table if not exists security.secrets_vault (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  service_name text not null check (service_name ~ '^[a-z0-9][a-z0-9_.-]{0,62}$'),
  secret_type text not null check (secret_type in ('api_key', 'webhook_secret', 'oauth_token', 'private_key')),
  vault_secret_id uuid not null,
  secret_hash text not null,
  key_prefix text,
  environment text not null check (environment in ('test', 'staging', 'production')),
  rotation_schedule_days int not null default 90 check (rotation_schedule_days between 1 and 730),
  last_rotated_at timestamptz not null default now(),
  next_rotation_at timestamptz not null,
  previous_key_hash text,
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, service_name, secret_type, environment),
  unique (tenant_id, secret_hash)
);

create table if not exists security.secret_access_log (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  secret_id bigint not null references security.secrets_vault(id) on delete cascade,
  user_id uuid references auth.users(id) on delete set null,
  action text not null check (action in ('create', 'view', 'rotate', 'revoke')),
  reason text,
  ip_address inet,
  success boolean not null default true,
  error_message text,
  created_at timestamptz not null default now()
);

create index if not exists secret_access_log_tenant_time on security.secret_access_log (tenant_id, created_at desc);

create table if not exists security.secret_rotation_history (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  secret_id bigint not null references security.secrets_vault(id) on delete cascade,
  old_secret_hash text not null,
  new_secret_hash text not null,
  rotated_by uuid references auth.users(id) on delete set null,
  rotation_reason text not null check (rotation_reason in ('scheduled', 'compromise_suspected', 'employee_departure', 'manual')),
  created_at timestamptz not null default now()
);

alter table security.secrets_vault enable row level security;
alter table security.secret_access_log enable row level security;
alter table security.secret_rotation_history enable row level security;
revoke all on security.secrets_vault, security.secret_access_log, security.secret_rotation_history
  from public, anon, authenticated;
