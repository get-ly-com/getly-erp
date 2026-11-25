-- 1571 Messaging hub, wired into the modules. Each trigger only raises an event; core.msg_event
-- does nothing unless the company has an active rule for it, and core.msg_event_safe swallows any
-- error so a message can never stop a sale, invoice, booking or alert from saving.

UPDATE core.msg_events SET placeholders = array_remove(placeholders, 'items') WHERE key = 'pos.sale_completed';

CREATE OR REPLACE FUNCTION core.msg_money(p NUMERIC)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT to_char(coalesce(p, 0), 'FM999999999990.00') $$;

-- ---------- Till and online orders ----------
CREATE OR REPLACE FUNCTION core.msg_on_order()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d JSONB; v_tz TEXT;
BEGIN
  SELECT time_zone INTO v_tz FROM scheduler.settings WHERE tenant_id = NEW.tenant_id;
  d := jsonb_build_object('customer_name', NEW.customer_name, 'phone', NEW.phone, 'email', NEW.email, 'number', NEW.number::text,
    'total', core.msg_money(NEW.total), 'currency', NEW.currency, 'order_id', NEW.id,
    'date', to_char(NEW.created_at AT TIME ZONE coalesce(v_tz, 'UTC'), 'DD Mon YYYY'));
  IF TG_OP = 'INSERT' THEN
    IF NEW.channel = 'pos' THEN
      PERFORM core.msg_event_safe(NEW.tenant_id, 'pos.sale_completed', d, 'commerce.orders', NEW.id::text);
    ELSIF coalesce(NEW.payment_method, '') <> 'card_online' OR NEW.paid_at IS NOT NULL THEN
      PERFORM core.msg_event_safe(NEW.tenant_id, 'shop.order_placed', d, 'commerce.orders', NEW.id::text);
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.channel <> 'pos' AND OLD.paid_at IS NULL AND NEW.paid_at IS NOT NULL AND NEW.payment_method = 'card_online' THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'shop.order_placed', d, 'commerce.orders', NEW.id::text);
  END IF;
  IF OLD.shipped_at IS NULL AND NEW.shipped_at IS NOT NULL THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'shop.order_shipped', d || jsonb_build_object('tracking', coalesce(NEW.tracking, '')), 'commerce.orders', NEW.id::text);
  END IF;
  IF OLD.status IS DISTINCT FROM NEW.status AND NEW.status = 'cancelled' THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'shop.order_cancelled', d || jsonb_build_object('reason', coalesce(NEW.cancel_reason, '')), 'commerce.orders', NEW.id::text);
  END IF;
  IF coalesce(NEW.refunded, 0) > coalesce(OLD.refunded, 0) THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'shop.refund_issued', d || jsonb_build_object('amount', core.msg_money(NEW.refunded - coalesce(OLD.refunded, 0))),
      'commerce.orders', NEW.id::text || ':' || core.msg_money(NEW.refunded));
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS msg_order_events ON commerce.orders;
CREATE TRIGGER msg_order_events AFTER INSERT OR UPDATE OF paid_at, shipped_at, status, refunded ON commerce.orders
  FOR EACH ROW EXECUTE FUNCTION core.msg_on_order();

-- ---------- Invoices (not till or shop sales, not imports, not drafts) ----------
CREATE OR REPLACE FUNCTION core.msg_on_invoice()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d JSONB; c accounting.customers;
BEGIN
  IF coalesce(NEW.description, '') ~ '^(Till sale #|Online order #|Brought over from)' THEN RETURN NEW; END IF;
  SELECT * INTO c FROM accounting.customers WHERE id = NEW.customer_id;
  d := jsonb_build_object('customer_name', coalesce(NEW.customer_name, c.name), 'email', coalesce(NEW.customer_email, c.email), 'phone', c.phone,
    'number', NEW.invoice_number, 'total', core.msg_money(NEW.amount), 'currency', NEW.currency,
    'due_date', to_char(NEW.due_date, 'DD Mon YYYY'));
  IF NEW.status IN ('sent', 'partial') AND (TG_OP = 'INSERT' OR OLD.status IN ('draft')) THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'accounting.invoice_issued', d, 'accounting.invoices', NEW.id::text);
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.status IS DISTINCT FROM 'paid' AND NEW.status = 'paid' THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'accounting.invoice_paid', d, 'accounting.invoices', NEW.id::text);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS msg_invoice_events ON accounting.invoices;
CREATE TRIGGER msg_invoice_events AFTER INSERT OR UPDATE OF status ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION core.msg_on_invoice();

-- ---------- Bookings ----------
CREATE OR REPLACE FUNCTION core.msg_booking_data(b scheduler.bookings)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('customer_name', b.customer_name, 'phone', b.customer_phone, 'email', b.customer_email,
    'date', to_char(b.starts_at AT TIME ZONE coalesce(st.time_zone, 'UTC'), 'Dy DD Mon'),
    'time', to_char(b.starts_at AT TIME ZONE coalesce(st.time_zone, 'UTC'), 'HH24:MI'),
    'service', coalesce(sv.name, 'your appointment'))
  FROM (SELECT 1) one
  LEFT JOIN scheduler.settings st ON st.tenant_id = b.tenant_id
  LEFT JOIN scheduler.services sv ON sv.id = b.service_id
$$;

CREATE OR REPLACE FUNCTION core.msg_on_booking()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'INSERT' AND NEW.status = 'booked' AND NEW.starts_at > now() THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'scheduler.booking_confirmed', core.msg_booking_data(NEW), 'scheduler.bookings', NEW.id::text);
  ELSIF TG_OP = 'UPDATE' AND OLD.status IS DISTINCT FROM 'cancelled' AND NEW.status = 'cancelled' THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'scheduler.booking_cancelled', core.msg_booking_data(NEW), 'scheduler.bookings', NEW.id::text);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS msg_booking_events ON scheduler.bookings;
CREATE TRIGGER msg_booking_events AFTER INSERT OR UPDATE OF status ON scheduler.bookings
  FOR EACH ROW EXECUTE FUNCTION core.msg_on_booking();

-- ---------- Support tickets ----------
CREATE OR REPLACE FUNCTION core.msg_on_ticket()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF OLD.status IS DISTINCT FROM NEW.status AND NEW.status = 'solved' THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'support.ticket_solved',
      jsonb_build_object('customer_name', NEW.customer_name, 'email', NEW.customer_email, 'number', NEW.number::text, 'subject', NEW.subject,
        'phone', (SELECT c.phone FROM crm.contacts c WHERE c.id = NEW.contact_id)),
      'chat.tickets', NEW.id::text || ':' || to_char(now(), 'YYYYMMDDHH24MI'));
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS msg_ticket_events ON chat.tickets;
CREATE TRIGGER msg_ticket_events AFTER UPDATE OF status ON chat.tickets
  FOR EACH ROW EXECUTE FUNCTION core.msg_on_ticket();

-- ---------- Leave decisions (to the employee) ----------
CREATE OR REPLACE FUNCTION core.msg_on_leave()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e hr.employees;
BEGIN
  IF OLD.status IS DISTINCT FROM NEW.status AND NEW.status IN ('approved', 'rejected') THEN
    SELECT * INTO e FROM hr.employees WHERE id = NEW.employee_id;
    IF e.user_id IS NOT NULL THEN
      PERFORM core.msg_event_safe(NEW.tenant_id, 'hr.leave_decided',
        jsonb_build_object('user_ids', jsonb_build_array(e.user_id), 'decision', CASE WHEN NEW.status = 'approved' THEN 'approved' ELSE 'declined' END,
          'start_date', to_char(NEW.start_date, 'DD Mon'), 'end_date', to_char(NEW.end_date, 'DD Mon'), 'days', NEW.days::text,
          'note', coalesce(NEW.decision_note, ''), 'link', '/dashboard/hr/leave'),
        'hr.leave_requests', NEW.id::text || ':' || NEW.status);
    END IF;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS msg_leave_events ON hr.leave_requests;
CREATE TRIGGER msg_leave_events AFTER UPDATE OF status ON hr.leave_requests
  FOR EACH ROW EXECUTE FUNCTION core.msg_on_leave();

-- ---------- Every module's in-app alert → staff SMS / WhatsApp / email ----------
CREATE OR REPLACE FUNCTION core.msg_on_notification()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF coalesce(NEW.category, '') = 'messages' THEN RETURN NEW; END IF;
  IF NOT EXISTS (SELECT 1 FROM core.msg_rules WHERE tenant_id = NEW.tenant_id AND event_key = 'staff.notification' AND active) THEN RETURN NEW; END IF;
  PERFORM core.msg_event_safe(NEW.tenant_id, 'staff.notification',
    jsonb_build_object('user_ids', jsonb_build_array(NEW.user_id), 'title', NEW.title, 'body', coalesce(NEW.body, ''),
      'link', coalesce(NEW.link, ''), 'category', coalesce(NEW.category, 'general')),
    'crm.notifications', NEW.id::text);
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS msg_notification_events ON crm.notifications;
CREATE TRIGGER msg_notification_events AFTER INSERT ON crm.notifications
  FOR EACH ROW EXECUTE FUNCTION core.msg_on_notification();

-- ---------- Hourly: booking reminders about 24 hours ahead ----------
CREATE OR REPLACE FUNCTION core.msg_hourly()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b scheduler.bookings; n INT := 0;
BEGIN
  FOR b IN SELECT x.* FROM scheduler.bookings x
           WHERE x.status = 'booked' AND x.starts_at >= now() + interval '23 hours' AND x.starts_at < now() + interval '24 hours'
             AND EXISTS (SELECT 1 FROM core.msg_rules r WHERE r.tenant_id = x.tenant_id AND r.event_key = 'scheduler.booking_reminder' AND r.active) LOOP
    n := n + core.msg_event_safe(b.tenant_id, 'scheduler.booking_reminder', core.msg_booking_data(b), 'scheduler.bookings', 'reminder:' || b.id);
  END LOOP;
  RETURN n;
END $$;

REVOKE ALL ON FUNCTION core.msg_money(NUMERIC), core.msg_on_order(), core.msg_on_invoice(), core.msg_booking_data(scheduler.bookings),
  core.msg_on_booking(), core.msg_on_ticket(), core.msg_on_leave(), core.msg_on_notification(), core.msg_hourly() FROM PUBLIC, anon, authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule('messages-hub-hourly') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'messages-hub-hourly');
  PERFORM cron.schedule('messages-hub-hourly', '7 * * * *', 'SELECT core.msg_hourly()');
END $$;
