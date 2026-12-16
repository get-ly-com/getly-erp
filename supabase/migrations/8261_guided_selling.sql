-- 8261 Guided selling: a short list of questions a seller asks the customer, and rules that turn the answers into
-- recommended items for a quote. Each rule says "when the answer to <question> is <answer>, add <points> to <item>,
-- because <reason>". Items are ranked by their points; every recommendation lists the rules that gave it points (the
-- Why?). Negative points push an item down or out. The seller picks items and starts a normal draft quote with them.
-- Rules only, no AI. Owners and admins set up questions and rules; every member can use the guide.
--   crm.guide_get(p_tenant)                                         questions, rules and items to pick from
--   crm.guide_question_save(p_tenant, p_id, p_question, p_answers, p_position)
--   crm.guide_question_delete(p_tenant, p_id)
--   crm.guide_rule_save(p_tenant, p_question, p_answer, p_item, p_points, p_reason)
--   crm.guide_rule_delete(p_tenant, p_id)
--   crm.guide_recommend(p_tenant, p_answers jsonb {question_id: answer})
-- Undo: supabase/rollback/8261_guided_selling_down.sql

CREATE TABLE IF NOT EXISTS crm.guide_questions (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id  uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  position   int NOT NULL DEFAULT 100,
  question   text NOT NULL CHECK (length(btrim(question)) BETWEEN 1 AND 200),
  answers    text[] NOT NULL CHECK (cardinality(answers) BETWEEN 2 AND 12),
  created_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid
);
CREATE INDEX IF NOT EXISTS idx_crm_guide_questions_tenant ON crm.guide_questions (tenant_id, position);

CREATE TABLE IF NOT EXISTS crm.guide_rules (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  question_id uuid NOT NULL REFERENCES crm.guide_questions(id) ON DELETE CASCADE,
  answer      text NOT NULL CHECK (length(btrim(answer)) BETWEEN 1 AND 100),
  item_id     uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  points      int NOT NULL CHECK (points BETWEEN -100 AND 100 AND points <> 0),
  reason      text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 200),
  created_at  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (question_id, answer, item_id)
);
CREATE INDEX IF NOT EXISTS idx_crm_guide_rules_tenant ON crm.guide_rules (tenant_id, question_id);

ALTER TABLE crm.guide_questions ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.guide_rules ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON crm.guide_questions, crm.guide_rules FROM PUBLIC, anon, authenticated;
DROP POLICY IF EXISTS guide_questions_read ON crm.guide_questions;
CREATE POLICY guide_questions_read ON crm.guide_questions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT m.tenant_id FROM public.tenant_members m WHERE m.user_id = auth.uid()));
DROP POLICY IF EXISTS guide_rules_read ON crm.guide_rules;
CREATE POLICY guide_rules_read ON crm.guide_rules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT m.tenant_id FROM public.tenant_members m WHERE m.user_id = auth.uid()));

CREATE OR REPLACE FUNCTION crm._guide_member(p_tenant uuid, p_admin boolean)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()
                  AND (NOT p_admin OR m.role IN ('owner', 'admin'))) THEN
    RAISE EXCEPTION '%', CASE WHEN p_admin THEN 'Only owners and admins can change the selling guide' ELSE 'Not found' END;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION crm.guide_get(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM crm._guide_member(p_tenant, false);
  RETURN jsonb_build_object(
    'can_edit', EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')),
    'questions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', q.id, 'position', q.position, 'question', q.question, 'answers', to_jsonb(q.answers),
        'rules', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'answer', r.answer, 'item_id', r.item_id, 'item', i.name,
                   'points', r.points, 'reason', r.reason) ORDER BY r.answer, r.points DESC)
                FROM crm.guide_rules r LEFT JOIN inventory.items i ON i.id = r.item_id
               WHERE r.question_id = q.id AND r.tenant_id = p_tenant), '[]'::jsonb))
        ORDER BY q.position, q.created_at)
      FROM crm.guide_questions q WHERE q.tenant_id = p_tenant), '[]'::jsonb),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'price', x.price) ORDER BY x.name)
      FROM (SELECT i.id, i.name, i.price FROM inventory.items i WHERE i.tenant_id = p_tenant ORDER BY i.name LIMIT 1000) x), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION crm.guide_question_save(p_tenant uuid, p_id uuid, p_question text, p_answers text[], p_position int DEFAULT 100)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_answers text[]; v_id uuid;
BEGIN
  PERFORM crm._guide_member(p_tenant, true);
  SELECT coalesce(array_agg(DISTINCT left(btrim(a), 100)), '{}') INTO v_answers FROM unnest(coalesce(p_answers, '{}')) a WHERE btrim(a) <> '';
  IF coalesce(btrim(p_question), '') = '' THEN RAISE EXCEPTION 'Write the question'; END IF;
  IF cardinality(v_answers) < 2 OR cardinality(v_answers) > 12 THEN RAISE EXCEPTION 'Give between 2 and 12 different answers'; END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM crm.guide_questions WHERE tenant_id = p_tenant) >= 50 THEN RAISE EXCEPTION 'A guide can have at most 50 questions'; END IF;
    INSERT INTO crm.guide_questions (tenant_id, position, question, answers, created_by)
    VALUES (p_tenant, coalesce(p_position, 100), left(btrim(p_question), 200), v_answers, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE crm.guide_questions SET question = left(btrim(p_question), 200), answers = v_answers, position = coalesce(p_position, position)
     WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Question not found'; END IF;
    -- rules for answers that were removed no longer apply
    DELETE FROM crm.guide_rules WHERE question_id = v_id AND tenant_id = p_tenant AND NOT (answer = ANY (v_answers));
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION crm.guide_question_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM crm._guide_member(p_tenant, true);
  DELETE FROM crm.guide_questions WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Question not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION crm.guide_rule_save(p_tenant uuid, p_question uuid, p_answer text, p_item uuid, p_points int, p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM crm._guide_member(p_tenant, true);
  IF NOT EXISTS (SELECT 1 FROM crm.guide_questions q WHERE q.id = p_question AND q.tenant_id = p_tenant AND btrim(p_answer) = ANY (q.answers)) THEN
    RAISE EXCEPTION 'Pick one of the question''s answers';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.items i WHERE i.id = p_item AND i.tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF p_points IS NULL OR p_points = 0 OR p_points NOT BETWEEN -100 AND 100 THEN RAISE EXCEPTION 'Points must be between -100 and 100, not 0'; END IF;
  IF coalesce(btrim(p_reason), '') = '' THEN RAISE EXCEPTION 'Say why, so sellers can explain it to the customer'; END IF;
  IF (SELECT count(*) FROM crm.guide_rules WHERE tenant_id = p_tenant) >= 2000 THEN RAISE EXCEPTION 'A guide can have at most 2000 rules'; END IF;
  INSERT INTO crm.guide_rules (tenant_id, question_id, answer, item_id, points, reason)
  VALUES (p_tenant, p_question, btrim(p_answer), p_item, p_points, left(btrim(p_reason), 200))
  ON CONFLICT (question_id, answer, item_id) DO UPDATE SET points = excluded.points, reason = excluded.reason
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION crm.guide_rule_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM crm._guide_member(p_tenant, true);
  DELETE FROM crm.guide_rules WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
END $$;

-- p_answers: {"<question id>": "<answer>"}. Items with a total above zero, best first, each with its reasons.
CREATE OR REPLACE FUNCTION crm.guide_recommend(p_tenant uuid, p_answers jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_rows jsonb;
BEGIN
  PERFORM crm._guide_member(p_tenant, false);
  IF p_answers IS NULL OR jsonb_typeof(p_answers) <> 'object' THEN RAISE EXCEPTION 'Answer at least one question'; END IF;
  WITH a AS (
    SELECT q.id AS question_id, q.question, e.value AS answer
      FROM jsonb_each_text(p_answers) e
      JOIN crm.guide_questions q ON q.tenant_id = p_tenant AND q.id::text = e.key AND e.value = ANY (q.answers)
  ), hits AS (
    SELECT r.item_id, r.points, a.question, a.answer, r.reason
      FROM a JOIN crm.guide_rules r ON r.question_id = a.question_id AND r.answer = a.answer AND r.tenant_id = p_tenant
  ), s AS (
    SELECT h.item_id, sum(h.points) AS score,
           jsonb_agg(jsonb_build_object('question', h.question, 'answer', h.answer, 'points', h.points, 'reason', h.reason)
                     ORDER BY abs(h.points) DESC) AS why
      FROM hits h GROUP BY h.item_id
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', s.item_id, 'name', i.name, 'price', i.price, 'score', s.score, 'why', s.why)
                            ORDER BY s.score DESC, i.name), '[]'::jsonb)
    INTO v_rows
    FROM s JOIN inventory.items i ON i.id = s.item_id AND i.tenant_id = p_tenant
   WHERE s.score > 0;
  RETURN jsonb_build_object('answered', (SELECT count(*) FROM jsonb_each_text(p_answers)), 'items', v_rows);
END $$;

REVOKE ALL ON FUNCTION crm._guide_member(uuid, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION crm.guide_get(uuid), crm.guide_question_save(uuid, uuid, text, text[], int), crm.guide_question_delete(uuid, uuid),
  crm.guide_rule_save(uuid, uuid, text, uuid, int, text), crm.guide_rule_delete(uuid, uuid), crm.guide_recommend(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.guide_get(uuid), crm.guide_question_save(uuid, uuid, text, text[], int), crm.guide_question_delete(uuid, uuid),
  crm.guide_rule_save(uuid, uuid, text, uuid, int, text), crm.guide_rule_delete(uuid, uuid), crm.guide_recommend(uuid, jsonb) TO authenticated;
