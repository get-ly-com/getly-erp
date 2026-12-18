-- 6960 Marketing guardrails: the three Salesforce gaps that were really missing.
--  1. Contact limits   - cap marketing messages per person per day/week across email, SMS and WhatsApp,
--                        and hold messages queued in quiet hours until morning (tenant time zone).
--  2. Campaign budgets - planned spend per campaign tag and period vs actual (spend log + campaign cost).
--  3. Engagement score - email opens/clicks, site visits and form fills add points to the lead score;
--                        a new lead that crosses the threshold is handed to sales with a call task.
-- Everything is OFF by default: nothing changes for a company until a manager turns it on.
-- A/B testing already exists (marketing.ab_tests, 1100-series) and is not touched here.

-- ───────────────────────── 1. Contact limits ─────────────────────────

CREATE TABLE IF NOT EXISTS marketing.contact_limits (
  tenant_id    UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled      BOOLEAN NOT NULL DEFAULT false,
  max_per_day  INT NOT NULL DEFAULT 1 CHECK (max_per_day BETWEEN 1 AND 10),
  max_per_week INT NOT NULL DEFAULT 3 CHECK (max_per_week BETWEEN 1 AND 50),
  quiet_on     BOOLEAN NOT NULL DEFAULT true,
  quiet_start  SMALLINT NOT NULL DEFAULT 21 CHECK (quiet_start BETWEEN 0 AND 23),
  quiet_end    SMALLINT NOT NULL DEFAULT 8 CHECK (quiet_end BETWEEN 0 AND 23),
  time_zone    TEXT NOT NULL DEFAULT 'UTC',
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (max_per_day <= max_per_week)
);
ALTER TABLE marketing.contact_limits ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS marketing.contact_limit_log (
  id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel     TEXT NOT NULL CHECK (channel IN ('email', 'sms', 'whatsapp')),
  address     TEXT NOT NULL CHECK (length(address) <= 254),
  action      TEXT NOT NULL CHECK (action IN ('skipped', 'delayed')),
  reason      TEXT NOT NULL CHECK (length(reason) <= 200),
  campaign_id UUID,
  at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_contact_limit_log_tenant ON marketing.contact_limit_log (tenant_id, at DESC);
ALTER TABLE marketing.contact_limit_log ENABLE ROW LEVEL SECURITY;

-- Indexes so the per-person count stays cheap as the tables grow
CREATE INDEX IF NOT EXISTS idx_marketing_sends_person ON marketing.sends (tenant_id, lower(address), created_at DESC);
CREATE INDEX IF NOT EXISTS idx_sms_messages_person ON marketing.sms_messages (tenant_id, phone, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_wa_messages_person ON marketing.wa_messages (tenant_id, phone, created_at DESC);

-- Marketing messages (not receipts, tests or follow-ups) one person got or is about to get since p_since.
-- A person is matched by email address, phone number or CRM contact across all three channels.
CREATE OR REPLACE FUNCTION marketing.messages_to_person(p_tenant UUID, p_email TEXT, p_phone TEXT, p_contact UUID, p_since TIMESTAMPTZ)
RETURNS INT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT (
    (SELECT count(*) FROM marketing.sends s
      WHERE s.tenant_id = p_tenant AND s.created_at >= p_since
        AND s.kind IN ('campaign', 'journey') AND s.status NOT IN ('failed', 'bounced', 'skipped', 'cancelled')
        AND ((p_email IS NOT NULL AND lower(s.address) = p_email)
          OR (p_phone IS NOT NULL AND s.channel = 'sms' AND s.address = p_phone)
          OR (p_contact IS NOT NULL AND s.contact_id = p_contact)))
    + (SELECT count(*) FROM marketing.sms_messages m
      WHERE m.tenant_id = p_tenant AND m.created_at >= p_since AND m.campaign_id IS NOT NULL
        AND m.status NOT IN ('failed', 'skipped') AND p_phone IS NOT NULL AND m.phone = p_phone)
    + (SELECT count(*) FROM marketing.wa_messages w
      WHERE w.tenant_id = p_tenant AND w.created_at >= p_since AND w.campaign_id IS NOT NULL
        AND w.status NOT IN ('failed', 'skipped')
        AND ((p_phone IS NOT NULL AND w.phone = p_phone) OR (p_contact IS NOT NULL AND w.contact_id = p_contact)))
  )::int;
$$;
REVOKE ALL ON FUNCTION marketing.messages_to_person(UUID, TEXT, TEXT, UUID, TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;

-- When the next allowed send time is, or NULL if now is outside quiet hours.
CREATE OR REPLACE FUNCTION marketing.quiet_until(p_limits marketing.contact_limits)
RETURNS TIMESTAMPTZ
LANGUAGE plpgsql STABLE SET search_path = ''
AS $$
DECLARE
  v_local TIMESTAMP := now() AT TIME ZONE p_limits.time_zone;
  v_hour INT := extract(hour FROM v_local);
  v_quiet BOOLEAN;
  v_wake TIMESTAMP;
BEGIN
  IF NOT p_limits.quiet_on OR p_limits.quiet_start = p_limits.quiet_end THEN RETURN NULL; END IF;
  IF p_limits.quiet_start < p_limits.quiet_end THEN
    v_quiet := v_hour >= p_limits.quiet_start AND v_hour < p_limits.quiet_end;
  ELSE
    v_quiet := v_hour >= p_limits.quiet_start OR v_hour < p_limits.quiet_end;
  END IF;
  IF NOT v_quiet THEN RETURN NULL; END IF;
  v_wake := date_trunc('day', v_local) + make_interval(hours => p_limits.quiet_end);
  IF v_wake <= v_local THEN v_wake := v_wake + interval '1 day'; END IF;
  RETURN v_wake AT TIME ZONE p_limits.time_zone;
END;
$$;

-- BEFORE INSERT on the three outbound queues. Skips a message over the cap, delays one queued in quiet hours.
CREATE OR REPLACE FUNCTION marketing.contact_limit_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  lim marketing.contact_limits;
  v_channel TEXT;
  v_email TEXT;
  v_phone TEXT;
  v_contact UUID;
  v_address TEXT;
  v_day INT;
  v_week INT;
  v_reason TEXT;
  v_wake TIMESTAMPTZ;
BEGIN
  SELECT * INTO lim FROM marketing.contact_limits c WHERE c.tenant_id = NEW.tenant_id AND c.enabled;
  IF NOT FOUND THEN RETURN NEW; END IF;

  IF TG_TABLE_NAME = 'sends' THEN
    IF NEW.kind NOT IN ('campaign', 'journey') OR NEW.status <> 'queued' THEN RETURN NEW; END IF;
    v_channel := NEW.channel;
    v_address := NEW.address;
    v_contact := NEW.contact_id;
    IF NEW.channel = 'email' THEN v_email := lower(NEW.address); ELSE v_phone := NEW.address; END IF;
  ELSE
    IF NEW.campaign_id IS NULL OR NEW.status <> 'queued' THEN RETURN NEW; END IF;
    v_channel := CASE TG_TABLE_NAME WHEN 'sms_messages' THEN 'sms' ELSE 'whatsapp' END;
    v_phone := NEW.phone;
    v_address := NEW.phone;
    IF TG_TABLE_NAME = 'wa_messages' THEN v_contact := NEW.contact_id; END IF;
  END IF;
  IF v_address IS NULL THEN RETURN NEW; END IF;

  v_day := marketing.messages_to_person(NEW.tenant_id, v_email, v_phone, v_contact, now() - interval '1 day');
  v_week := marketing.messages_to_person(NEW.tenant_id, v_email, v_phone, v_contact, now() - interval '7 days');
  IF v_day >= lim.max_per_day THEN
    v_reason := format('Contact limit: already %s message%s today', v_day, CASE WHEN v_day = 1 THEN '' ELSE 's' END);
  ELSIF v_week >= lim.max_per_week THEN
    v_reason := format('Contact limit: already %s messages this week', v_week);
  END IF;

  IF v_reason IS NOT NULL THEN
    NEW.status := 'skipped';
    IF TG_TABLE_NAME = 'sends' THEN NEW.last_error := v_reason; ELSE NEW.error := v_reason; END IF;
    INSERT INTO marketing.contact_limit_log (tenant_id, channel, address, action, reason, campaign_id)
    VALUES (NEW.tenant_id, v_channel, left(v_address, 254), 'skipped', v_reason, NEW.campaign_id);
    RETURN NEW;
  END IF;

  v_wake := marketing.quiet_until(lim);
  IF v_wake IS NOT NULL THEN
    IF TG_TABLE_NAME = 'sends' THEN
      NEW.next_at := greatest(coalesce(NEW.next_at, now()), v_wake);
    ELSE
      NEW.next_attempt_at := greatest(coalesce(NEW.next_attempt_at, now()), v_wake);
    END IF;
    INSERT INTO marketing.contact_limit_log (tenant_id, channel, address, action, reason, campaign_id)
    VALUES (NEW.tenant_id, v_channel, left(v_address, 254), 'delayed',
      format('Quiet hours: held until %s:00', lpad(lim.quiet_end::text, 2, '0')), NEW.campaign_id);
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION marketing.contact_limit_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS y_contact_limit ON marketing.sends;
CREATE TRIGGER y_contact_limit BEFORE INSERT ON marketing.sends FOR EACH ROW EXECUTE FUNCTION marketing.contact_limit_guard();
DROP TRIGGER IF EXISTS y_contact_limit ON marketing.sms_messages;
CREATE TRIGGER y_contact_limit BEFORE INSERT ON marketing.sms_messages FOR EACH ROW EXECUTE FUNCTION marketing.contact_limit_guard();
DROP TRIGGER IF EXISTS y_contact_limit ON marketing.wa_messages;
CREATE TRIGGER y_contact_limit BEFORE INSERT ON marketing.wa_messages FOR EACH ROW EXECUTE FUNCTION marketing.contact_limit_guard();

-- Is the caller a manager? (require_manager raises when not)
CREATE OR REPLACE FUNCTION marketing.caller_manages(p_tenant UUID)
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
REVOKE ALL ON FUNCTION marketing.caller_manages(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.caller_manages(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.contact_limits_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  lim marketing.contact_limits;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO lim FROM marketing.contact_limits WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN lim := ROW(p_tenant, false, 1, 3, true, 21, 8, 'UTC', now())::marketing.contact_limits; END IF;
  RETURN json_build_object(
    'settings', json_build_object('enabled', lim.enabled, 'max_per_day', lim.max_per_day, 'max_per_week', lim.max_per_week,
      'quiet_on', lim.quiet_on, 'quiet_start', lim.quiet_start, 'quiet_end', lim.quiet_end, 'time_zone', lim.time_zone),
    'stats', (SELECT json_build_object(
        'skipped', count(*) FILTER (WHERE action = 'skipped'),
        'delayed', count(*) FILTER (WHERE action = 'delayed'))
      FROM marketing.contact_limit_log WHERE tenant_id = p_tenant AND at >= now() - interval '30 days'),
    'busiest', (SELECT coalesce(json_agg(b ORDER BY b.messages DESC), '[]'::json) FROM (
        SELECT lower(address) AS address, count(*) AS messages FROM marketing.sends
        WHERE tenant_id = p_tenant AND kind IN ('campaign', 'journey') AND created_at >= now() - interval '7 days'
          AND status NOT IN ('failed', 'bounced', 'skipped', 'cancelled')
        GROUP BY 1 HAVING count(*) > 1 ORDER BY 2 DESC LIMIT 10) b),
    'best_hour', (SELECT extract(hour FROM opened_at AT TIME ZONE lim.time_zone)::int FROM marketing.sends
        WHERE tenant_id = p_tenant AND opened_at IS NOT NULL AND opened_at >= now() - interval '90 days'
        GROUP BY 1 HAVING count(*) >= 5 ORDER BY count(*) DESC LIMIT 1),
    'log', (SELECT coalesce(json_agg(l ORDER BY l.at DESC), '[]'::json) FROM (
        SELECT g.channel, g.address, g.action, g.reason, g.at, c.name AS campaign
        FROM marketing.contact_limit_log g LEFT JOIN marketing.campaigns c ON c.id = g.campaign_id
        WHERE g.tenant_id = p_tenant ORDER BY g.at DESC LIMIT 50) l),
    'can_manage', marketing.caller_manages(p_tenant));
END;
$$;
GRANT EXECUTE ON FUNCTION marketing.contact_limits_overview(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.contact_limits_save(p_tenant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_day INT := coalesce(nullif(p_data->>'max_per_day', '')::int, 1);
  v_week INT := coalesce(nullif(p_data->>'max_per_week', '')::int, 3);
  v_start INT := coalesce(nullif(p_data->>'quiet_start', '')::int, 21);
  v_end INT := coalesce(nullif(p_data->>'quiet_end', '')::int, 8);
  v_tz TEXT := coalesce(nullif(btrim(p_data->>'time_zone'), ''), 'UTC');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_day NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'Messages per day must be between 1 and 10'; END IF;
  IF v_week NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'Messages per week must be between 1 and 50'; END IF;
  IF v_day > v_week THEN RAISE EXCEPTION 'The daily limit can''t be more than the weekly limit'; END IF;
  IF v_start NOT BETWEEN 0 AND 23 OR v_end NOT BETWEEN 0 AND 23 THEN RAISE EXCEPTION 'Quiet hours must be between 0 and 23'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = v_tz) THEN RAISE EXCEPTION 'Unknown time zone %', v_tz; END IF;
  INSERT INTO marketing.contact_limits AS c (tenant_id, enabled, max_per_day, max_per_week, quiet_on, quiet_start, quiet_end, time_zone, updated_at)
  VALUES (p_tenant, coalesce((p_data->>'enabled')::boolean, false), v_day, v_week, coalesce((p_data->>'quiet_on')::boolean, true),
    v_start, v_end, v_tz, now())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, max_per_day = EXCLUDED.max_per_day,
    max_per_week = EXCLUDED.max_per_week, quiet_on = EXCLUDED.quiet_on, quiet_start = EXCLUDED.quiet_start,
    quiet_end = EXCLUDED.quiet_end, time_zone = EXCLUDED.time_zone, updated_at = now();
END;
$$;
GRANT EXECUTE ON FUNCTION marketing.contact_limits_save(UUID, JSONB) TO authenticated;

-- ───────────────────────── 2. Campaign budgets ─────────────────────────

CREATE TABLE IF NOT EXISTS marketing.budgets (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  utm_campaign  TEXT NOT NULL CHECK (utm_campaign ~ '^[a-z0-9][a-z0-9_.-]{0,99}$'),
  starts_on     DATE NOT NULL,
  ends_on       DATE NOT NULL,
  amount        NUMERIC(14, 2) NOT NULL CHECK (amount > 0 AND amount <= 100000000),
  alert_percent INT NOT NULL DEFAULT 90 CHECK (alert_percent BETWEEN 50 AND 100),
  note          TEXT CHECK (length(note) <= 200),
  created_by    UUID DEFAULT auth.uid(),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on),
  UNIQUE (tenant_id, utm_campaign, starts_on)
);
CREATE INDEX IF NOT EXISTS idx_marketing_budgets_tenant ON marketing.budgets (tenant_id, starts_on);
ALTER TABLE marketing.budgets ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION marketing.budget_overview(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN RAISE EXCEPTION 'Choose a start date on or before the end date'; END IF;
  WITH b AS (
    SELECT * FROM marketing.budgets WHERE tenant_id = p_tenant AND starts_on <= p_to AND ends_on >= p_from
  ), actual AS (
    SELECT b.id,
      coalesce((SELECT sum(s.amount) FROM marketing.spend s
        WHERE s.tenant_id = p_tenant AND s.utm_campaign = b.utm_campaign AND s.spent_on BETWEEN b.starts_on AND b.ends_on), 0)
      + coalesce((SELECT sum(c.cost) FROM marketing.campaigns c
        WHERE c.tenant_id = p_tenant AND c.cost > 0 AND coalesce(c.utm_campaign, marketing.utm_key(c.name)) = b.utm_campaign
          AND coalesce(c.sent_at, c.started_at, c.created_at)::date BETWEEN b.starts_on AND b.ends_on), 0) AS spent,
      (SELECT count(*) FROM crm.leads l
        WHERE l.tenant_id = p_tenant AND marketing.utm_key(l.campaign) = b.utm_campaign
          AND l.created_at::date BETWEEN b.starts_on AND b.ends_on) AS leads,
      (SELECT count(*) FROM crm.leads l
        WHERE l.tenant_id = p_tenant AND marketing.utm_key(l.campaign) = b.utm_campaign AND l.status = 'converted'
          AND l.created_at::date BETWEEN b.starts_on AND b.ends_on) AS converted
    FROM b
  ), rows AS (
    SELECT b.id, b.utm_campaign, b.starts_on, b.ends_on, b.amount, b.alert_percent, b.note, a.spent, a.leads, a.converted,
      round(100 * a.spent / b.amount, 1) AS used_percent,
      CASE WHEN a.leads > 0 THEN round(a.spent / a.leads, 2) END AS cost_per_lead,
      CASE WHEN a.spent > b.amount THEN 'over'
           WHEN 100 * a.spent / b.amount >= b.alert_percent THEN 'near'
           ELSE 'ok' END AS state,
      -- On pace? Share of the period gone vs share of the budget used.
      round(100 * least(1, greatest(0, (current_date - b.starts_on + 1)::numeric / (b.ends_on - b.starts_on + 1))), 1) AS time_percent
    FROM b JOIN actual a ON a.id = b.id
  ), unbudgeted AS (
    SELECT s.utm_campaign, sum(s.amount) AS spent FROM marketing.spend s
    WHERE s.tenant_id = p_tenant AND s.spent_on BETWEEN p_from AND p_to
      AND NOT EXISTS (SELECT 1 FROM marketing.budgets x WHERE x.tenant_id = p_tenant AND x.utm_campaign = s.utm_campaign
        AND s.spent_on BETWEEN x.starts_on AND x.ends_on)
    GROUP BY 1
  )
  SELECT json_build_object(
    'currency', accounting.base_currency(p_tenant),
    'budgets', (SELECT coalesce(json_agg(r ORDER BY r.state = 'ok', r.used_percent DESC), '[]'::json) FROM rows r),
    'totals', (SELECT json_build_object('planned', coalesce(sum(amount), 0), 'spent', coalesce(sum(spent), 0),
        'leads', coalesce(sum(leads), 0), 'over', count(*) FILTER (WHERE state = 'over'), 'near', count(*) FILTER (WHERE state = 'near'))
      FROM rows),
    'unbudgeted', (SELECT coalesce(json_agg(u ORDER BY u.spent DESC), '[]'::json) FROM unbudgeted u),
    'tags', (SELECT coalesce(json_agg(DISTINCT k), '[]'::json) FROM (
        SELECT utm_campaign AS k FROM marketing.spend WHERE tenant_id = p_tenant
        UNION SELECT utm_campaign FROM marketing.campaigns WHERE tenant_id = p_tenant AND utm_campaign IS NOT NULL) t),
    'can_manage', marketing.caller_manages(p_tenant)
  ) INTO result;
  RETURN result;
END;
$$;
GRANT EXECUTE ON FUNCTION marketing.budget_overview(UUID, DATE, DATE) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.budget_save(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID := nullif(p_data->>'id', '')::uuid;
  v_key TEXT := marketing.utm_key(p_data->>'utm_campaign');
  v_amount NUMERIC := nullif(p_data->>'amount', '')::numeric;
  v_start DATE := nullif(p_data->>'starts_on', '')::date;
  v_end DATE := nullif(p_data->>'ends_on', '')::date;
  v_alert INT := coalesce(nullif(p_data->>'alert_percent', '')::int, 90);
  v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_key IS NULL THEN RAISE EXCEPTION 'Enter the campaign tag, the utm_campaign in your links'; END IF;
  IF v_amount IS NULL OR v_amount <= 0 OR v_amount > 100000000 THEN RAISE EXCEPTION 'Enter the budget amount'; END IF;
  IF v_start IS NULL OR v_end IS NULL OR v_end < v_start THEN RAISE EXCEPTION 'Choose a start date on or before the end date'; END IF;
  IF v_alert NOT BETWEEN 50 AND 100 THEN RAISE EXCEPTION 'Warn at between 50%% and 100%%'; END IF;
  IF length(v_note) > 200 THEN RAISE EXCEPTION 'Keep the note under 200 characters'; END IF;
  IF EXISTS (SELECT 1 FROM marketing.budgets b WHERE b.tenant_id = p_tenant AND b.utm_campaign = v_key
      AND b.id IS DISTINCT FROM v_id AND b.starts_on <= v_end AND b.ends_on >= v_start) THEN
    RAISE EXCEPTION 'There is already a budget for % in those dates', v_key;
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO marketing.budgets (tenant_id, utm_campaign, starts_on, ends_on, amount, alert_percent, note)
    VALUES (p_tenant, v_key, v_start, v_end, round(v_amount, 2), v_alert, v_note) RETURNING id INTO v_id;
  ELSE
    UPDATE marketing.budgets SET utm_campaign = v_key, starts_on = v_start, ends_on = v_end, amount = round(v_amount, 2),
      alert_percent = v_alert, note = v_note
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Budget not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;
GRANT EXECUTE ON FUNCTION marketing.budget_save(UUID, JSONB) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.budget_delete(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM marketing.budgets WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Budget not found'; END IF;
END;
$$;
GRANT EXECUTE ON FUNCTION marketing.budget_delete(UUID, UUID) TO authenticated;

-- ───────────────────── 3. Engagement score + sales hand-off ─────────────────────

ALTER TABLE crm.leads ADD COLUMN IF NOT EXISTS engagement_points INT NOT NULL DEFAULT 0;
ALTER TABLE crm.leads ADD COLUMN IF NOT EXISTS engagement_reasons JSONB NOT NULL DEFAULT '[]'::jsonb;
ALTER TABLE crm.leads ADD COLUMN IF NOT EXISTS handed_off_at TIMESTAMPTZ;

CREATE TABLE IF NOT EXISTS marketing.engagement_settings (
  tenant_id       UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled         BOOLEAN NOT NULL DEFAULT false,
  open_points     INT NOT NULL DEFAULT 2 CHECK (open_points BETWEEN 0 AND 20),
  click_points    INT NOT NULL DEFAULT 5 CHECK (click_points BETWEEN 0 AND 30),
  visit_points    INT NOT NULL DEFAULT 3 CHECK (visit_points BETWEEN 0 AND 20),
  form_points     INT NOT NULL DEFAULT 15 CHECK (form_points BETWEEN 0 AND 50),
  max_points      INT NOT NULL DEFAULT 40 CHECK (max_points BETWEEN 5 AND 100),
  window_days     INT NOT NULL DEFAULT 90 CHECK (window_days BETWEEN 7 AND 365),
  handoff_on      BOOLEAN NOT NULL DEFAULT true,
  handoff_score   INT NOT NULL DEFAULT 70 CHECK (handoff_score BETWEEN 10 AND 100),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE marketing.engagement_settings ENABLE ROW LEVEL SECURITY;

-- Same function as live (territories + routing version), with engagement points added before the 0-100 clamp.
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

  FOR scoring IN SELECT * FROM crm.score_rules r WHERE r.tenant_id = NEW.tenant_id LOOP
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

-- Recompute engagement points for one company's open leads, then hand hot new leads to sales.
CREATE OR REPLACE FUNCTION marketing.engagement_refresh(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  cfg marketing.engagement_settings;
  v_since TIMESTAMPTZ;
  v_scored INT := 0;
  v_handed INT := 0;
  h RECORD;
BEGIN
  SELECT * INTO cfg FROM marketing.engagement_settings WHERE tenant_id = p_tenant AND enabled;
  IF NOT FOUND THEN RETURN json_build_object('scored', 0, 'handed_off', 0); END IF;
  v_since := now() - make_interval(days => cfg.window_days);
  PERFORM set_config('crm.trusted', 'on', true);

  WITH facts AS (
    SELECT l.id,
      (SELECT count(*) FROM marketing.sends s WHERE s.tenant_id = p_tenant AND s.channel = 'email' AND s.opened_at >= v_since
         AND (s.lead_id = l.id OR (l.email IS NOT NULL AND lower(s.address) = l.email))) AS opens,
      (SELECT count(*) FROM marketing.sends s WHERE s.tenant_id = p_tenant AND s.channel = 'email' AND s.clicked_at >= v_since
         AND (s.lead_id = l.id OR (l.email IS NOT NULL AND lower(s.address) = l.email))) AS clicks,
      (SELECT count(*) FROM marketing.touches t WHERE t.tenant_id = p_tenant AND t.kind = 'visit' AND t.at >= v_since
         AND (t.lead_id = l.id OR (l.email IS NOT NULL AND t.email = l.email))) AS visits,
      (l.from_form OR EXISTS (SELECT 1 FROM marketing.touches t WHERE t.tenant_id = p_tenant AND t.kind = 'form' AND t.at >= v_since
         AND (t.lead_id = l.id OR (l.email IS NOT NULL AND t.email = l.email)))) AS form
    FROM crm.leads l
    WHERE l.tenant_id = p_tenant AND l.status IN ('new', 'working')
  ), pts AS (
    SELECT f.id,
      jsonb_strip_nulls(jsonb_build_array(
        CASE WHEN f.opens > 0 AND cfg.open_points > 0 THEN jsonb_build_object('label', least(f.opens, 5) || ' email open' || CASE WHEN least(f.opens, 5) = 1 THEN '' ELSE 's' END, 'points', cfg.open_points * least(f.opens, 5)) END,
        CASE WHEN f.clicks > 0 AND cfg.click_points > 0 THEN jsonb_build_object('label', least(f.clicks, 5) || ' email click' || CASE WHEN least(f.clicks, 5) = 1 THEN '' ELSE 's' END, 'points', cfg.click_points * least(f.clicks, 5)) END,
        CASE WHEN f.visits > 0 AND cfg.visit_points > 0 THEN jsonb_build_object('label', least(f.visits, 5) || ' site visit' || CASE WHEN least(f.visits, 5) = 1 THEN '' ELSE 's' END, 'points', cfg.visit_points * least(f.visits, 5)) END,
        CASE WHEN f.form AND cfg.form_points > 0 THEN jsonb_build_object('label', 'Filled in a form', 'points', cfg.form_points) END
      )) AS parts
    FROM facts f
  ), clean AS (
    SELECT p.id, coalesce(jsonb_agg(e) FILTER (WHERE e <> 'null'::jsonb), '[]'::jsonb) AS reasons,
      least(cfg.max_points, coalesce(sum((e->>'points')::int) FILTER (WHERE e <> 'null'::jsonb), 0))::int AS points
    FROM pts p LEFT JOIN LATERAL jsonb_array_elements(p.parts) e ON true
    GROUP BY p.id
  ), upd AS (
    UPDATE crm.leads l SET engagement_points = c.points,
      engagement_reasons = CASE WHEN c.points = 0 THEN '[]'::jsonb
        ELSE c.reasons || CASE WHEN c.points < (SELECT coalesce(sum((x->>'points')::int), 0) FROM jsonb_array_elements(c.reasons) x)
          THEN jsonb_build_array(jsonb_build_object('label', 'Engagement capped at ' || cfg.max_points, 'points',
            c.points - (SELECT coalesce(sum((x->>'points')::int), 0) FROM jsonb_array_elements(c.reasons) x)))
          ELSE '[]'::jsonb END END
    FROM clean c
    WHERE l.id = c.id AND (l.engagement_points IS DISTINCT FROM c.points)
    RETURNING l.id
  )
  SELECT count(*) INTO v_scored FROM upd;

  IF cfg.handoff_on THEN
    FOR h IN
      UPDATE crm.leads l SET status = 'working', handed_off_at = now()
      -- Only leads that actually engaged: turning this on must not dump every old lead on sales.
      WHERE l.tenant_id = p_tenant AND l.status = 'new' AND l.handed_off_at IS NULL AND l.score >= cfg.handoff_score
        AND l.engagement_points > 0
      RETURNING l.id, l.name, l.owner_id, l.score
    LOOP
      INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, lead_id, owner_id)
      VALUES (p_tenant, 'task', left('Hot lead from marketing: call ' || h.name, 200),
        'Score reached ' || h.score || '. Marketing handed this lead to sales.', current_date, h.id, h.owner_id);
      v_handed := v_handed + 1;
    END LOOP;
  END IF;

  RETURN json_build_object('scored', v_scored, 'handed_off', v_handed);
END;
$$;
REVOKE ALL ON FUNCTION marketing.engagement_refresh(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.engagement_tick()
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t UUID;
BEGIN
  FOR t IN SELECT tenant_id FROM marketing.engagement_settings WHERE enabled LOOP
    BEGIN
      PERFORM marketing.engagement_refresh(t);
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'engagement_refresh % failed: %', t, SQLERRM;
    END;
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION marketing.engagement_tick() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.engagement_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  cfg marketing.engagement_settings;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO cfg FROM marketing.engagement_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN cfg := ROW(p_tenant, false, 2, 5, 3, 15, 40, 90, true, 70, now())::marketing.engagement_settings; END IF;
  RETURN json_build_object(
    'settings', json_build_object('enabled', cfg.enabled, 'open_points', cfg.open_points, 'click_points', cfg.click_points,
      'visit_points', cfg.visit_points, 'form_points', cfg.form_points, 'max_points', cfg.max_points,
      'window_days', cfg.window_days, 'handoff_on', cfg.handoff_on, 'handoff_score', cfg.handoff_score),
    'stats', (SELECT json_build_object(
        'engaged', count(*) FILTER (WHERE engagement_points > 0),
        'ready', count(*) FILTER (WHERE status = 'new' AND score >= cfg.handoff_score AND handed_off_at IS NULL AND engagement_points > 0),
        'handed_30d', count(*) FILTER (WHERE handed_off_at >= now() - interval '30 days'),
        'converted_after', count(*) FILTER (WHERE handed_off_at IS NOT NULL AND status = 'converted'),
        'handed_all', count(*) FILTER (WHERE handed_off_at IS NOT NULL))
      FROM crm.leads WHERE tenant_id = p_tenant),
    'top', (SELECT coalesce(json_agg(x ORDER BY x.engagement_points DESC, x.score DESC), '[]'::json) FROM (
        SELECT id, name, company_name, status, score, engagement_points, engagement_reasons, handed_off_at
        FROM crm.leads WHERE tenant_id = p_tenant AND engagement_points > 0 AND status IN ('new', 'working')
        ORDER BY engagement_points DESC, score DESC LIMIT 20) x),
    'can_manage', marketing.caller_manages(p_tenant));
END;
$$;
GRANT EXECUTE ON FUNCTION marketing.engagement_overview(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.engagement_save(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v INT[];
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  v := ARRAY[coalesce(nullif(p_data->>'open_points', '')::int, 2), coalesce(nullif(p_data->>'click_points', '')::int, 5),
    coalesce(nullif(p_data->>'visit_points', '')::int, 3), coalesce(nullif(p_data->>'form_points', '')::int, 15),
    coalesce(nullif(p_data->>'max_points', '')::int, 40), coalesce(nullif(p_data->>'window_days', '')::int, 90),
    coalesce(nullif(p_data->>'handoff_score', '')::int, 70)];
  IF v[1] NOT BETWEEN 0 AND 20 THEN RAISE EXCEPTION 'Points per open must be 0 to 20'; END IF;
  IF v[2] NOT BETWEEN 0 AND 30 THEN RAISE EXCEPTION 'Points per click must be 0 to 30'; END IF;
  IF v[3] NOT BETWEEN 0 AND 20 THEN RAISE EXCEPTION 'Points per visit must be 0 to 20'; END IF;
  IF v[4] NOT BETWEEN 0 AND 50 THEN RAISE EXCEPTION 'Points for a form must be 0 to 50'; END IF;
  IF v[5] NOT BETWEEN 5 AND 100 THEN RAISE EXCEPTION 'The engagement cap must be 5 to 100'; END IF;
  IF v[6] NOT BETWEEN 7 AND 365 THEN RAISE EXCEPTION 'Look back between 7 and 365 days'; END IF;
  IF v[7] NOT BETWEEN 10 AND 100 THEN RAISE EXCEPTION 'The hand-off score must be 10 to 100'; END IF;
  INSERT INTO marketing.engagement_settings AS e (tenant_id, enabled, open_points, click_points, visit_points, form_points,
    max_points, window_days, handoff_on, handoff_score, updated_at)
  VALUES (p_tenant, coalesce((p_data->>'enabled')::boolean, false), v[1], v[2], v[3], v[4], v[5], v[6],
    coalesce((p_data->>'handoff_on')::boolean, true), v[7], now())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, open_points = EXCLUDED.open_points,
    click_points = EXCLUDED.click_points, visit_points = EXCLUDED.visit_points, form_points = EXCLUDED.form_points,
    max_points = EXCLUDED.max_points, window_days = EXCLUDED.window_days, handoff_on = EXCLUDED.handoff_on,
    handoff_score = EXCLUDED.handoff_score, updated_at = now();
  IF NOT coalesce((p_data->>'enabled')::boolean, false) THEN
    -- Turning it off takes the engagement points back out of every score.
    PERFORM set_config('crm.trusted', 'on', true);
    UPDATE crm.leads SET engagement_points = 0, engagement_reasons = '[]'::jsonb
    WHERE tenant_id = p_tenant AND engagement_points <> 0;
    RETURN json_build_object('scored', 0, 'handed_off', 0);
  END IF;
  RETURN marketing.engagement_refresh(p_tenant);
END;
$$;
GRANT EXECUTE ON FUNCTION marketing.engagement_save(UUID, JSONB) TO authenticated;

-- Hourly refresh for companies that turned it on
DO $$
BEGIN
  PERFORM cron.unschedule('marketing-engagement-score') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'marketing-engagement-score');
  PERFORM cron.schedule('marketing-engagement-score', '17 * * * *', 'SELECT marketing.engagement_tick()');
END $$;
