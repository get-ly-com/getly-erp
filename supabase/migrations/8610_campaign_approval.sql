-- 8610 Approval before send for marketing campaigns (email in marketing.campaigns, SMS in marketing.sms_campaigns,
-- WhatsApp in marketing.wa_campaigns). Pattern follows social posts (social.needs_approval) and 6960.
--
-- A company can turn on "campaigns need approval" (optionally only above N recipients). Then:
--   * Someone sends a draft for approval; an owner or admin approves or rejects it with a note.
--   * The approver can't be the person who sent it, unless the company has only one owner/admin (logged).
--   * A BEFORE trigger blocks any campaign from starting (draft -> scheduled/sending) without an approval.
--     Every send path goes through a status change on one of the three tables, so the guard catches them all:
--       email: schedule_campaign (draft->scheduled), queue_due_campaigns (scheduled->sending, already approved),
--              ab_schedule (ab_tests stage -> waiting, guarded on ab_tests), ab_tick (draft->sending);
--       SMS:   sms_launch_campaign (draft->sending);  WhatsApp: wa_launch_campaign (draft->sending).
--   * Campaigns already scheduled or sending are never touched (only the move OUT of draft is checked).
--   * Changing the content after approval clears the approval; a scheduled email campaign goes back to draft.
-- OFF by default: nothing changes for any company until a manager turns it on.

-- ───────────────────────── Tables ─────────────────────────

CREATE TABLE IF NOT EXISTS marketing.campaign_approval_settings (
  tenant_id      UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled        BOOLEAN NOT NULL DEFAULT false,
  min_recipients INT CHECK (min_recipients IS NULL OR min_recipients BETWEEN 1 AND 10000000),
  updated_by     UUID,
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE marketing.campaign_approval_settings ENABLE ROW LEVEL SECURITY;

-- One row per request. Rows are never deleted: together they are the approval history.
CREATE TABLE IF NOT EXISTS marketing.campaign_approvals (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id      UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind           TEXT NOT NULL CHECK (kind IN ('email', 'sms', 'whatsapp')),
  campaign_id    UUID NOT NULL,
  campaign_name  TEXT CHECK (length(campaign_name) <= 150),
  recipients     INT,
  status         TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'cleared', 'withdrawn')),
  request_note   TEXT CHECK (length(request_note) <= 500),
  requested_by   UUID,
  requested_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  decided_by     UUID,
  decided_at     TIMESTAMPTZ,
  decision_note  TEXT CHECK (length(decision_note) <= 500),
  self_approved  BOOLEAN NOT NULL DEFAULT false,
  cleared_at     TIMESTAMPTZ,
  cleared_reason TEXT CHECK (length(cleared_reason) <= 200)
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_campaign_approvals_open ON marketing.campaign_approvals (kind, campaign_id)
  WHERE status IN ('pending', 'approved');
CREATE INDEX IF NOT EXISTS idx_campaign_approvals_tenant ON marketing.campaign_approvals (tenant_id, requested_at DESC);
ALTER TABLE marketing.campaign_approvals ENABLE ROW LEVEL SECURITY;

-- Every step, in order (submitted, approved, rejected, cleared, withdrawn).
CREATE TABLE IF NOT EXISTS marketing.campaign_approval_log (
  id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  approval_id UUID REFERENCES marketing.campaign_approvals(id) ON DELETE CASCADE,
  kind        TEXT NOT NULL CHECK (kind IN ('email', 'sms', 'whatsapp')),
  campaign_id UUID NOT NULL,
  action      TEXT NOT NULL CHECK (action IN ('submitted', 'approved', 'rejected', 'cleared', 'withdrawn')),
  actor       UUID,
  note        TEXT CHECK (length(note) <= 500),
  at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_campaign_approval_log_tenant ON marketing.campaign_approval_log (tenant_id, at DESC);
ALTER TABLE marketing.campaign_approval_log ENABLE ROW LEVEL SECURITY;

-- Members can read their own company's rows; all writes go through the functions below.
DROP POLICY IF EXISTS member_read ON marketing.campaign_approval_settings;
CREATE POLICY member_read ON marketing.campaign_approval_settings FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
DROP POLICY IF EXISTS member_read ON marketing.campaign_approvals;
CREATE POLICY member_read ON marketing.campaign_approvals FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
DROP POLICY IF EXISTS member_read ON marketing.campaign_approval_log;
CREATE POLICY member_read ON marketing.campaign_approval_log FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
REVOKE ALL ON marketing.campaign_approval_settings, marketing.campaign_approvals, marketing.campaign_approval_log FROM anon;
GRANT SELECT ON marketing.campaign_approval_settings, marketing.campaign_approvals, marketing.campaign_approval_log TO authenticated;

-- ───────────────────────── Helpers ─────────────────────────

-- Is the caller an owner or admin? (Same as 6960 caller_manages, kept here so this file stands alone.)
CREATE OR REPLACE FUNCTION marketing.approval_can_manage(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN true;
EXCEPTION WHEN OTHERS THEN
  RETURN false;
END;
$$;
REVOKE ALL ON FUNCTION marketing.approval_can_manage(UUID) FROM PUBLIC, anon, authenticated;

-- Does a campaign of this size need approval in this company?
CREATE OR REPLACE FUNCTION marketing.approval_required(p_tenant UUID, p_recipients INT)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce((SELECT s.enabled AND (s.min_recipients IS NULL OR coalesce(p_recipients, 0) >= s.min_recipients)
    FROM marketing.campaign_approval_settings s WHERE s.tenant_id = p_tenant), false);
$$;
REVOKE ALL ON FUNCTION marketing.approval_required(UUID, INT) FROM PUBLIC, anon, authenticated;

-- How many people a campaign would reach right now.
CREATE OR REPLACE FUNCTION marketing.approval_reach(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS INT
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n INT := 0;
BEGIN
  IF p_kind = 'email' THEN
    SELECT count(*) INTO n FROM marketing.campaigns c, marketing.audience_people(c.tenant_id, c.audience) p
    WHERE c.id = p_id AND c.tenant_id = p_tenant AND NOT p.suppressed;
  ELSIF p_kind = 'sms' THEN
    SELECT count(*) INTO n FROM marketing.sms_campaigns k, marketing.sms_audience_rows(k.tenant_id, k.tag_id) a
    WHERE k.id = p_id AND k.tenant_id = p_tenant;
  ELSE
    SELECT count(*) INTO n FROM marketing.wa_campaigns k, marketing.wa_audience_rows(k.tenant_id, k.tag_id, k.list_id) a
    WHERE k.id = p_id AND k.tenant_id = p_tenant AND a.opted_in;
  END IF;
  RETURN n;
END;
$$;
REVOKE ALL ON FUNCTION marketing.approval_reach(UUID, TEXT, UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.is_approved(p_kind TEXT, p_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM marketing.campaign_approvals a WHERE a.kind = p_kind AND a.campaign_id = p_id AND a.status = 'approved');
$$;
REVOKE ALL ON FUNCTION marketing.is_approved(TEXT, UUID) FROM PUBLIC, anon, authenticated;

-- Clear an approval (and any waiting request) because the content changed.
CREATE OR REPLACE FUNCTION marketing.approval_clear(p_tenant UUID, p_kind TEXT, p_id UUID, p_reason TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE a RECORD; had BOOLEAN := false;
BEGIN
  FOR a IN UPDATE marketing.campaign_approvals SET status = 'cleared', cleared_at = now(), cleared_reason = left(p_reason, 200)
      WHERE kind = p_kind AND campaign_id = p_id AND status = 'approved' RETURNING id LOOP
    had := true;
    INSERT INTO marketing.campaign_approval_log (tenant_id, approval_id, kind, campaign_id, action, actor, note)
    VALUES (p_tenant, a.id, p_kind, p_id, 'cleared', auth.uid(), left(p_reason, 500));
  END LOOP;
  RETURN had;
END;
$$;
REVOKE ALL ON FUNCTION marketing.approval_clear(UUID, TEXT, UUID, TEXT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.approval_block_message(p_recipients INT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT format('This campaign needs approval before it can go out (%s recipient%s). Send it for approval in Marketing > Approvals, and an owner or admin will check it.',
    coalesce(p_recipients, 0), CASE WHEN p_recipients = 1 THEN '' ELSE 's' END);
$$;

-- ───────────────────────── Guards ─────────────────────────

-- Email campaigns (marketing.campaigns).
CREATE OR REPLACE FUNCTION marketing.campaign_approval_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_reach INT;
  v_kind TEXT := CASE WHEN NEW.channel = 'sms' THEN 'sms' ELSE 'email' END;
BEGIN
  -- Content changed: any approval no longer counts.
  IF TG_OP = 'UPDATE' AND (NEW.subject, NEW.subject_b, NEW.preheader, NEW.from_name, NEW.blocks, NEW.sms_body, NEW.audience, NEW.list_ids)
      IS DISTINCT FROM (OLD.subject, OLD.subject_b, OLD.preheader, OLD.from_name, OLD.blocks, OLD.sms_body, OLD.audience, OLD.list_ids) THEN
    IF marketing.approval_clear(NEW.tenant_id, v_kind, NEW.id, 'Changed after approval') AND NEW.status = 'scheduled' AND OLD.status = 'scheduled'
       AND EXISTS (SELECT 1 FROM marketing.campaign_approval_settings s WHERE s.tenant_id = NEW.tenant_id AND s.enabled) THEN
      NEW.status := 'draft';
      NEW.scheduled_at := NULL;
      NEW.problem := 'Changed after approval, so it was taken off the schedule. Send it for approval again.';
    END IF;
  END IF;

  -- Only the move from not-started to started is checked. Running campaigns and later steps pass.
  IF NEW.status NOT IN ('scheduled', 'sending') THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND OLD.status IN ('scheduled', 'sending', 'sent', 'cancelled') THEN RETURN NEW; END IF;
  IF NOT EXISTS (SELECT 1 FROM marketing.campaign_approval_settings s WHERE s.tenant_id = NEW.tenant_id AND s.enabled) THEN RETURN NEW; END IF;
  IF marketing.is_approved(v_kind, NEW.id) THEN RETURN NEW; END IF;

  v_reach := CASE WHEN NEW.recipients > 0 THEN NEW.recipients
                  WHEN TG_OP = 'UPDATE' THEN marketing.approval_reach(NEW.tenant_id, 'email', NEW.id) ELSE 0 END;
  IF NOT marketing.approval_required(NEW.tenant_id, v_reach) THEN RETURN NEW; END IF;
  RAISE EXCEPTION '%', marketing.approval_block_message(v_reach) USING ERRCODE = 'P0001';
END;
$$;
REVOKE ALL ON FUNCTION marketing.campaign_approval_guard() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS y_campaign_approval ON marketing.campaigns;
CREATE TRIGGER y_campaign_approval BEFORE INSERT OR UPDATE ON marketing.campaigns
  FOR EACH ROW EXECUTE FUNCTION marketing.campaign_approval_guard();

-- A/B tests: scheduling the test starts the send later, so check at the moment it is scheduled,
-- and clear the approval if version B changes.
CREATE OR REPLACE FUNCTION marketing.ab_approval_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_reach INT;
BEGIN
  IF TG_OP = 'UPDATE' AND (NEW.subject_b, NEW.preheader_b, NEW.blocks_b) IS DISTINCT FROM (OLD.subject_b, OLD.preheader_b, OLD.blocks_b) THEN
    PERFORM marketing.approval_clear(NEW.tenant_id, 'email', NEW.campaign_id, 'Version B changed after approval');
    IF NEW.stage = 'waiting' AND OLD.stage = 'waiting'
       AND EXISTS (SELECT 1 FROM marketing.campaign_approval_settings s WHERE s.tenant_id = NEW.tenant_id AND s.enabled) THEN
      NEW.stage := 'ready';
      NEW.start_at := NULL;
      NEW.problem := 'Changed after approval. Send it for approval again, then start the test.';
    END IF;
  END IF;
  IF NEW.stage <> 'waiting' OR (TG_OP = 'UPDATE' AND OLD.stage = 'waiting') THEN RETURN NEW; END IF;
  IF NOT EXISTS (SELECT 1 FROM marketing.campaign_approval_settings s WHERE s.tenant_id = NEW.tenant_id AND s.enabled) THEN RETURN NEW; END IF;
  IF marketing.is_approved('email', NEW.campaign_id) THEN RETURN NEW; END IF;
  v_reach := marketing.approval_reach(NEW.tenant_id, 'email', NEW.campaign_id);
  IF NOT marketing.approval_required(NEW.tenant_id, v_reach) THEN RETURN NEW; END IF;
  RAISE EXCEPTION '%', marketing.approval_block_message(v_reach) USING ERRCODE = 'P0001';
END;
$$;
REVOKE ALL ON FUNCTION marketing.ab_approval_guard() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS y_ab_approval ON marketing.ab_tests;
CREATE TRIGGER y_ab_approval BEFORE INSERT OR UPDATE ON marketing.ab_tests
  FOR EACH ROW EXECUTE FUNCTION marketing.ab_approval_guard();

-- SMS and WhatsApp campaigns (draft -> sending on launch).
CREATE OR REPLACE FUNCTION marketing.msg_campaign_approval_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_kind TEXT := CASE TG_TABLE_NAME WHEN 'sms_campaigns' THEN 'sms' ELSE 'whatsapp' END;
  v_changed BOOLEAN := false;
  v_reach INT;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF v_kind = 'sms' THEN
      v_changed := (to_jsonb(NEW) - 'status' - 'mode' - 'launched_at' - 'finished_at') IS DISTINCT FROM (to_jsonb(OLD) - 'status' - 'mode' - 'launched_at' - 'finished_at');
    ELSE
      v_changed := (to_jsonb(NEW) - 'status' - 'mode' - 'launched_at' - 'finished_at') IS DISTINCT FROM (to_jsonb(OLD) - 'status' - 'mode' - 'launched_at' - 'finished_at');
    END IF;
    IF v_changed THEN PERFORM marketing.approval_clear(NEW.tenant_id, v_kind, NEW.id, 'Changed after approval'); END IF;
  END IF;

  IF NEW.status <> 'sending' OR (TG_OP = 'UPDATE' AND OLD.status <> 'draft') THEN RETURN NEW; END IF;
  IF NOT EXISTS (SELECT 1 FROM marketing.campaign_approval_settings s WHERE s.tenant_id = NEW.tenant_id AND s.enabled) THEN RETURN NEW; END IF;
  IF marketing.is_approved(v_kind, NEW.id) THEN RETURN NEW; END IF;
  v_reach := marketing.approval_reach(NEW.tenant_id, v_kind, NEW.id);
  IF NOT marketing.approval_required(NEW.tenant_id, v_reach) THEN RETURN NEW; END IF;
  RAISE EXCEPTION '%', marketing.approval_block_message(v_reach) USING ERRCODE = 'P0001';
END;
$$;
REVOKE ALL ON FUNCTION marketing.msg_campaign_approval_guard() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS y_campaign_approval ON marketing.sms_campaigns;
CREATE TRIGGER y_campaign_approval BEFORE INSERT OR UPDATE ON marketing.sms_campaigns
  FOR EACH ROW EXECUTE FUNCTION marketing.msg_campaign_approval_guard();
DROP TRIGGER IF EXISTS y_campaign_approval ON marketing.wa_campaigns;
CREATE TRIGGER y_campaign_approval BEFORE INSERT OR UPDATE ON marketing.wa_campaigns
  FOR EACH ROW EXECUTE FUNCTION marketing.msg_campaign_approval_guard();

-- ───────────────────────── Actions ─────────────────────────

-- Name and status of a campaign of any kind, or NULL when it isn't in this company.
CREATE OR REPLACE FUNCTION marketing.approval_campaign(p_tenant UUID, p_kind TEXT, p_id UUID, OUT name TEXT, OUT status TEXT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF p_kind = 'email' THEN
    SELECT c.name, c.status INTO name, status FROM marketing.campaigns c WHERE c.id = p_id AND c.tenant_id = p_tenant;
  ELSIF p_kind = 'sms' THEN
    SELECT c.name, c.status INTO name, status FROM marketing.sms_campaigns c WHERE c.id = p_id AND c.tenant_id = p_tenant;
  ELSIF p_kind = 'whatsapp' THEN
    SELECT c.name, c.status INTO name, status FROM marketing.wa_campaigns c WHERE c.id = p_id AND c.tenant_id = p_tenant;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION marketing.approval_campaign(UUID, TEXT, UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.approval_submit(p_tenant UUID, p_kind TEXT, p_id UUID, p_note TEXT DEFAULT NULL)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c RECORD; v_id UUID; v_note TEXT := nullif(btrim(coalesce(p_note, '')), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_kind NOT IN ('email', 'sms', 'whatsapp') THEN RAISE EXCEPTION 'Unknown campaign type'; END IF;
  IF length(v_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  SELECT * INTO c FROM marketing.approval_campaign(p_tenant, p_kind, p_id);
  IF c.name IS NULL THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  IF c.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft campaign can be sent for approval'; END IF;
  IF EXISTS (SELECT 1 FROM marketing.campaign_approvals WHERE kind = p_kind AND campaign_id = p_id AND status = 'approved') THEN
    RAISE EXCEPTION 'This campaign is already approved';
  END IF;
  IF EXISTS (SELECT 1 FROM marketing.campaign_approvals WHERE kind = p_kind AND campaign_id = p_id AND status = 'pending') THEN
    RAISE EXCEPTION 'This campaign is already waiting for approval';
  END IF;
  INSERT INTO marketing.campaign_approvals (tenant_id, kind, campaign_id, campaign_name, recipients, request_note, requested_by)
  VALUES (p_tenant, p_kind, p_id, left(c.name, 150), marketing.approval_reach(p_tenant, p_kind, p_id), v_note, auth.uid())
  RETURNING id INTO v_id;
  INSERT INTO marketing.campaign_approval_log (tenant_id, approval_id, kind, campaign_id, action, actor, note)
  VALUES (p_tenant, v_id, p_kind, p_id, 'submitted', auth.uid(), v_note);
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION marketing.approval_submit(UUID, TEXT, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.approval_submit(UUID, TEXT, UUID, TEXT) TO authenticated;

-- The person who asked (or a manager) can take a waiting request back.
CREATE OR REPLACE FUNCTION marketing.approval_withdraw(p_tenant UUID, p_approval UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE a marketing.campaign_approvals;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO a FROM marketing.campaign_approvals WHERE id = p_approval AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR a.status <> 'pending' THEN RAISE EXCEPTION 'This request is no longer waiting'; END IF;
  IF a.requested_by IS DISTINCT FROM auth.uid() AND NOT marketing.approval_can_manage(p_tenant) THEN
    RAISE EXCEPTION 'Only the person who asked, or an owner or admin, can take it back';
  END IF;
  UPDATE marketing.campaign_approvals SET status = 'withdrawn', decided_at = now(), decided_by = auth.uid() WHERE id = a.id;
  INSERT INTO marketing.campaign_approval_log (tenant_id, approval_id, kind, campaign_id, action, actor)
  VALUES (p_tenant, a.id, a.kind, a.campaign_id, 'withdrawn', auth.uid());
END;
$$;
REVOKE ALL ON FUNCTION marketing.approval_withdraw(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.approval_withdraw(UUID, UUID) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.approval_decide(p_tenant UUID, p_approval UUID, p_approve BOOLEAN, p_note TEXT DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a marketing.campaign_approvals;
  c RECORD;
  v_note TEXT := nullif(btrim(coalesce(p_note, '')), '');
  v_managers INT;
  v_self BOOLEAN := false;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_approve IS NULL THEN RAISE EXCEPTION 'Choose approve or reject'; END IF;
  IF length(v_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  IF NOT p_approve AND v_note IS NULL THEN RAISE EXCEPTION 'Say why it was rejected, so they can fix it'; END IF;
  SELECT * INTO a FROM marketing.campaign_approvals WHERE id = p_approval AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR a.status <> 'pending' THEN RAISE EXCEPTION 'This request is no longer waiting'; END IF;
  SELECT * INTO c FROM marketing.approval_campaign(p_tenant, a.kind, a.campaign_id);
  IF c.name IS NULL THEN RAISE EXCEPTION 'The campaign was deleted'; END IF;
  IF c.status <> 'draft' THEN RAISE EXCEPTION 'This campaign is no longer a draft'; END IF;
  IF a.requested_by IS NOT DISTINCT FROM auth.uid() THEN
    SELECT count(*) INTO v_managers FROM public.tenant_members WHERE tenant_id = p_tenant AND role IN ('owner', 'admin');
    IF v_managers > 1 THEN RAISE EXCEPTION 'You sent this for approval, so another owner or admin has to decide'; END IF;
    v_self := true;
  END IF;
  UPDATE marketing.campaign_approvals SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    decided_by = auth.uid(), decided_at = now(), decision_note = v_note, self_approved = v_self AND p_approve,
    recipients = marketing.approval_reach(p_tenant, a.kind, a.campaign_id)
  WHERE id = a.id;
  INSERT INTO marketing.campaign_approval_log (tenant_id, approval_id, kind, campaign_id, action, actor, note)
  VALUES (p_tenant, a.id, a.kind, a.campaign_id, CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, auth.uid(),
    left(concat_ws(' ', v_note, CASE WHEN v_self THEN '(approved own request: only one owner or admin)' END), 500));
  RETURN json_build_object('status', CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, 'self_approved', v_self AND p_approve);
END;
$$;
REVOKE ALL ON FUNCTION marketing.approval_decide(UUID, UUID, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.approval_decide(UUID, UUID, BOOLEAN, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.approval_settings_save(p_tenant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_min INT := nullif(btrim(coalesce(p_data->>'min_recipients', '')), '')::int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_min IS NOT NULL AND v_min NOT BETWEEN 1 AND 10000000 THEN RAISE EXCEPTION 'The recipient number must be 1 or more'; END IF;
  INSERT INTO marketing.campaign_approval_settings AS s (tenant_id, enabled, min_recipients, updated_by, updated_at)
  VALUES (p_tenant, coalesce((p_data->>'enabled')::boolean, false), v_min, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, min_recipients = EXCLUDED.min_recipients,
    updated_by = EXCLUDED.updated_by, updated_at = now();
END;
$$;
REVOKE ALL ON FUNCTION marketing.approval_settings_save(UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.approval_settings_save(UUID, JSONB) TO authenticated;

-- Status of one campaign, for the editor's button.
CREATE OR REPLACE FUNCTION marketing.approval_state(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE a marketing.campaign_approvals;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO a FROM marketing.campaign_approvals WHERE tenant_id = p_tenant AND kind = p_kind AND campaign_id = p_id
  ORDER BY requested_at DESC LIMIT 1;
  RETURN json_build_object(
    'enabled', coalesce((SELECT enabled FROM marketing.campaign_approval_settings WHERE tenant_id = p_tenant), false),
    'min_recipients', (SELECT min_recipients FROM marketing.campaign_approval_settings WHERE tenant_id = p_tenant),
    'status', a.status, 'id', a.id, 'note', a.decision_note, 'decided_at', a.decided_at);
END;
$$;
REVOKE ALL ON FUNCTION marketing.approval_state(UUID, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.approval_state(UUID, TEXT, UUID) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.person_label(p_user UUID)
RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email) FROM auth.users u WHERE u.id = p_user;
$$;
REVOKE ALL ON FUNCTION marketing.person_label(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.approval_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s marketing.campaign_approval_settings;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM marketing.campaign_approval_settings WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'settings', json_build_object('enabled', coalesce(s.enabled, false), 'min_recipients', s.min_recipients),
    'can_manage', marketing.approval_can_manage(p_tenant),
    'me', auth.uid(),
    'managers', (SELECT count(*) FROM public.tenant_members WHERE tenant_id = p_tenant AND role IN ('owner', 'admin')),
    'waiting', (SELECT coalesce(json_agg(w ORDER BY w.requested_at), '[]'::json) FROM (
        SELECT a.id, a.kind, a.campaign_id, a.campaign_name AS name, a.recipients, a.request_note, a.requested_at,
          a.requested_by, marketing.person_label(a.requested_by) AS requested_by_name
        FROM marketing.campaign_approvals a WHERE a.tenant_id = p_tenant AND a.status = 'pending') w),
    'drafts', (SELECT coalesce(json_agg(d ORDER BY d.created_at DESC), '[]'::json) FROM (
        SELECT x.* FROM (
          SELECT 'email' AS kind, c.id, c.name, c.created_at FROM marketing.campaigns c WHERE c.tenant_id = p_tenant AND c.status = 'draft'
          UNION ALL SELECT 'sms', k.id, k.name, k.created_at FROM marketing.sms_campaigns k WHERE k.tenant_id = p_tenant AND k.status = 'draft'
          UNION ALL SELECT 'whatsapp', k.id, k.name, k.created_at FROM marketing.wa_campaigns k WHERE k.tenant_id = p_tenant AND k.status = 'draft'
        ) x
        WHERE NOT EXISTS (SELECT 1 FROM marketing.campaign_approvals a WHERE a.kind = x.kind AND a.campaign_id = x.id AND a.status IN ('pending', 'approved'))
        ORDER BY x.created_at DESC LIMIT 50) d),
    'approved', (SELECT coalesce(json_agg(p ORDER BY p.decided_at DESC), '[]'::json) FROM (
        SELECT a.id, a.kind, a.campaign_id, a.campaign_name AS name, a.recipients, a.decided_at, a.self_approved,
          marketing.person_label(a.decided_by) AS decided_by_name
        FROM marketing.campaign_approvals a WHERE a.tenant_id = p_tenant AND a.status = 'approved'
        ORDER BY a.decided_at DESC LIMIT 50) p),
    'history', (SELECT coalesce(json_agg(h ORDER BY h.at DESC), '[]'::json) FROM (
        SELECT g.id, g.kind, g.action, g.note, g.at, a.campaign_name AS name, marketing.person_label(g.actor) AS actor_name
        FROM marketing.campaign_approval_log g LEFT JOIN marketing.campaign_approvals a ON a.id = g.approval_id
        WHERE g.tenant_id = p_tenant ORDER BY g.at DESC LIMIT 100) h));
END;
$$;
REVOKE ALL ON FUNCTION marketing.approval_overview(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.approval_overview(UUID) TO authenticated;
