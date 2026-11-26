-- 1518: Shop customers. Groups shoppers from the shop's own orders (online and in store) into rules-based
-- segments, so the shop can win repeat sales from people who already bought instead of paying for ads.
--
-- A shopper is one person across orders: the customer record when the order has one (an email seen on an
-- order with a customer record joins that record), else the lower-case email, else the phone digits.
-- Orders with none of these (walk-in sales) are left out. Cancelled and fully refunded orders don't count;
-- spend is the order total less refunds.
--
-- Segments (VIP overlaps the others, for example a VIP who is also a regular):
--   new        1 order, in the last 30 days
--   one_time   1 order, 31 to 120 days ago
--   regulars   3 or more orders, last order in the last 180 days, and not at risk
--   vip        top 10% of shoppers by spend in the last 12 months, with 3 or more orders
--   at_risk    2 or more orders, last order 60 to 180 days ago and more than twice their usual gap
--   lapsed     last order more than 180 days ago
--
-- Email consent comes from marketing.consents (channel email): subscribed, unsubscribed or bounced.
-- Read only; nothing is written. Win-back codes are made with the existing commerce.save_discount_code.
-- Each segment list is capped at 5,000 shoppers (highest spend first); 'truncated' says when it was cut.

CREATE OR REPLACE FUNCTION commerce.customer_segments(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_cap int := 5000;
  v_currency text;
  v_result jsonb;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT currency INTO v_currency FROM commerce.settings WHERE tenant_id = p_tenant;

  WITH o AS (
    SELECT o.id, o.customer_id, o.customer_name, o.channel, o.created_at,
      nullif(lower(btrim(coalesce(o.email, ''))), '') AS em,
      nullif(regexp_replace(coalesce(o.phone, ''), '\D', '', 'g'), '') AS ph,
      greatest(coalesce(o.total, 0) - coalesce(o.refunded, 0), 0) AS net
    FROM commerce.orders o
    WHERE o.tenant_id = p_tenant AND o.status NOT IN ('cancelled', 'refunded')
  ),
  -- An email used on an order that has a customer record belongs to that record
  email_owner AS (
    SELECT DISTINCT ON (o.em) o.em, o.customer_id FROM o
    WHERE o.em IS NOT NULL AND o.customer_id IS NOT NULL ORDER BY o.em, o.created_at DESC
  ),
  keyed AS (
    SELECT o.*,
      CASE WHEN coalesce(o.customer_id, eo.customer_id) IS NOT NULL THEN 'c:' || coalesce(o.customer_id, eo.customer_id)::text
           WHEN o.em IS NOT NULL THEN 'e:' || o.em
           WHEN char_length(o.ph) >= 6 THEN 'p:' || o.ph END AS key
    FROM o LEFT JOIN email_owner eo ON eo.em = o.em AND o.customer_id IS NULL
  ),
  agg AS (
    SELECT k.key,
      (array_agg(btrim(k.customer_name) ORDER BY k.created_at DESC) FILTER (WHERE nullif(btrim(k.customer_name), '') IS NOT NULL))[1] AS name,
      (array_agg(k.em ORDER BY k.created_at DESC) FILTER (WHERE k.em IS NOT NULL))[1] AS email,
      (array_agg(k.ph ORDER BY k.created_at DESC) FILTER (WHERE k.ph IS NOT NULL))[1] AS phone,
      count(*)::int AS orders,
      count(*) FILTER (WHERE k.channel = 'online')::int AS online_orders,
      count(*) FILTER (WHERE k.channel = 'pos')::int AS store_orders,
      round(sum(k.net), 2) AS spend,
      round(coalesce(sum(k.net) FILTER (WHERE k.created_at > now() - interval '365 days'), 0), 2) AS spend_12m,
      min(k.created_at) AS first_at, max(k.created_at) AS last_at
    FROM keyed k WHERE k.key IS NOT NULL GROUP BY k.key
  ),
  ranked AS (
    SELECT a.*,
      row_number() OVER (ORDER BY a.spend_12m DESC, a.orders DESC, a.key) AS spend_rank,
      count(*) FILTER (WHERE a.spend_12m > 0) OVER () AS spenders
    FROM agg a
  ),
  x AS (
    SELECT r.key, coalesce(r.name, r.email, r.phone, 'Shopper') AS name, r.email, r.phone, r.orders, r.online_orders,
      r.store_orders, r.spend, r.spend_12m, r.first_at, r.last_at,
      CASE WHEN r.orders > 1 THEN (extract(epoch FROM r.last_at - r.first_at) / 86400.0 / (r.orders - 1))::numeric END AS gap_days,
      (extract(epoch FROM now() - r.last_at) / 86400.0)::numeric AS days_since,
      (r.orders >= 3 AND r.spend_12m > 0 AND r.spend_rank <= greatest(ceil(r.spenders * 0.10), 1)) AS vip,
      c.status AS consent
    FROM ranked r
    LEFT JOIN marketing.consents c
      ON c.tenant_id = p_tenant AND c.channel = 'email' AND r.email IS NOT NULL AND c.address = r.email
  ),
  y AS (
    SELECT x.*, (x.orders >= 2 AND x.days_since >= 60 AND x.days_since <= 180
                 AND x.gap_days IS NOT NULL AND x.days_since > 2 * greatest(x.gap_days, 1)) AS at_risk
    FROM x
  ),
  defs(ord, key, label, rule, action) AS (VALUES
    (1, 'new', 'New', '1 order, in the last 30 days', 'Thank them and suggest a second buy'),
    (2, 'one_time', 'One-time', '1 order, 31 to 120 days ago', 'Give them a reason to come back'),
    (3, 'regulars', 'Regulars', '3 or more orders and still buying on their usual rhythm', 'Keep them close with early access'),
    (4, 'vip', 'VIP', 'Top 10% by spend in the last 12 months, with 3 or more orders', 'Say thank you, no discount needed'),
    (5, 'at_risk', 'At risk', '2 or more orders, last one 60 to 180 days ago and more than twice their usual gap', 'Win them back before they forget you'),
    (6, 'lapsed', 'Lapsed', 'Last order more than 180 days ago', 'One win-back offer, then stop')
  ),
  members AS (
    SELECT d.key AS seg, y.* FROM defs d JOIN y ON CASE d.key
      WHEN 'new' THEN y.orders = 1 AND y.days_since <= 30
      WHEN 'one_time' THEN y.orders = 1 AND y.days_since > 30 AND y.days_since <= 120
      WHEN 'regulars' THEN y.orders >= 3 AND y.days_since <= 180 AND NOT y.at_risk
      WHEN 'vip' THEN y.vip
      WHEN 'at_risk' THEN y.at_risk
      WHEN 'lapsed' THEN y.days_since > 180
      ELSE false
    END
  ),
  numbered AS (
    SELECT m.*, row_number() OVER (PARTITION BY m.seg ORDER BY m.spend DESC, m.last_at DESC) AS rn FROM members m
  )
  SELECT jsonb_build_object(
    'currency', v_currency,
    'generated_at', now(),
    'shoppers', (SELECT count(*) FROM x),
    'repeat_shoppers', (SELECT count(*) FROM x WHERE x.orders >= 2),
    'cap', v_cap,
    'consent', jsonb_build_object(
      'tracked', EXISTS (SELECT 1 FROM marketing.consents c WHERE c.tenant_id = p_tenant AND c.channel = 'email'),
      'subscribed', (SELECT count(*) FROM x WHERE x.consent = 'subscribed'),
      'blocked', (SELECT count(*) FROM x WHERE x.consent IN ('unsubscribed', 'bounced')),
      'unknown', (SELECT count(*) FROM x WHERE x.email IS NOT NULL AND x.consent IS NULL)),
    'segments', (SELECT jsonb_agg(jsonb_build_object(
        'key', d.key, 'label', d.label, 'rule', d.rule, 'action', d.action,
        'count', coalesce(st.n, 0),
        'spend', coalesce(st.spend, 0),
        'orders', coalesce(st.orders, 0),
        'avg_order', CASE WHEN coalesce(st.orders, 0) > 0 THEN round(st.spend / st.orders, 2) ELSE 0 END,
        'last_order', st.last_at,
        'with_email', coalesce(st.with_email, 0),
        'truncated', coalesce(st.n, 0) > v_cap,
        'list', coalesce((SELECT jsonb_agg(jsonb_build_object(
            'key', n.key, 'name', n.name, 'email', n.email, 'phone', n.phone, 'orders', n.orders,
            'online_orders', n.online_orders, 'store_orders', n.store_orders,
            'spend', n.spend, 'spend_12m', n.spend_12m,
            'avg_order', round(n.spend / greatest(n.orders, 1), 2),
            'first_order', n.first_at, 'last_order', n.last_at,
            'days_since', round(n.days_since), 'gap_days', round(n.gap_days),
            'consent', n.consent) ORDER BY n.rn)
          FROM numbered n WHERE n.seg = d.key AND n.rn <= v_cap), '[]'::jsonb)
      ) ORDER BY d.ord)
      FROM defs d LEFT JOIN LATERAL (
        SELECT count(*) AS n, sum(m.spend) AS spend, sum(m.orders) AS orders, max(m.last_at) AS last_at,
          count(*) FILTER (WHERE m.email IS NOT NULL) AS with_email
        FROM members m WHERE m.seg = d.key) st ON true)
  ) INTO v_result;

  RETURN v_result;
END $$;

REVOKE ALL ON FUNCTION commerce.customer_segments(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.customer_segments(uuid) TO authenticated;
