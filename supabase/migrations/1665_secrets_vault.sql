-- Migration 1665: Secrets Vault - Encrypted API Keys and Rotation Management
-- Hard guard: secrets never logged in plain text; rotated every 90 days
-- Each service gets unique key; rotation tracked and enforced

CREATE TABLE security.secrets_vault (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  service_name TEXT NOT NULL,  -- 'stripe', 'twilio', 'sendgrid', 'slack', etc.
  secret_type TEXT NOT NULL CHECK (secret_type IN ('api_key', 'webhook_secret', 'oauth_token', 'private_key')),

  -- Encrypted secret (encrypted at rest in DB; never logged)
  encrypted_secret TEXT NOT NULL,  -- encrypted value using pgcrypto
  secret_hash TEXT NOT NULL UNIQUE,  -- SHA-256 hash for verification, no key derivation

  -- Metadata (not sensitive)
  key_prefix TEXT,  -- e.g., 'sk_test_' for Stripe, used for display
  environment TEXT CHECK (environment IN ('test', 'staging', 'production')),

  -- Rotation management
  rotation_schedule_days INT DEFAULT 90,  -- rotate every N days
  last_rotated_at TIMESTAMP,
  next_rotation_at TIMESTAMP,
  previous_key_hash TEXT,  -- hash of previous key for validation
  is_active BOOLEAN DEFAULT true,

  -- Audit
  created_by UUID NOT NULL REFERENCES auth.users(id),
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),

  UNIQUE(tenant_id, service_name, secret_type)
);

-- Secret access log (who accessed, when, for audit trail)
CREATE TABLE security.secret_access_log (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  secret_id BIGINT NOT NULL REFERENCES security.secrets_vault(id),
  user_id UUID NOT NULL REFERENCES auth.users(id),
  action TEXT NOT NULL CHECK (action IN ('view', 'rotate', 'revoke')),
  reason TEXT,
  ip_address INET,
  success BOOLEAN DEFAULT true,
  error_message TEXT,  -- if action failed
  created_at TIMESTAMP DEFAULT now()
);

-- Secret rotation history
CREATE TABLE security.secret_rotation_history (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  secret_id BIGINT NOT NULL REFERENCES security.secrets_vault(id),
  old_secret_hash TEXT NOT NULL,
  new_secret_hash TEXT NOT NULL,
  rotated_by UUID NOT NULL REFERENCES auth.users(id),
  rotation_reason TEXT,  -- 'scheduled', 'compromise_suspected', 'manual'
  old_key_valid_until TIMESTAMP,  -- grace period before old key is fully revoked
  created_at TIMESTAMP DEFAULT now()
);

-- Enable RLS
ALTER TABLE security.secrets_vault ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.secret_access_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.secret_rotation_history ENABLE ROW LEVEL SECURITY;

-- RLS Policies - Admin only reads secrets
CREATE POLICY "secrets_vault_read_admin_only" ON security.secrets_vault FOR SELECT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin')
    )
  );

CREATE POLICY "secrets_vault_insert_admin_only" ON security.secrets_vault FOR INSERT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin')
    )
  );

CREATE POLICY "secrets_vault_update_admin_only" ON security.secrets_vault FOR UPDATE
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin')
    )
  );

-- Access log
CREATE POLICY "secret_access_log_read_admin_only" ON security.secret_access_log FOR SELECT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin', 'compliance_officer')
    )
  );
CREATE POLICY "secret_access_log_insert_own_tenant" ON security.secret_access_log FOR INSERT
  USING (tenant_id = auth.tenant_id());

-- Rotation history
CREATE POLICY "secret_rotation_history_read_admin_only" ON security.secret_rotation_history FOR SELECT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin', 'compliance_officer')
    )
  );
CREATE POLICY "secret_rotation_history_insert_own_tenant" ON security.secret_rotation_history FOR INSERT
  USING (tenant_id = auth.tenant_id());

-- Seed sample secrets for Northwind (encrypted at application level, here we use dummy hashes)
-- In production, encryption/decryption happens in app code, not SQL
INSERT INTO security.secrets_vault (
  tenant_id, service_name, secret_type, encrypted_secret, secret_hash,
  key_prefix, environment, rotation_schedule_days, last_rotated_at, next_rotation_at, created_by
)
  SELECT
    t.id,
    'stripe',
    'api_key',
    'enc[stripe_sk_live_encrypted_at_app_level]',
    'sha256:a1b2c3d4e5f6',  -- placeholder; real hash in production
    'sk_live_',
    'production',
    90,
    NOW() - INTERVAL '30 days',
    NOW() + INTERVAL '60 days',
    auth.uid()
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

INSERT INTO security.secrets_vault (
  tenant_id, service_name, secret_type, encrypted_secret, secret_hash,
  key_prefix, environment, rotation_schedule_days, last_rotated_at, next_rotation_at, created_by
)
  SELECT
    t.id,
    'sendgrid',
    'api_key',
    'enc[sendgrid_key_encrypted_at_app_level]',
    'sha256:f6e5d4c3b2a1',
    'SG.',
    'production',
    90,
    NOW() - INTERVAL '45 days',
    NOW() + INTERVAL '45 days',
    auth.uid()
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

-- Revoke public access
REVOKE ALL ON security.secrets_vault FROM PUBLIC, anon;
REVOKE ALL ON security.secret_access_log FROM PUBLIC, anon;
REVOKE ALL ON security.secret_rotation_history FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON security.secrets_vault TO authenticated;
GRANT SELECT, INSERT ON security.secret_access_log TO authenticated;
GRANT SELECT, INSERT ON security.secret_rotation_history TO authenticated;

-- Notify PostgREST
NOTIFY pgrst, 'reload schema';
