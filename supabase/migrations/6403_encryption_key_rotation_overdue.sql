-- Gap register category 57 "Data Encryption", item "Encryption key rotation automation" (LOW).
-- Wave 11, build/g11-slice8.
--
-- Checked live before writing anything here (read-only execute_sql against tgnlwebvbuppafytztym,
-- no DDL run):
--   - security.enc_keys already exists with a per-key rotation_days cadence and last_rotated_at
--     (columns confirmed live), and public.enc_key_rotate(p_tenant, p_id, p_reason, p_note) already
--     rotates a key's version and appends to security.enc_key_rotations (an append-only log, trigger
--     security.enc_rotations_append_only). So "rotate a key" and "log that it happened" both already
--     exist and are not duplicated here.
--   - The gap: nothing ever checks whether a key's own rotation_days cadence has actually been kept.
--     No cron job anywhere mentions enc_key/rotation/encryption (confirmed live: cron.job has no such
--     jobname or command), and no function computes a next-due date from rotation_days. A key with a
--     90-day policy could go untouched indefinitely with nobody told.
--   - Both security.enc_keys and security.enc_key_rotations have row level security enabled but, as
--     found live, zero policies on either table -- they are reachable only through the existing
--     SECURITY DEFINER functions (enc_key_save, enc_key_rotate), never through a direct table grant.
--     This migration keeps that shape: the new read and sweep functions are SECURITY DEFINER and
--     check security.require_role themselves; no table policy is added.
--   - This table is currently unreferenced by any backend route (confirmed by grep across
--     backend/services) -- the key registry itself is dormant, not just its rotation check. That is
--     a separate, larger gap (a key-management UI) than this item asks for; this migration adds only
--     the automation this specific gap names (detect overdue, notify, sweep), mirroring
--     compliance.sox_control_overdue / sox_overdue_notify / sox_control_alerts (migration 6393)'s
--     next-due / notify / nightly-cron-plus-on-demand-sweep shape, applied to encryption keys instead
--     of SOX controls. A thin route pair is added in the same change (accounting-service:
--     encryption-keys.js / encryption-keys-calc.js) so the capability is reachable even before any
--     key-creation UI exists, the same way sox-controls/overdue is reachable independent of a full
--     SOX-controls screen.
--
-- Access: encryption keys are sensitive. Only owner or admin may read the overdue list or trigger an
-- on-demand sweep (security.require_role(p_tenant, array['owner','admin'])), the same pair that may
-- already create or rotate a key via enc_key_save/enc_key_rotate. No other role (accountant, viewer)
-- is referenced anywhere in this migration. public.tenant_members.role is confirmed live to hold
-- exactly four values: owner, admin, accountant, viewer.
--
-- Idempotent (CREATE OR REPLACE FUNCTION throughout; cron job upserted via cron.schedule, which
-- replaces a job of the same name). Additive only: no table or column changes, no data changes, no
-- change to any existing function, policy or cron job.
-- NOT APPLIED. Live database apply needs the founder's yes.

-- Every active key, past its own rotation_days cadence counted from the later of its last rotation
-- and its creation. Keys with no rotation_days set (no policy chosen) are never listed -- this never
-- invents a cadence the key owner did not set.
CREATE OR REPLACE FUNCTION security.enc_key_overdue(p_tenant UUID)
 RETURNS TABLE(id UUID, name TEXT, protects TEXT, rotation_days INT, last_rotated_at TIMESTAMPTZ, next_due DATE)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM security.require_role(p_tenant, ARRAY['owner', 'admin']);
  RETURN QUERY
  SELECT k.id, k.name, k.protects, k.rotation_days, k.last_rotated_at,
         (COALESCE(k.last_rotated_at, k.created_at) + (k.rotation_days || ' days')::interval)::date AS next_due
    FROM security.enc_keys k
   WHERE k.tenant_id = p_tenant AND k.status = 'active' AND k.rotation_days IS NOT NULL
     AND (COALESCE(k.last_rotated_at, k.created_at) + (k.rotation_days || ' days')::interval)::date <= CURRENT_DATE
   ORDER BY k.name;
END;
$$;

-- Tells the tenant's owner and admin members that a key is overdue for rotation. Deduped by key and
-- next_due so the nightly sweep does not repeat itself every night until the key is rotated (which
-- moves next_due forward) or a new cycle boundary passes, the same dedupe_key shape as
-- compliance.sox_overdue_notify.
CREATE OR REPLACE FUNCTION security.enc_key_overdue_notify(k security.enc_keys, p_next_due DATE)
 RETURNS VOID
 LANGUAGE SQL SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  SELECT k.tenant_id, m.user_id,
         k.name || ' is overdue for key rotation',
         'This key protects ' || COALESCE(NULLIF(btrim(k.protects), ''), 'data') || ' and was due to be rotated on '
           || to_char(p_next_due, 'DD Mon YYYY') || ' (every ' || k.rotation_days || ' days). Rotate it to issue a fresh version.',
         '/dashboard/security/encryption-keys?open=' || k.id,
         'enc-key-overdue:' || k.id || ':' || p_next_due,
         'security'
    FROM public.tenant_members m
   WHERE m.tenant_id = k.tenant_id AND m.role IN ('owner', 'admin')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- The sweep for one tenant: notify once per overdue key. Returns a count so an on-demand run can
-- report what it did. Shared by the cron-wide security.enc_key_rotation_alerts() and the on-demand
-- security.enc_key_rotation_alerts_run(p_tenant). Does not call security.require_role itself -- the
-- cron target runs for every tenant, with no signed-in user; the on-demand wrapper below gates it.
CREATE OR REPLACE FUNCTION security.enc_key_overdue_sweep_tenant(p_tenant UUID)
 RETURNS JSONB
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  k security.enc_keys;
  v_next_due DATE;
  v_notified INT := 0;
BEGIN
  FOR k IN
    SELECT * FROM security.enc_keys
     WHERE tenant_id = p_tenant AND status = 'active' AND rotation_days IS NOT NULL
  LOOP
    v_next_due := (COALESCE(k.last_rotated_at, k.created_at) + (k.rotation_days || ' days')::interval)::date;
    IF v_next_due <= CURRENT_DATE THEN
      PERFORM security.enc_key_overdue_notify(k, v_next_due);
      v_notified := v_notified + 1;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('checked_tenant', p_tenant, 'overdue_notified', v_notified);
END;
$$;

-- Cron target: every tenant with at least one encryption key, once a night.
CREATE OR REPLACE FUNCTION security.enc_key_rotation_alerts()
 RETURNS VOID
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_tenant UUID;
BEGIN
  FOR v_tenant IN SELECT DISTINCT tenant_id FROM security.enc_keys LOOP
    PERFORM security.enc_key_overdue_sweep_tenant(v_tenant);
  END LOOP;
END;
$$;

-- On-demand run for one tenant, from a "check key rotation now"-style action. Gated to owner/admin.
CREATE OR REPLACE FUNCTION security.enc_key_rotation_alerts_run(p_tenant UUID)
 RETURNS JSONB
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM security.require_role(p_tenant, ARRAY['owner', 'admin']);
  RETURN security.enc_key_overdue_sweep_tenant(p_tenant);
END;
$$;

SELECT cron.schedule(
  'encryption-key-rotation-alerts',
  '15 2 * * *',
  $$SELECT security.enc_key_rotation_alerts()$$
);
