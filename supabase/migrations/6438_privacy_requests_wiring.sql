-- Gap register: "Data privacy controls" (Data Warehouse, category 47, MEDIUM). Migration 6432.
-- NOT APPLIED. Live database apply needs the founder's yes.
--
-- Findings before writing a single line here (live project tgnlwebvbuppafytztym, read-only checks):
--   - core.privacy_settings (tenant_id PK, allow_indexing/allow_insights/allow_transcription/
--     short_emails, updated_at/updated_by) already has a complete read/write pair:
--     public.privacy_get(p_tenant) and public.privacy_set(p_tenant, p_key, p_value), both
--     SECURITY DEFINER, both already owner/admin-gated for the write. The table itself carries
--     RLS with zero policies (rowsecurity = true, no pg_policies rows) -- intentional: every
--     access goes through those two RPCs, so there is nothing to add here. Confirmed by repo-wide
--     grep: "privacy_get"/"privacy_set" are called from no route, anywhere.
--   - grc.dpias (+ grc.dpia_risks) already has a full write side -- grc.save_dpia(p_tenant, p_id,
--     p_data) for create/update (with up to 50 nested risks) and grc.sign_off_dpia(p_tenant, p_id,
--     p_data) for the Article 36 high-risk-residual gate and the next-review date -- and a full
--     read side, grc.processing(p_tenant), which already returns processing_activities, nested
--     dpias+risks (gated to processing_manager = owner/admin or a custom governance.manage grant,
--     exactly as grc.dpias' own live RLS: a RESTRICTIVE access_view plus a PERMISSIVE
--     managers_only), retention schedule and stats in one call. All of that RLS and all four RPCs
--     are already live and correct; confirmed by repo-wide grep they are called from no route,
--     anywhere. Nothing to add here either -- only a route layer, in accounting-service, not SQL.
--   - grc.privacy_requests is the real gap: a data-subject-request tracker (kind: access/delete/
--     correct; status: open/in_progress/completed/rejected; a NOT NULL due_on -- a genuine legal
--     deadline, not an invented one) with RLS enabled but only one RESTRICTIVE SELECT policy
--     (access_view, same governance.view tenant gate as dpias) and no PERMISSIVE policy at all --
--     so, as found, nobody can read a single row, and there is no write path of any kind (no RPC,
--     no direct-table RLS). No existing automation touches it (no cron.job row mentions it).
--   - A second, unrelated table, grc.dsar_requests, already covers the same real-world need (a
--     data-subject-access-request tracker) in far more depth -- numbered requests, a jurisdiction
--     (law) column with its own per-law response-day calculation (grc.dsar_days), an
--     extension/extended_days trail, an events log (grc.dsar_events) -- with its own full RPC set
--     (grc.dsar_list/dsar_detail/save_dsar/set_dsar_status/extend_dsar/add_dsar_note), also
--     already live and also called from no route anywhere. This migration does not touch
--     dsar_requests or decide which of the two the product should keep live going forward -- see
--     the build report for that doubt. It wires only the table the gap register names:
--     grc.privacy_requests.
--
-- This migration gives grc.privacy_requests the same shape every other grc write already has:
-- SECURITY DEFINER RPCs that re-check membership/role themselves (table RLS is read-only, by
-- design, the same as grc.dpias), plus an overdue sweep mirrored off
-- compliance.sox_control_overdue (migration 6393) and security.enc_key_overdue (migration 6403),
-- since due_on is a genuine column here, not an invented one.
--
-- Access, deliberately narrower than grc.dpias: this table carries one named individual's request
-- details (subject_name/subject_email/subject_phone) for every row, not a company-level
-- assessment, so both read and write are owner/admin only (grc.is_manager), with no
-- governance.manage / accountant / viewer path -- unlike grc.processing_manager, which dpias
-- already uses and this migration leaves alone.

-- A PERMISSIVE role gate for the RESTRICTIVE access_view policy already live on this table (same
-- two-policy shape grc.dpias/grc.dpia_risks already use). Combined, a row is only visible to an
-- owner or admin who is also in a tenant the caller may read for governance.view -- direct ad-hoc
-- selects stay owner/admin-only even though every route in this migration reads through an RPC.
CREATE POLICY owner_admin_read ON grc.privacy_requests FOR SELECT TO authenticated
  USING (grc.is_manager(tenant_id));

-- Every open request for a tenant, most urgent due date first, owner/admin only. The read side for
-- GET /privacy/requests.
CREATE OR REPLACE FUNCTION grc.privacy_request_list(p_tenant UUID)
 RETURNS JSON
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN coalesce((
    SELECT json_agg(json_build_object(
      'id', r.id, 'ref', r.ref, 'kind', r.kind, 'subject_name', r.subject_name, 'subject_email', r.subject_email,
      'subject_phone', r.subject_phone, 'received_on', r.received_on, 'due_on', r.due_on, 'status', r.status,
      'notes', r.notes, 'findings', r.findings, 'searched_at', r.searched_at, 'completed_at', r.completed_at,
      'handled_by', r.handled_by, 'handled_by_name', grc.person_name(r.handled_by), 'created_at', r.created_at,
      'updated_at', r.updated_at, 'overdue', r.due_on <= current_date AND r.status NOT IN ('completed', 'rejected'))
      ORDER BY (r.status IN ('completed', 'rejected')), r.due_on, r.ref)
    FROM grc.privacy_requests r WHERE r.tenant_id = p_tenant), '[]'::json);
END;
$$;

-- Creates or edits a request. Owner/admin only (accounting.require_manager). A new request gets
-- the next per-tenant ref under an advisory lock, the same collision-free numbering
-- grc.save_dsar/grc.dsar_requests already use, and opens at status = 'open'; editing never moves
-- status (grc.set_privacy_request_status below is the only path for that, same split
-- grc.save_dpia/grc.sign_off_dpia already use).
CREATE OR REPLACE FUNCTION grc.save_privacy_request(p_tenant UUID, p_id UUID, p_data JSONB)
 RETURNS UUID
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'access');
  v_name TEXT := btrim(coalesce(p_data->>'subject_name', ''));
  v_email TEXT := btrim(coalesce(p_data->>'subject_email', ''));
  v_phone TEXT := btrim(coalesce(p_data->>'subject_phone', ''));
  v_received DATE := coalesce(grc.date_or_null(p_data->>'received_on'), current_date);
  -- 30 days is only this route's convenience default when no due date is given (a commonly used
  -- baseline across GDPR/CCPA/PDPL-style access-request laws) -- never a computed legal answer;
  -- the caller may always set the real one for whichever law applies to this request.
  v_due DATE := coalesce(grc.date_or_null(p_data->>'due_on'), v_received + 30);
  v_notes TEXT := left(coalesce(p_data->>'notes', ''), 4000);
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_kind NOT IN ('access', 'delete', 'correct') THEN RAISE EXCEPTION 'Choose what the person is asking for'; END IF;
  IF length(v_name) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Add the person''s name'; END IF;
  IF length(v_email) > 200 THEN RAISE EXCEPTION 'That email is too long'; END IF;
  IF length(v_phone) > 50 THEN RAISE EXCEPTION 'That phone number is too long'; END IF;
  IF v_received > current_date THEN RAISE EXCEPTION 'The received date can''t be in the future'; END IF;
  IF v_due < v_received THEN RAISE EXCEPTION 'The deadline can''t be before the received date'; END IF;

  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('grc.privacy_requests:' || p_tenant::text));
    INSERT INTO grc.privacy_requests (tenant_id, ref, kind, subject_name, subject_email, subject_phone,
      received_on, due_on, notes, created_by)
    VALUES (p_tenant, (SELECT coalesce(max(ref), 0) + 1 FROM grc.privacy_requests WHERE tenant_id = p_tenant),
      v_kind, v_name, v_email, v_phone, v_received, v_due, v_notes, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.privacy_requests SET kind = v_kind, subject_name = v_name, subject_email = v_email,
      subject_phone = v_phone, received_on = v_received, due_on = v_due, notes = v_notes, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- Moves a request through its lifecycle: open -> in_progress -> completed/rejected (or straight to
-- either). Owner/admin only. Records who handled it and, on completed/rejected, when. p_findings,
-- when given, is stored as-is (what was found/done for the person, e.g. "data exported and
-- emailed"); kept separate from notes, which is the internal working log.
CREATE OR REPLACE FUNCTION grc.set_privacy_request_status(p_tenant UUID, p_id UUID, p_status TEXT, p_findings JSONB)
 RETURNS UUID
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_status NOT IN ('open', 'in_progress', 'completed', 'rejected') THEN RAISE EXCEPTION 'Choose a valid status'; END IF;
  UPDATE grc.privacy_requests SET status = p_status, handled_by = auth.uid(), updated_at = now(),
    findings = coalesce(p_findings, findings),
    searched_at = CASE WHEN p_status = 'in_progress' AND searched_at IS NULL THEN now() ELSE searched_at END,
    completed_at = CASE WHEN p_status IN ('completed', 'rejected') THEN now() ELSE NULL END
  WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN v_id;
END;
$$;

-- Every request past its own due_on that is still open or in_progress, owner/admin only. The read
-- side for GET /privacy/requests/overdue, mirroring compliance.sox_control_overdue's shape.
CREATE OR REPLACE FUNCTION grc.privacy_request_overdue(p_tenant UUID)
 RETURNS TABLE(id UUID, ref INT, kind TEXT, subject_name TEXT, due_on DATE, status TEXT)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN QUERY
  SELECT r.id, r.ref, r.kind, r.subject_name, r.due_on, r.status
    FROM grc.privacy_requests r
   WHERE r.tenant_id = p_tenant AND r.status NOT IN ('completed', 'rejected') AND r.due_on <= CURRENT_DATE
   ORDER BY r.due_on, r.ref;
END;
$$;

-- Tells the tenant's owner/admin members (grc.notify with no p_user falls back to that same set)
-- that a request is overdue. Deduped by request and due_on so the nightly sweep does not repeat
-- itself every night until the request moves on or its due_on changes.
CREATE OR REPLACE FUNCTION grc.privacy_overdue_notify(r grc.privacy_requests)
 RETURNS VOID
 LANGUAGE SQL SECURITY DEFINER SET search_path = ''
AS $$
  SELECT grc.notify(r.tenant_id, NULL,
    'Privacy request #' || r.ref || ' is overdue',
    initcap(r.kind) || ' request from ' || r.subject_name || ' was due ' || to_char(r.due_on, 'DD Mon YYYY')
      || '. Open it and move it to in progress, complete it, or reject it with a reason.',
    '/dashboard/accounting/privacy-requests?open=' || r.id,
    'privacy-request-overdue:' || r.id || ':' || r.due_on);
$$;

-- The sweep for one tenant: notify once per overdue request. Returns a count so an on-demand run
-- can report what it did. Shared by the cron-wide grc.privacy_request_alerts() and the on-demand
-- grc.privacy_request_alerts_run(p_tenant).
CREATE OR REPLACE FUNCTION grc.privacy_overdue_sweep_tenant(p_tenant UUID)
 RETURNS JSONB
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r grc.privacy_requests; v_notified INT := 0;
BEGIN
  FOR r IN
    SELECT * FROM grc.privacy_requests
     WHERE tenant_id = p_tenant AND status NOT IN ('completed', 'rejected') AND due_on <= CURRENT_DATE
  LOOP
    PERFORM grc.privacy_overdue_notify(r);
    v_notified := v_notified + 1;
  END LOOP;
  RETURN jsonb_build_object('checked_tenant', p_tenant, 'overdue_notified', v_notified);
END;
$$;

-- Cron target: every tenant with at least one privacy request, once a night.
CREATE OR REPLACE FUNCTION grc.privacy_request_alerts()
 RETURNS VOID
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_tenant UUID;
BEGIN
  FOR v_tenant IN SELECT DISTINCT tenant_id FROM grc.privacy_requests LOOP
    PERFORM grc.privacy_overdue_sweep_tenant(v_tenant);
  END LOOP;
END;
$$;

-- On-demand run for one tenant (POST /privacy/requests/overdue/alerts/run). Owner/admin only, the
-- same require_manager check every write in this migration already uses.
CREATE OR REPLACE FUNCTION grc.privacy_request_alerts_run(p_tenant UUID)
 RETURNS JSONB
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN grc.privacy_overdue_sweep_tenant(p_tenant);
END;
$$;

REVOKE ALL ON FUNCTION grc.privacy_overdue_notify(grc.privacy_requests) FROM PUBLIC;
REVOKE ALL ON FUNCTION grc.privacy_overdue_sweep_tenant(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION grc.privacy_request_alerts() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grc.privacy_request_list(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION grc.save_privacy_request(UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION grc.set_privacy_request_status(UUID, UUID, TEXT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION grc.privacy_request_overdue(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION grc.privacy_request_alerts_run(UUID) TO authenticated;

SELECT cron.schedule('privacy-request-overdue-alerts', '15 7 * * *', 'select grc.privacy_request_alerts()');
