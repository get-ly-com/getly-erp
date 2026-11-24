-- 485: Customer portal, Orders and Bookings tabs (read-only).
--   Orders:   shop / online orders (commerce.orders, with courier shipments) and sales orders (revenue.orders)
--   Bookings: calendar bookings (scheduler.bookings) and service visits (field.jobs)
-- Only the signed-in customer's own records: matched on their customer record, their CRM contact, or the
-- email they signed in with (the portal link was sent to that address, so it is theirs).

CREATE OR REPLACE FUNCTION marketing.portal_orders(p_session text)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'customer' THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(x ORDER BY x.date DESC NULLS LAST, x.number DESC) FROM (
    SELECT 'shop' AS kind, o.number::text AS number, o.created_at::date AS date, o.status, o.total, coalesce(nullif(o.currency, ''), accounting.base_currency(me.w_tenant)) AS currency,
           o.tracking, o.shipped_at, (SELECT max(s.delivered_at) FROM commerce.shipments s WHERE s.order_id = o.id) AS delivered_at,
           (SELECT s.awb FROM commerce.shipments s WHERE s.order_id = o.id ORDER BY s.created_at DESC LIMIT 1) AS awb,
           (SELECT coalesce(json_agg(json_build_object('name', l.name, 'quantity', l.quantity) ORDER BY l.position), '[]'::json) FROM commerce.order_lines l WHERE l.order_id = o.id) AS lines
    FROM commerce.orders o
    WHERE o.tenant_id = me.w_tenant
      AND ((me.w_customer IS NOT NULL AND o.customer_id = me.w_customer) OR lower(o.email) = me.w_email)
    UNION ALL
    SELECT 'sales', r.number::text, r.order_date, r.status, r.total, coalesce(nullif(r.currency, ''), accounting.base_currency(me.w_tenant)),
           NULL, NULL, NULL, NULL,
           (SELECT coalesce(json_agg(json_build_object('name', coalesce(l->>'description', l->>'name'), 'quantity', l->>'quantity')), '[]'::json)
              FROM jsonb_array_elements(CASE WHEN jsonb_typeof(r.line_items) = 'array' THEN r.line_items ELSE '[]'::jsonb END) l)
    FROM revenue.orders r
    WHERE r.tenant_id = me.w_tenant AND me.w_customer IS NOT NULL AND r.customer_id = me.w_customer
    LIMIT 200) x), '[]'::json);
END;
$function$;

CREATE OR REPLACE FUNCTION marketing.portal_bookings(p_session text)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'customer' THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(x ORDER BY (x.starts_at >= now()) DESC, CASE WHEN x.starts_at >= now() THEN x.starts_at END ASC, x.starts_at DESC) FROM (
    SELECT 'booking' AS kind, coalesce(sv.name, 'Appointment') AS title, b.starts_at, b.ends_at,
           CASE WHEN b.cancelled_at IS NOT NULL THEN 'cancelled' ELSE b.status END AS status,
           coalesce(b.location_detail, b.location_type) AS place, NULL::text AS who
    FROM scheduler.bookings b
    LEFT JOIN scheduler.services sv ON sv.id = b.service_id
    LEFT JOIN crm.contacts ct ON ct.id = b.contact_id
    WHERE b.tenant_id = me.w_tenant
      AND ((me.w_contact IS NOT NULL AND b.contact_id = me.w_contact)
           OR (me.w_customer IS NOT NULL AND ct.customer_id = me.w_customer)
           OR lower(b.customer_email) = me.w_email)
    UNION ALL
    SELECT 'visit', coalesce(j.title, 'Service visit'), coalesce(j.scheduled_start, j.window_start), coalesce(j.scheduled_end, j.window_end),
           j.status, j.site_address, NULL
    FROM field.jobs j
    WHERE j.tenant_id = me.w_tenant
      AND ((me.w_customer IS NOT NULL AND j.customer_id = me.w_customer) OR (me.w_contact IS NOT NULL AND j.contact_id = me.w_contact)
           OR lower(j.customer_email) = me.w_email)
    LIMIT 200) x), '[]'::json);
END;
$function$;

GRANT EXECUTE ON FUNCTION marketing.portal_orders(text), marketing.portal_bookings(text) TO anon, authenticated;
