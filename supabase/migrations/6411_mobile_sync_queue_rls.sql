-- Gap register: category 53 "Offline sync capabilities" (HIGH, "$500K+ field ops").
-- Wave 12, build/g12-offline-sync.
--
-- Findings checked live before writing anything here (read-only execute_sql against
-- tgnlwebvbuppafytztym; no DDL run):
--   - public.mobile_sync_queue already exists live, 0 rows, with columns:
--       id uuid pk, tenant_id uuid NOT NULL, user_id uuid NOT NULL, device_id varchar NULL,
--       entity_type varchar NULL, entity_id uuid NULL, operation varchar NULL, payload jsonb NULL,
--       status sync_status NULL DEFAULT 'pending' (enum: pending/syncing/synced/failed),
--       attempted_at timestamp NULL, synced_at timestamp NULL, error_message text NULL,
--       retry_count int DEFAULT 0, created_at timestamp DEFAULT now().
--     RLS is already ENABLED on the table but has ZERO policies, so it is fully locked -- even a
--     tenant's own members cannot reach it today. No backend route anywhere references it.
--   - The table already carries its own user_id column (uuid, NOT NULL) alongside tenant_id. There
--     is no separate device-registration table anywhere in the schema (checked tablename ILIKE
--     '%device%'/'%mobile%'/'%push_token%' -- only mobile_sync_queue itself matches), and none is
--     needed: device_id here is just a label for which physical/app instance queued an item, not a
--     new principal. Access control is auth.uid() -> public.tenant_members, exactly like every
--     other table in this project; device_id never appears in a USING/WITH CHECK clause.
--   - public.tenant_members.role is confirmed live to hold exactly four values: owner, admin,
--     accountant, viewer.
--   - No existing offline/sync/mobile queue code exists anywhere in backend/services or frontend
--     (grepped both trees for "mobile_sync"/"offline"; only unrelated hits: a PWA offline.html,
--     a service worker, and a chat "offline" status string). This is genuinely greenfield.
--
-- Design (deliberately narrower than "any tenant member can see the whole tenant's queue", because
-- a sync queue's payload is the literal contents of another member's offline edits -- a sync queue
-- is not just another ledger row):
--   - RLS SELECT: a caller can see a mobile_sync_queue row only when they are a member (any of the
--     four roles) of its tenant_id AND the row's user_id is their own auth.uid(). No role gets
--     visibility into another member's queued payloads. This is tighter than the tenant-wide
--     "tenant_id IN (...)" shape used elsewhere, which would otherwise let a viewer read another
--     member's queued offline edits (customer data, draft invoice lines, etc.) before they are even
--     applied. A tenant-wide audit view for owner/admin is a reasonable follow-on but is NOT built
--     here -- it needs its own, separate design (e.g. a read-only summary without payload contents)
--     and is out of scope for this pass.
--   - No direct INSERT/UPDATE/DELETE policy, mirroring compliance.access_certifications (migration
--     6400): every write goes through one of the three SECURITY DEFINER functions below, which
--     validate input and enforce the same tenant-membership + "it's your own row" rule from inside
--     the function instead of relying only on RLS error shapes.
--   - public.mobile_sync_enqueue(p_tenant, p_device, p_entity_type, p_entity_id, p_operation,
--     p_payload): records one offline-made change. Always inserts with user_id = auth.uid() --
--     a caller can never enqueue on another member's behalf. Validates operation is one of
--     create/update/delete, entity_type is non-empty, and the payload is a JSON object under 64 KB
--     (plenty for a single record's field changes; rejects an obviously wrong/oversized blob rather
--     than guessing at a real per-entity schema, which does not exist anywhere in this project).
--   - public.mobile_sync_claim(p_tenant, p_limit): claims up to p_limit (default 20, max 100) of
--     the caller's own pending rows for that tenant, atomically (FOR UPDATE SKIP LOCKED) so two
--     devices signed in as the same member never both claim the same row, marks them 'syncing' with
--     attempted_at = now(), and returns them for the caller to actually apply.
--   - public.mobile_sync_ack(p_tenant, p_id, p_status, p_error): marks one of the caller's own
--     'syncing' rows either 'synced' (synced_at = now()) or 'failed' (retry_count incremented,
--     error_message recorded). Raises 'Not found' for any id that is not the caller's own row
--     currently in 'syncing' -- including a second ack on an already-acked row, which is treated
--     the same as a wrong id rather than silently succeeding twice.
--   - Explicitly OUT OF SCOPE: what happens when two devices' queued operations conflict (e.g. both
--     queued an update to the same entity_id while offline). This migration only gives the queue a
--     safe place to live and a safe way to move through pending -> syncing -> synced/failed; the
--     actual "last write wins / merge / reject" policy for a real conflict is a follow-on that needs
--     its own design once there is a concrete caller applying these operations to real entities.
--
-- NOT APPLIED. Live database apply needs the founder's yes.

ALTER TABLE public.mobile_sync_queue
  ADD CONSTRAINT mobile_sync_queue_operation_check
  CHECK (operation IS NULL OR operation IN ('create', 'update', 'delete'));

ALTER TABLE public.mobile_sync_queue
  ADD CONSTRAINT mobile_sync_queue_entity_type_check
  CHECK (entity_type IS NULL OR length(btrim(entity_type)) > 0);

CREATE INDEX IF NOT EXISTS mobile_sync_queue_claim_idx
  ON public.mobile_sync_queue (tenant_id, user_id, status, created_at);

-- RLS is already enabled live; this migration only adds policies to it (it currently has none).
DROP POLICY IF EXISTS mobile_sync_queue_select ON public.mobile_sync_queue;
CREATE POLICY mobile_sync_queue_select ON public.mobile_sync_queue
  FOR SELECT TO authenticated
  USING (
    user_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members m
       WHERE m.tenant_id = mobile_sync_queue.tenant_id
         AND m.user_id = auth.uid()
         AND m.role IN ('owner', 'admin', 'accountant', 'viewer')
    )
  );

-- No direct INSERT/UPDATE/DELETE policy: every write goes through the SECURITY DEFINER functions
-- below, which enforce membership and ownership themselves.

-- Records one offline-made change. Always enqueued under the caller's own user_id.
CREATE OR REPLACE FUNCTION public.mobile_sync_enqueue(
  p_tenant UUID,
  p_device TEXT,
  p_entity_type TEXT,
  p_entity_id UUID,
  p_operation TEXT,
  p_payload JSONB
) RETURNS public.mobile_sync_queue
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_row public.mobile_sync_queue;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.tenant_members
     WHERE tenant_id = p_tenant AND user_id = auth.uid()
       AND role IN ('owner', 'admin', 'accountant', 'viewer')
  ) THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  IF p_operation IS NULL OR p_operation NOT IN ('create', 'update', 'delete') THEN
    RAISE EXCEPTION 'operation must be create, update or delete';
  END IF;
  IF p_entity_type IS NULL OR length(btrim(p_entity_type)) = 0 THEN
    RAISE EXCEPTION 'entity_type is required';
  END IF;
  IF p_payload IS NULL OR jsonb_typeof(p_payload) <> 'object' THEN
    RAISE EXCEPTION 'payload must be a JSON object';
  END IF;
  IF pg_column_size(p_payload) > 65536 THEN
    RAISE EXCEPTION 'payload is too large';
  END IF;

  INSERT INTO public.mobile_sync_queue
    (tenant_id, user_id, device_id, entity_type, entity_id, operation, payload, status)
  VALUES
    (p_tenant, auth.uid(), p_device, btrim(p_entity_type), p_entity_id, p_operation, p_payload, 'pending')
  RETURNING * INTO v_row;

  RETURN v_row;
END;
$$;

-- Claims up to p_limit of the caller's own pending rows for one tenant, atomically, so two devices
-- signed in as the same member never double-process the same queued change.
CREATE OR REPLACE FUNCTION public.mobile_sync_claim(
  p_tenant UUID,
  p_limit INT DEFAULT 20
) RETURNS SETOF public.mobile_sync_queue
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_limit INT;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.tenant_members
     WHERE tenant_id = p_tenant AND user_id = auth.uid()
       AND role IN ('owner', 'admin', 'accountant', 'viewer')
  ) THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  v_limit := LEAST(GREATEST(COALESCE(p_limit, 20), 1), 100);

  RETURN QUERY
  UPDATE public.mobile_sync_queue
     SET status = 'syncing', attempted_at = now()
   WHERE id IN (
     SELECT q.id FROM public.mobile_sync_queue q
      WHERE q.tenant_id = p_tenant
        AND q.user_id = auth.uid()
        AND q.status = 'pending'
      ORDER BY q.created_at ASC
      LIMIT v_limit
      FOR UPDATE SKIP LOCKED
   )
  RETURNING *;
END;
$$;

-- Marks one of the caller's own 'syncing' rows as synced or failed. Any other id (not the caller's
-- own row, not currently 'syncing') raises 'Not found' -- including a second ack on the same row.
CREATE OR REPLACE FUNCTION public.mobile_sync_ack(
  p_tenant UUID,
  p_id UUID,
  p_status TEXT,
  p_error TEXT DEFAULT NULL
) RETURNS public.mobile_sync_queue
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_row public.mobile_sync_queue;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.tenant_members
     WHERE tenant_id = p_tenant AND user_id = auth.uid()
       AND role IN ('owner', 'admin', 'accountant', 'viewer')
  ) THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  IF p_status NOT IN ('synced', 'failed') THEN
    RAISE EXCEPTION 'status must be synced or failed';
  END IF;

  UPDATE public.mobile_sync_queue
     SET status = p_status,
         synced_at = CASE WHEN p_status = 'synced' THEN now() ELSE synced_at END,
         error_message = CASE WHEN p_status = 'failed' THEN p_error ELSE NULL END,
         retry_count = CASE WHEN p_status = 'failed' THEN COALESCE(retry_count, 0) + 1 ELSE retry_count END
   WHERE id = p_id
     AND tenant_id = p_tenant
     AND user_id = auth.uid()
     AND status = 'syncing'
  RETURNING * INTO v_row;

  IF v_row.id IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  RETURN v_row;
END;
$$;

GRANT EXECUTE ON FUNCTION public.mobile_sync_enqueue(UUID, TEXT, TEXT, UUID, TEXT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION public.mobile_sync_claim(UUID, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.mobile_sync_ack(UUID, UUID, TEXT, TEXT) TO authenticated;
