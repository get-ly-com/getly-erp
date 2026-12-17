-- Gap register: category 56 "Role-Based Access", item "Access certification automation" (MEDIUM).
-- Wave 10, build/g10-access-cert.
--
-- Findings checked live before writing anything here (read-only execute_sql against
-- tgnlwebvbuppafytztym; no DDL run):
--   - public.tenant_members.role is confirmed live to hold exactly four values: owner, admin,
--     accountant, viewer. Nothing else is ever used. This migration's RLS and functions never
--     reference manager/auditor/hr/stock/sales or any other role.
--   - An "access" schema already exists (the Access Brain permission engine, migrations 127-135)
--     with its own access.reviews / access.review_lines / access.member_roles tables and a
--     public.access_review_decide() function. That system reviews access.member_roles -- a
--     per-tenant, custom-role RBAC layer the Access Brain maintains in parallel to
--     public.tenant_members (access.roles.tier defaults to 'staff' and roles there are
--     tenant-defined, not the fixed owner/admin/accountant/viewer set). It is a DIFFERENT,
--     incompatible role model from tenant_members and is NOT reused or duplicated here: this
--     migration certifies tenant_members access specifically, the thing the gap register item
--     and the app's actual, simple role model are about. grc.attestations/attestation_responses
--     and vertical.it_access_review are also adjacent (generic compliance attestations and a
--     manually-typed IT access review list respectively) but neither is keyed to
--     tenant_members or computes a next-due cycle, so neither is duplicated either.
--   - No existing cert%/attest%/access_review%/recertif% table or function tracks a "last
--     certified" / "next due" cycle for tenant_members. This is a genuine gap.
--
-- What this adds, mirroring compliance.sox_control_overdue / sox_overdue_notify / cron pattern
-- from migration 6393 (same next-due-by-cycle, notify-via-crm.notifications, nightly-cron-plus-
-- on-demand-sweep shape, applied to tenant members instead of SOX controls):
--   - compliance.access_certifications: an append-only log of "owner/admin X certified member Y's
--     access, at time T, holding role R". No new role, no mutation of tenant_members.
--   - compliance.access_certification_overdue(p_tenant): every tenant member who has never been
--     certified, or whose last certification is more than one quarter (91 days, reusing
--     compliance.sox_cycle_days('quarterly')) old. Readable by all four roles (read-only for
--     accountant/viewer).
--   - compliance.access_certify(p_tenant, p_user): records a certification. Restricted to owner or
--     admin (SECURITY DEFINER checks public.tenant_members.role directly; RLS grants no direct
--     INSERT). A member cannot certify their own access, mirroring public.access_review_decide's
--     same rule in the unrelated Access Brain schema.
--   - compliance.access_cert_overdue_notify / access_cert_overdue_sweep_tenant /
--     access_cert_alerts (cron) / access_cert_alerts_run(p_tenant): notify owner/admin via
--     crm.notifications when a member is overdue, deduped per member per next_due the same way
--     sox_overdue_notify dedupes per control. Nightly cron plus an on-demand sweep for
--     POST /access-certification/overdue/alerts/run. The on-demand sweep is owner/admin only
--     (an admin-only tenant-wide action, no reason for accountant/viewer to trigger it).
--
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS compliance.access_certifications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  user_id UUID NOT NULL,
  role_at_certification TEXT NOT NULL,
  certified_by UUID NOT NULL,
  certified_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS access_certifications_lookup_idx
  ON compliance.access_certifications (tenant_id, user_id, certified_at DESC);

ALTER TABLE compliance.access_certifications ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS access_certifications_select ON compliance.access_certifications;
CREATE POLICY access_certifications_select ON compliance.access_certifications
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.tenant_members m
       WHERE m.tenant_id = access_certifications.tenant_id
         AND m.user_id = auth.uid()
         AND m.role IN ('owner', 'admin', 'accountant', 'viewer')
    )
  );

-- No direct INSERT/UPDATE/DELETE policy: every write goes through the SECURITY DEFINER
-- compliance.access_certify() below, which enforces the owner/admin-only, not-self rule.

-- Next due date for one member: a quarter (91 days) after their last certification, or after they
-- joined the tenant when never certified. Reuses compliance.sox_cycle_days so both features share
-- one definition of "a quarter" instead of two.
CREATE OR REPLACE FUNCTION compliance.access_cert_next_due(p_since DATE)
 RETURNS DATE
 LANGUAGE SQL IMMUTABLE SET search_path = ''
AS $$
  SELECT compliance.sox_next_due('quarterly', p_since);
$$;

-- Every tenant member overdue for certification: never certified, or last certified more than one
-- quarter ago. Readable by owner, admin, accountant and viewer (read-only for the latter two).
CREATE OR REPLACE FUNCTION compliance.access_certification_overdue(p_tenant UUID)
 RETURNS TABLE(user_id UUID, role TEXT, last_certified_at TIMESTAMPTZ, next_due DATE)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.tenant_members
     WHERE tenant_id = p_tenant AND user_id = auth.uid()
       AND role IN ('owner', 'admin', 'accountant', 'viewer')
  ) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN QUERY
  SELECT m.user_id, m.role, c.last_certified_at,
         compliance.access_cert_next_due(coalesce(c.last_certified_at::date, m.created_at::date))
    FROM public.tenant_members m
    LEFT JOIN LATERAL (
      SELECT MAX(certified_at) AS last_certified_at FROM compliance.access_certifications
       WHERE tenant_id = p_tenant AND user_id = m.user_id
    ) c ON TRUE
   WHERE m.tenant_id = p_tenant
     AND compliance.access_cert_next_due(coalesce(c.last_certified_at::date, m.created_at::date)) <= CURRENT_DATE
   ORDER BY compliance.access_cert_next_due(coalesce(c.last_certified_at::date, m.created_at::date)) ASC;
END;
$$;

-- Records that an owner or admin certified a member's current access. Not self-certifiable.
CREATE OR REPLACE FUNCTION compliance.access_certify(p_tenant UUID, p_user UUID)
 RETURNS compliance.access_certifications
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_caller_role TEXT;
  v_member_role TEXT;
  v_row compliance.access_certifications;
BEGIN
  SELECT role INTO v_caller_role FROM public.tenant_members
   WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_caller_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF v_caller_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only an owner or admin can certify access';
  END IF;
  IF p_user = auth.uid() THEN
    RAISE EXCEPTION 'Someone else must certify your own access';
  END IF;

  SELECT role INTO v_member_role FROM public.tenant_members
   WHERE tenant_id = p_tenant AND user_id = p_user;
  IF v_member_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  INSERT INTO compliance.access_certifications (tenant_id, user_id, role_at_certification, certified_by)
  VALUES (p_tenant, p_user, v_member_role, auth.uid())
  RETURNING * INTO v_row;

  PERFORM compliance.access_cert_overdue_notify_clear(p_tenant, p_user);

  RETURN v_row;
END;
$$;

-- Clears any still-open "overdue" notification for a member once they are freshly certified, so the
-- owner/admin inbox does not keep a stale alert around after the review happened.
CREATE OR REPLACE FUNCTION compliance.access_cert_overdue_notify_clear(p_tenant UUID, p_user UUID)
 RETURNS VOID
 LANGUAGE SQL SECURITY DEFINER SET search_path = ''
AS $$
  DELETE FROM crm.notifications
   WHERE tenant_id = p_tenant
     AND dedupe_key LIKE 'access-cert-overdue:' || p_user || ':%'
     AND read_at IS NULL;
$$;

-- Tells owner/admin members that a member is overdue for access certification. Deduped by member and
-- next_due so the nightly sweep does not repeat itself until the cycle boundary moves.
CREATE OR REPLACE FUNCTION compliance.access_cert_overdue_notify(p_tenant UUID, p_user UUID, p_role TEXT, p_next_due DATE)
 RETURNS VOID
 LANGUAGE SQL SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  SELECT p_tenant, m.user_id,
         'Access certification overdue',
         'A member with the ' || p_role || ' role has not had their access certified since '
           || to_char(p_next_due, 'DD Mon YYYY') || ' and is now overdue for quarterly review. '
           || 'Confirm they should keep their current access, or revoke it.',
         '/dashboard/settings/access-certification?member=' || p_user,
         'access-cert-overdue:' || p_user || ':' || p_next_due,
         'security'
    FROM public.tenant_members m
   WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- The sweep for one tenant: notify once per overdue member. Returns a count for the on-demand route.
CREATE OR REPLACE FUNCTION compliance.access_cert_overdue_sweep_tenant(p_tenant UUID)
 RETURNS JSONB
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  m RECORD;
  v_next_due DATE;
  v_last TIMESTAMPTZ;
  v_notified INT := 0;
BEGIN
  FOR m IN SELECT * FROM public.tenant_members WHERE tenant_id = p_tenant LOOP
    SELECT MAX(certified_at) INTO v_last FROM compliance.access_certifications
     WHERE tenant_id = p_tenant AND user_id = m.user_id;
    v_next_due := compliance.access_cert_next_due(coalesce(v_last::date, m.created_at::date));
    IF v_next_due IS NOT NULL AND v_next_due <= CURRENT_DATE THEN
      PERFORM compliance.access_cert_overdue_notify(p_tenant, m.user_id, m.role, v_next_due);
      v_notified := v_notified + 1;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('checked_tenant', p_tenant, 'overdue_notified', v_notified);
END;
$$;

-- Cron target: every tenant that has at least one member, once a night.
CREATE OR REPLACE FUNCTION compliance.access_cert_alerts()
 RETURNS VOID
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_tenant UUID;
BEGIN
  FOR v_tenant IN SELECT DISTINCT tenant_id FROM public.tenant_members LOOP
    PERFORM compliance.access_cert_overdue_sweep_tenant(v_tenant);
  END LOOP;
END;
$$;

-- On-demand run for one tenant (POST /access-certification/overdue/alerts/run). Owner/admin only --
-- a tenant-wide notification sweep, same restriction as who may certify.
CREATE OR REPLACE FUNCTION compliance.access_cert_alerts_run(p_tenant UUID)
 RETURNS JSONB
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF v_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only an owner or admin can run the access certification overdue check';
  END IF;
  RETURN compliance.access_cert_overdue_sweep_tenant(p_tenant);
END;
$$;

REVOKE ALL ON FUNCTION compliance.access_cert_overdue_notify(UUID, UUID, TEXT, DATE) FROM PUBLIC;
REVOKE ALL ON FUNCTION compliance.access_cert_overdue_notify_clear(UUID, UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION compliance.access_cert_overdue_sweep_tenant(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION compliance.access_cert_alerts() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION compliance.access_certification_overdue(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION compliance.access_certify(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION compliance.access_cert_alerts_run(UUID) TO authenticated;

SELECT cron.schedule('access-certification-overdue-alerts', '15 7 * * *', 'select compliance.access_cert_alerts()');
