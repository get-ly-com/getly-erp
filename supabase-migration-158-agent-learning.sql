-- 158: Self-learning agents.
-- The agents learn from three things, every day:
--   1. Edits: items a person keeps skipping, and suppliers a person keeps switching to.
--   2. Reasons: a one-tap "why" when a proposal is turned down.
--   3. Results: whether the action worked (a reminder got the invoice paid).
-- Lessons start as "learning" and only change proposals once they are "active" (seen enough
-- times). Counter-evidence weakens them. A person can switch any lesson off or pin it on.
-- Nothing here widens what an agent may do; it only makes its proposals closer to what people approve.

CREATE TABLE IF NOT EXISTS planning.agent_lessons (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  agent TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('skip', 'prefer_vendor', 'reason', 'ineffective')),
  subject_key TEXT NOT NULL,
  subject_label TEXT,
  value TEXT,
  value_label TEXT,
  hits INT NOT NULL DEFAULT 0,
  applied INT NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'learning' CHECK (status IN ('learning', 'active', 'pinned', 'off')),
  first_seen TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, agent, kind, subject_key)
);
ALTER TABLE planning.agent_lessons ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS planning.agent_outcomes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  proposal_id UUID NOT NULL REFERENCES planning.agent_proposals(id) ON DELETE CASCADE,
  agent TEXT NOT NULL,
  item_key TEXT NOT NULL,
  subject_key TEXT,
  subject_label TEXT,
  outcome TEXT NOT NULL CHECK (outcome IN ('worked', 'no_result')),
  days INT,
  measured_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (proposal_id, item_key)
);
ALTER TABLE planning.agent_outcomes ENABLE ROW LEVEL SECURITY;

ALTER TABLE planning.agent_proposals ADD COLUMN IF NOT EXISTS reject_reason TEXT;
ALTER TABLE planning.agent_proposals ADD COLUMN IF NOT EXISTS learned JSONB;

-- What an item is "about": the customer for reminders, the stock item for reorders
CREATE OR REPLACE FUNCTION planning.lesson_subject(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent
    WHEN 'collections' THEN coalesce(nullif(it->>'customer_id', ''), 'name:' || lower(it->>'customer'))
    WHEN 'purchasing' THEN it->>'item_id'
    ELSE NULL END
$$;
CREATE OR REPLACE FUNCTION planning.lesson_label(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent WHEN 'collections' THEN it->>'customer' WHEN 'purchasing' THEN coalesce(it->>'name', it->>'sku') ELSE NULL END
$$;

CREATE OR REPLACE FUNCTION planning.lesson_bump(p_tenant UUID, p_agent TEXT, p_kind TEXT, p_key TEXT, p_label TEXT,
  p_delta INT, p_value TEXT DEFAULT NULL, p_value_label TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE need INT := CASE p_kind WHEN 'skip' THEN 3 WHEN 'prefer_vendor' THEN 2 WHEN 'ineffective' THEN 3 ELSE 999 END;
BEGIN
  IF p_key IS NULL THEN RETURN; END IF;
  IF p_delta < 0 AND NOT EXISTS (SELECT 1 FROM planning.agent_lessons WHERE tenant_id = p_tenant AND agent = p_agent AND kind = p_kind AND subject_key = p_key) THEN
    RETURN;
  END IF;
  INSERT INTO planning.agent_lessons AS l (tenant_id, agent, kind, subject_key, subject_label, value, value_label, hits)
    VALUES (p_tenant, p_agent, p_kind, p_key, p_label, p_value, p_value_label, greatest(p_delta, 0))
  ON CONFLICT (tenant_id, agent, kind, subject_key) DO UPDATE SET
    -- A different supplier choice restarts the count for that item
    hits = CASE WHEN p_kind = 'prefer_vendor' AND l.value IS DISTINCT FROM excluded.value THEN 1 ELSE greatest(l.hits + p_delta, 0) END,
    value = coalesce(excluded.value, l.value), value_label = coalesce(excluded.value_label, l.value_label),
    subject_label = coalesce(excluded.subject_label, l.subject_label), last_seen = now();
  UPDATE planning.agent_lessons SET status = CASE
      WHEN status IN ('pinned', 'off') THEN status
      WHEN hits >= need THEN 'active' ELSE 'learning' END
    WHERE tenant_id = p_tenant AND agent = p_agent AND kind = p_kind AND subject_key = p_key;
END $$;

-- 1. Learn from each decision
CREATE OR REPLACE FUNCTION planning.learn_from_decision()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE it JSONB; k TEXT;
BEGIN
  IF OLD.status <> 'pending' OR NEW.status NOT IN ('approved', 'rejected') OR NEW.agent NOT IN ('collections', 'purchasing') THEN RETURN NEW; END IF;
  IF NEW.status = 'approved' AND NOT NEW.auto THEN
    FOR it IN SELECT x FROM jsonb_array_elements(NEW.items) x LOOP
      k := planning.lesson_subject(NEW.agent, it);
      IF it->>'key' = ANY(coalesce(NEW.skipped, '{}')) THEN
        PERFORM planning.lesson_bump(NEW.tenant_id, NEW.agent, 'skip', k, planning.lesson_label(NEW.agent, it), 1);
      ELSE
        -- Approved this time: evidence against "always skip"
        PERFORM planning.lesson_bump(NEW.tenant_id, NEW.agent, 'skip', k, NULL, -1);
      END IF;
    END LOOP;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS agent_learn_decision ON planning.agent_proposals;
CREATE TRIGGER agent_learn_decision AFTER UPDATE OF status ON planning.agent_proposals
  FOR EACH ROW EXECUTE FUNCTION planning.learn_from_decision();

-- Learn supplier switches made on a pending reorder
CREATE OR REPLACE FUNCTION planning.learn_vendor_switch()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE n JSONB; o JSONB;
BEGIN
  IF NEW.agent <> 'purchasing' OR NEW.status <> 'pending' THEN RETURN NEW; END IF;
  FOR n IN SELECT x FROM jsonb_array_elements(NEW.items) x LOOP
    SELECT x INTO o FROM jsonb_array_elements(OLD.items) x WHERE x->>'key' = n->>'key';
    IF o IS NOT NULL AND n->>'vendor_id' IS NOT NULL AND n->>'vendor_id' IS DISTINCT FROM o->>'vendor_id' THEN
      PERFORM planning.lesson_bump(NEW.tenant_id, 'purchasing', 'prefer_vendor', n->>'item_id', coalesce(n->>'name', n->>'sku'), 1,
        n->>'vendor_id', n->>'vendor');
    END IF;
  END LOOP;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS agent_learn_vendor ON planning.agent_proposals;
CREATE TRIGGER agent_learn_vendor AFTER UPDATE OF items ON planning.agent_proposals
  FOR EACH ROW EXECUTE FUNCTION planning.learn_vendor_switch();

-- 2. Use what it learned on every new proposal
CREATE OR REPLACE FUNCTION planning.apply_lessons()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE it JSONB; k TEXT; kept JSONB := '[]'::jsonb; left_out JSONB := '[]'::jsonb; switched JSONB := '[]'::jsonb;
  pv planning.agent_lessons; vname TEXT; tot NUMERIC := 0;
BEGIN
  IF NEW.agent NOT IN ('collections', 'purchasing') OR NEW.status <> 'pending' THEN RETURN NEW; END IF;
  FOR it IN SELECT x FROM jsonb_array_elements(NEW.items) x LOOP
    k := planning.lesson_subject(NEW.agent, it);
    IF EXISTS (SELECT 1 FROM planning.agent_lessons WHERE tenant_id = NEW.tenant_id AND agent = NEW.agent AND kind = 'skip'
               AND subject_key = k AND status IN ('active', 'pinned')) THEN
      left_out := left_out || jsonb_build_object('key', it->>'key', 'label', planning.lesson_label(NEW.agent, it));
      UPDATE planning.agent_lessons SET applied = applied + 1 WHERE tenant_id = NEW.tenant_id AND agent = NEW.agent AND kind = 'skip' AND subject_key = k;
      CONTINUE;
    END IF;
    IF NEW.agent = 'purchasing' THEN
      SELECT * INTO pv FROM planning.agent_lessons WHERE tenant_id = NEW.tenant_id AND agent = 'purchasing' AND kind = 'prefer_vendor'
        AND subject_key = it->>'item_id' AND status IN ('active', 'pinned');
      IF FOUND AND pv.value IS DISTINCT FROM it->>'vendor_id' THEN
        SELECT name INTO vname FROM accounting.vendors WHERE id = pv.value::uuid AND tenant_id = NEW.tenant_id AND coalesce(is_active, true);
        IF vname IS NOT NULL THEN
          switched := switched || jsonb_build_object('label', coalesce(it->>'name', it->>'sku'), 'from', it->>'vendor', 'to', vname);
          it := it || jsonb_build_object('vendor_id', pv.value, 'vendor', vname, 'warning', NULL, 'learned', 'Supplier you usually pick');
          UPDATE planning.agent_lessons SET applied = applied + 1 WHERE id = pv.id;
        END IF;
      END IF;
      IF it->>'vendor_id' IS NOT NULL THEN tot := tot + coalesce((it->>'amount')::numeric, 0); END IF;
    ELSE
      tot := tot + coalesce((it->>'base_amount')::numeric, (it->>'amount')::numeric, 0);
    END IF;
    kept := kept || it;
  END LOOP;
  IF jsonb_array_length(left_out) > 0 OR jsonb_array_length(switched) > 0 THEN
    NEW.items := kept;
    NEW.total := tot;
    NEW.learned := jsonb_build_object('left_out', left_out, 'switched', switched);
    NEW.summary := NEW.summary || ' Learned from your past decisions: '
      || CASE WHEN jsonb_array_length(left_out) > 0 THEN jsonb_array_length(left_out) || ' left out that you always skip' ELSE '' END
      || CASE WHEN jsonb_array_length(left_out) > 0 AND jsonb_array_length(switched) > 0 THEN ', ' ELSE '' END
      || CASE WHEN jsonb_array_length(switched) > 0 THEN jsonb_array_length(switched) || ' switched to the supplier you usually pick' ELSE '' END || '.';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS agent_apply_lessons ON planning.agent_proposals;
CREATE TRIGGER agent_apply_lessons BEFORE INSERT ON planning.agent_proposals
  FOR EACH ROW EXECUTE FUNCTION planning.apply_lessons();

-- 3. One-tap reason when turning a proposal down
CREATE OR REPLACE FUNCTION planning.set_reject_reason(p_tenant UUID, p_proposal UUID, p_reason TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE p planning.agent_proposals;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_reason NOT IN ('wrong_timing', 'wrong_amount', 'wrong_items', 'not_needed', 'other') THEN RAISE EXCEPTION 'Unknown reason'; END IF;
  UPDATE planning.agent_proposals SET reject_reason = p_reason WHERE id = p_proposal AND tenant_id = p_tenant AND status = 'rejected'
    RETURNING * INTO p;
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a turned-down proposal can have a reason'; END IF;
  PERFORM planning.lesson_bump(p_tenant, p.agent, 'reason', p_reason, NULL, 1);
  PERFORM planning.audit(p_tenant, p_proposal, p.agent, 'reason', jsonb_build_object('reason', p_reason));
  RETURN json_build_object('ok', true);
END $$;

-- 4. Measure results: did the reminder get the invoice paid?
CREATE OR REPLACE FUNCTION planning.measure_outcomes()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r RECORD; n INT := 0; k TEXT;
BEGIN
  FOR r IN
    SELECT p.id, p.tenant_id, p.executed_at, x AS it
    FROM planning.agent_proposals p CROSS JOIN LATERAL jsonb_array_elements(p.items) x
    WHERE p.agent = 'collections' AND p.status = 'done' AND p.executed_at < now() - interval '3 days'
      AND p.executed_at > now() - interval '120 days'
      AND NOT (x->>'key' = ANY(coalesce(p.skipped, '{}')))
      AND NOT EXISTS (SELECT 1 FROM planning.agent_outcomes o WHERE o.proposal_id = p.id AND o.item_key = x->>'key')
  LOOP
    k := planning.lesson_subject('collections', r.it);
    IF EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = (r.it->>'invoice_id')::uuid
               AND (i.status = 'paid' OR i.amount - i.amount_paid - i.amount_credited <= 0)) THEN
      INSERT INTO planning.agent_outcomes (tenant_id, proposal_id, agent, item_key, subject_key, subject_label, outcome, days)
        VALUES (r.tenant_id, r.id, 'collections', r.it->>'key', k, r.it->>'customer', 'worked', (current_date - r.executed_at::date));
      PERFORM planning.lesson_bump(r.tenant_id, 'collections', 'ineffective', k, NULL, -1);
      n := n + 1;
    ELSIF r.executed_at < now() - interval '14 days' THEN
      INSERT INTO planning.agent_outcomes (tenant_id, proposal_id, agent, item_key, subject_key, subject_label, outcome, days)
        VALUES (r.tenant_id, r.id, 'collections', r.it->>'key', k, r.it->>'customer', 'no_result', 14);
      -- Reminders keep failing for this customer: suggest a call instead
      PERFORM planning.lesson_bump(r.tenant_id, 'collections', 'ineffective', k, r.it->>'customer', 1);
      n := n + 1;
    END IF;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION planning.measure_outcomes() FROM PUBLIC, anon, authenticated;

-- What the agents learned, for the Autopilot page
CREATE OR REPLACE FUNCTION planning.agent_learning(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM planning.role_in(p_tenant);
  RETURN json_build_object(
    'lessons', coalesce((SELECT json_agg(l ORDER BY l.status = 'off', l.last_seen DESC) FROM (
      SELECT id, agent, kind, subject_key, subject_label, value_label, hits, applied, status, first_seen, last_seen
      FROM planning.agent_lessons WHERE tenant_id = p_tenant AND (kind <> 'reason') ORDER BY last_seen DESC LIMIT 200) l), '[]'::json),
    'reasons', coalesce((SELECT json_object_agg(subject_key, hits) FROM planning.agent_lessons WHERE tenant_id = p_tenant AND kind = 'reason'), '{}'::json),
    'outcomes', coalesce((SELECT json_agg(o) FROM (
      SELECT agent, count(*) FILTER (WHERE outcome = 'worked') AS worked, count(*) AS measured,
        round(avg(days) FILTER (WHERE outcome = 'worked'), 1) AS avg_days
      FROM planning.agent_outcomes WHERE tenant_id = p_tenant AND measured_at > now() - interval '90 days' GROUP BY agent) o), '[]'::json),
    'weekly', coalesce((SELECT json_agg(w ORDER BY w.week) FROM (
      SELECT date_trunc('week', measured_at)::date AS week, count(*) FILTER (WHERE outcome = 'worked') AS worked, count(*) AS measured
      FROM planning.agent_outcomes WHERE tenant_id = p_tenant AND measured_at > now() - interval '84 days' GROUP BY 1) w), '[]'::json)
  );
END $$;

CREATE OR REPLACE FUNCTION planning.set_lesson(p_tenant UUID, p_lesson UUID, p_status TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE l planning.agent_lessons;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_status NOT IN ('pinned', 'off', 'learning') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE planning.agent_lessons SET status = p_status, hits = CASE WHEN p_status = 'learning' THEN 0 ELSE hits END
    WHERE id = p_lesson AND tenant_id = p_tenant RETURNING * INTO l;
  IF NOT FOUND THEN RAISE EXCEPTION 'Lesson not found'; END IF;
  PERFORM planning.audit(p_tenant, NULL, l.agent, 'lesson', jsonb_build_object('lesson', l.kind, 'subject', l.subject_label, 'status', p_status));
  RETURN json_build_object('ok', true);
END $$;

REVOKE ALL ON FUNCTION planning.lesson_bump(UUID, TEXT, TEXT, TEXT, TEXT, INT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION planning.agent_learning(UUID), planning.set_lesson(UUID, UUID, TEXT), planning.set_reject_reason(UUID, UUID, TEXT) TO authenticated;

-- Measure results each morning, just before the agents run
SELECT cron.unschedule('planning-agents-learn') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'planning-agents-learn');
SELECT cron.schedule('planning-agents-learn', '5 6 * * *', $$SELECT planning.measure_outcomes()$$);
