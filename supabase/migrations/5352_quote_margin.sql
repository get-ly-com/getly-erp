-- 5352 60-Second Quote: cost and margin on every line (wave 6, pain: "quotes take too long and I lose the job")
-- Quotes (crm.quotes) already carry lines, tax, approvals, PDF/email and convert to invoices and orders. What a seller
-- could not see was what each line costs and what the quote earns, so they priced blind. This works out each line's
-- cost (the stock item's average cost, else its last purchase price) and the margin,
-- and flags lines below the company's target margin.
--   crm.quote_margin(p_tenant, p_quote)                 one quote, line by line
--   crm.quote_margin_list(p_tenant, p_days)             open and recent quotes with their margin
--   crm.quote_margin_target_save(p_tenant, p_pct)       target margin (default 30%)

CREATE TABLE IF NOT EXISTS crm.quote_settings (
  tenant_id         uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  target_margin_pct numeric NOT NULL DEFAULT 30 CHECK (target_margin_pct BETWEEN 0 AND 95),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  updated_by        uuid
);
ALTER TABLE crm.quote_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON crm.quote_settings FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION crm._quote_lines(p_tenant uuid, p_quote uuid)
RETURNS TABLE (n int, description text, item_id uuid, quantity numeric, unit_price numeric, net numeric,
               unit_cost numeric, cost_source text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT x.n::int, x.l->>'description',
         CASE WHEN coalesce(x.l->>'item_id', '') ~ '^[0-9a-f-]{36}$' THEN (x.l->>'item_id')::uuid END,
         coalesce(nullif(x.l->>'quantity', '')::numeric, 0),
         coalesce(nullif(x.l->>'unit_price', '')::numeric, 0),
         coalesce(nullif(x.l->>'net', '')::numeric,
                  coalesce(nullif(x.l->>'quantity', '')::numeric, 0) * coalesce(nullif(x.l->>'unit_price', '')::numeric, 0)
                  - coalesce(nullif(x.l->>'discount', '')::numeric, 0)),
         c.unit_cost, c.source
  FROM crm.quotes q
  CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(q.line_items) = 'array' THEN q.line_items ELSE '[]' END) WITH ORDINALITY AS x(l, n)
  LEFT JOIN LATERAL (
    SELECT coalesce(a.avg_cost, lp.unit_price) AS unit_cost,
           CASE WHEN a.avg_cost IS NOT NULL THEN 'Average cost' WHEN lp.unit_price IS NOT NULL THEN 'Last purchase price' END AS source
    FROM (SELECT nullif(i.avg_cost, 0) AS avg_cost FROM inventory.items i
          WHERE i.id = (x.l->>'item_id')::uuid AND i.tenant_id = p_tenant) a
    FULL JOIN (SELECT pp.unit_price FROM procure._purchase_prices(p_tenant) pp
               WHERE pp.item_id = (x.l->>'item_id')::uuid ORDER BY pp.bought_on DESC LIMIT 1) lp ON true
  ) c ON coalesce(x.l->>'item_id', '') ~ '^[0-9a-f-]{36}$'
  WHERE q.id = p_quote AND q.tenant_id = p_tenant
$$;

CREATE OR REPLACE FUNCTION crm.quote_margin(p_tenant uuid, p_quote uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_target numeric; v_lines jsonb; q crm.quotes;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT * INTO q FROM crm.quotes WHERE id = p_quote AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quote not found'; END IF;
  v_target := coalesce((SELECT target_margin_pct FROM crm.quote_settings WHERE tenant_id = p_tenant), 30);

  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'n', l.n, 'description', l.description, 'item_id', l.item_id, 'quantity', l.quantity, 'unit_price', l.unit_price,
      'net', round(l.net, 2), 'unit_cost', round(l.unit_cost, 4), 'cost_source', l.cost_source,
      'cost', CASE WHEN l.unit_cost IS NOT NULL THEN round(l.unit_cost * l.quantity, 2) END,
      'profit', CASE WHEN l.unit_cost IS NOT NULL THEN round(l.net - l.unit_cost * l.quantity, 2) END,
      'margin_pct', CASE WHEN l.unit_cost IS NOT NULL AND l.net > 0 THEN round((l.net - l.unit_cost * l.quantity) / l.net * 100, 1) END,
      'below_target', l.unit_cost IS NOT NULL AND l.net > 0 AND (l.net - l.unit_cost * l.quantity) / l.net * 100 < v_target,
      'min_price', CASE WHEN l.unit_cost IS NOT NULL AND v_target < 100 THEN round(l.unit_cost / (1 - v_target / 100), 2) END
    ) ORDER BY l.n), '[]')
  INTO v_lines FROM crm._quote_lines(p_tenant, p_quote) l;

  RETURN jsonb_build_object(
    'quote_id', q.id, 'quote_number', q.quote_number, 'status', q.status, 'target_pct', v_target,
    'net', (SELECT coalesce(sum((x->>'net')::numeric), 0) FROM jsonb_array_elements(v_lines) x),
    'known_net', (SELECT coalesce(sum((x->>'net')::numeric), 0) FROM jsonb_array_elements(v_lines) x WHERE x->>'cost' IS NOT NULL),
    'cost', (SELECT coalesce(sum((x->>'cost')::numeric), 0) FROM jsonb_array_elements(v_lines) x),
    'profit', (SELECT coalesce(sum((x->>'profit')::numeric), 0) FROM jsonb_array_elements(v_lines) x),
    'margin_pct', (SELECT CASE WHEN sum((x->>'net')::numeric) > 0 THEN round(sum((x->>'profit')::numeric) / sum((x->>'net')::numeric) * 100, 1) END
                   FROM jsonb_array_elements(v_lines) x WHERE x->>'cost' IS NOT NULL),
    'lines_without_cost', (SELECT count(*) FROM jsonb_array_elements(v_lines) x WHERE x->>'cost' IS NULL),
    'lines_below_target', (SELECT count(*) FROM jsonb_array_elements(v_lines) x WHERE (x->>'below_target')::boolean),
    'lines', v_lines);
END $$;

CREATE OR REPLACE FUNCTION crm.quote_margin_list(p_tenant uuid, p_days int DEFAULT 90)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_days int := least(greatest(coalesce(p_days, 90), 7), 365); v_target numeric; v_rows jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  v_target := coalesce((SELECT target_margin_pct FROM crm.quote_settings WHERE tenant_id = p_tenant), 30);
  WITH qs AS (
    SELECT q.id, q.quote_number, q.status, q.issue_date, q.total, q.company_id
    FROM crm.quotes q
    WHERE q.tenant_id = p_tenant AND coalesce(q.issue_date, q.created_at::date) >= current_date - v_days
    ORDER BY coalesce(q.issue_date, q.created_at::date) DESC LIMIT 300
  ), m AS (
    SELECT qs.*, sum(l.net) AS net,
           sum(l.net) FILTER (WHERE l.unit_cost IS NOT NULL) AS known_net,
           sum(l.net - l.unit_cost * l.quantity) FILTER (WHERE l.unit_cost IS NOT NULL) AS profit,
           count(*) FILTER (WHERE l.n IS NOT NULL AND l.unit_cost IS NULL) AS no_cost
    FROM qs LEFT JOIN LATERAL crm._quote_lines(p_tenant, qs.id) l ON true
    GROUP BY qs.id, qs.quote_number, qs.status, qs.issue_date, qs.total, qs.company_id
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', m.id, 'quote_number', m.quote_number, 'status', m.status, 'issue_date', m.issue_date, 'total', m.total,
      'customer', co.name, 'net', round(coalesce(m.net, 0), 2), 'profit', round(m.profit, 2),
      'margin_pct', CASE WHEN m.known_net > 0 THEN round(m.profit / m.known_net * 100, 1) END,
      'below_target', m.known_net > 0 AND m.profit / m.known_net * 100 < v_target,
      'lines_without_cost', m.no_cost
    ) ORDER BY m.issue_date DESC NULLS LAST), '[]')
  INTO v_rows
  FROM m LEFT JOIN crm.companies co ON co.id = m.company_id;

  RETURN jsonb_build_object('days', v_days, 'target_pct', v_target,
    'quotes', jsonb_array_length(v_rows),
    'below_target', (SELECT count(*) FROM jsonb_array_elements(v_rows) x WHERE (x->>'below_target')::boolean),
    'rows', v_rows);
END $$;

CREATE OR REPLACE FUNCTION crm.quote_margin_target_save(p_tenant uuid, p_pct numeric)
RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can set the target margin';
  END IF;
  IF p_pct IS NULL OR p_pct < 0 OR p_pct > 95 THEN RAISE EXCEPTION 'Pick a target between 0 and 95%%'; END IF;
  INSERT INTO crm.quote_settings (tenant_id, target_margin_pct, updated_by) VALUES (p_tenant, p_pct, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET target_margin_pct = excluded.target_margin_pct, updated_at = now(), updated_by = auth.uid();
  RETURN p_pct;
END $$;

REVOKE ALL ON FUNCTION crm._quote_lines(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION crm.quote_margin(uuid, uuid), crm.quote_margin_list(uuid, int), crm.quote_margin_target_save(uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.quote_margin(uuid, uuid), crm.quote_margin_list(uuid, int), crm.quote_margin_target_save(uuid, numeric) TO authenticated;
