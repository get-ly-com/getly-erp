-- 5351 No-Show Guard (wave 6, pain: "no-shows and cancellations cost me")
-- Saved cards, deposits, no-show and late-cancel fees and booking reminders already exist (446, 981, 1040). Added:
--   1. Risk for each coming booking, from the customer's own history (past no-shows, late cancels), whether a deposit
--      or saved card holds it, and how far ahead it was booked. scheduler.noshow_board(p_tenant, p_days)
--   2. A waitlist for one-to-one appointments. When a booking is cancelled, everyone waiting for that service on that
--      day is messaged that a slot opened, with the booking page link. scheduler.appt_waitlist_add / _remove
--   3. Optional automatic no-show: once a booking is over by the grace time and nobody marked it, mark it no-show and
--      raise the service's no-show fee as before. OFF until an owner turns it on. Cron 'noshow-guard' every 15 minutes.

CREATE TABLE IF NOT EXISTS scheduler.noshow_settings (
  tenant_id     uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  auto_mark     boolean NOT NULL DEFAULT false,
  grace_minutes int NOT NULL DEFAULT 30 CHECK (grace_minutes BETWEEN 10 AND 1440),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  updated_by    uuid
);
ALTER TABLE scheduler.noshow_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON scheduler.noshow_settings FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS scheduler.appt_waitlist (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  service_id  uuid NOT NULL REFERENCES scheduler.services(id) ON DELETE CASCADE,
  name        text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  email       text CHECK (email IS NULL OR email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone       text CHECK (phone IS NULL OR length(phone) <= 30),
  from_date   date NOT NULL,
  to_date     date NOT NULL,
  note        text CHECK (note IS NULL OR length(note) <= 300),
  status      text NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting', 'offered', 'booked', 'removed')),
  offered_at  timestamptz,
  created_by  uuid,
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (to_date >= from_date),
  CHECK (email IS NOT NULL OR phone IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS appt_waitlist_lookup ON scheduler.appt_waitlist (tenant_id, service_id, status, from_date, to_date);
ALTER TABLE scheduler.appt_waitlist ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON scheduler.appt_waitlist FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION scheduler._noshow_staff(p_tenant uuid, p_manage boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT p_manage THEN
    PERFORM scheduler.require_staff(p_tenant);      -- same people who can mark attendance
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can change this';
  END IF;
END $$;

-- 1. Risk board
CREATE OR REPLACE FUNCTION scheduler.noshow_board(p_tenant uuid, p_days int DEFAULT 2)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_days int := least(greatest(coalesce(p_days, 2), 1), 14); v_rows jsonb;
BEGIN
  PERFORM scheduler._noshow_staff(p_tenant);
  WITH coming AS (
    SELECT b.*, s.name AS service, s.no_show_fee, s.deposit_pct, s.price
    FROM scheduler.bookings b JOIN scheduler.services s ON s.id = b.service_id
    WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.starts_at BETWEEN now() AND now() + make_interval(days => v_days)
  ), hist AS (
    SELECT c.id,
      (SELECT count(*) FROM scheduler.bookings h WHERE h.tenant_id = p_tenant AND h.id <> c.id AND h.starts_at < now()
         AND h.attendance = 'no_show'
         AND ((c.contact_id IS NOT NULL AND h.contact_id = c.contact_id) OR (c.customer_email IS NOT NULL AND lower(h.customer_email) = lower(c.customer_email)))) AS no_shows,
      (SELECT count(*) FROM scheduler.bookings h JOIN scheduler.services hs ON hs.id = h.service_id
         WHERE h.tenant_id = p_tenant AND h.id <> c.id AND h.status = 'cancelled' AND h.cancelled_at IS NOT NULL
         AND h.cancelled_at > h.starts_at - make_interval(hours => coalesce(hs.late_cancel_hours, 24))
         AND ((c.contact_id IS NOT NULL AND h.contact_id = c.contact_id) OR (c.customer_email IS NOT NULL AND lower(h.customer_email) = lower(c.customer_email)))) AS late_cancels,
      (SELECT count(*) FROM scheduler.bookings h WHERE h.tenant_id = p_tenant AND h.id <> c.id AND h.attendance = 'attended'
         AND ((c.contact_id IS NOT NULL AND h.contact_id = c.contact_id) OR (c.customer_email IS NOT NULL AND lower(h.customer_email) = lower(c.customer_email)))) AS visits,
      (c.deposit_invoice_id IS NOT NULL) AS has_deposit,
      EXISTS (SELECT 1 FROM scheduler.saved_cards sc WHERE sc.tenant_id = p_tenant AND sc.contact_id = c.contact_id AND sc.revoked_at IS NULL) AS has_card,
      extract(day FROM c.starts_at - c.created_at)::int AS days_ahead
    FROM coming c
  ), scored AS (
    SELECT c.*, h.no_shows, h.late_cancels, h.visits, h.has_deposit, h.has_card, h.days_ahead,
      least(100, h.no_shows * 35 + h.late_cancels * 15
                 + CASE WHEN h.visits = 0 AND h.no_shows = 0 AND h.late_cancels = 0 THEN 15 ELSE 0 END
                 + CASE WHEN h.days_ahead >= 14 THEN 10 ELSE 0 END
                 - CASE WHEN h.has_deposit THEN 30 ELSE 0 END
                 - CASE WHEN h.has_card THEN 20 ELSE 0 END
                 - least(h.visits, 5) * 3) AS score
    FROM coming c JOIN hist h ON h.id = c.id
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'starts_at', starts_at, 'service', service, 'customer', customer_name,
      'phone', customer_phone, 'email', customer_email,
      'no_shows', no_shows, 'late_cancels', late_cancels, 'visits', visits,
      'has_deposit', has_deposit, 'has_card', has_card, 'days_ahead', days_ahead,
      'risk', CASE WHEN greatest(score, 0) >= 40 THEN 'high' WHEN greatest(score, 0) >= 20 THEN 'medium' ELSE 'low' END,
      'score', greatest(score, 0),
      'reasons', to_jsonb(array_remove(ARRAY[
          CASE WHEN no_shows > 0 THEN no_shows || ' no-show' || CASE WHEN no_shows = 1 THEN '' ELSE 's' END || ' before' END,
          CASE WHEN late_cancels > 0 THEN late_cancels || ' late cancel' || CASE WHEN late_cancels = 1 THEN '' ELSE 's' END END,
          CASE WHEN visits = 0 AND no_shows = 0 AND late_cancels = 0 THEN 'First visit' END,
          CASE WHEN days_ahead >= 14 THEN 'Booked ' || days_ahead || ' days ahead' END,
          CASE WHEN NOT has_deposit AND NOT has_card THEN 'No deposit or card' END], NULL)),
      'action', CASE WHEN greatest(score, 0) >= 40 AND NOT has_deposit THEN 'Ask for a deposit or call to confirm'
                     WHEN greatest(score, 0) >= 20 THEN 'Call or message to confirm'
                     ELSE NULL END
    ) ORDER BY greatest(score, 0) DESC, starts_at), '[]')
  INTO v_rows FROM scored;

  RETURN jsonb_build_object(
    'days', v_days,
    'bookings', jsonb_array_length(v_rows),
    'high', (SELECT count(*) FROM jsonb_array_elements(v_rows) x WHERE x->>'risk' = 'high'),
    'medium', (SELECT count(*) FROM jsonb_array_elements(v_rows) x WHERE x->>'risk' = 'medium'),
    'settings', (SELECT jsonb_build_object('auto_mark', coalesce(s.auto_mark, false), 'grace_minutes', coalesce(s.grace_minutes, 30))
                 FROM (SELECT 1) one LEFT JOIN scheduler.noshow_settings s ON s.tenant_id = p_tenant),
    'waitlist', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'service', sv.name, 'service_id', w.service_id, 'name', w.name,
                   'email', w.email, 'phone', w.phone, 'from_date', w.from_date, 'to_date', w.to_date, 'status', w.status,
                   'offered_at', w.offered_at, 'note', w.note) ORDER BY w.from_date, w.created_at), '[]')
                 FROM scheduler.appt_waitlist w JOIN scheduler.services sv ON sv.id = w.service_id
                 WHERE w.tenant_id = p_tenant AND w.status IN ('waiting', 'offered') AND w.to_date >= current_date),
    'services', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name), '[]')
                 FROM scheduler.services WHERE tenant_id = p_tenant AND coalesce(is_active, true)),
    'rows', v_rows);
END $$;

CREATE OR REPLACE FUNCTION scheduler.noshow_settings_save(p_tenant uuid, p_auto_mark boolean, p_grace_minutes int DEFAULT 30)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM scheduler._noshow_staff(p_tenant, true);
  INSERT INTO scheduler.noshow_settings (tenant_id, auto_mark, grace_minutes, updated_by)
  VALUES (p_tenant, coalesce(p_auto_mark, false), least(greatest(coalesce(p_grace_minutes, 30), 10), 1440), auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET auto_mark = excluded.auto_mark, grace_minutes = excluded.grace_minutes, updated_at = now(), updated_by = auth.uid();
  RETURN jsonb_build_object('auto_mark', coalesce(p_auto_mark, false), 'grace_minutes', least(greatest(coalesce(p_grace_minutes, 30), 10), 1440));
END $$;

-- 2. Waitlist
CREATE OR REPLACE FUNCTION scheduler.appt_waitlist_add(p_tenant uuid, p_service uuid, p_name text, p_email text, p_phone text,
                                                       p_from date, p_to date, p_note text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM scheduler._noshow_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.services WHERE id = p_service AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Service not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose the days they can come'; END IF;
  IF p_to > current_date + 180 THEN RAISE EXCEPTION 'Pick days within the next 6 months'; END IF;
  INSERT INTO scheduler.appt_waitlist (tenant_id, service_id, name, email, phone, from_date, to_date, note, created_by)
  VALUES (p_tenant, p_service, btrim(p_name), nullif(btrim(coalesce(p_email, '')), ''), nullif(btrim(coalesce(p_phone, '')), ''),
          greatest(p_from, current_date), p_to, nullif(btrim(coalesce(p_note, '')), ''), auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.appt_waitlist_set(p_tenant uuid, p_id uuid, p_status text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM scheduler._noshow_staff(p_tenant);
  IF p_status NOT IN ('booked', 'removed', 'waiting') THEN RAISE EXCEPTION 'Choose booked, removed or waiting'; END IF;
  UPDATE scheduler.appt_waitlist SET status = p_status WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- When a booking is cancelled, offer the slot to people waiting for that service on that day
CREATE OR REPLACE FUNCTION scheduler.offer_freed_slot()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE w record; v_service text; v_when text; v_key text; v_link text; v_tz text;
BEGIN
  IF NEW.status <> 'cancelled' OR OLD.status = 'cancelled' OR NEW.starts_at <= now() THEN RETURN NEW; END IF;
  SELECT name INTO v_service FROM scheduler.services WHERE id = NEW.service_id;
  v_tz := coalesce(scheduler.tz(NEW.tenant_id), 'UTC');
  v_when := to_char(NEW.starts_at AT TIME ZONE v_tz, 'Dy DD Mon "at" HH24:MI');
  SELECT booking_key INTO v_key FROM scheduler.settings WHERE tenant_id = NEW.tenant_id;
  v_link := CASE WHEN v_key IS NOT NULL THEN accounting.app_url() || '/book/' || v_key END;
  FOR w IN SELECT * FROM scheduler.appt_waitlist
           WHERE tenant_id = NEW.tenant_id AND service_id = NEW.service_id AND status IN ('waiting', 'offered')
             AND (NEW.starts_at AT TIME ZONE v_tz)::date BETWEEN from_date AND to_date
           ORDER BY created_at LIMIT 5 LOOP
    IF w.email IS NOT NULL THEN
      PERFORM core.msg_queue(NEW.tenant_id, NULL, 'waitlist_offer', 'email', w.email, w.name,
        'A ' || v_service || ' slot just opened',
        'Hi ' || w.name || ',' || E'\n\n' || 'A ' || v_service || ' appointment just opened on ' || v_when || '. ' ||
        CASE WHEN v_link IS NOT NULL THEN 'Book it here before someone else does: ' || v_link ELSE 'Reply to this email to take it.' END,
        NULL, NULL, NULL, 'scheduler.appt_waitlist', w.id::text, 'waitlist:' || w.id || ':' || NEW.id);
    END IF;
    IF w.phone IS NOT NULL THEN
      PERFORM core.msg_queue(NEW.tenant_id, NULL, 'waitlist_offer', 'sms', w.phone, w.name, NULL,
        'A ' || v_service || ' slot opened ' || v_when || '.' || coalesce(' Book: ' || v_link, ' Reply to take it.'),
        NULL, NULL, NULL, 'scheduler.appt_waitlist', w.id::text, 'waitlist-sms:' || w.id || ':' || NEW.id);
    END IF;
    UPDATE scheduler.appt_waitlist SET status = 'offered', offered_at = now() WHERE id = w.id;
  END LOOP;
  RETURN NEW;
EXCEPTION WHEN others THEN
  RETURN NEW;   -- a failed offer must never stop a cancellation
END $$;

DROP TRIGGER IF EXISTS offer_freed_slot ON scheduler.bookings;
CREATE TRIGGER offer_freed_slot AFTER UPDATE OF status ON scheduler.bookings
  FOR EACH ROW WHEN (NEW.status = 'cancelled' AND OLD.status IS DISTINCT FROM 'cancelled')
  EXECUTE FUNCTION scheduler.offer_freed_slot();

-- 3. Automatic no-show (only for companies that turned it on)
CREATE OR REPLACE FUNCTION scheduler.noshow_auto_all()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE b record; v_n int := 0;
BEGIN
  FOR b IN
    SELECT bk.id, bk.tenant_id, sv.no_show_fee
    FROM scheduler.noshow_settings ns
    JOIN scheduler.bookings bk ON bk.tenant_id = ns.tenant_id
    JOIN scheduler.services sv ON sv.id = bk.service_id
    WHERE ns.auto_mark AND bk.status = 'booked' AND bk.attendance IS NULL
      AND bk.ends_at < now() - make_interval(mins => ns.grace_minutes)
      AND bk.ends_at > now() - interval '2 days'          -- never reach back into old history
      AND bk.starts_at > ns.updated_at                    -- only bookings after it was turned on
  LOOP
    UPDATE scheduler.bookings SET attendance = 'no_show', attendance_at = now(), attendance_by = NULL
      WHERE id = b.id AND attendance IS NULL;
    IF FOUND THEN
      PERFORM scheduler.studio_charge_fee(b.id, 'no_show', b.no_show_fee);
      v_n := v_n + 1;
    END IF;
  END LOOP;
  RETURN v_n;
END $$;

REVOKE ALL ON FUNCTION scheduler._noshow_staff(uuid, boolean), scheduler.offer_freed_slot(), scheduler.noshow_auto_all() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION scheduler.noshow_board(uuid, int), scheduler.noshow_settings_save(uuid, boolean, int),
  scheduler.appt_waitlist_add(uuid, uuid, text, text, text, date, date, text), scheduler.appt_waitlist_set(uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION scheduler.noshow_board(uuid, int), scheduler.noshow_settings_save(uuid, boolean, int),
  scheduler.appt_waitlist_add(uuid, uuid, text, text, text, date, date, text), scheduler.appt_waitlist_set(uuid, uuid, text) TO authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule('noshow-guard') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'noshow-guard');
  PERFORM cron.schedule('noshow-guard', '*/15 * * * *', 'SELECT scheduler.noshow_auto_all()');
END $$;
