-- 6971: product questions and answers, "helpful" votes on reviews, exact star counts.
-- Shoppers ask a question on a product page; the shop answers it and it shows under the product.
-- Shoppers can mark a review helpful (one vote per browser). The star breakdown now counts every
-- published review, not only the 30 newest the shop page loads.

-- ---------------------------------------------------------------- tables

CREATE TABLE IF NOT EXISTS commerce.product_questions (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id     uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  question    text NOT NULL CHECK (char_length(question) BETWEEN 10 AND 500),
  asker_name  text CHECK (char_length(asker_name) <= 80),
  email       text CHECK (char_length(email) <= 254),
  status      text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'published', 'hidden')),
  answer      text CHECK (char_length(answer) <= 1500),
  answered_by uuid,
  answered_at timestamptz,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS product_questions_shop ON commerce.product_questions (tenant_id, item_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS product_questions_recent ON commerce.product_questions (tenant_id, created_at DESC);

ALTER TABLE commerce.reviews ADD COLUMN IF NOT EXISTS helpful integer NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS commerce.review_votes (
  tenant_id  uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  review_id  uuid NOT NULL REFERENCES commerce.reviews(id) ON DELETE CASCADE,
  voter      text NOT NULL CHECK (voter ~ '^[A-Za-z0-9-]{16,64}$'),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (review_id, voter)
);
CREATE INDEX IF NOT EXISTS review_votes_recent ON commerce.review_votes (tenant_id, created_at DESC);

ALTER TABLE commerce.product_questions ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.review_votes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.product_questions, commerce.review_votes FROM anon, authenticated;
GRANT SELECT ON commerce.product_questions TO authenticated;

DROP POLICY IF EXISTS tenant_rows ON commerce.product_questions;
CREATE POLICY tenant_rows ON commerce.product_questions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('commerce.view')));

-- ---------------------------------------------------------------- shop side (no sign-in)

-- A product id the shop sells online (a variant counts as its parent product).
CREATE OR REPLACE FUNCTION commerce.qa_shop_item(p_tenant uuid, p_item uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT p.item_id FROM commerce.products p
  WHERE p.tenant_id = p_tenant AND p.online AND p.item_id IN (p_item, commerce.review_item(p_item))
  ORDER BY p.item_id = p_item DESC LIMIT 1
$$;
REVOKE ALL ON FUNCTION commerce.qa_shop_item(uuid, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION commerce.shop_ask_question(p_slug text, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings := commerce.sf_shop(p_slug);
  v_item uuid; v_q text; v_name text; v_email text;
BEGIN
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' OR coalesce(btrim(p_data->>'website'), '') <> '' THEN
    RAISE EXCEPTION 'Something went wrong. Please try again.';
  END IF;
  v_item := commerce.qa_shop_item(s.tenant_id, commerce.sf_uuid(p_data->>'item_id'));
  IF v_item IS NULL THEN RAISE EXCEPTION 'This product is no longer sold here'; END IF;
  v_q := btrim(regexp_replace(coalesce(p_data->>'question', ''), '\s+', ' ', 'g'));
  IF char_length(v_q) < 10 THEN RAISE EXCEPTION 'Write your question in a few more words'; END IF;
  IF char_length(v_q) > 500 THEN RAISE EXCEPTION 'Keep your question under 500 characters'; END IF;
  v_name := nullif(left(btrim(coalesce(p_data->>'name', '')), 80), '');
  v_email := nullif(lower(btrim(coalesce(p_data->>'email', ''))), '');
  IF v_email IS NOT NULL AND (char_length(v_email) > 254 OR v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') THEN
    RAISE EXCEPTION 'Enter a valid email address, or leave it empty';
  END IF;
  IF (SELECT count(*) FROM commerce.product_questions WHERE tenant_id = s.tenant_id AND created_at > now() - interval '1 hour') >= 100
     OR (v_email IS NOT NULL AND (SELECT count(*) FROM commerce.product_questions
           WHERE tenant_id = s.tenant_id AND lower(email) = v_email AND created_at > now() - interval '1 day') >= 5) THEN
    RAISE EXCEPTION 'Lots of questions have come in. Please try again later.';
  END IF;
  INSERT INTO commerce.product_questions (tenant_id, item_id, question, asker_name, email)
  VALUES (s.tenant_id, v_item, v_q, v_name, v_email);
  RETURN json_build_object('ok', true);
END $$;

CREATE OR REPLACE FUNCTION commerce.shop_questions(p_slug text, p_item uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings := commerce.sf_shop(p_slug); v_item uuid;
BEGIN
  v_item := commerce.qa_shop_item(s.tenant_id, p_item);
  IF v_item IS NULL THEN RETURN '[]'::json; END IF;
  RETURN coalesce((SELECT json_agg(json_build_object('id', q.id, 'question', q.question, 'answer', q.answer,
      'asker', coalesce(split_part(btrim(q.asker_name), ' ', 1), ''), 'asked_at', q.created_at, 'answered_at', q.answered_at)
      ORDER BY q.answered_at DESC NULLS LAST)
    FROM (SELECT * FROM commerce.product_questions WHERE tenant_id = s.tenant_id AND item_id = v_item
          AND status = 'published' AND answer IS NOT NULL ORDER BY answered_at DESC LIMIT 50) q), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION commerce.shop_review_helpful(p_slug text, p_review uuid, p_voter text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings := commerce.sf_shop(p_slug); v_n integer;
BEGIN
  IF coalesce(p_voter, '') !~ '^[A-Za-z0-9-]{16,64}$' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM commerce.reviews WHERE id = p_review AND tenant_id = s.tenant_id AND status = 'published') THEN
    RAISE EXCEPTION 'This review is no longer on the shop';
  END IF;
  IF (SELECT count(*) FROM commerce.review_votes WHERE tenant_id = s.tenant_id AND created_at > now() - interval '1 hour') >= 2000 THEN
    RAISE EXCEPTION 'Please try again later.';
  END IF;
  INSERT INTO commerce.review_votes (tenant_id, review_id, voter) VALUES (s.tenant_id, p_review, p_voter)
    ON CONFLICT DO NOTHING;
  IF FOUND THEN
    UPDATE commerce.reviews SET helpful = helpful + 1 WHERE id = p_review RETURNING helpful INTO v_n;
  ELSE
    SELECT helpful INTO v_n FROM commerce.reviews WHERE id = p_review;
  END IF;
  RETURN json_build_object('helpful', v_n);
END $$;

-- Same as before, plus exact star counts per product and the helpful count per review.
CREATE OR REPLACE FUNCTION commerce.shop_reviews(p_slug text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  RETURN json_build_object(
    'summary', coalesce((SELECT json_object_agg(item_id, json_build_object('average', avg_rating, 'count', n,
        'stars', json_build_object('5', s5, '4', s4, '3', s3, '2', s2, '1', s1))) FROM (
      SELECT r.item_id, round(avg(r.rating), 1) AS avg_rating, count(*) AS n,
        count(*) FILTER (WHERE r.rating = 5) s5, count(*) FILTER (WHERE r.rating = 4) s4, count(*) FILTER (WHERE r.rating = 3) s3,
        count(*) FILTER (WHERE r.rating = 2) s2, count(*) FILTER (WHERE r.rating = 1) s1
      FROM commerce.reviews r
      WHERE r.tenant_id = s.tenant_id AND r.status = 'published' GROUP BY r.item_id) a), '{}'::json),
    'reviews', coalesce((SELECT json_agg(json_build_object('id', x.id, 'item_id', x.item_id, 'rating', x.rating, 'title', x.title, 'body', x.body,
        'author', x.author, 'verified', x.verified, 'reply', x.reply, 'created_at', x.created_at, 'helpful', x.helpful,
        'photos', coalesce((SELECT json_agg(m.path ORDER BY m.created_at) FROM commerce.review_media m
                            WHERE m.review_id = x.id AND m.status = 'published' AND m.kind = 'photo'), '[]'::json)) ORDER BY x.item_id, x.created_at DESC) FROM (
      SELECT r.*, row_number() OVER (PARTITION BY r.item_id ORDER BY r.created_at DESC) AS n,
        btrim(split_part(btrim(r.author_name), ' ', 1) || coalesce(' ' || nullif(left(split_part(btrim(r.author_name), ' ', 2), 1), '') || '.', '')) AS author
      FROM commerce.reviews r WHERE r.tenant_id = s.tenant_id AND r.status = 'published') x WHERE x.n <= 30), '[]'::json));
END $$;

-- ---------------------------------------------------------------- owner side

CREATE OR REPLACE FUNCTION commerce.list_questions(p_tenant uuid, p_status text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN json_build_object(
    'counts', (SELECT json_build_object('pending', count(*) FILTER (WHERE status = 'pending'),
        'published', count(*) FILTER (WHERE status = 'published'), 'hidden', count(*) FILTER (WHERE status = 'hidden'))
      FROM commerce.product_questions WHERE tenant_id = p_tenant),
    'questions', coalesce((SELECT json_agg(json_build_object('id', q.id, 'item_id', q.item_id, 'product', i.name, 'question', q.question,
        'asker_name', q.asker_name, 'email', q.email, 'status', q.status, 'answer', q.answer, 'answered_at', q.answered_at,
        'created_at', q.created_at) ORDER BY q.created_at DESC)
      FROM (SELECT * FROM commerce.product_questions WHERE tenant_id = p_tenant AND (p_status IS NULL OR status = p_status)
            ORDER BY created_at DESC LIMIT 500) q
      JOIN inventory.items i ON i.id = q.item_id), '[]'::json));
END $$;

-- Answer and publish, or hide. Publishing needs an answer.
CREATE OR REPLACE FUNCTION commerce.answer_question(p_tenant uuid, p_id uuid, p_status text, p_answer text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_answer text := nullif(btrim(coalesce(p_answer, '')), '');
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.answer_question', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('pending', 'published', 'hidden') THEN RAISE EXCEPTION 'Choose publish or hide'; END IF;
  IF char_length(v_answer) > 1500 THEN RAISE EXCEPTION 'Keep the answer under 1500 characters'; END IF;
  UPDATE commerce.product_questions SET status = p_status,
    answer = coalesce(v_answer, answer),
    answered_by = CASE WHEN v_answer IS NOT NULL THEN auth.uid() ELSE answered_by END,
    answered_at = CASE WHEN v_answer IS NOT NULL THEN now() ELSE answered_at END
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Question not found'; END IF;
  IF p_status = 'published' AND (SELECT answer FROM commerce.product_questions WHERE id = p_id) IS NULL THEN
    RAISE EXCEPTION 'Write an answer before putting it on the shop';
  END IF;
END $$;

REVOKE ALL ON FUNCTION commerce.shop_ask_question(text, jsonb), commerce.shop_questions(text, uuid),
  commerce.shop_review_helpful(text, uuid, text), commerce.list_questions(uuid, text),
  commerce.answer_question(uuid, uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_ask_question(text, jsonb), commerce.shop_questions(text, uuid),
  commerce.shop_review_helpful(text, uuid, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION commerce.list_questions(uuid, text), commerce.answer_question(uuid, uuid, text, text) TO authenticated;
