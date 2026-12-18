-- 8611 Marketing calendar: one timeline of everything going out.
--  * marketing.calendar(p_tenant, p_from, p_to) lists campaigns (email/SMS/WhatsApp), SMS/WhatsApp/MMS/push
--    campaigns, live journeys, social posts, blog posts, events and published landing pages, each with a link.
--  * Clash check: two or more customer-facing sends on the same day whose audiences may overlap
--    (same list, same tag, same saved audience, or one of them goes to all contacts).
--  * Blackout days: date ranges a manager marks (e.g. a holiday). Sends on them are only warned, never blocked.
-- Days are counted in the company time zone (contact limits setting, else notification settings, else UTC).
-- Read-only on every existing table. Safe to run twice.

CREATE TABLE IF NOT EXISTS marketing.blackout_days (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id  UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  starts_on  DATE NOT NULL,
  ends_on    DATE NOT NULL,
  reason     TEXT NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 200),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on AND ends_on - starts_on <= 366)
);
CREATE INDEX IF NOT EXISTS idx_blackout_days_tenant ON marketing.blackout_days (tenant_id, starts_on);
ALTER TABLE marketing.blackout_days ENABLE ROW LEVEL SECURITY;
-- No direct table access: everything goes through the functions below.
REVOKE ALL ON marketing.blackout_days FROM PUBLIC, anon, authenticated;

-- Company time zone. contact_limits (6960) may not exist on every database, so it is read dynamically.
CREATE OR REPLACE FUNCTION marketing.calendar_time_zone(p_tenant UUID)
RETURNS TEXT
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_tz TEXT;
BEGIN
  IF to_regclass('marketing.contact_limits') IS NOT NULL THEN
    EXECUTE 'SELECT time_zone FROM marketing.contact_limits WHERE tenant_id = $1' INTO v_tz USING p_tenant;
  END IF;
  IF v_tz IS NULL OR v_tz = 'UTC' THEN
    SELECT n.time_zone INTO v_tz FROM core.notification_settings n
    WHERE n.tenant_id = p_tenant AND n.time_zone IS NOT NULL
    ORDER BY (n.user_id = auth.uid()) DESC NULLS LAST, n.updated_at DESC NULLS LAST LIMIT 1;
  END IF;
  IF v_tz IS NULL OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names z WHERE z.name = v_tz) THEN
    v_tz := 'UTC';
  END IF;
  RETURN v_tz;
END;
$$;
REVOKE ALL ON FUNCTION marketing.calendar_time_zone(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.calendar_time_zone(UUID) TO authenticated;

-- Audience keys for one campaign: 'all', 'list:<id>', 'tag:<id>' or 'aud:<hash>' (same saved filter).
CREATE OR REPLACE FUNCTION marketing.calendar_audience_keys(p_lists UUID[], p_tag UUID, p_audience JSONB)
RETURNS TEXT[]
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE
    WHEN cardinality(p_lists) > 0 THEN ARRAY(SELECT 'list:' || l::text FROM unnest(p_lists) l)
    WHEN p_tag IS NOT NULL THEN ARRAY['tag:' || p_tag::text]
    WHEN p_audience IS NULL OR p_audience = '{}'::jsonb
      OR (coalesce(p_audience->>'source', 'all') = 'all'
          AND coalesce(jsonb_array_length(CASE WHEN jsonb_typeof(p_audience->'lifecycle') = 'array' THEN p_audience->'lifecycle' END), 0) = 0
          AND coalesce(jsonb_array_length(CASE WHEN jsonb_typeof(p_audience->'tags') = 'array' THEN p_audience->'tags' END), 0) = 0)
      THEN ARRAY['all']
    ELSE ARRAY['aud:' || md5(p_audience::text)]
  END;
$$;

DROP FUNCTION IF EXISTS marketing.calendar(UUID, DATE, DATE);
CREATE FUNCTION marketing.calendar(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS TABLE (
  kind TEXT, id UUID, title TEXT, channel TEXT, "when" TIMESTAMPTZ, day DATE, status TEXT,
  audience_size INT, link TEXT, customer_facing BOOLEAN, clash BOOLEAN, clash_reason TEXT, blackout_reason TEXT
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
#variable_conflict use_column
DECLARE
  v_tz TEXT;
  v_from TIMESTAMPTZ;
  v_to TIMESTAMPTZ;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Pick a valid date range'; END IF;
  IF p_to - p_from > 400 THEN RAISE EXCEPTION 'Pick a range of about a year or less'; END IF;
  v_tz := marketing.calendar_time_zone(p_tenant);
  v_from := p_from::timestamp AT TIME ZONE v_tz;
  v_to := (p_to + 1)::timestamp AT TIME ZONE v_tz;

  RETURN QUERY
  WITH raw AS (
    -- Email / SMS / WhatsApp campaigns (main builder)
    SELECT 'campaign'::text AS kind, c.id, c.name AS title, c.channel,
      coalesce(c.sent_at, c.started_at, c.scheduled_at) AS at, c.status,
      c.recipients AS size, '/dashboard/marketing/campaign/' || c.id AS link, true AS facing,
      marketing.calendar_audience_keys(c.list_ids, NULL, c.audience) AS keys
    FROM marketing.campaigns c
    WHERE c.tenant_id = p_tenant AND c.status <> 'cancelled'
      AND coalesce(c.sent_at, c.started_at, c.scheduled_at) >= v_from AND coalesce(c.sent_at, c.started_at, c.scheduled_at) < v_to
    UNION ALL
    SELECT 'sms_campaign', s.id, s.name, 'sms', coalesce(s.launched_at, s.finished_at), s.status, NULL::int,
      '/dashboard/marketing/sms', true, marketing.calendar_audience_keys(NULL, s.tag_id, NULL)
    FROM marketing.sms_campaigns s
    WHERE s.tenant_id = p_tenant AND coalesce(s.launched_at, s.finished_at) >= v_from AND coalesce(s.launched_at, s.finished_at) < v_to
    UNION ALL
    SELECT 'wa_campaign', w.id, w.name, 'whatsapp', coalesce(w.launched_at, w.finished_at), w.status, NULL::int,
      '/dashboard/marketing/whatsapp', true,
      marketing.calendar_audience_keys(CASE WHEN w.list_id IS NOT NULL THEN ARRAY[w.list_id] END, w.tag_id, NULL)
    FROM marketing.wa_campaigns w
    WHERE w.tenant_id = p_tenant AND coalesce(w.launched_at, w.finished_at) >= v_from AND coalesce(w.launched_at, w.finished_at) < v_to
    UNION ALL
    SELECT 'mms_campaign', mm.id, mm.name, 'mms', coalesce(mm.sent_at, mm.scheduled_at), mm.status,
      CASE WHEN (mm.stats->>'recipients') ~ '^\d{1,9}$' THEN (mm.stats->>'recipients')::int END,
      '/dashboard/marketing/mms', true, marketing.calendar_audience_keys(NULL, NULL, mm.audience)
    FROM marketing.mms_campaigns mm
    WHERE mm.tenant = p_tenant AND coalesce(mm.sent_at, mm.scheduled_at) >= v_from AND coalesce(mm.sent_at, mm.scheduled_at) < v_to
    UNION ALL
    SELECT 'push_campaign', pc.id, pc.name, 'push', coalesce(pc.sent_at, pc.scheduled_at), pc.status,
      CASE WHEN (pc.stats->>'recipients') ~ '^\d{1,9}$' THEN (pc.stats->>'recipients')::int END,
      '/dashboard/marketing/push', true, marketing.calendar_audience_keys(NULL, NULL, pc.audience)
    FROM marketing.push_campaigns pc
    WHERE pc.tenant = p_tenant AND coalesce(pc.sent_at, pc.scheduled_at) >= v_from AND coalesce(pc.sent_at, pc.scheduled_at) < v_to
    UNION ALL
    -- Live journeys run every day; shown once, on the day they started (or the first day of the range).
    SELECT 'journey', j.id, j.name, 'journey', greatest(coalesce(j.started_at, j.updated_at), v_from), j.status, NULL::int,
      '/dashboard/marketing/journeys', false, NULL::text[]
    FROM marketing.journeys j
    WHERE j.tenant_id = p_tenant AND j.status = 'active' AND coalesce(j.started_at, j.updated_at) < v_to
    UNION ALL
    SELECT 'social_post', sp.id, coalesce(nullif(btrim(sp.title), ''), 'Social post'), 'social',
      coalesce(sp.scheduled_at, sp.posted_at AT TIME ZONE 'UTC'), sp.status, NULL::int,
      '/dashboard/social?post=' || sp.id, false, NULL::text[]
    FROM social.posts sp
    WHERE sp.tenant_id = p_tenant AND sp.status NOT IN ('rejected', 'cancelled')
      AND coalesce(sp.scheduled_at, sp.posted_at AT TIME ZONE 'UTC') >= v_from AND coalesce(sp.scheduled_at, sp.posted_at AT TIME ZONE 'UTC') < v_to
    UNION ALL
    SELECT 'blog_post', b.id, b.title, 'blog', coalesce(b.published_at, b.publish_at), b.status, NULL::int,
      '/dashboard/marketing/blog?id=' || b.id, false, NULL::text[]
    FROM marketing.blog_posts b
    WHERE b.tenant_id = p_tenant AND b.status IN ('scheduled', 'published')
      AND coalesce(b.published_at, b.publish_at) >= v_from AND coalesce(b.published_at, b.publish_at) < v_to
    UNION ALL
    SELECT 'event', e.id, e.title, 'event', e.starts_at, e.status, e.capacity,
      '/dashboard/marketing/events?id=' || e.id, false, NULL::text[]
    FROM marketing.events e
    WHERE e.tenant_id = p_tenant AND e.status <> 'draft' AND e.starts_at >= v_from AND e.starts_at < v_to
    UNION ALL
    SELECT 'landing_page', lp.id, lp.title, 'page', lp.published_at, lp.status, NULL::int,
      '/dashboard/marketing/page/' || lp.id, false, NULL::text[]
    FROM marketing.landing_pages lp
    WHERE lp.tenant_id = p_tenant AND lp.status = 'published' AND lp.published_at >= v_from AND lp.published_at < v_to
  ),
  dated AS (
    SELECT r.*, (r.at AT TIME ZONE v_tz)::date AS d FROM raw r
  ),
  clashes AS (
    SELECT a.kind, a.id,
      string_agg(DISTINCT format('Same day as "%s"%s', o.title,
        CASE WHEN 'all' = ANY(a.keys) AND 'all' = ANY(o.keys) THEN ', both to all contacts'
             WHEN 'all' = ANY(a.keys) OR 'all' = ANY(o.keys) THEN ', one goes to all contacts'
             ELSE ', same list or audience' END), '; ') AS reason
    FROM dated a
    JOIN dated o ON o.d = a.d AND o.facing AND (o.kind, o.id) <> (a.kind, a.id)
      AND o.status NOT IN ('draft', 'failed', 'cancelled') AND a.status NOT IN ('draft', 'failed', 'cancelled')
      AND ('all' = ANY(a.keys) OR 'all' = ANY(o.keys) OR a.keys && o.keys)
    WHERE a.facing
    GROUP BY a.kind, a.id
  )
  SELECT d.kind, d.id, d.title, d.channel, d.at, d.d, d.status, d.size, d.link, d.facing,
    (c.reason IS NOT NULL), c.reason,
    (SELECT string_agg(bd.reason, '; ' ORDER BY bd.starts_on) FROM marketing.blackout_days bd
      WHERE bd.tenant_id = p_tenant AND d.d BETWEEN bd.starts_on AND bd.ends_on)
  FROM dated d LEFT JOIN clashes c ON c.kind = d.kind AND c.id = d.id
  ORDER BY d.at, d.kind, d.title;
END;
$$;
REVOKE ALL ON FUNCTION marketing.calendar(UUID, DATE, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.calendar(UUID, DATE, DATE) TO authenticated;

-- Blackout days in a range, plus the time zone and whether the caller may edit them.
CREATE OR REPLACE FUNCTION marketing.blackout_list(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_manages BOOLEAN;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  BEGIN
    PERFORM accounting.require_manager(p_tenant);
    v_manages := true;
  EXCEPTION WHEN OTHERS THEN
    v_manages := false;
  END;
  RETURN json_build_object(
    'blackouts', (SELECT coalesce(json_agg(json_build_object('id', b.id, 'starts_on', b.starts_on, 'ends_on', b.ends_on, 'reason', b.reason)
        ORDER BY b.starts_on), '[]'::json)
      FROM marketing.blackout_days b
      WHERE b.tenant_id = p_tenant AND b.ends_on >= p_from AND b.starts_on <= p_to),
    'time_zone', marketing.calendar_time_zone(p_tenant),
    'can_manage', v_manages);
END;
$$;
REVOKE ALL ON FUNCTION marketing.blackout_list(UUID, DATE, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.blackout_list(UUID, DATE, DATE) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.blackout_save(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_start DATE;
  v_end DATE;
  v_reason TEXT := btrim(coalesce(p_data->>'reason', ''));
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  BEGIN
    v_start := (p_data->>'starts_on')::date;
    v_end := coalesce(nullif(p_data->>'ends_on', '')::date, v_start);
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'Pick valid dates';
  END;
  IF v_start IS NULL THEN RAISE EXCEPTION 'Pick a start date'; END IF;
  IF v_end < v_start THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  IF v_end - v_start > 366 THEN RAISE EXCEPTION 'A blackout can be at most a year long'; END IF;
  IF v_reason = '' THEN RAISE EXCEPTION 'Say why, for example a holiday'; END IF;
  IF length(v_reason) > 200 THEN RAISE EXCEPTION 'Keep the reason under 200 characters'; END IF;
  INSERT INTO marketing.blackout_days (tenant_id, starts_on, ends_on, reason, created_by)
  VALUES (p_tenant, v_start, v_end, v_reason, auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION marketing.blackout_save(UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.blackout_save(UUID, JSONB) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.blackout_delete(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM marketing.blackout_days WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Blackout not found'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION marketing.blackout_delete(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.blackout_delete(UUID, UUID) TO authenticated;
