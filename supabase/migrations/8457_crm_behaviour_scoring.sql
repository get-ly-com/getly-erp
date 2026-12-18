-- 8457: lead scoring learns from behaviour, and contacts get a score too.
--   New rule kinds (crm.score_rules): page_visit (url contains the words), form_submit, chat.
--   Each counts the last 90 days, up to 5 times, like the existing "activity" rule.
--   Behaviour comes from the contact: page views of its linked website visitors (8453/8455), website form
--   submissions (8452) and website chats / WhatsApp (chat.conversations.contact_id).
--   Leads: a lead converted from a contact (crm.leads.converted_contact_id, set by website forms) adds the
--   contact's behaviour points in crm.prepare_lead.
--   Contacts: scores live in crm.contact_scores, NOT on crm.contacts, so a page view never fires the
--   contacts audit log, outgoing events or webhooks. Same rules, same 0-100 range.
--   Open leads are only touched when the contact's behaviour points change (rare: each rule caps at 5),
--   so lead automations are not set off by every page view.
-- Undo: drop triggers score_page_view (crm.page_views), score_visitor_link (crm.track_visitors),
--   score_form (crm.web_form_submissions), score_chat (chat.conversations), score_contact (crm.contacts),
--   score_activity (crm.activities); drop table crm.contact_scores; drop functions crm.behaviour_points,
--   crm.contact_rescore, crm.score_contact_trg, crm.score_visitor_trg, crm.score_view_trg,
--   crm.contact_score; restore crm.prepare_lead and crm.save_lead_settings from before 8457 and the old
--   score_rules kind check (email, phone, company, title_contains, source_is, activity).

ALTER TABLE crm.score_rules DROP CONSTRAINT IF EXISTS score_rules_kind_check;
ALTER TABLE crm.score_rules ADD CONSTRAINT score_rules_kind_check CHECK (kind = ANY (ARRAY[
  'email', 'phone', 'company', 'title_contains', 'source_is', 'activity', 'page_visit', 'form_submit', 'chat']));

CREATE TABLE IF NOT EXISTS crm.contact_scores (
  contact_id UUID PRIMARY KEY REFERENCES crm.contacts(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,
  score INT NOT NULL DEFAULT 0 CHECK (score BETWEEN 0 AND 100),
  behaviour INT NOT NULL DEFAULT 0,
  reasons JSONB NOT NULL DEFAULT '[]'::jsonb,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS contact_scores_tenant ON crm.contact_scores (tenant_id, score DESC);
ALTER TABLE crm.contact_scores ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON crm.contact_scores FROM anon, authenticated;   -- read through crm.contact_score()

-- Behaviour points for one contact: {total, reasons}. Only the behaviour kinds.
CREATE OR REPLACE FUNCTION crm.behaviour_points(p_tenant UUID, p_contact UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r crm.score_rules; n INT; earned INT; total INT := 0; reasons JSONB := '[]'::jsonb; label TEXT;
  since TIMESTAMPTZ := now() - interval '90 days';
BEGIN
  IF p_contact IS NULL THEN RETURN jsonb_build_object('total', 0, 'reasons', '[]'::jsonb); END IF;
  FOR r IN SELECT * FROM crm.score_rules s WHERE s.tenant_id = p_tenant AND s.kind IN ('page_visit', 'form_submit', 'chat') LOOP
    n := 0;
    IF r.kind = 'page_visit' THEN
      SELECT count(*) INTO n FROM (
        SELECT 1 FROM crm.track_visitors v JOIN crm.page_views pv ON pv.tenant_id = v.tenant_id AND pv.visitor_id = v.visitor_id
         WHERE v.tenant_id = p_tenant AND v.contact_id = p_contact AND pv.viewed_at >= since
           AND position(lower(coalesce(r.match, '')) IN lower(pv.url)) > 0
         LIMIT 5) x;
      label := 'Visited a page with "' || r.match || '"';
    ELSIF r.kind = 'form_submit' THEN
      SELECT count(*) INTO n FROM (SELECT 1 FROM crm.web_form_submissions f
        WHERE f.tenant_id = p_tenant AND f.contact_id = p_contact AND f.created_at >= since LIMIT 5) x;
      label := 'Sent a website form';
    ELSIF r.kind = 'chat' THEN
      SELECT count(*) INTO n FROM (SELECT 1 FROM chat.conversations c
        WHERE c.tenant_id = p_tenant AND c.contact_id = p_contact AND c.created_at >= since LIMIT 5) x;
      label := 'Chatted with you';
    END IF;
    IF n > 0 THEN
      earned := r.points * n;
      total := total + earned;
      reasons := reasons || jsonb_build_object('label', label || CASE WHEN n > 1 THEN ' (' || n || ' times)' ELSE '' END, 'points', earned);
    END IF;
  END LOOP;
  RETURN jsonb_build_object('total', total, 'reasons', reasons);
END $$;
REVOKE ALL ON FUNCTION crm.behaviour_points(UUID, UUID) FROM PUBLIC, anon, authenticated;

-- Recompute one contact's score; when its behaviour points change, rescore its open leads
CREATE OR REPLACE FUNCTION crm.contact_rescore(p_contact UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c crm.contacts; r crm.score_rules; earned INT; label TEXT; total INT := 0; reasons JSONB := '[]'::jsonb;
  touches INT; b JSONB; old_behaviour INT;
BEGIN
  SELECT * INTO c FROM crm.contacts WHERE id = p_contact;
  IF NOT FOUND THEN RETURN; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.score_rules s WHERE s.tenant_id = c.tenant_id) THEN
    DELETE FROM crm.contact_scores WHERE contact_id = c.id;
    RETURN;
  END IF;
  SELECT count(*) INTO touches FROM (SELECT 1 FROM crm.activities a WHERE a.contact_id = c.id AND a.automation_id IS NULL LIMIT 5) x;
  FOR r IN SELECT * FROM crm.score_rules s WHERE s.tenant_id = c.tenant_id AND s.kind NOT IN ('page_visit', 'form_submit', 'chat') LOOP
    earned := 0;
    IF r.kind = 'email' AND nullif(btrim(coalesce(c.email, '')), '') IS NOT NULL THEN earned := r.points; label := 'Has an email';
    ELSIF r.kind = 'phone' AND nullif(btrim(coalesce(c.phone, '')), '') IS NOT NULL THEN earned := r.points; label := 'Has a phone number';
    ELSIF r.kind = 'company' AND c.company_id IS NOT NULL THEN earned := r.points; label := 'Has a company';
    ELSIF r.kind = 'title_contains' AND position(lower(r.match) IN lower(coalesce(c.job_title, ''))) > 0 THEN
      earned := r.points; label := 'Job title has ' || r.match;
    ELSIF r.kind = 'source_is' AND lower(r.match) = lower(coalesce(c.source, '')) THEN earned := r.points; label := 'Came from ' || r.match;
    ELSIF r.kind = 'activity' AND touches > 0 THEN earned := r.points * touches; label := touches || ' logged on the timeline';
    END IF;
    IF earned <> 0 THEN
      total := total + earned;
      reasons := reasons || jsonb_build_object('label', label, 'points', earned);
    END IF;
  END LOOP;
  b := crm.behaviour_points(c.tenant_id, c.id);
  total := total + (b->>'total')::int;
  reasons := reasons || (b->'reasons');

  SELECT behaviour INTO old_behaviour FROM crm.contact_scores WHERE contact_id = c.id;
  INSERT INTO crm.contact_scores (contact_id, tenant_id, score, behaviour, reasons, updated_at)
    VALUES (c.id, c.tenant_id, greatest(0, least(100, total)), (b->>'total')::int, reasons, now())
  ON CONFLICT (contact_id) DO UPDATE SET score = EXCLUDED.score, behaviour = EXCLUDED.behaviour,
    reasons = EXCLUDED.reasons, updated_at = now();

  IF old_behaviour IS DISTINCT FROM (b->>'total')::int THEN
    UPDATE crm.leads SET status = status
     WHERE tenant_id = c.tenant_id AND converted_contact_id = c.id AND status IN ('new', 'working');
  END IF;
END $$;
REVOKE ALL ON FUNCTION crm.contact_rescore(UUID) FROM PUBLIC, anon, authenticated;

-- What the contact page shows. Members only.
CREATE OR REPLACE FUNCTION crm.contact_score(p_tenant UUID, p_contact UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s crm.contact_scores;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contact not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.score_rules WHERE tenant_id = p_tenant) THEN
    RETURN jsonb_build_object('has_rules', false);
  END IF;
  SELECT * INTO s FROM crm.contact_scores WHERE contact_id = p_contact;
  IF NOT FOUND THEN
    PERFORM crm.contact_rescore(p_contact);
    SELECT * INTO s FROM crm.contact_scores WHERE contact_id = p_contact;
  END IF;
  RETURN jsonb_build_object('has_rules', true, 'score', coalesce(s.score, 0), 'reasons', coalesce(s.reasons, '[]'::jsonb),
    'updated_at', s.updated_at);
END $$;
REVOKE ALL ON FUNCTION crm.contact_score(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.contact_score(UUID, UUID) TO authenticated;

-- Triggers. Each one is cheap and never blocks the write it follows.
CREATE OR REPLACE FUNCTION crm.score_contact_trg()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_contact UUID; v_old UUID;
BEGIN
  IF TG_TABLE_NAME = 'contacts' THEN v_contact := NEW.id;
  ELSIF TG_TABLE_NAME = 'track_visitors' THEN v_contact := NEW.contact_id;
  ELSE
    v_contact := NEW.contact_id;
    IF TG_OP = 'UPDATE' THEN v_old := OLD.contact_id; END IF;
  END IF;
  BEGIN
    IF v_contact IS NOT NULL AND EXISTS (SELECT 1 FROM crm.score_rules s WHERE s.tenant_id = NEW.tenant_id) THEN
      PERFORM crm.contact_rescore(v_contact);
    END IF;
    IF v_old IS NOT NULL AND v_old IS DISTINCT FROM v_contact THEN PERFORM crm.contact_rescore(v_old); END IF;
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'contact score skipped: %', SQLERRM;
  END;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION crm.score_contact_trg() FROM PUBLIC, anon, authenticated;

-- A page view counts for the contact its visitor is linked to (if any)
CREATE OR REPLACE FUNCTION crm.score_view_trg()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_contact UUID;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM crm.score_rules s WHERE s.tenant_id = NEW.tenant_id AND s.kind = 'page_visit') THEN RETURN NULL; END IF;
  SELECT contact_id INTO v_contact FROM crm.track_visitors WHERE tenant_id = NEW.tenant_id AND visitor_id = NEW.visitor_id;
  IF v_contact IS NOT NULL THEN
    BEGIN PERFORM crm.contact_rescore(v_contact);
    EXCEPTION WHEN OTHERS THEN RAISE WARNING 'contact score skipped: %', SQLERRM; END;
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION crm.score_view_trg() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS score_page_view ON crm.page_views;
CREATE TRIGGER score_page_view AFTER INSERT ON crm.page_views FOR EACH ROW EXECUTE FUNCTION crm.score_view_trg();
DROP TRIGGER IF EXISTS score_visitor_link ON crm.track_visitors;
CREATE TRIGGER score_visitor_link AFTER INSERT OR UPDATE OF contact_id ON crm.track_visitors
  FOR EACH ROW WHEN (NEW.contact_id IS NOT NULL) EXECUTE FUNCTION crm.score_contact_trg();
DROP TRIGGER IF EXISTS score_form ON crm.web_form_submissions;
CREATE TRIGGER score_form AFTER INSERT OR UPDATE OF contact_id ON crm.web_form_submissions FOR EACH ROW EXECUTE FUNCTION crm.score_contact_trg();
DROP TRIGGER IF EXISTS score_chat ON chat.conversations;
CREATE TRIGGER score_chat AFTER INSERT OR UPDATE OF contact_id ON chat.conversations FOR EACH ROW EXECUTE FUNCTION crm.score_contact_trg();
DROP TRIGGER IF EXISTS score_contact ON crm.contacts;
CREATE TRIGGER score_contact AFTER INSERT OR UPDATE OF email, phone, company_id, job_title, source ON crm.contacts
  FOR EACH ROW EXECUTE FUNCTION crm.score_contact_trg();
DROP TRIGGER IF EXISTS score_activity ON crm.activities;
CREATE TRIGGER score_activity AFTER INSERT OR UPDATE OF contact_id ON crm.activities FOR EACH ROW EXECUTE FUNCTION crm.score_contact_trg();

-- Leads: same as before, plus the behaviour of the contact the lead came from
CREATE OR REPLACE FUNCTION crm.prepare_lead()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  scoring crm.score_rules;
  touches INT := 0;
  earned INT;
  label TEXT;
  total INT := 0;
  reasons JSONB := '[]'::jsonb;
  routed JSONB;
  behaviour JSONB;
BEGIN
  NEW.name := trim(NEW.name);
  NEW.email := nullif(lower(trim(coalesce(NEW.email, ''))), '');
  NEW.phone := nullif(trim(coalesce(NEW.phone, '')), '');
  NEW.company_name := nullif(trim(coalesce(NEW.company_name, '')), '');
  NEW.job_title := nullif(trim(coalesce(NEW.job_title, '')), '');
  NEW.source := nullif(trim(coalesce(NEW.source, '')), '');

  IF NOT crm.trusted() THEN
    IF NEW.status = 'converted' AND (TG_OP = 'INSERT' OR OLD.status <> 'converted') THEN
      RAISE EXCEPTION 'Use Convert to turn a lead into a contact';
    END IF;
    IF TG_OP = 'INSERT' THEN
      NEW.from_form := false;
      NEW.converted_contact_id := NULL;
      NEW.converted_company_id := NULL;
      NEW.converted_deal_id := NULL;
      NEW.converted_at := NULL;
      NEW.engagement_points := 0;
      NEW.engagement_reasons := '[]'::jsonb;
      NEW.handed_off_at := NULL;
    ELSE
      NEW.from_form := OLD.from_form;
      NEW.converted_contact_id := OLD.converted_contact_id;
      NEW.converted_company_id := OLD.converted_company_id;
      NEW.converted_deal_id := OLD.converted_deal_id;
      NEW.converted_at := OLD.converted_at;
      NEW.engagement_points := OLD.engagement_points;
      NEW.engagement_reasons := OLD.engagement_reasons;
      NEW.handed_off_at := OLD.handed_off_at;
    END IF;
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.status = 'converted' AND NEW.status <> 'converted' THEN
    RAISE EXCEPTION 'This lead has already been converted';
  END IF;
  IF NEW.status <> 'disqualified' THEN
    NEW.disqualified_reason := NULL;
  END IF;

  IF NEW.territory_id IS NOT NULL AND NEW.territory_id IS DISTINCT FROM (CASE WHEN TG_OP = 'UPDATE' THEN OLD.territory_id END)
     AND NOT EXISTS (SELECT 1 FROM crm.territories t WHERE t.id = NEW.territory_id AND t.tenant_id = NEW.tenant_id) THEN
    RAISE EXCEPTION 'Territory not found';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.territory_id IS NULL OR NEW.owner_id IS NULL THEN
      routed := crm.route_facts(NEW.tenant_id, crm.lead_facts(NEW), NEW.territory_id, NEW.owner_id IS NULL);
      NEW.territory_id := (routed->>'territory_id')::uuid;
      NEW.owner_id := coalesce(NEW.owner_id, (routed->>'owner_id')::uuid);
    END IF;
    IF NOT coalesce((routed->>'queue')::boolean, false) THEN
      NEW.owner_id := coalesce(NEW.owner_id, crm.next_owner(NEW.tenant_id), auth.uid());
    END IF;
  ELSE
    SELECT count(*) INTO touches FROM crm.activities a WHERE a.lead_id = NEW.id AND a.automation_id IS NULL;
  END IF;

  FOR scoring IN SELECT * FROM crm.score_rules r WHERE r.tenant_id = NEW.tenant_id AND r.kind NOT IN ('page_visit', 'form_submit', 'chat') LOOP
    earned := 0;
    IF scoring.kind = 'email' AND NEW.email IS NOT NULL THEN
      earned := scoring.points;
      label := 'Has an email';
    ELSIF scoring.kind = 'phone' AND NEW.phone IS NOT NULL THEN
      earned := scoring.points;
      label := 'Has a phone number';
    ELSIF scoring.kind = 'company' AND NEW.company_name IS NOT NULL THEN
      earned := scoring.points;
      label := 'Has a company';
    ELSIF scoring.kind = 'title_contains' AND position(lower(scoring.match) IN lower(coalesce(NEW.job_title, ''))) > 0 THEN
      earned := scoring.points;
      label := 'Job title has ' || scoring.match;
    ELSIF scoring.kind = 'source_is' AND lower(scoring.match) = lower(coalesce(NEW.source, '')) THEN
      earned := scoring.points;
      label := 'Came from ' || scoring.match;
    ELSIF scoring.kind = 'activity' AND touches > 0 THEN
      earned := scoring.points * least(touches, 5);
      label := least(touches, 5) || ' logged on the timeline';
    END IF;
    IF earned <> 0 THEN
      total := total + earned;
      reasons := reasons || jsonb_build_object('label', label, 'points', earned);
    END IF;
  END LOOP;

  -- 8457: website visits, forms and chats of the contact this lead came from
  IF NEW.converted_contact_id IS NOT NULL THEN
    BEGIN
      behaviour := crm.behaviour_points(NEW.tenant_id, NEW.converted_contact_id);
      total := total + (behaviour->>'total')::int;
      reasons := reasons || (behaviour->'reasons');
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'lead behaviour score skipped: %', SQLERRM;
    END;
  END IF;

  IF coalesce(NEW.engagement_points, 0) <> 0 THEN
    total := total + NEW.engagement_points;
    reasons := reasons || coalesce(NEW.engagement_reasons, '[]'::jsonb);
  END IF;

  NEW.score := greatest(0, least(100, total));
  NEW.score_reasons := reasons;
  NEW.updated_at := now();
  RETURN NEW;
END;
$function$;

-- Settings: page_visit needs words to match; saving rescores contacts too
CREATE OR REPLACE FUNCTION crm.save_lead_settings(p_tenant uuid, p_settings jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  chosen UUID[];
  item JSONB;
  c RECORD;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('crm.save_lead_settings', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);

  SELECT coalesce(array_agg(value::uuid), '{}') INTO chosen FROM jsonb_array_elements_text(coalesce(p_settings->'assignees', '[]'::jsonb));
  IF p_settings->>'assign_mode' NOT IN ('creator', 'round_robin') THEN
    RAISE EXCEPTION 'Choose how leads are assigned';
  END IF;
  IF p_settings->>'assign_mode' = 'round_robin' AND cardinality(chosen) = 0 THEN
    RAISE EXCEPTION 'Choose who takes turns';
  END IF;
  IF EXISTS (
    SELECT 1 FROM unnest(chosen) person
    WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = person AND m.role <> 'viewer')
  ) THEN
    RAISE EXCEPTION 'That person is not on the team';
  END IF;
  IF length(trim(coalesce(p_settings->>'form_source', ''))) = 0 OR length(p_settings->>'form_source') > 100 THEN
    RAISE EXCEPTION 'Enter the source for form leads';
  END IF;
  IF length(trim(coalesce(p_settings->>'form_thanks', ''))) = 0 OR length(p_settings->>'form_thanks') > 500 THEN
    RAISE EXCEPTION 'Enter the thank you message';
  END IF;
  IF coalesce(jsonb_typeof(p_settings->'rules'), '') <> 'array' OR jsonb_array_length(p_settings->'rules') > 50 THEN
    RAISE EXCEPTION 'Scoring rules are not valid';
  END IF;

  UPDATE crm.lead_settings
    SET assign_mode = p_settings->>'assign_mode',
      assignees = chosen,
      form_enabled = coalesce((p_settings->>'form_enabled')::boolean, false),
      form_source = trim(p_settings->>'form_source'),
      form_thanks = trim(p_settings->>'form_thanks')
    WHERE tenant_id = p_tenant;

  DELETE FROM crm.score_rules WHERE tenant_id = p_tenant;
  FOR item IN SELECT value FROM jsonb_array_elements(p_settings->'rules') LOOP
    IF item->>'kind' IN ('title_contains', 'source_is', 'page_visit') AND length(trim(coalesce(item->>'match', ''))) = 0 THEN
      RAISE EXCEPTION 'Every text rule needs words to match';
    END IF;
    IF length(coalesce(item->>'match', '')) > 200 THEN
      RAISE EXCEPTION 'Words to match must be 200 characters or fewer';
    END IF;
    INSERT INTO crm.score_rules (tenant_id, kind, match, points)
      VALUES (p_tenant, item->>'kind', CASE WHEN item->>'kind' IN ('title_contains', 'source_is', 'page_visit') THEN trim(item->>'match') END, (item->>'points')::int);
  END LOOP;

  UPDATE crm.leads SET status = status WHERE tenant_id = p_tenant AND status IN ('new', 'working');
  -- Contacts: rescore the most recent 2,000 now; the rest are scored the next time they change or are opened
  DELETE FROM crm.contact_scores WHERE tenant_id = p_tenant;
  FOR c IN SELECT id FROM crm.contacts WHERE tenant_id = p_tenant ORDER BY updated_at DESC NULLS LAST LIMIT 2000 LOOP
    PERFORM crm.contact_rescore(c.id);
  END LOOP;
END;
$function$;

-- First scores for contacts of companies that already have rules (live had 69 contacts when written)
DO $$
DECLARE c RECORD;
BEGIN
  FOR c IN SELECT k.id FROM crm.contacts k WHERE EXISTS (SELECT 1 FROM crm.score_rules s WHERE s.tenant_id = k.tenant_id) LIMIT 5000 LOOP
    PERFORM crm.contact_rescore(c.id);
  END LOOP;
END $$;
