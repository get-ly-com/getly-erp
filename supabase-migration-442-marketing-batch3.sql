-- 442: Send-time optimisation, in-app messages, WhatsApp and in-app journey steps, product
-- recommendations ({{recommendations}} in emails), content library, cross-channel performance.

-- ============ Best time to send ============
-- The hour (UTC) this person opens email most; null until they've opened at least twice
CREATE OR REPLACE FUNCTION marketing.best_hour(p_tenant UUID, p_email TEXT)
RETURNS INT LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT h FROM (SELECT extract(hour FROM opened_at)::int h, count(*) n FROM marketing.sends
    WHERE tenant_id = p_tenant AND lower(address) = lower(p_email) AND opened_at IS NOT NULL GROUP BY 1) x
  WHERE n >= 1 AND (SELECT count(*) FROM marketing.sends WHERE tenant_id = p_tenant AND lower(address) = lower(p_email) AND opened_at IS NOT NULL) >= 2
  ORDER BY n DESC, h LIMIT 1;
$$;
-- Next time that hour comes round (within 24 hours)
CREATE OR REPLACE FUNCTION marketing.best_time(p_tenant UUID, p_email TEXT)
RETURNS TIMESTAMPTZ LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT CASE WHEN h IS NULL THEN now()
    ELSE date_trunc('hour', now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC'
         + make_interval(hours => ((h - extract(hour FROM now() AT TIME ZONE 'UTC')::int + 24) % 24)) END
  FROM (SELECT marketing.best_hour(p_tenant, p_email) h) x;
$$;
REVOKE ALL ON FUNCTION marketing.best_hour(UUID, TEXT), marketing.best_time(UUID, TEXT) FROM PUBLIC, anon, authenticated;

-- ============ In-app messages ============
CREATE TABLE IF NOT EXISTS marketing.inapp_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  person_key TEXT NOT NULL,
  journey_id UUID,
  title TEXT NOT NULL,
  body TEXT,
  button TEXT,
  url TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL DEFAULT now() + interval '30 days',
  seen_at TIMESTAMPTZ,
  clicked_at TIMESTAMPTZ,
  dismissed_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS inapp_person ON marketing.inapp_messages (tenant_id, person_key) WHERE dismissed_at IS NULL;
ALTER TABLE marketing.inapp_messages ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.inapp_messages FROM anon, authenticated;

-- Public (tracker): what this visitor should see now: unread in-app messages and the live app/web experience
CREATE OR REPLACE FUNCTION marketing.inapp_fetch(p_site TEXT, p_visitor TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_tenant UUID; v_email TEXT; t JSONB; e marketing.experiences;
BEGIN
  SELECT tenant_id INTO v_tenant FROM marketing.settings WHERE site_key = p_site;
  IF v_tenant IS NULL OR coalesce(p_visitor, '') !~ '^[A-Za-z0-9_-]{8,64}$' THEN RETURN NULL; END IF;
  SELECT email INTO v_email FROM marketing.behavior_events WHERE tenant_id = v_tenant AND visitor_id = p_visitor AND email IS NOT NULL ORDER BY at DESC LIMIT 1;
  UPDATE marketing.inapp_messages SET seen_at = coalesce(seen_at, now())
   WHERE tenant_id = v_tenant AND person_key IN (p_visitor, coalesce(v_email, '')) AND dismissed_at IS NULL AND expires_at > now();
  t := marketing.profile_traits(v_tenant, coalesce(v_email, p_visitor));
  e := marketing.pick_experience(v_tenant, t, 'app');
  PERFORM marketing.log_hit(e, 'app', p_visitor, 'impression');
  RETURN json_build_object(
    'messages', coalesce((SELECT json_agg(json_build_object('id', id, 'title', title, 'body', body, 'button', button, 'url', url) ORDER BY created_at DESC)
      FROM marketing.inapp_messages WHERE tenant_id = v_tenant AND person_key IN (p_visitor, coalesce(v_email, '')) AND dismissed_at IS NULL AND expires_at > now()), '[]'::json),
    'experience', CASE WHEN e.id IS NULL THEN NULL ELSE json_build_object('id', e.id, 'headline', e.content->'app'->>'headline', 'text', e.content->'app'->>'text',
      'button', e.content->'app'->>'button', 'url', e.content->'app'->>'url') END,
    'first_name', marketing.first_name(t->>'name'));
END $$;

CREATE OR REPLACE FUNCTION marketing.inapp_action(p_site TEXT, p_visitor TEXT, p_id UUID, p_action TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_tenant UUID; e marketing.experiences;
BEGIN
  SELECT tenant_id INTO v_tenant FROM marketing.settings WHERE site_key = p_site;
  IF v_tenant IS NULL OR coalesce(p_visitor, '') !~ '^[A-Za-z0-9_-]{8,64}$' THEN RETURN; END IF;
  IF p_action = 'experience_click' THEN
    SELECT * INTO e FROM marketing.experiences WHERE id = p_id AND tenant_id = v_tenant AND status = 'live';
    IF FOUND AND EXISTS (SELECT 1 FROM marketing.experience_hits WHERE experience_id = e.id AND who = p_visitor AND kind = 'impression') THEN
      PERFORM marketing.log_hit(e, 'app', p_visitor, 'conversion');
    END IF;
    RETURN;
  END IF;
  UPDATE marketing.inapp_messages SET
    clicked_at = CASE WHEN p_action = 'click' THEN coalesce(clicked_at, now()) ELSE clicked_at END,
    dismissed_at = now()
   WHERE id = p_id AND tenant_id = v_tenant;
END $$;
REVOKE ALL ON FUNCTION marketing.inapp_fetch(TEXT, TEXT), marketing.inapp_action(TEXT, TEXT, UUID, TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION marketing.inapp_fetch(TEXT, TEXT), marketing.inapp_action(TEXT, TEXT, UUID, TEXT) TO anon;

-- ============ Product recommendations ============
-- From invoice lines: what people who bought the same things also bought; best sellers otherwise.
CREATE OR REPLACE FUNCTION marketing.recommendations(p_tenant UUID, p_email TEXT, p_limit INT)
RETURNS TABLE (product TEXT, score NUMERIC, reason TEXT) LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH lines AS (
    SELECT lower(i.customer_email) who, btrim(li->>'description') item
      FROM accounting.invoices i, jsonb_array_elements(CASE WHEN jsonb_typeof(i.line_items) = 'array' THEN i.line_items ELSE '[]' END) li
     WHERE i.tenant_id = p_tenant AND i.customer_email LIKE '%@%' AND i.status NOT IN ('draft', 'void', 'cancelled') AND coalesce(btrim(li->>'description'), '') <> ''
  ), mine AS (SELECT DISTINCT item FROM lines WHERE who = lower(p_email)),
  peers AS (SELECT DISTINCT who FROM lines WHERE item IN (SELECT item FROM mine) AND who <> lower(coalesce(p_email, ''))),
  alsobought AS (
    SELECT item, count(DISTINCT who)::numeric score, 'People who bought what you bought also bought this' reason
      FROM lines WHERE who IN (SELECT who FROM peers) AND item NOT IN (SELECT item FROM mine) GROUP BY item),
  best AS (
    SELECT item, count(DISTINCT who)::numeric / 1000 score, 'Popular right now' reason
      FROM lines WHERE item NOT IN (SELECT item FROM mine) AND item NOT IN (SELECT item FROM alsobought) GROUP BY item)
  SELECT item, score, reason FROM (SELECT * FROM alsobought UNION ALL SELECT * FROM best) z
   ORDER BY score DESC, item LIMIT least(greatest(coalesce(p_limit, 3), 1), 20);
$$;
REVOKE ALL ON FUNCTION marketing.recommendations(UUID, TEXT, INT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.recommend(p_tenant UUID, p_key TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(r) FROM marketing.recommendations(p_tenant, p_key, 5) r), '[]'::json);
END $$;
REVOKE ALL ON FUNCTION marketing.recommend(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.recommend(UUID, TEXT) TO authenticated;

-- {{recommendations}} in an email becomes the person's top three
CREATE OR REPLACE FUNCTION marketing.offer_fill(p_value TEXT, p_send marketing.sends, p_html BOOLEAN)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v TEXT := p_value; t JSONB; e marketing.experiences; c JSONB := '{}'::jsonb; f TEXT; val TEXT; recs TEXT;
BEGIN
  IF v IS NULL THEN RETURN v; END IF;
  IF position('{{recommendations}}' IN v) > 0 THEN
    SELECT CASE WHEN p_html THEN string_agg('&bull; ' || marketing.esc(product), '<br>') ELSE string_agg('- ' || product, E'\n') END
      INTO recs FROM marketing.recommendations(p_send.tenant_id, p_send.address, 3);
    v := replace(v, '{{recommendations}}', coalesce(recs, ''));
  END IF;
  IF position('{{offer_' IN v) = 0 THEN RETURN v; END IF;
  t := marketing.profile_traits(p_send.tenant_id, p_send.address);
  e := marketing.pick_experience(p_send.tenant_id, t, 'email');
  IF e.id IS NOT NULL THEN
    c := e.content->'email';
    IF NOT coalesce(p_send.test_mode, false) THEN PERFORM marketing.log_hit(e, 'email', lower(p_send.address), 'impression'); END IF;
  END IF;
  FOREACH f IN ARRAY ARRAY['headline', 'text', 'button', 'url'] LOOP
    val := coalesce(c->>f, CASE f WHEN 'url' THEN accounting.app_url() ELSE '' END);
    v := replace(v, '{{offer_' || f || '}}', CASE WHEN p_html AND f <> 'url' THEN marketing.esc(val) ELSE val END);
  END LOOP;
  RETURN v;
END $$;
DO $$
DECLARE d TEXT := pg_get_functiondef('marketing.personalize(text, marketing.sends, integer, boolean)'::regprocedure);
BEGIN
  IF position('{{recommendations}}' IN d) = 0 THEN
    EXECUTE replace(d, $q$IF position('{{offer_' IN v) > 0 THEN$q$, $q$IF position('{{offer_' IN v) > 0 OR position('{{recommendations}}' IN v) > 0 THEN$q$);
  END IF;
END $$;

-- ============ Journeys: WhatsApp, in-app and best-time steps ============
DO $$
DECLARE d TEXT;
BEGIN
  d := pg_get_functiondef('marketing.journey_check(jsonb, jsonb)'::regprocedure);
  IF position($q$WHEN 'inapp'$q$ IN d) = 0 THEN
    d := replace(d, $q$WHEN 'exit' THEN NULL;$q$, $q$WHEN 'exit' THEN NULL;
      WHEN 'whatsapp' THEN IF coalesce(s->>'template_id', '') = '' THEN RAISE EXCEPTION 'Step %: pick an approved WhatsApp template', i; END IF;
      WHEN 'inapp' THEN IF coalesce(btrim(s->>'title'), '') = '' THEN RAISE EXCEPTION 'Step %: give the in-app message a title', i; END IF;$q$);
    EXECUTE d;
  END IF;

  d := pg_get_functiondef('marketing.journey_tick()'::regprocedure);
  IF position($q$'inapp'$q$ IN d) = 0 THEN
    -- Best send time for journey emails
    d := replace(d, $q$INSERT INTO marketing.sends (tenant_id, kind, channel, journey_id, run_id, node_id, address, name, fields, subject, html, text_body, links, created_by)
          VALUES (r.tenant_id, 'journey', 'email', r.journey_id, r.id, i::text, r.email, r.name, jsonb_build_object('first_name', v_first),
            left(st->>'subject', 200), rendered.html, rendered.text_body, rendered.links, NULL);$q$,
      $q$INSERT INTO marketing.sends (tenant_id, kind, channel, journey_id, run_id, node_id, address, name, fields, subject, html, text_body, links, created_by, next_at)
          VALUES (r.tenant_id, 'journey', 'email', r.journey_id, r.id, i::text, r.email, r.name, jsonb_build_object('first_name', v_first),
            left(st->>'subject', 200), rendered.html, rendered.text_body, rendered.links, NULL,
            CASE WHEN coalesce((st->>'best_time')::boolean, false) THEN marketing.best_time(r.tenant_id, r.email) ELSE now() END);$q$);
    d := replace(d, $q$ELSIF st->>'type' = 'exit' THEN$q$, $q$ELSIF st->>'type' = 'whatsapp' THEN
        IF r.phone IS NULL THEN outcome := 'skipped: no phone';
        ELSIF NOT EXISTS (SELECT 1 FROM marketing.wa_consents k WHERE k.tenant_id = r.tenant_id AND k.phone = r.phone AND k.status = 'opted_in') THEN outcome := 'skipped: not opted in to WhatsApp';
        ELSE
          SELECT id INTO v_sms FROM marketing.wa_campaigns WHERE tenant_id = r.tenant_id AND name = left('Journey: ' || r.jname, 100) || ' · step ' || (i + 1);
          v_mode := CASE WHEN coalesce(demo.is_demo_tenant(r.tenant_id), false) THEN 'test'
                         ELSE coalesce((SELECT mode FROM marketing.wa_connections WHERE tenant_id = r.tenant_id), 'test') END;
          IF v_sms IS NULL THEN
            INSERT INTO marketing.wa_campaigns (tenant_id, name, template_id, variable_values, status, mode, launched_at)
            VALUES (r.tenant_id, left('Journey: ' || r.jname, 100) || ' · step ' || (i + 1), (st->>'template_id')::uuid,
              coalesce(ARRAY(SELECT jsonb_array_elements_text(coalesce(st->'values', '[]'))), '{}'), 'sending', v_mode, now()) RETURNING id INTO v_sms;
          ELSE
            UPDATE marketing.wa_campaigns SET status = 'sending', template_id = (st->>'template_id')::uuid, mode = v_mode, finished_at = NULL WHERE id = v_sms;
          END IF;
          INSERT INTO marketing.wa_messages (tenant_id, campaign_id, phone, name) VALUES (r.tenant_id, v_sms, r.phone, r.name) ON CONFLICT DO NOTHING;
          outcome := 'WhatsApp queued';
        END IF;
      ELSIF st->>'type' = 'inapp' THEN
        INSERT INTO marketing.inapp_messages (tenant_id, person_key, journey_id, title, body, button, url)
        VALUES (r.tenant_id, r.person_key, r.journey_id, left(st->>'title', 200), left(st->>'text', 2000), left(st->>'button', 60),
          CASE WHEN coalesce(marketing.is_web_link(st->>'url'), false) THEN st->>'url' END);
        outcome := 'in-app message waiting';
      ELSIF st->>'type' = 'exit' THEN$q$);
    EXECUTE d;
  END IF;
END $$;

-- ============ Content library ============
CREATE TABLE IF NOT EXISTS marketing.content_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('image', 'block', 'email', 'sms', 'whatsapp', 'push', 'snippet')),
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  folder TEXT,
  data JSONB NOT NULL DEFAULT '{}'::jsonb,
  tags TEXT[] NOT NULL DEFAULT '{}',
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS content_items_tenant ON marketing.content_items (tenant_id, kind, updated_at DESC);
ALTER TABLE marketing.content_items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.content_items FROM anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.content_list(p_tenant UUID, p_kind TEXT, p_search TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(c ORDER BY c.updated_at DESC) FROM marketing.content_items c
    WHERE c.tenant_id = p_tenant AND (coalesce(p_kind, '') = '' OR c.kind = p_kind)
      AND (coalesce(p_search, '') = '' OR c.name ILIKE '%' || p_search || '%' OR c.folder ILIKE '%' || p_search || '%' OR p_search = ANY (c.tags))), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION marketing.content_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id UUID;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF length(coalesce(p_data->'data', '{}')::text) > 200000 THEN RAISE EXCEPTION 'That is too big for the library'; END IF;
  IF p_data->>'kind' = 'image' AND NOT coalesce(marketing.is_web_link(p_data->'data'->>'url'), false) THEN RAISE EXCEPTION 'An image needs a link that starts with https://'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO marketing.content_items (tenant_id, kind, name, folder, data, tags, created_by)
    VALUES (p_tenant, p_data->>'kind', btrim(p_data->>'name'), nullif(btrim(coalesce(p_data->>'folder', '')), ''), coalesce(p_data->'data', '{}'),
      coalesce(ARRAY(SELECT lower(btrim(x)) FROM jsonb_array_elements_text(coalesce(p_data->'tags', '[]')) x WHERE btrim(x) <> ''), '{}'), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE marketing.content_items SET name = btrim(p_data->>'name'), folder = nullif(btrim(coalesce(p_data->>'folder', '')), ''), data = coalesce(p_data->'data', '{}'),
      tags = coalesce(ARRAY(SELECT lower(btrim(x)) FROM jsonb_array_elements_text(coalesce(p_data->'tags', '[]')) x WHERE btrim(x) <> ''), '{}'), updated_at = now()
     WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION marketing.content_delete(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  DELETE FROM marketing.content_items WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- ============ Cross-channel performance ============
CREATE OR REPLACE FUNCTION marketing.performance(p_tenant UUID, p_days INT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE since TIMESTAMPTZ := now() - make_interval(days => least(greatest(coalesce(p_days, 30), 1), 365));
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'email', (SELECT json_build_object('sent', count(*) FILTER (WHERE status = 'sent'), 'opened', count(opened_at), 'clicked', count(clicked_at),
        'bounced', count(bounced_at), 'unsubscribed', count(unsubscribed_at),
        'campaign', count(*) FILTER (WHERE kind = 'campaign' AND status = 'sent'), 'journey', count(*) FILTER (WHERE kind = 'journey' AND status = 'sent'))
      FROM marketing.sends WHERE tenant_id = p_tenant AND channel = 'email' AND NOT coalesce(test_mode, false) AND created_at >= since),
    'sms', (SELECT json_build_object('sent', count(*) FILTER (WHERE status IN ('sent', 'delivered')), 'delivered', count(delivered_at), 'failed', count(*) FILTER (WHERE status = 'failed'))
      FROM marketing.sms_messages WHERE tenant_id = p_tenant AND created_at >= since),
    'whatsapp', (SELECT json_build_object('sent', count(sent_at), 'delivered', count(delivered_at), 'read', count(read_at), 'failed', count(*) FILTER (WHERE status = 'failed'))
      FROM marketing.wa_messages WHERE tenant_id = p_tenant AND created_at >= since),
    'inapp', (SELECT json_build_object('created', count(*), 'seen', count(seen_at), 'clicked', count(clicked_at))
      FROM marketing.inapp_messages WHERE tenant_id = p_tenant AND created_at >= since),
    'web', (SELECT json_build_object('visits', count(*) FILTER (WHERE kind = 'visit'), 'leads', count(*) FILTER (WHERE kind = 'form'))
      FROM marketing.touches WHERE tenant_id = p_tenant AND at >= since),
    'experiences', (SELECT json_build_object('shown', count(*) FILTER (WHERE kind = 'impression'), 'clicked', count(*) FILTER (WHERE kind = 'conversion'))
      FROM marketing.experience_hits WHERE tenant_id = p_tenant AND at >= since),
    'journeys', (SELECT json_build_object('entered', count(*), 'finished', count(*) FILTER (WHERE status = 'done'), 'goal', count(*) FILTER (WHERE reason LIKE 'Bought%'))
      FROM marketing.journey_runs WHERE tenant_id = p_tenant AND created_at >= since),
    'ads', (SELECT json_build_object('syncs', count(*), 'uploaded', coalesce(sum(uploaded), 0)) FROM marketing.ad_syncs WHERE tenant_id = p_tenant AND created_at >= since AND status = 'done'),
    'revenue', (SELECT json_build_object('orders', count(*), 'amount', coalesce(sum(coalesce(base_amount, amount)), 0),
        'from_marketing', coalesce(sum(coalesce(base_amount, amount)) FILTER (WHERE EXISTS (
          SELECT 1 FROM marketing.sends s WHERE s.tenant_id = p_tenant AND lower(s.address) = lower(i.customer_email) AND s.clicked_at IS NOT NULL
             AND s.clicked_at BETWEEN coalesce(i.invoice_date::timestamptz, i.created_at) - interval '30 days' AND coalesce(i.invoice_date::timestamptz, i.created_at))), 0))
      FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void', 'cancelled') AND i.created_at >= since));
END $$;

REVOKE ALL ON FUNCTION marketing.content_list(UUID, TEXT, TEXT), marketing.content_save(UUID, UUID, JSONB), marketing.content_delete(UUID, UUID),
  marketing.performance(UUID, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.content_list(UUID, TEXT, TEXT), marketing.content_save(UUID, UUID, JSONB), marketing.content_delete(UUID, UUID),
  marketing.performance(UUID, INT) TO authenticated;
