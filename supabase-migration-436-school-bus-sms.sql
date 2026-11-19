-- 436: School bus text alerts
--   When the bus is near a stop (or arrives), text each guardian of the students at that stop.
--   Off until the school switches it on. Uses the school's own SMS connection (Twilio) and the
--   existing SMS queue, which re-checks opt-in before every text; demo companies stay in test mode.
-- Additive only.

CREATE TABLE IF NOT EXISTS learning.school_bus_sms (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled boolean NOT NULL DEFAULT false,
  on_near boolean NOT NULL DEFAULT true,
  on_arrived boolean NOT NULL DEFAULT false,
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE learning.school_bus_sms ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON learning.school_bus_sms FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION learning.school_bus_sms_get(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN jsonb_build_object(
    'settings', coalesce((SELECT to_jsonb(s) - 'tenant_id' FROM learning.school_bus_sms s WHERE tenant_id = p_tenant),
                         jsonb_build_object('enabled', false, 'on_near', true, 'on_arrived', false)),
    'sms_mode', (SELECT mode FROM marketing.sms_connections WHERE tenant_id = p_tenant),
    'guardians_opted_in', (SELECT count(DISTINCT g.id) FROM learning.school_guardians g JOIN crm.contacts c ON c.id = g.contact_id
        JOIN marketing.sms_consents k ON k.tenant_id = g.tenant_id AND k.status = 'opted_in'
          AND k.phone = marketing.wa_phone(c.phone, marketing.sms_cc(p_tenant))
        WHERE g.tenant_id = p_tenant),
    'guardians', (SELECT count(*) FROM learning.school_guardians WHERE tenant_id = p_tenant),
    'sent_today', (SELECT count(*) FROM marketing.sms_messages m JOIN marketing.sms_campaigns k ON k.id = m.campaign_id
        WHERE m.tenant_id = p_tenant AND k.name LIKE 'Bus alert:%' AND m.created_at::date = current_date));
END $$;

CREATE OR REPLACE FUNCTION learning.school_bus_sms_set(p_tenant uuid, p_enabled boolean, p_on_near boolean, p_on_arrived boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(p_enabled, false) AND NOT EXISTS (SELECT 1 FROM marketing.sms_connections WHERE tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Connect your SMS account under Marketing, SMS first';
  END IF;
  INSERT INTO learning.school_bus_sms (tenant_id, enabled, on_near, on_arrived, updated_by)
  VALUES (p_tenant, coalesce(p_enabled, false), coalesce(p_on_near, true), coalesce(p_on_arrived, false), auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = excluded.enabled, on_near = excluded.on_near, on_arrived = excluded.on_arrived,
    updated_by = excluded.updated_by, updated_at = now();
  RETURN learning.school_bus_sms_get(p_tenant);
END $$;

-- Queues the texts for one alert. Never blocks the alert itself.
CREATE OR REPLACE FUNCTION learning.school_bus_sms_alert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s learning.school_bus_sms; rt text; st text; v_mode text; camp uuid; body text; n int;
BEGIN
  SELECT * INTO s FROM learning.school_bus_sms WHERE tenant_id = NEW.tenant_id;
  IF NOT coalesce(s.enabled, false) OR (NEW.kind = 'near' AND NOT s.on_near) OR (NEW.kind = 'arrived' AND NOT s.on_arrived) THEN RETURN NEW; END IF;
  BEGIN
    SELECT name INTO rt FROM learning.school_routes WHERE id = NEW.route_id;
    SELECT name INTO st FROM learning.school_route_stops WHERE id = NEW.stop_id;
    v_mode := coalesce((SELECT mode FROM marketing.sms_connections WHERE tenant_id = NEW.tenant_id), 'test');
    IF coalesce(demo.is_demo_tenant(NEW.tenant_id), false) THEN v_mode := 'test'; END IF;
    body := CASE NEW.kind WHEN 'near' THEN 'The school bus (' || rt || ') is near ' || st || '. Please be ready.'
                          ELSE 'The school bus (' || rt || ') has arrived at ' || st || '.' END;
    INSERT INTO marketing.sms_campaigns (tenant_id, name, body, status, mode, launched_at)
    VALUES (NEW.tenant_id, left('Bus alert: ' || rt || ', ' || NEW.kind || ', ' || st || ', ' || NEW.day, 120), left(body, 1000), 'sending', v_mode, now())
    RETURNING id INTO camp;
    INSERT INTO marketing.sms_messages (tenant_id, campaign_id, phone, name)
    SELECT DISTINCT ON (k.phone) NEW.tenant_id, camp, k.phone, gc.name
    FROM learning.school_route_students rs
    JOIN learning.school_guardian_students gs ON gs.tenant_id = rs.tenant_id AND gs.contact_id = rs.contact_id
    JOIN learning.school_guardians g ON g.id = gs.guardian_id
    JOIN crm.contacts gc ON gc.id = g.contact_id
    JOIN marketing.sms_consents k ON k.tenant_id = NEW.tenant_id AND k.status = 'opted_in'
      AND k.phone = marketing.wa_phone(gc.phone, marketing.sms_cc(NEW.tenant_id))
    WHERE rs.tenant_id = NEW.tenant_id AND rs.stop_id = NEW.stop_id AND (rs.starts_on IS NULL OR rs.starts_on <= NEW.day)
    ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n = 0 THEN DELETE FROM marketing.sms_campaigns WHERE id = camp; END IF;
  EXCEPTION WHEN others THEN
    RAISE WARNING 'school bus sms skipped: %', SQLERRM;
  END;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS school_bus_sms_alert ON learning.school_stop_alerts;
CREATE TRIGGER school_bus_sms_alert AFTER INSERT ON learning.school_stop_alerts
  FOR EACH ROW EXECUTE FUNCTION learning.school_bus_sms_alert();

REVOKE ALL ON FUNCTION learning.school_bus_sms_alert() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION learning.school_bus_sms_get(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION learning.school_bus_sms_set(uuid, boolean, boolean, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION learning.school_bus_sms_get(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION learning.school_bus_sms_set(uuid, boolean, boolean, boolean) TO authenticated;

UPDATE accounting.industry_packs SET version = version + 1, updated_at = now(),
  pack = pack || jsonb_build_object('coming', '[]'::jsonb, 'readiness', 'ready')
WHERE code = 'school';

NOTIFY pgrst, 'reload schema';
