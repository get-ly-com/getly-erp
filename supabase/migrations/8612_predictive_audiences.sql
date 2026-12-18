-- 8612 Smart audiences: ready-made, rules-based audiences a marketer can pick when sending a campaign.
-- No AI. Every person is in an audience for a plain reason worked out from their own buying history:
--   likely_again  - has bought 2+ times and the time since the last purchase is close to their usual gap
--   drifting      - has bought 2+ times and is now 1.5x past their usual gap (same rule as analytics.churn_scan, 5600:
--                   middle gap between order days, gap floor 7 days, at least 14 days quiet)
--   big_quiet     - top 20% by total spend and quiet for longer than usual (or 60+ days)
--   new_once      - bought once in the last 90 days (second-purchase nudge)
--   engaged_never - opened/clicked emails, visited or filled a form in the last 90 days but never bought
-- Sales come from accounting.invoices (sent, partly paid, paid; last 3 years) and accounting.customers.
-- A customer is linked to a CRM contact by crm.contacts.customer_id, else by the same email address.
-- Each audience is copied into a static marketing list named "Smart: ..." (marketing.lists / list_members), so any
-- picker that understands lists (WhatsApp campaigns, event follow-ups) can use it. Refreshed daily by pg_cron.
-- OFF by default: nothing runs for a company until a manager turns it on.

CREATE TABLE IF NOT EXISTS marketing.smart_audience_settings (
  tenant_id    UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled      BOOLEAN NOT NULL DEFAULT false,
  refreshed_at TIMESTAMPTZ,
  last_error   TEXT CHECK (length(last_error) <= 500),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE marketing.smart_audience_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON marketing.smart_audience_settings;
CREATE POLICY tenant_rows ON marketing.smart_audience_settings FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));

-- One system list per company and audience
CREATE TABLE IF NOT EXISTS marketing.smart_audience_lists (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  audience  TEXT NOT NULL CHECK (audience IN ('likely_again', 'drifting', 'big_quiet', 'new_once', 'engaged_never')),
  list_id   UUID NOT NULL REFERENCES marketing.lists(id) ON DELETE CASCADE,
  PRIMARY KEY (tenant_id, audience)
);
ALTER TABLE marketing.smart_audience_lists ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON marketing.smart_audience_lists;
CREATE POLICY tenant_rows ON marketing.smart_audience_lists FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));

-- Who is in each audience and why (rebuilt on every refresh)
CREATE TABLE IF NOT EXISTS marketing.smart_audience_members (
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  audience    TEXT NOT NULL CHECK (audience IN ('likely_again', 'drifting', 'big_quiet', 'new_once', 'engaged_never')),
  member_key  TEXT NOT NULL CHECK (length(member_key) <= 254),
  name        TEXT CHECK (length(name) <= 200),
  email       TEXT,
  phone       TEXT CHECK (length(phone) <= 40),
  contact_id  UUID,
  customer_id UUID,
  reason      TEXT NOT NULL CHECK (length(reason) <= 300),
  rank        NUMERIC NOT NULL DEFAULT 0,
  PRIMARY KEY (tenant_id, audience, member_key)
);
ALTER TABLE marketing.smart_audience_members ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON marketing.smart_audience_members;
CREATE POLICY tenant_rows ON marketing.smart_audience_members FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));

-- Rules: who belongs where today. Internal only.
CREATE OR REPLACE FUNCTION marketing.smart_audience_compute(p_tenant UUID)
RETURNS TABLE (audience TEXT, member_key TEXT, name TEXT, email TEXT, phone TEXT, contact_id UUID, customer_id UUID, reason TEXT, rank NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH inv AS (
    SELECT i.customer_id, i.invoice_date AS od, coalesce(nullif(i.base_amount, 0), i.amount) AS amt
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid')
      AND i.invoice_date >= current_date - interval '3 years' AND i.invoice_date <= current_date
  ), days AS (
    SELECT d.customer_id, d.od, d.od - lag(d.od) OVER (PARTITION BY d.customer_id ORDER BY d.od) AS gap
    FROM (SELECT DISTINCT inv.customer_id, inv.od FROM inv) d
  ), stats AS (
    SELECT d.customer_id, count(*)::int AS orders, min(d.od) AS first_order, max(d.od) AS last_order,
      greatest((percentile_cont(0.5) WITHIN GROUP (ORDER BY d.gap) FILTER (WHERE d.gap IS NOT NULL))::numeric, 7) AS usual_gap
    FROM days d GROUP BY d.customer_id
  ), spend AS (
    SELECT inv.customer_id, sum(inv.amt) AS total FROM inv GROUP BY inv.customer_id
  ), cust AS (
    SELECT s.customer_id, s.orders, s.first_order, s.last_order, round(s.usual_gap) AS usual_gap,
      (current_date - s.last_order) AS quiet, sp.total,
      percent_rank() OVER (ORDER BY sp.total) AS spend_rank,
      c.name, marketing.norm_email(c.email) AS email, nullif(btrim(c.phone), '') AS phone,
      coalesce((SELECT ct.id FROM crm.contacts ct WHERE ct.tenant_id = p_tenant AND ct.customer_id = c.id LIMIT 1),
               (SELECT ct.id FROM crm.contacts ct WHERE ct.tenant_id = p_tenant AND c.email IS NOT NULL
                  AND marketing.norm_email(ct.email) = marketing.norm_email(c.email) LIMIT 1)) AS contact_id
    FROM stats s JOIN spend sp ON sp.customer_id = s.customer_id
    JOIN accounting.customers c ON c.id = s.customer_id AND c.tenant_id = p_tenant AND c.is_active
    WHERE sp.total > 0
  ), cur AS (
    SELECT coalesce((SELECT i.currency FROM accounting.invoices i WHERE i.tenant_id = p_tenant ORDER BY i.invoice_date DESC LIMIT 1), '') AS code
  ), buyers AS (
    SELECT cust.*, coalesce(cust.email, cust.phone, 'customer:' || cust.customer_id::text) AS mkey FROM cust
    WHERE cust.email IS NOT NULL OR cust.phone IS NOT NULL
  ), engaged AS (
    SELECT e.email, count(*) FILTER (WHERE e.k = 'click')::int AS clicks, count(*) FILTER (WHERE e.k = 'open')::int AS opens,
      count(*) FILTER (WHERE e.k = 'form')::int AS forms, count(*) FILTER (WHERE e.k = 'visit')::int AS visits,
      max(e.contact_id::text)::uuid AS contact_id
    FROM (
      SELECT marketing.norm_email(t.email) AS email, CASE t.kind WHEN 'email_click' THEN 'click' WHEN 'form' THEN 'form' ELSE 'visit' END AS k, t.contact_id
      FROM marketing.touches t
      WHERE t.tenant_id = p_tenant AND t.at >= now() - interval '90 days' AND t.email IS NOT NULL AND t.kind IN ('email_click', 'form', 'visit')
      UNION ALL
      SELECT marketing.norm_email(s.address), CASE WHEN s.clicked_at IS NOT NULL THEN 'click' ELSE 'open' END, s.contact_id
      FROM marketing.sends s
      WHERE s.tenant_id = p_tenant AND s.channel = 'email' AND s.opened_at IS NOT NULL AND s.opened_at >= now() - interval '90 days'
    ) e
    WHERE e.email IS NOT NULL
    GROUP BY e.email
  )
  -- 1. Likely to buy again: due about now
  (SELECT 'likely_again', b.mkey, b.name, b.email, b.phone, b.contact_id, b.customer_id,
     format('Buys about every %s days. Last bought %s days ago, so due about now.', b.usual_gap, b.quiet),
     (1 - abs(1 - b.quiet / b.usual_gap)) * 100
   FROM buyers b
   WHERE b.orders >= 2 AND b.quiet BETWEEN b.usual_gap * 0.75 AND b.usual_gap * 1.25
   ORDER BY 9 DESC LIMIT 5000)
  UNION ALL
  -- 2. Drifting away: 1.5x past their usual gap (churn radar rule), not yet gone a full year
  (SELECT 'drifting', b.mkey, b.name, b.email, b.phone, b.contact_id, b.customer_id,
     format('Usually buys every %s days but it has been %s days (%sx longer). Spent %s %s before.',
       b.usual_gap, b.quiet, round(b.quiet / b.usual_gap, 1), (SELECT cur.code FROM cur), to_char(round(b.total), 'FM999,999,999,990')),
     b.total
   FROM buyers b
   WHERE b.orders >= 2 AND b.quiet >= 14 AND b.quiet >= b.usual_gap * 1.5 AND b.quiet <= 365
   ORDER BY 9 DESC LIMIT 5000)
  UNION ALL
  -- 3. Big spenders gone quiet: top 20% by spend, quiet longer than usual
  (SELECT 'big_quiet', b.mkey, b.name, b.email, b.phone, b.contact_id, b.customer_id,
     format('Among your top 20%% of customers (%s %s spent). Nothing bought for %s days.',
       (SELECT cur.code FROM cur), to_char(round(b.total), 'FM999,999,999,990'), b.quiet),
     b.total
   FROM buyers b
   WHERE b.spend_rank >= 0.8 AND b.quiet >= greatest(45, CASE WHEN b.orders >= 2 THEN b.usual_gap * 1.5 ELSE 60 END)
   ORDER BY 9 DESC LIMIT 5000)
  UNION ALL
  -- 4. New customers who bought once
  (SELECT 'new_once', b.mkey, b.name, b.email, b.phone, b.contact_id, b.customer_id,
     format('Bought once, %s days ago (%s). A good time to ask for a second order.', b.quiet, to_char(b.last_order, 'FMDD Mon YYYY')),
     -b.quiet
   FROM buyers b
   WHERE b.orders = 1 AND b.quiet BETWEEN 7 AND 90
   ORDER BY 9 DESC LIMIT 5000)
  UNION ALL
  -- 5. Engaged but never bought
  (SELECT 'engaged_never', e.email, ct.name, e.email, ct.phone, coalesce(ct.id, e.contact_id), NULL::uuid,
     'Last 90 days: ' || array_to_string(ARRAY[
        CASE WHEN e.clicks > 0 THEN e.clicks || ' click' || CASE WHEN e.clicks = 1 THEN '' ELSE 's' END END,
        CASE WHEN e.opens > 0 THEN e.opens || ' email open' || CASE WHEN e.opens = 1 THEN '' ELSE 's' END END,
        CASE WHEN e.forms > 0 THEN e.forms || ' form' || CASE WHEN e.forms = 1 THEN '' ELSE 's' END || ' filled' END,
        CASE WHEN e.visits > 0 THEN e.visits || ' site visit' || CASE WHEN e.visits = 1 THEN '' ELSE 's' END END], ', ')
       || '. Has never bought.',
     (e.clicks * 3 + e.forms * 3 + e.opens + e.visits)::numeric
   FROM engaged e
   LEFT JOIN LATERAL (SELECT c.id, c.name, nullif(btrim(c.phone), '') AS phone, c.customer_id FROM crm.contacts c
     WHERE c.tenant_id = p_tenant AND marketing.norm_email(c.email) = e.email ORDER BY c.customer_id NULLS FIRST LIMIT 1) ct ON true
   WHERE (e.clicks * 3 + e.forms * 3 + e.opens + e.visits) >= 2
     AND NOT EXISTS (SELECT 1 FROM accounting.customers cu JOIN accounting.invoices i ON i.customer_id = cu.id AND i.tenant_id = p_tenant
                     WHERE cu.tenant_id = p_tenant AND marketing.norm_email(cu.email) = e.email AND i.status IN ('sent', 'partial', 'paid'))
     AND NOT EXISTS (SELECT 1 FROM crm.contacts c2 JOIN accounting.invoices i ON i.customer_id = c2.customer_id AND i.tenant_id = p_tenant
                     WHERE c2.tenant_id = p_tenant AND marketing.norm_email(c2.email) = e.email AND i.status IN ('sent', 'partial', 'paid'))
   ORDER BY 9 DESC LIMIT 5000);
$$;
REVOKE ALL ON FUNCTION marketing.smart_audience_compute(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.smart_audience_label(p_audience TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_audience
    WHEN 'likely_again' THEN 'Smart: Likely to buy again'
    WHEN 'drifting' THEN 'Smart: Drifting away'
    WHEN 'big_quiet' THEN 'Smart: Big spenders gone quiet'
    WHEN 'new_once' THEN 'Smart: Bought once'
    WHEN 'engaged_never' THEN 'Smart: Engaged, never bought' END;
$$;

-- Rebuild one company's audiences and their Smart lists. Internal only (called by refresh_now and the daily job).
CREATE OR REPLACE FUNCTION marketing.smart_audience_refresh(p_tenant UUID)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a TEXT;
  v_list UUID;
  v_total INT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM marketing.smart_audience_settings s WHERE s.tenant_id = p_tenant AND s.enabled) THEN RETURN 0; END IF;

  DELETE FROM marketing.smart_audience_members m WHERE m.tenant_id = p_tenant;
  INSERT INTO marketing.smart_audience_members (tenant_id, audience, member_key, name, email, phone, contact_id, customer_id, reason, rank)
  SELECT DISTINCT ON (c.audience, lower(c.member_key)) p_tenant, c.audience, left(lower(c.member_key), 254), left(c.name, 200), c.email,
    left(c.phone, 40), c.contact_id, c.customer_id, left(c.reason, 300), coalesce(c.rank, 0)
  FROM marketing.smart_audience_compute(p_tenant) c
  ORDER BY c.audience, lower(c.member_key), c.rank DESC;

  FOREACH a IN ARRAY ARRAY['likely_again', 'drifting', 'big_quiet', 'new_once', 'engaged_never'] LOOP
    SELECT l.list_id INTO v_list FROM marketing.smart_audience_lists l WHERE l.tenant_id = p_tenant AND l.audience = a;
    IF v_list IS NULL THEN
      INSERT INTO marketing.lists (tenant_id, name, kind, description, filters, created_by)
      VALUES (p_tenant, marketing.smart_audience_label(a), 'static',
        'Kept up to date every day by Smart audiences. Changes made here are replaced on the next refresh.',
        jsonb_build_object('smart_audience', a), NULL)
      RETURNING id INTO v_list;
      INSERT INTO marketing.smart_audience_lists (tenant_id, audience, list_id) VALUES (p_tenant, a, v_list);
    END IF;

    DELETE FROM marketing.list_members lm
    WHERE lm.list_id = v_list AND NOT EXISTS (
      SELECT 1 FROM marketing.smart_audience_members m WHERE m.tenant_id = p_tenant AND m.audience = a AND m.member_key = lm.member_key);
    INSERT INTO marketing.list_members AS lm (tenant_id, list_id, member_key, email, phone, name, contact_id, fields)
    SELECT p_tenant, v_list, m.member_key, m.email, m.phone, m.name, m.contact_id, jsonb_build_object('reason', m.reason)
    FROM marketing.smart_audience_members m WHERE m.tenant_id = p_tenant AND m.audience = a
    ON CONFLICT (list_id, member_key) DO UPDATE SET email = EXCLUDED.email, phone = EXCLUDED.phone, name = EXCLUDED.name,
      contact_id = EXCLUDED.contact_id, fields = EXCLUDED.fields;
    UPDATE marketing.lists SET updated_at = now() WHERE id = v_list;
    v_list := NULL;
  END LOOP;

  SELECT count(*) INTO v_total FROM marketing.smart_audience_members m WHERE m.tenant_id = p_tenant;
  UPDATE marketing.smart_audience_settings SET refreshed_at = now(), last_error = NULL WHERE tenant_id = p_tenant;
  RETURN v_total;
END;
$$;
REVOKE ALL ON FUNCTION marketing.smart_audience_refresh(UUID) FROM PUBLIC, anon, authenticated;

-- Daily job: every company that turned it on, one at a time; one company failing does not stop the rest.
CREATE OR REPLACE FUNCTION marketing.smart_audience_tick()
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t UUID;
  n INT := 0;
BEGIN
  FOR t IN SELECT s.tenant_id FROM marketing.smart_audience_settings s WHERE s.enabled
           ORDER BY s.refreshed_at NULLS FIRST LIMIT 500 LOOP
    BEGIN
      PERFORM marketing.smart_audience_refresh(t);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      UPDATE marketing.smart_audience_settings SET last_error = left(SQLERRM, 500), refreshed_at = now() WHERE tenant_id = t;
    END;
  END LOOP;
  RETURN n;
END;
$$;
REVOKE ALL ON FUNCTION marketing.smart_audience_tick() FROM PUBLIC, anon, authenticated;

-- ───────── Screen RPCs ─────────

CREATE OR REPLACE FUNCTION marketing.smart_audiences_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  st marketing.smart_audience_settings;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO st FROM marketing.smart_audience_settings WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'enabled', coalesce(st.enabled, false),
    'refreshed_at', st.refreshed_at,
    'last_error', st.last_error,
    'audiences', (SELECT json_agg(json_build_object(
        'key', a.key,
        'name', substr(marketing.smart_audience_label(a.key), 8),
        'list_id', (SELECT l.list_id FROM marketing.smart_audience_lists l WHERE l.tenant_id = p_tenant AND l.audience = a.key),
        'count', (SELECT count(*) FROM marketing.smart_audience_members m WHERE m.tenant_id = p_tenant AND m.audience = a.key),
        'with_email', (SELECT count(*) FROM marketing.smart_audience_members m WHERE m.tenant_id = p_tenant AND m.audience = a.key AND m.email IS NOT NULL),
        'with_phone', (SELECT count(*) FROM marketing.smart_audience_members m WHERE m.tenant_id = p_tenant AND m.audience = a.key AND m.phone IS NOT NULL),
        'sample', (SELECT coalesce(json_agg(json_build_object('name', s.name, 'email', s.email, 'phone', s.phone, 'reason', s.reason) ORDER BY s.rank DESC), '[]'::json)
          FROM (SELECT m.name, m.email, m.phone, m.reason, m.rank FROM marketing.smart_audience_members m
                WHERE m.tenant_id = p_tenant AND m.audience = a.key ORDER BY m.rank DESC LIMIT 8) s)
      ) ORDER BY a.ord)
      FROM unnest(ARRAY['likely_again', 'drifting', 'big_quiet', 'new_once', 'engaged_never']) WITH ORDINALITY a(key, ord)),
    'can_manage', marketing.caller_manages(p_tenant));
END;
$$;
REVOKE ALL ON FUNCTION marketing.smart_audiences_overview(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.smart_audiences_overview(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.smart_audiences_save(p_tenant UUID, p_enabled BOOLEAN)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO marketing.smart_audience_settings AS s (tenant_id, enabled, updated_at)
  VALUES (p_tenant, coalesce(p_enabled, false), now())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, updated_at = now();
  IF coalesce(p_enabled, false) THEN RETURN marketing.smart_audience_refresh(p_tenant); END IF;
  RETURN 0;
END;
$$;
REVOKE ALL ON FUNCTION marketing.smart_audiences_save(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.smart_audiences_save(UUID, BOOLEAN) TO authenticated;

CREATE OR REPLACE FUNCTION marketing.smart_audiences_refresh_now(p_tenant UUID)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM marketing.smart_audience_settings WHERE tenant_id = p_tenant AND enabled) THEN
    RAISE EXCEPTION 'Turn on Smart audiences first';
  END IF;
  RETURN marketing.smart_audience_refresh(p_tenant);
END;
$$;
REVOKE ALL ON FUNCTION marketing.smart_audiences_refresh_now(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.smart_audiences_refresh_now(UUID) TO authenticated;

-- Daily at 04:23 UTC
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.unschedule('marketing-smart-audiences') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'marketing-smart-audiences');
    PERFORM cron.schedule('marketing-smart-audiences', '23 4 * * *', 'SELECT marketing.smart_audience_tick()');
  END IF;
END $$;
