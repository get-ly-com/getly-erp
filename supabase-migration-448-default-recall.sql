-- 448: A company-wide default recall period for booking services (after 446).
-- New services start with default_recall_months unless they set their own; existing services are not changed, and a
-- service can still be cleared to "no recall" on the Services page. Set on Scheduler > Follow-up with the other reminders.

ALTER TABLE scheduler.reminder_settings ADD COLUMN IF NOT EXISTS default_recall_months int CHECK (default_recall_months BETWEEN 1 AND 60);

CREATE OR REPLACE FUNCTION scheduler.service_default_recall()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NEW.recall_months IS NULL THEN
    SELECT default_recall_months INTO NEW.recall_months FROM scheduler.reminder_settings WHERE tenant_id = NEW.tenant_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS service_default_recall ON scheduler.services;
CREATE TRIGGER service_default_recall BEFORE INSERT ON scheduler.services
  FOR EACH ROW EXECUTE FUNCTION scheduler.service_default_recall();

CREATE OR REPLACE FUNCTION scheduler.reminder_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s scheduler.reminder_settings;
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM scheduler.reminder_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'appointment_enabled', coalesce(s.appointment_enabled, false),
    'hours_before', coalesce(s.hours_before, 24),
    'recall_enabled', coalesce(s.recall_enabled, false),
    'default_recall_months', s.default_recall_months,
    'reply_to', s.reply_to,
    'can_manage', scheduler.is_manager(p_tenant),
    'email_connected', accounting.email_connected(),
    'booking_page', EXISTS (SELECT 1 FROM scheduler.settings WHERE tenant_id = p_tenant AND booking_enabled AND booking_key IS NOT NULL),
    'recall', coalesce((SELECT jsonb_object_agg(id, recall_months) FROM scheduler.services WHERE tenant_id = p_tenant AND recall_months IS NOT NULL), '{}'::jsonb),
    'emails', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'kind', g.kind, 'to', g.to_address, 'subject', g.subject, 'status', g.status,
        'error', g.error, 'created_at', g.created_at, 'sent_at', g.sent_at, 'customer_name', b.customer_name, 'starts_at', b.starts_at) ORDER BY g.created_at DESC)
      FROM (SELECT * FROM scheduler.reminder_emails WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 50) g
      JOIN scheduler.bookings b ON b.id = g.booking_id), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION scheduler.reminder_settings_save(p_tenant uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE hours int; reply text := nullif(btrim(coalesce(p_data->>'reply_to', '')), '');
  recall_raw text := nullif(btrim(coalesce(p_data->>'default_recall_months', '')), ''); recall int;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF coalesce(p_data->>'hours_before', '') !~ '^\d{1,3}$' OR (p_data->>'hours_before')::int NOT BETWEEN 1 AND 168 THEN
    RAISE EXCEPTION 'Send the reminder between 1 and 168 hours before';
  END IF;
  hours := (p_data->>'hours_before')::int;
  IF reply IS NOT NULL AND reply !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid reply-to email'; END IF;
  IF recall_raw IS NOT NULL AND (recall_raw !~ '^\d{1,2}$' OR recall_raw::int NOT BETWEEN 1 AND 60) THEN
    RAISE EXCEPTION 'Default recall is 1 to 60 months, or leave it empty';
  END IF;
  recall := recall_raw::int;
  INSERT INTO scheduler.reminder_settings (tenant_id, appointment_enabled, hours_before, recall_enabled, default_recall_months, reply_to, updated_by, updated_at)
  VALUES (p_tenant, coalesce((p_data->>'appointment_enabled')::boolean, false), hours, coalesce((p_data->>'recall_enabled')::boolean, false), recall, reply, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET appointment_enabled = EXCLUDED.appointment_enabled, hours_before = EXCLUDED.hours_before,
    recall_enabled = EXCLUDED.recall_enabled, default_recall_months = EXCLUDED.default_recall_months, reply_to = EXCLUDED.reply_to,
    updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN scheduler.reminder_overview(p_tenant);
END;
$$;

REVOKE ALL ON FUNCTION scheduler.service_default_recall() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION scheduler.reminder_overview(uuid), scheduler.reminder_settings_save(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION scheduler.reminder_overview(uuid), scheduler.reminder_settings_save(uuid, jsonb) TO authenticated;
