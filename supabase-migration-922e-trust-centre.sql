-- 922e: trust centre + security questionnaire answer bank (Governance > Trust centre, /saas/governance/trust-centre)
--
-- Trust centre: one public page per company at /trust-centre/<token>. The company writes items (certifications,
-- security practices, privacy, policies, subprocessors, documents) and ticks which to publish. Nothing shows until
-- the page itself is switched on, and the page only ever shows published items and published answers. A linked
-- policy shows its title and version number only, never its text. The link can be changed at any time, which
-- stops the old one working.
--
-- Answer bank: approved answers to the questions customers ask in security questionnaires, with category, tags,
-- an owner and a review date. Paste a customer's questions and the bank suggests the closest approved answer for
-- each (pg_trgm similarity). An answer can also be published as a question and answer on the trust centre.
--
-- Who can do what: governance managers (owners, admins, governance.manage) run the trust centre and decide what is
-- published; members who can edit can add and update answers; every member can search the bank.
-- Public read: public.trust_centre(p_token), granted to anon.

CREATE TABLE grc.trust_centres (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  token TEXT NOT NULL UNIQUE CHECK (token ~ '^[0-9a-f]{40}$'),
  published BOOLEAN NOT NULL DEFAULT false,
  title TEXT CHECK (length(title) <= 120),
  intro TEXT CHECK (length(intro) <= 4000),
  contact_email TEXT CHECK (contact_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  show_answers BOOLEAN NOT NULL DEFAULT true,
  published_at TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE grc.trust_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  section TEXT NOT NULL CHECK (section IN ('certification', 'security', 'privacy', 'policy', 'subprocessor', 'document')),
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 160),
  body TEXT CHECK (length(body) <= 4000),
  badge TEXT CHECK (length(badge) <= 40),
  valid_until DATE,
  link_url TEXT CHECK (link_url ~ '^https://[^\s]+$' AND length(link_url) <= 500),
  policy_id UUID REFERENCES grc.policies(id) ON DELETE SET NULL,
  published BOOLEAN NOT NULL DEFAULT false,
  position INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX trust_items_tenant ON grc.trust_items (tenant_id, section, position);
CREATE INDEX trust_items_policy ON grc.trust_items (policy_id);

CREATE TABLE grc.answer_bank (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  category TEXT NOT NULL DEFAULT 'security' CHECK (category IN ('security', 'privacy', 'compliance', 'infrastructure', 'people', 'legal', 'other')),
  question TEXT NOT NULL CHECK (length(question) BETWEEN 1 AND 1000),
  answer TEXT NOT NULL CHECK (length(answer) BETWEEN 1 AND 8000),
  internal_notes TEXT CHECK (length(internal_notes) <= 4000),
  tags TEXT[] NOT NULL DEFAULT '{}',
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  reviewed_on DATE NOT NULL DEFAULT current_date,
  review_months INT NOT NULL DEFAULT 12 CHECK (review_months BETWEEN 1 AND 36),
  published BOOLEAN NOT NULL DEFAULT false,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX answer_bank_tenant ON grc.answer_bank (tenant_id, category);
CREATE INDEX answer_bank_owner ON grc.answer_bank (owner_id);
CREATE INDEX answer_bank_question_trgm ON grc.answer_bank USING gin (question extensions.gin_trgm_ops);

CREATE FUNCTION grc.trust_manager(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND access.gate(p_tenant, 'governance.manage') <> 'deny'
    AND (grc.is_manager(p_tenant) OR access.gate(p_tenant, 'governance.manage') = 'allow');
$$;

ALTER TABLE grc.trust_centres ENABLE ROW LEVEL SECURITY;
CREATE POLICY managers_only ON grc.trust_centres FOR SELECT TO authenticated USING (grc.trust_manager(tenant_id));
ALTER TABLE grc.trust_items ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.trust_items FOR SELECT TO authenticated USING (grc.is_member(tenant_id));
ALTER TABLE grc.answer_bank ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.answer_bank FOR SELECT TO authenticated USING (grc.is_member(tenant_id));
REVOKE ALL ON grc.trust_centres, grc.trust_items, grc.answer_bank FROM PUBLIC, anon;
GRANT SELECT ON grc.trust_centres, grc.trust_items, grc.answer_bank TO authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.trust_centres FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.trust_items FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.answer_bank FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- ============================================================ admin view
CREATE FUNCTION grc.trust_centre_admin(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_mgr BOOLEAN; c grc.trust_centres;
BEGIN
  IF NOT grc.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  v_mgr := grc.trust_manager(p_tenant);
  SELECT * INTO c FROM grc.trust_centres WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'can_manage', v_mgr,
    'can_edit', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role <> 'viewer'),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'centre', CASE WHEN v_mgr THEN json_build_object('exists', c.tenant_id IS NOT NULL, 'token', c.token, 'published', coalesce(c.published, false),
        'title', coalesce(c.title, ''), 'intro', coalesce(c.intro, ''), 'contact_email', coalesce(c.contact_email, ''),
        'show_answers', coalesce(c.show_answers, true), 'published_at', c.published_at, 'updated_at', c.updated_at) END,
    'items', (SELECT coalesce(json_agg(json_build_object('id', i.id, 'section', i.section, 'title', i.title, 'body', coalesce(i.body, ''),
        'badge', coalesce(i.badge, ''), 'valid_until', i.valid_until, 'link_url', coalesce(i.link_url, ''), 'policy_id', i.policy_id,
        'policy', p.title, 'policy_version', p.current_version, 'published', i.published, 'position', i.position,
        'expired', i.valid_until IS NOT NULL AND i.valid_until < current_date)
        ORDER BY i.section, i.position, i.title), '[]'::json)
      FROM grc.trust_items i LEFT JOIN grc.policies p ON p.id = i.policy_id WHERE i.tenant_id = p_tenant),
    'policies', CASE WHEN v_mgr THEN (SELECT coalesce(json_agg(json_build_object('id', id, 'title', title, 'version', current_version, 'status', status) ORDER BY title), '[]'::json)
                                      FROM grc.policies WHERE tenant_id = p_tenant) ELSE '[]'::json END,
    'answers', (SELECT coalesce(json_agg(json_build_object('id', a.id, 'category', a.category, 'question', a.question, 'answer', a.answer,
        'internal_notes', coalesce(a.internal_notes, ''), 'tags', to_json(a.tags), 'owner_id', a.owner_id, 'owner', grc.person_name(a.owner_id),
        'reviewed_on', a.reviewed_on, 'review_months', a.review_months,
        'review_due', (a.reviewed_on + make_interval(months => a.review_months))::date,
        'needs_review', (a.reviewed_on + make_interval(months => a.review_months))::date <= current_date,
        'published', a.published, 'updated_at', a.updated_at)
        ORDER BY a.category, a.question), '[]'::json)
      FROM grc.answer_bank a WHERE a.tenant_id = p_tenant),
    'people', grc.people(p_tenant)
  );
END $$;

-- ============================================================ trust centre settings (creates the link on first save)
CREATE FUNCTION grc.save_trust_centre(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c grc.trust_centres; v_pub BOOLEAN := coalesce((p_data->>'published')::boolean, false); v_email TEXT := nullif(btrim(coalesce(p_data->>'contact_email', '')), '');
BEGIN
  IF NOT grc.trust_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change the trust centre'; END IF;
  PERFORM access.check(p_tenant, true, true, 'Not allowed');
  IF length(p_data->>'title') > 120 OR length(p_data->>'intro') > 4000 THEN RAISE EXCEPTION 'One of the fields is too long'; END IF;
  IF v_email IS NOT NULL AND v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid contact email'; END IF;
  IF v_pub AND v_email IS NULL THEN RAISE EXCEPTION 'Add a contact email before you publish, so customers can ask for more'; END IF;
  INSERT INTO grc.trust_centres (tenant_id, token) VALUES (p_tenant, encode(extensions.gen_random_bytes(20), 'hex'))
  ON CONFLICT (tenant_id) DO NOTHING;
  UPDATE grc.trust_centres SET published = v_pub, title = nullif(btrim(p_data->>'title'), ''), intro = nullif(btrim(p_data->>'intro'), ''),
    contact_email = v_email, show_answers = coalesce((p_data->>'show_answers')::boolean, true),
    published_at = CASE WHEN v_pub AND NOT published THEN now() WHEN v_pub THEN published_at END, updated_at = now()
  WHERE tenant_id = p_tenant RETURNING * INTO c;
  RETURN json_build_object('token', c.token, 'published', c.published);
END $$;

CREATE FUNCTION grc.trust_centre_new_link(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v TEXT := encode(extensions.gen_random_bytes(20), 'hex');
BEGIN
  IF NOT grc.trust_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change the trust centre'; END IF;
  PERFORM access.check(p_tenant, true, true, 'Not allowed');
  UPDATE grc.trust_centres SET token = v, updated_at = now() WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Save the trust centre first'; END IF;
  RETURN v;
END $$;

-- ============================================================ items
CREATE FUNCTION grc.save_trust_item(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id UUID := p_id; v_title TEXT := btrim(coalesce(p_data->>'title', '')); v_url TEXT := nullif(btrim(coalesce(p_data->>'link_url', '')), '');
  v_policy UUID := nullif(p_data->>'policy_id', '')::uuid; v_section TEXT := coalesce(nullif(p_data->>'section', ''), 'security');
BEGIN
  IF NOT grc.trust_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change the trust centre'; END IF;
  PERFORM access.check(p_tenant, true, true, 'Not allowed');
  IF v_section NOT IN ('certification', 'security', 'privacy', 'policy', 'subprocessor', 'document') THEN RAISE EXCEPTION 'Choose a section'; END IF;
  IF length(v_title) = 0 OR length(v_title) > 160 THEN RAISE EXCEPTION 'Enter a title of up to 160 characters'; END IF;
  IF length(p_data->>'body') > 4000 OR length(p_data->>'badge') > 40 THEN RAISE EXCEPTION 'One of the fields is too long'; END IF;
  IF v_url IS NOT NULL AND (v_url !~ '^https://[^\s]+$' OR length(v_url) > 500) THEN RAISE EXCEPTION 'Links must start with https://'; END IF;
  IF v_policy IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.policies WHERE id = v_policy AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Policy not found'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO grc.trust_items (tenant_id, section, title, position)
      VALUES (p_tenant, v_section, v_title, coalesce((SELECT max(position) + 1 FROM grc.trust_items WHERE tenant_id = p_tenant AND section = v_section), 0))
      RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM grc.trust_items WHERE id = v_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  UPDATE grc.trust_items SET section = v_section, title = v_title, body = nullif(btrim(p_data->>'body'), ''), badge = nullif(btrim(p_data->>'badge'), ''),
    valid_until = nullif(p_data->>'valid_until', '')::date, link_url = v_url, policy_id = v_policy,
    published = coalesce((p_data->>'published')::boolean, false),
    position = coalesce(nullif(p_data->>'position', '')::int, position), updated_at = now()
  WHERE id = v_id AND tenant_id = p_tenant;
  RETURN v_id;
END $$;

-- ============================================================ answers
CREATE FUNCTION grc.save_answer(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id UUID := p_id; v_role TEXT; v_mgr BOOLEAN; a grc.answer_bank;
  v_q TEXT := btrim(coalesce(p_data->>'question', '')); v_a TEXT := btrim(coalesce(p_data->>'answer', ''));
  v_owner UUID := nullif(p_data->>'owner_id', '')::uuid;
  v_tags TEXT[] := coalesce((SELECT array_agg(DISTINCT lower(btrim(t))) FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_data->'tags') = 'array' THEN p_data->'tags' ELSE '[]'::jsonb END) t WHERE btrim(t) <> ''), '{}');
  v_pub BOOLEAN := coalesce((p_data->>'published')::boolean, false);
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role <> 'viewer', 'Your role can only view this company');
  v_mgr := grc.trust_manager(p_tenant);
  IF length(v_q) = 0 OR length(v_q) > 1000 THEN RAISE EXCEPTION 'Enter the question, up to 1,000 characters'; END IF;
  IF length(v_a) = 0 OR length(v_a) > 8000 THEN RAISE EXCEPTION 'Enter the answer, up to 8,000 characters'; END IF;
  IF coalesce(p_data->>'category', 'security') NOT IN ('security', 'privacy', 'compliance', 'infrastructure', 'people', 'legal', 'other') THEN RAISE EXCEPTION 'Choose a category'; END IF;
  IF length(p_data->>'internal_notes') > 4000 OR cardinality(v_tags) > 20 OR EXISTS (SELECT 1 FROM unnest(v_tags) t WHERE length(t) > 40) THEN RAISE EXCEPTION 'One of the fields is too long'; END IF;
  IF v_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_owner) THEN RAISE EXCEPTION 'The owner must be in your team'; END IF;
  IF coalesce(nullif(p_data->>'review_months', '')::int, 12) NOT BETWEEN 1 AND 36 THEN RAISE EXCEPTION 'Review every 1 to 36 months'; END IF;
  IF nullif(p_data->>'reviewed_on', '')::date > current_date THEN RAISE EXCEPTION 'The reviewed date can''t be in the future'; END IF;

  IF v_id IS NOT NULL THEN
    SELECT * INTO a FROM grc.answer_bank WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Answer not found'; END IF;
    IF a.published AND NOT v_mgr THEN RAISE EXCEPTION 'This answer is on the trust centre, so only an owner or admin can change it'; END IF;
  END IF;
  IF v_pub IS DISTINCT FROM coalesce(a.published, false) AND NOT v_mgr THEN RAISE EXCEPTION 'Only an owner or admin can publish answers'; END IF;

  IF v_id IS NULL THEN
    INSERT INTO grc.answer_bank (tenant_id, question, answer, created_by) VALUES (p_tenant, v_q, v_a, auth.uid()) RETURNING id INTO v_id;
  END IF;
  UPDATE grc.answer_bank SET category = coalesce(nullif(p_data->>'category', ''), 'security'), question = v_q, answer = v_a,
    internal_notes = nullif(btrim(p_data->>'internal_notes'), ''), tags = v_tags, owner_id = v_owner,
    reviewed_on = coalesce(nullif(p_data->>'reviewed_on', '')::date, current_date), review_months = coalesce(nullif(p_data->>'review_months', '')::int, 12),
    published = v_pub, updated_at = now()
  WHERE id = v_id AND tenant_id = p_tenant;
  RETURN v_id;
END $$;

-- Suggest the closest approved answer for each pasted question
CREATE FUNCTION grc.answer_bank_match(p_tenant UUID, p_questions JSONB)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT grc.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF jsonb_typeof(p_questions) <> 'array' OR jsonb_array_length(p_questions) > 300 THEN RAISE EXCEPTION 'Paste up to 300 questions'; END IF;
  RETURN (
    SELECT coalesce(json_agg(json_build_object('question', q.text, 'matches', (
      SELECT coalesce(json_agg(json_build_object('id', m.id, 'question', m.question, 'answer', m.answer, 'category', m.category,
          'score', round((m.score * 100)::numeric), 'needs_review', m.needs_review) ORDER BY m.score DESC), '[]'::json)
      FROM (SELECT a.id, a.question, a.answer, a.category,
              greatest(extensions.similarity(a.question, q.text), extensions.word_similarity(q.text, a.question)) AS score,
              (a.reviewed_on + make_interval(months => a.review_months))::date <= current_date AS needs_review
            FROM grc.answer_bank a WHERE a.tenant_id = p_tenant
            ORDER BY 5 DESC LIMIT 3) m WHERE m.score >= 0.25)) ORDER BY q.n), '[]'::json)
    FROM (SELECT left(btrim(value), 1000) AS text, n FROM jsonb_array_elements_text(p_questions) WITH ORDINALITY AS x(value, n) WHERE btrim(value) <> '') q
  );
END $$;

CREATE FUNCTION grc.delete_trust_record(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n INT;
BEGIN
  IF NOT grc.trust_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can delete'; END IF;
  PERFORM access.check(p_tenant, true, true, 'Not allowed');
  IF p_kind = 'item' THEN
    DELETE FROM grc.trust_items WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'answer' THEN
    DELETE FROM grc.answer_bank WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- ============================================================ the public page (no sign in, the token is the key)
CREATE FUNCTION public.trust_centre(p_token TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c grc.trust_centres;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{40}$' THEN RAISE EXCEPTION 'This trust centre link isn''t valid'; END IF;
  SELECT * INTO c FROM grc.trust_centres WHERE token = p_token AND published;
  IF NOT FOUND THEN RAISE EXCEPTION 'This trust centre isn''t available. Ask the company for the current link.'; END IF;
  RETURN json_build_object(
    'company', coalesce(c.title, (SELECT name FROM public.tenants WHERE id = c.tenant_id)),
    'intro', c.intro, 'contact_email', c.contact_email,
    'updated_at', greatest(c.updated_at, (SELECT max(updated_at) FROM grc.trust_items WHERE tenant_id = c.tenant_id AND published),
                           CASE WHEN c.show_answers THEN (SELECT max(updated_at) FROM grc.answer_bank WHERE tenant_id = c.tenant_id AND published) END),
    'items', (SELECT coalesce(json_agg(json_build_object('section', i.section, 'title', i.title, 'body', i.body, 'badge', i.badge,
        'valid_until', i.valid_until, 'link_url', i.link_url, 'policy_version', p.current_version)
        ORDER BY array_position(ARRAY['certification', 'security', 'privacy', 'policy', 'subprocessor', 'document'], i.section), i.position, i.title), '[]'::json)
      FROM grc.trust_items i LEFT JOIN grc.policies p ON p.id = i.policy_id
      WHERE i.tenant_id = c.tenant_id AND i.published AND (i.valid_until IS NULL OR i.valid_until >= current_date)),
    'answers', CASE WHEN c.show_answers THEN (SELECT coalesce(json_agg(json_build_object('category', a.category, 'question', a.question, 'answer', a.answer)
        ORDER BY a.category, a.question), '[]'::json)
      FROM grc.answer_bank a WHERE a.tenant_id = c.tenant_id AND a.published) ELSE '[]'::json END
  );
END $$;

REVOKE EXECUTE ON FUNCTION grc.trust_manager(UUID), grc.trust_centre_admin(UUID), grc.save_trust_centre(UUID, JSONB), grc.trust_centre_new_link(UUID),
  grc.save_trust_item(UUID, UUID, JSONB), grc.save_answer(UUID, UUID, JSONB), grc.answer_bank_match(UUID, JSONB),
  grc.delete_trust_record(UUID, TEXT, UUID), public.trust_centre(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grc.trust_manager(UUID), grc.trust_centre_admin(UUID), grc.save_trust_centre(UUID, JSONB), grc.trust_centre_new_link(UUID),
  grc.save_trust_item(UUID, UUID, JSONB), grc.save_answer(UUID, UUID, JSONB), grc.answer_bank_match(UUID, JSONB),
  grc.delete_trust_record(UUID, TEXT, UUID) TO authenticated;
REVOKE EXECUTE ON FUNCTION grc.trust_manager(UUID), grc.trust_centre_admin(UUID), grc.save_trust_centre(UUID, JSONB), grc.trust_centre_new_link(UUID),
  grc.save_trust_item(UUID, UUID, JSONB), grc.save_answer(UUID, UUID, JSONB), grc.answer_bank_match(UUID, JSONB),
  grc.delete_trust_record(UUID, TEXT, UUID) FROM anon;
GRANT EXECUTE ON FUNCTION public.trust_centre(TEXT) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
