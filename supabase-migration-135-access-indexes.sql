-- Run after supabase-migration-134. The access gate looks these tables up on every call, so index the lookups.
CREATE INDEX IF NOT EXISTS break_glass_user_open ON access.break_glass (tenant_id, user_id) WHERE closed_at IS NULL;
CREATE INDEX IF NOT EXISTS delegations_to_user ON access.delegations (tenant_id, to_user) WHERE NOT revoked;
CREATE INDEX IF NOT EXISTS requests_user_approved ON access.requests (tenant_id, user_id) WHERE status = 'approved';
CREATE INDEX IF NOT EXISTS member_roles_role ON access.member_roles (role_id);
CREATE INDEX IF NOT EXISTS role_permissions_perm ON access.role_permissions (perm_key);
CREATE INDEX IF NOT EXISTS roles_tenant ON access.roles (tenant_id);
CREATE INDEX IF NOT EXISTS review_lines_user ON access.review_lines (user_id);
DROP INDEX IF EXISTS access.member_roles_user;
