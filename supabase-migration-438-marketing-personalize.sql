-- 438: Personalize. One profile per person across email, web, SMS, WhatsApp and push, and
-- "experiences": rules that pick what each person sees on each channel.
-- Web: landing pages swap the hero for the matching experience (marketing.web_experience).
-- Email: {{offer_headline}}, {{offer_text}}, {{offer_button}}, {{offer_url}} in a campaign fill in per person.
-- SMS, WhatsApp, push and apps read marketing.decide for the person and channel.

CREATE TABLE IF NOT EXISTS marketing.experiences (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'live', 'paused')),
  priority INT NOT NULL DEFAULT 100,
  audience JSONB NOT NULL DEFAULT '{}'::jsonb,
  content JSONB NOT NULL DEFAULT '{}'::jsonb,
  impressions INT NOT NULL DEFAULT 0,
  conversions INT NOT NULL DEFAULT 0,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS experiences_tenant ON marketing.experiences (tenant_id, status, priority);

CREATE TABLE IF NOT EXISTS marketing.experience_hits (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  experience_id UUID NOT NULL REFERENCES marketing.experiences(id) ON DELETE CASCADE,
  channel TEXT NOT NULL,
  who TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('impression', 'conversion')),
  at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS experience_hits_lookup ON marketing.experience_hits (experience_id, who, kind, at);

ALTER TABLE marketing.experiences ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.experience_hits ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS experiences_read ON marketing.experiences;
CREATE POLICY experiences_read ON marketing.experiences FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
DROP POLICY IF EXISTS experience_hits_read ON marketing.experience_hits;
CREATE POLICY experience_hits_read ON marketing.experience_hits FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));

-- The profile: everything we know about one person, from an email, a phone or a web visitor id.
CREATE OR REPLACE FUNCTION marketing.profile_traits(p_tenant UUID, p_key TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  k TEXT := lower(btrim(coalesce(p_key, '')));
  v_email TEXT; v_phone TEXT; v_visitors TEXT[];
  v_name TEXT;
  sent INT := 0; opened INT := 0; clicked INT := 0; visits INT := 0; forms INT := 0;
  sms_ok BOOLEAN := false; wa_ok BOOLEAN := false; email_ok BOOLEAN := true;
  last_at TIMESTAMPTZ; v_source TEXT; v_score INT; v_stage TEXT; v_channel TEXT;
BEGIN
  IF k = '' THEN RETURN NULL; END IF;
  IF k LIKE '%@%' THEN v_email := k;
  ELSIF k ~ '^\+?[0-9 ()-]{6,20}$' THEN v_phone := regexp_replace(k, '[^0-9+]', '', 'g');
  ELSE
    -- A web visitor: find the email they gave on a form, if any
    SELECT lower(email) INTO v_email FROM marketing.touches
     WHERE tenant_id = p_tenant AND visitor_id = k AND email IS NOT NULL ORDER BY at DESC LIMIT 1;
  END IF;

  SELECT array_agg(DISTINCT visitor_id) INTO v_visitors FROM marketing.touches
   WHERE tenant_id = p_tenant AND visitor_id IS NOT NULL
     AND (visitor_id = k OR (v_email IS NOT NULL AND lower(email) = v_email));

  IF v_email IS NOT NULL THEN
    SELECT count(*) FILTER (WHERE sent_at IS NOT NULL), count(*) FILTER (WHERE opened_at IS NOT NULL),
           count(*) FILTER (WHERE clicked_at IS NOT NULL), max(greatest(sent_at, opened_at, clicked_at)), max(name)
      INTO sent, opened, clicked, last_at, v_name
      FROM marketing.sends WHERE tenant_id = p_tenant AND lower(address) = v_email AND NOT coalesce(test_mode, false);
    email_ok := NOT coalesce(marketing.suppressed(p_tenant, v_email), false);
  ELSE
    email_ok := false;
  END IF;

  SELECT count(*) FILTER (WHERE kind = 'visit'), count(*) FILTER (WHERE kind = 'form'), greatest(last_at, max(at))
    INTO visits, forms, last_at
    FROM marketing.touches
   WHERE tenant_id = p_tenant AND (visitor_id = ANY (coalesce(v_visitors, '{}')) OR (v_email IS NOT NULL AND lower(email) = v_email));
  SELECT utm_source INTO v_source FROM marketing.touches
   WHERE tenant_id = p_tenant AND utm_source IS NOT NULL
     AND (visitor_id = ANY (coalesce(v_visitors, '{}')) OR (v_email IS NOT NULL AND lower(email) = v_email))
   ORDER BY at DESC LIMIT 1;

  IF v_phone IS NOT NULL THEN
    SELECT status = 'opted_in', coalesce(v_name, name) INTO sms_ok, v_name FROM marketing.sms_consents WHERE tenant_id = p_tenant AND phone = v_phone;
    SELECT status = 'opted_in', coalesce(v_name, name) INTO wa_ok, v_name FROM marketing.wa_consents WHERE tenant_id = p_tenant AND phone = v_phone;
  END IF;

  v_score := least(100, opened * 5 + clicked * 15 + visits * 5 + forms * 25);
  IF last_at IS NOT NULL AND last_at < now() - interval '90 days' THEN v_score := v_score / 3; END IF;
  v_stage := CASE
    WHEN last_at IS NOT NULL AND last_at < now() - interval '90 days' THEN 'dormant'
    WHEN forms > 0 THEN 'lead'
    WHEN v_score >= 30 THEN 'engaged'
    ELSE 'new' END;
  v_channel := CASE
    WHEN coalesce(wa_ok, false) THEN 'whatsapp'
    WHEN email_ok AND (clicked > 0 OR opened >= visits) AND sent > 0 THEN 'email'
    WHEN coalesce(sms_ok, false) THEN 'sms'
    WHEN visits > 0 THEN 'web'
    WHEN email_ok THEN 'email'
    ELSE 'web' END;

  RETURN jsonb_build_object('key', k, 'email', v_email, 'phone', v_phone, 'name', v_name,
    'emails_sent', sent, 'emails_opened', opened, 'emails_clicked', clicked, 'visits', visits, 'forms', forms,
    'email_ok', email_ok, 'sms_ok', coalesce(sms_ok, false), 'whatsapp_ok', coalesce(wa_ok, false),
    'score', v_score, 'stage', v_stage, 'channel', v_channel, 'source', v_source, 'last_seen', last_at);
END $$;

-- Does a person (traits) fit an experience's audience?
CREATE OR REPLACE FUNCTION marketing.experience_fits(p_audience JSONB, p_traits JSONB)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT (jsonb_array_length(coalesce(p_audience->'stages', '[]')) = 0 OR p_audience->'stages' ? (p_traits->>'stage'))
     AND (jsonb_array_length(coalesce(p_audience->'sources', '[]')) = 0 OR p_audience->'sources' ? lower(coalesce(p_traits->>'source', '')))
     AND (jsonb_array_length(coalesce(p_audience->'channels', '[]')) = 0 OR p_audience->'channels' ? (p_traits->>'channel'))
     AND coalesce((p_traits->>'score')::int, 0) >= coalesce((p_audience->>'min_score')::int, 0)
     AND coalesce((p_traits->>'score')::int, 0) <= coalesce((p_audience->>'max_score')::int, 100);
$$;

-- The best live experience for this person on this channel (lowest priority number wins)
CREATE OR REPLACE FUNCTION marketing.pick_experience(p_tenant UUID, p_traits JSONB, p_channel TEXT)
RETURNS marketing.experiences LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT e.* FROM marketing.experiences e
   WHERE e.tenant_id = p_tenant AND e.status = 'live'
     AND e.content ? p_channel AND coalesce(e.content->p_channel->>'enabled', 'true') <> 'false'
     AND marketing.experience_fits(e.audience, p_traits)
   ORDER BY e.priority, e.created_at LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION marketing.log_hit(p_exp marketing.experiences, p_channel TEXT, p_who TEXT, p_kind TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF p_exp.id IS NULL OR coalesce(p_who, '') = '' THEN RETURN; END IF;
  -- Count a person once a day per channel
  IF EXISTS (SELECT 1 FROM marketing.experience_hits WHERE experience_id = p_exp.id AND who = p_who AND channel = p_channel AND kind = p_kind AND at > now() - interval '1 day') THEN RETURN; END IF;
  INSERT INTO marketing.experience_hits (tenant_id, experience_id, channel, who, kind) VALUES (p_exp.tenant_id, p_exp.id, p_channel, p_who, p_kind);
  IF p_kind = 'impression' THEN UPDATE marketing.experiences SET impressions = impressions + 1 WHERE id = p_exp.id;
  ELSE UPDATE marketing.experiences SET conversions = conversions + 1 WHERE id = p_exp.id; END IF;
END $$;

-- For apps, SMS, WhatsApp and push senders: what should this person get on this channel?
CREATE OR REPLACE FUNCTION marketing.decide(p_tenant UUID, p_key TEXT, p_channel TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE t JSONB; e marketing.experiences;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_channel NOT IN ('web', 'email', 'sms', 'whatsapp', 'push', 'app') THEN RAISE EXCEPTION 'Unknown channel'; END IF;
  t := marketing.profile_traits(p_tenant, p_key);
  e := marketing.pick_experience(p_tenant, t, p_channel);
  PERFORM marketing.log_hit(e, p_channel, t->>'key', 'impression');
  RETURN json_build_object('profile', t, 'experience', CASE WHEN e.id IS NULL THEN NULL ELSE json_build_object('id', e.id, 'name', e.name, 'content', e.content->p_channel) END);
END $$;

-- Preview: what one person sees on every channel, without counting it
CREATE OR REPLACE FUNCTION marketing.profile(p_tenant UUID, p_key TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE t JSONB; ch TEXT; e marketing.experiences; out JSONB := '{}'::jsonb;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  t := marketing.profile_traits(p_tenant, p_key);
  IF t IS NULL THEN RAISE EXCEPTION 'Type an email, a phone number or a visitor id'; END IF;
  FOREACH ch IN ARRAY ARRAY['web', 'email', 'sms', 'whatsapp', 'push', 'app'] LOOP
    e := marketing.pick_experience(p_tenant, t, ch);
    out := out || jsonb_build_object(ch, CASE WHEN e.id IS NULL THEN NULL ELSE jsonb_build_object('id', e.id, 'name', e.name, 'content', e.content->ch) END);
  END LOOP;
  RETURN json_build_object('profile', t, 'channels', out);
END $$;

-- People we know, with their traits (the most recent 60)
CREATE OR REPLACE FUNCTION marketing.profiles(p_tenant UUID, p_search TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE q TEXT := '%' || lower(btrim(coalesce(p_search, ''))) || '%';
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((
    SELECT json_agg(marketing.profile_traits(p_tenant, k) ORDER BY at DESC) FROM (
      SELECT k, max(at) at FROM (
        SELECT lower(address) k, coalesce(sent_at, created_at) at FROM marketing.sends WHERE tenant_id = p_tenant AND channel = 'email' AND NOT coalesce(test_mode, false)
        UNION ALL SELECT lower(email), at FROM marketing.touches WHERE tenant_id = p_tenant AND email IS NOT NULL
        UNION ALL SELECT visitor_id, at FROM marketing.touches WHERE tenant_id = p_tenant AND email IS NULL AND visitor_id IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM marketing.touches t2 WHERE t2.tenant_id = p_tenant AND t2.visitor_id = touches.visitor_id AND t2.email IS NOT NULL)
        UNION ALL SELECT phone, changed_at FROM marketing.wa_consents WHERE tenant_id = p_tenant
        UNION ALL SELECT phone, changed_at FROM marketing.sms_consents WHERE tenant_id = p_tenant
      ) s WHERE k LIKE q GROUP BY k ORDER BY max(at) DESC LIMIT 60
    ) x), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION marketing.experience_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(row_to_json(e) ORDER BY e.status = 'live' DESC, e.priority, e.created_at)
    FROM marketing.experiences e WHERE e.tenant_id = p_tenant), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION marketing.experience_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r marketing.experiences; ch TEXT; v_content JSONB := '{}'::jsonb;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF length(btrim(coalesce(p_data->>'name', ''))) = 0 THEN RAISE EXCEPTION 'Give the experience a name'; END IF;
  -- Keep only known channels; web links must be web addresses
  FOREACH ch IN ARRAY ARRAY['web', 'email', 'sms', 'whatsapp', 'push', 'app'] LOOP
    IF jsonb_typeof(p_data->'content'->ch) = 'object' THEN
      IF coalesce(p_data->'content'->ch->>'url', '') <> '' AND NOT marketing.is_web_link(p_data->'content'->ch->>'url') THEN
        RAISE EXCEPTION 'The % link must start with https://', ch;
      END IF;
      v_content := v_content || jsonb_build_object(ch, p_data->'content'->ch);
    END IF;
  END LOOP;
  IF v_content = '{}'::jsonb THEN RAISE EXCEPTION 'Add content for at least one channel'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO marketing.experiences (tenant_id, name, priority, audience, content, created_by)
    VALUES (p_tenant, btrim(p_data->>'name'), coalesce((p_data->>'priority')::int, 100), coalesce(p_data->'audience', '{}'), v_content, auth.uid())
    RETURNING * INTO r;
  ELSE
    UPDATE marketing.experiences SET name = btrim(p_data->>'name'), priority = coalesce((p_data->>'priority')::int, priority),
      audience = coalesce(p_data->'audience', '{}'), content = v_content, updated_at = now()
     WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO r;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN row_to_json(r);
END $$;

CREATE OR REPLACE FUNCTION marketing.experience_status(p_tenant UUID, p_id UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF p_status NOT IN ('draft', 'live', 'paused') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE marketing.experiences SET status = p_status, updated_at = now() WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION marketing.experience_delete(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  DELETE FROM marketing.experiences WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- Public: the web experience for a landing page visitor (counts an impression)
CREATE OR REPLACE FUNCTION marketing.web_experience(p_slug TEXT, p_visitor TEXT, p_utm JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_tenant UUID; t JSONB; e marketing.experiences;
  v_visitor TEXT := CASE WHEN coalesce(p_visitor, '') ~ '^[0-9a-f-]{16,40}$' THEN p_visitor END;
BEGIN
  SELECT tenant_id INTO v_tenant FROM marketing.landing_pages WHERE slug = lower(coalesce(p_slug, '')) AND status = 'published';
  IF v_tenant IS NULL OR v_visitor IS NULL THEN RETURN NULL; END IF;
  t := marketing.profile_traits(v_tenant, v_visitor);
  -- First visit: the source in the link counts
  IF t->>'source' IS NULL AND marketing.utm_part(p_utm, 'utm_source') IS NOT NULL THEN
    t := t || jsonb_build_object('source', lower(marketing.utm_part(p_utm, 'utm_source')));
  END IF;
  e := marketing.pick_experience(v_tenant, t, 'web');
  IF e.id IS NULL THEN RETURN NULL; END IF;
  PERFORM marketing.log_hit(e, 'web', v_visitor, 'impression');
  RETURN json_build_object('id', e.id, 'headline', e.content->'web'->>'headline', 'text', e.content->'web'->>'text',
    'button', e.content->'web'->>'button', 'url', e.content->'web'->>'url', 'first_name', marketing.first_name(t->>'name'));
END $$;

-- Public: a visitor clicked the personalized button
CREATE OR REPLACE FUNCTION marketing.web_convert(p_experience UUID, p_visitor TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE e marketing.experiences;
BEGIN
  IF coalesce(p_visitor, '') !~ '^[0-9a-f-]{16,40}$' THEN RETURN; END IF;
  SELECT * INTO e FROM marketing.experiences WHERE id = p_experience AND status = 'live';
  IF NOT FOUND THEN RETURN; END IF;
  -- Only someone who was shown it can convert
  IF NOT EXISTS (SELECT 1 FROM marketing.experience_hits WHERE experience_id = e.id AND who = p_visitor AND kind = 'impression') THEN RETURN; END IF;
  PERFORM marketing.log_hit(e, 'web', p_visitor, 'conversion');
END $$;

-- Email: {{offer_*}} tokens fill in from the matching email experience
CREATE OR REPLACE FUNCTION marketing.offer_fill(p_value TEXT, p_send marketing.sends, p_html BOOLEAN)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v TEXT := p_value; t JSONB; e marketing.experiences; c JSONB := '{}'::jsonb;
  f TEXT; val TEXT;
BEGIN
  IF v IS NULL OR position('{{offer_' IN v) = 0 THEN RETURN v; END IF;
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

CREATE OR REPLACE FUNCTION marketing.personalize(p_value text, p_send marketing.sends, p_links integer, p_html boolean)
 RETURNS text LANGUAGE plpgsql VOLATILE SET search_path TO '' AS $function$
DECLARE
  v TEXT := coalesce(p_value, '');
  base TEXT := accounting.app_url();
  first_name TEXT := coalesce(nullif(p_send.fields->>'first_name', ''), marketing.first_name(p_send.name), 'there');
  i INT;
BEGIN
  v := replace(v, '{{first_name}}', CASE WHEN p_html THEN marketing.esc(first_name) ELSE first_name END);
  v := replace(v, '{{name}}', CASE WHEN p_html THEN marketing.esc(coalesce(p_send.name, 'there')) ELSE coalesce(p_send.name, 'there') END);
  v := replace(v, '{{company}}', CASE WHEN p_html THEN marketing.esc(coalesce(p_send.fields->>'company', '')) ELSE coalesce(p_send.fields->>'company', '') END);
  FOR i IN 0 .. coalesce(p_links, 0) - 1 LOOP
    v := replace(v, '{{link:' || i || '}}', base || '/api/m/' || p_send.token || '?l=' || i);
  END LOOP;
  v := replace(v, '{{unsubscribe}}', base || '/lp/unsubscribe?t=' || p_send.token);
  v := replace(v, '{{open}}', base || '/api/m/' || p_send.token || '?o=1');
  IF position('{{offer_' IN v) > 0 THEN v := marketing.offer_fill(v, p_send, p_html); END IF;
  RETURN v;
END;
$function$;

REVOKE ALL ON FUNCTION marketing.profile_traits(UUID, TEXT), marketing.experience_fits(JSONB, JSONB),
  marketing.pick_experience(UUID, JSONB, TEXT), marketing.log_hit(marketing.experiences, TEXT, TEXT, TEXT),
  marketing.offer_fill(TEXT, marketing.sends, BOOLEAN) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION marketing.decide(UUID, TEXT, TEXT), marketing.profile(UUID, TEXT), marketing.profiles(UUID, TEXT),
  marketing.experience_list(UUID), marketing.experience_save(UUID, UUID, JSONB), marketing.experience_status(UUID, UUID, TEXT),
  marketing.experience_delete(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.decide(UUID, TEXT, TEXT), marketing.profile(UUID, TEXT), marketing.profiles(UUID, TEXT),
  marketing.experience_list(UUID), marketing.experience_save(UUID, UUID, JSONB), marketing.experience_status(UUID, UUID, TEXT),
  marketing.experience_delete(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION marketing.web_experience(TEXT, TEXT, JSONB), marketing.web_convert(UUID, TEXT) TO anon, authenticated;
GRANT SELECT ON marketing.experiences, marketing.experience_hits TO authenticated;
