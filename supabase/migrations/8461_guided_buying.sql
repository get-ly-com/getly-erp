-- 8461 (applied live as 8460_guided_buying) Guided buying: buying rules, preferred suppliers, hints while asking, and one "I need..." search.
-- Builds on purchase requests (procure.requests), catalogues, blanket orders and purchase contracts.
-- Rules first, no AI. Hints only advise; the one hard rule is "over X needs N suppliers asked for quotes",
-- and only when a manager turns it on.

-- Buying rules, one row per company
CREATE TABLE IF NOT EXISTS procure.buying_policy (
  tenant_id     uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  quotes_over   numeric(14,2) CHECK (quotes_over IS NULL OR quotes_over >= 0),
  quotes_needed int NOT NULL DEFAULT 3 CHECK (quotes_needed BETWEEN 2 AND 10),
  updated_by    uuid,
  updated_at    timestamptz NOT NULL DEFAULT now()
);

-- Preferred suppliers: for everything, for one spend account, or for one stock item
CREATE TABLE IF NOT EXISTS procure.preferred_suppliers (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id  uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_id  uuid NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  account_id uuid,
  item_id    uuid REFERENCES inventory.items(id) ON DELETE CASCADE,
  note       text CHECK (note IS NULL OR length(note) <= 200),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (account_id IS NULL OR item_id IS NULL)
);
CREATE UNIQUE INDEX IF NOT EXISTS preferred_suppliers_one
  ON procure.preferred_suppliers (tenant_id, vendor_id,
    coalesce(account_id, '00000000-0000-0000-0000-000000000000'::uuid),
    coalesce(item_id, '00000000-0000-0000-0000-000000000000'::uuid));
CREATE INDEX IF NOT EXISTS preferred_suppliers_vendor ON procure.preferred_suppliers (vendor_id);
CREATE INDEX IF NOT EXISTS preferred_suppliers_item ON procure.preferred_suppliers (item_id);

ALTER TABLE procure.buying_policy ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.preferred_suppliers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON procure.buying_policy;
CREATE POLICY tenant_rows ON procure.buying_policy FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_rows ON procure.preferred_suppliers;
CREATE POLICY tenant_rows ON procure.preferred_suppliers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
REVOKE ALL ON procure.buying_policy, procure.preferred_suppliers FROM anon;
REVOKE INSERT, UPDATE, DELETE ON procure.buying_policy, procure.preferred_suppliers FROM authenticated;
GRANT SELECT ON procure.buying_policy, procure.preferred_suppliers TO authenticated;

-- Read the rules and the preferred list
CREATE OR REPLACE FUNCTION procure.buying_policy_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN jsonb_build_object(
    'quotes_over', (SELECT quotes_over FROM procure.buying_policy WHERE tenant_id = p_tenant),
    'quotes_needed', coalesce((SELECT quotes_needed FROM procure.buying_policy WHERE tenant_id = p_tenant), 3),
    'preferred', coalesce((SELECT jsonb_agg(jsonb_build_object('id', ps.id, 'vendor_id', ps.vendor_id, 'vendor', v.name,
        'account_id', ps.account_id, 'account', a.code || ' ' || a.name, 'item_id', ps.item_id, 'item', i.name, 'note', ps.note)
        ORDER BY v.name, a.code NULLS FIRST, i.name NULLS FIRST)
      FROM procure.preferred_suppliers ps
      JOIN accounting.vendors v ON v.id = ps.vendor_id
      LEFT JOIN accounting.accounts a ON a.id = ps.account_id AND a.tenant_id = p_tenant
      LEFT JOIN inventory.items i ON i.id = ps.item_id
      WHERE ps.tenant_id = p_tenant), '[]'::jsonb));
END $$;

-- Save the rules and the whole preferred list in one go (owners and admins)
CREATE OR REPLACE FUNCTION procure.save_buying_policy(p_tenant uuid, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_over numeric := nullif(btrim(coalesce(p_data->>'quotes_over', '')), '')::numeric;
  v_needed int := coalesce(nullif(btrim(coalesce(p_data->>'quotes_needed', '')), '')::int, 3);
  v_rows jsonb := coalesce(p_data->'preferred', '[]'::jsonb);
  r jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_over IS NOT NULL AND v_over < 0 THEN RAISE EXCEPTION 'The quotes limit can''t be negative'; END IF;
  IF v_needed NOT BETWEEN 2 AND 10 THEN RAISE EXCEPTION 'Ask between 2 and 10 suppliers'; END IF;
  IF jsonb_typeof(v_rows) <> 'array' OR jsonb_array_length(v_rows) > 500 THEN RAISE EXCEPTION 'Up to 500 preferred suppliers'; END IF;

  FOR r IN SELECT * FROM jsonb_array_elements(v_rows) LOOP
    IF NOT procure.is_uuid(r->>'vendor_id') OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = (r->>'vendor_id')::uuid AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Choose a supplier for every preferred row';
    END IF;
    IF nullif(r->>'account_id', '') IS NOT NULL AND (NOT procure.is_uuid(r->>'account_id')
       OR NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = (r->>'account_id')::uuid AND tenant_id = p_tenant)) THEN
      RAISE EXCEPTION 'That account is not in this company';
    END IF;
    IF nullif(r->>'item_id', '') IS NOT NULL AND (NOT procure.is_uuid(r->>'item_id')
       OR NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = (r->>'item_id')::uuid AND tenant_id = p_tenant)) THEN
      RAISE EXCEPTION 'That item is not in this company';
    END IF;
    IF nullif(r->>'account_id', '') IS NOT NULL AND nullif(r->>'item_id', '') IS NOT NULL THEN
      RAISE EXCEPTION 'A preferred supplier is for an account or an item, not both';
    END IF;
  END LOOP;

  INSERT INTO procure.buying_policy (tenant_id, quotes_over, quotes_needed, updated_by, updated_at)
  VALUES (p_tenant, v_over, v_needed, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET quotes_over = excluded.quotes_over, quotes_needed = excluded.quotes_needed,
    updated_by = excluded.updated_by, updated_at = now();

  DELETE FROM procure.preferred_suppliers WHERE tenant_id = p_tenant;
  INSERT INTO procure.preferred_suppliers (tenant_id, vendor_id, account_id, item_id, note, created_by)
  SELECT DISTINCT ON (x.vendor_id, x.account_id, x.item_id) p_tenant, x.vendor_id, x.account_id, x.item_id, x.note, auth.uid()
  FROM (SELECT (e->>'vendor_id')::uuid AS vendor_id, nullif(e->>'account_id', '')::uuid AS account_id,
          nullif(e->>'item_id', '')::uuid AS item_id, left(nullif(btrim(e->>'note'), ''), 200) AS note
        FROM jsonb_array_elements(v_rows) e) x;
END $$;

-- Hints for a request being written. p_lines: [{item_id, description, account_id, quantity, est_price, vendor_id}]
-- Each hint: {line (index or null for the whole request), kind, text, and an optional fix to apply to the line}
CREATE OR REPLACE FUNCTION procure.buying_hints(p_tenant uuid, p_lines jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  hints jsonb := '[]'::jsonb;
  l jsonb;
  idx int := -1;
  v_item uuid; v_vendor uuid; v_account uuid; v_price numeric; v_qty numeric; v_desc text;
  v_total numeric := 0;
  pol procure.buying_policy;
  cat record; bl record; pc record; pref record;
  has_pref boolean;
BEGIN
  PERFORM procure.require_read(p_tenant);
  IF jsonb_typeof(coalesce(p_lines, 'null'::jsonb)) <> 'array' THEN RETURN hints; END IF;
  IF jsonb_array_length(p_lines) > 100 THEN RAISE EXCEPTION 'Up to 100 lines'; END IF;
  SELECT * INTO pol FROM procure.buying_policy WHERE tenant_id = p_tenant;

  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    idx := idx + 1;
    v_item := CASE WHEN procure.is_uuid(l->>'item_id') THEN (l->>'item_id')::uuid END;
    v_vendor := CASE WHEN procure.is_uuid(l->>'vendor_id') THEN (l->>'vendor_id')::uuid END;
    v_account := CASE WHEN procure.is_uuid(l->>'account_id') THEN (l->>'account_id')::uuid END;
    v_price := CASE WHEN coalesce(l->>'est_price', '') ~ '^\d+(\.\d+)?$' THEN (l->>'est_price')::numeric END;
    v_qty := CASE WHEN coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$' THEN (l->>'quantity')::numeric ELSE 0 END;
    v_desc := lower(nullif(btrim(coalesce(l->>'description', '')), ''));
    v_total := v_total + coalesce(v_price, 0) * v_qty;

    -- 1. A blanket order in force covers this stock item
    IF v_item IS NOT NULL THEN
      SELECT b.id, procure.ref('BPO', b.number) AS number, b.vendor_id, v.name AS vendor, bl2.agreed_price
        INTO bl
      FROM procure.blanket_orders b
      JOIN procure.blanket_lines bl2 ON bl2.order_id = b.id
      JOIN accounting.vendors v ON v.id = b.vendor_id
      WHERE b.tenant_id = p_tenant AND b.status = 'active' AND current_date BETWEEN b.start_date AND b.end_date
        AND bl2.item_id = v_item
      ORDER BY bl2.agreed_price NULLS LAST LIMIT 1;
      IF FOUND THEN
        hints := hints || jsonb_build_object('line', idx, 'kind', 'blanket', 'tone', 'good',
          'text', format('Covered by %s with %s at %s each. Once approved, call it off instead of a new order.', bl.number, bl.vendor, round(bl.agreed_price, 2)),
          'fix', jsonb_build_object('vendor_id', bl.vendor_id, 'est_price', bl.agreed_price));
      END IF;
    END IF;

    -- 2. A catalogue has it, on contract or cheaper than the price typed
    SELECT ci.id, ci.name, c.vendor_id, v.name AS vendor, procure.cat_price(ci) AS price,
           procure.cat_price(ci) IS DISTINCT FROM ci.price AS on_contract
      INTO cat
    FROM procure.catalogue_items ci
    JOIN procure.catalogues c ON c.id = ci.catalogue_id
    LEFT JOIN accounting.vendors v ON v.id = c.vendor_id
    WHERE ci.tenant_id = p_tenant AND ci.active AND c.active
      AND (c.valid_from IS NULL OR c.valid_from <= current_date) AND (c.valid_to IS NULL OR c.valid_to >= current_date)
      AND ((v_item IS NOT NULL AND ci.item_id = v_item)
        OR (v_item IS NULL AND v_desc IS NOT NULL AND length(v_desc) >= 3 AND position(v_desc IN lower(ci.name || ' ' || ci.sku)) > 0))
    ORDER BY procure.cat_price(ci) LIMIT 1;
    IF FOUND AND cat.price IS NOT NULL AND (v_price IS NULL OR v_price = 0 OR cat.price < v_price OR cat.on_contract)
       AND NOT (v_vendor IS NOT DISTINCT FROM cat.vendor_id AND v_price IS NOT DISTINCT FROM cat.price) THEN
      hints := hints || jsonb_build_object('line', idx, 'kind', 'catalogue', 'tone', 'good',
        'text', CASE
          WHEN cat.on_contract THEN format('%s has %s at a contract price of %s.', coalesce(cat.vendor, 'A catalogue'), cat.name, round(cat.price, 2))
          WHEN v_price > 0 THEN format('%s sells %s for %s, %s less than your price.', coalesce(cat.vendor, 'A catalogue'), cat.name, round(cat.price, 2), round(v_price - cat.price, 2))
          ELSE format('%s sells %s for %s.', coalesce(cat.vendor, 'A catalogue'), cat.name, round(cat.price, 2)) END,
        'fix', jsonb_strip_nulls(jsonb_build_object('vendor_id', cat.vendor_id, 'est_price', cat.price)));
    END IF;

    -- 3. The chosen supplier has a live purchase contract
    IF v_vendor IS NOT NULL THEN
      SELECT pc2.title, pc2.reference, pc2.end_date INTO pc
      FROM procure.purchase_contracts pc2
      WHERE pc2.tenant_id = p_tenant AND pc2.vendor_id = v_vendor AND pc2.status = 'active'
        AND current_date BETWEEN pc2.start_date AND coalesce(pc2.end_date, 'infinity'::date)
      ORDER BY pc2.end_date NULLS LAST LIMIT 1;
      IF FOUND THEN
        hints := hints || jsonb_build_object('line', idx, 'kind', 'contract', 'tone', 'info',
          'text', format('This supplier is under contract: %s%s%s. Use the agreed terms.', pc.title,
            CASE WHEN pc.reference IS NOT NULL THEN ' (' || pc.reference || ')' ELSE '' END,
            CASE WHEN pc.end_date IS NOT NULL THEN ', until ' || to_char(pc.end_date, 'DD Mon YYYY') ELSE '' END));
      END IF;
    END IF;

    -- 4. Preferred supplier: item rule first, then account rule, then company-wide
    SELECT EXISTS (SELECT 1 FROM procure.preferred_suppliers ps WHERE ps.tenant_id = p_tenant
      AND ((v_item IS NOT NULL AND ps.item_id = v_item) OR (v_item IS NULL AND v_account IS NOT NULL AND ps.account_id = v_account)
        OR (ps.item_id IS NULL AND ps.account_id IS NULL))) INTO has_pref;
    IF has_pref AND NOT EXISTS (SELECT 1 FROM procure.preferred_suppliers ps WHERE ps.tenant_id = p_tenant AND ps.vendor_id = v_vendor
      AND ((v_item IS NOT NULL AND ps.item_id = v_item) OR (v_item IS NULL AND v_account IS NOT NULL AND ps.account_id = v_account)
        OR (ps.item_id IS NULL AND ps.account_id IS NULL))) THEN
      SELECT ps.vendor_id, v.name AS vendor, ps.note INTO pref
      FROM procure.preferred_suppliers ps JOIN accounting.vendors v ON v.id = ps.vendor_id
      WHERE ps.tenant_id = p_tenant
        AND ((v_item IS NOT NULL AND ps.item_id = v_item) OR (v_item IS NULL AND v_account IS NOT NULL AND ps.account_id = v_account)
          OR (ps.item_id IS NULL AND ps.account_id IS NULL))
      ORDER BY (ps.item_id IS NOT NULL) DESC, (ps.account_id IS NOT NULL) DESC, v.name LIMIT 1;
      hints := hints || jsonb_build_object('line', idx, 'kind', 'preferred', 'tone', 'warn',
        'text', CASE WHEN v_vendor IS NULL THEN format('The company prefers %s for this.', pref.vendor)
                     ELSE format('The company prefers %s for this, not the supplier chosen.', pref.vendor) END
          || coalesce(' ' || pref.note, ''),
        'fix', jsonb_build_object('vendor_id', pref.vendor_id));
    END IF;
  END LOOP;

  -- 5. The quotes rule, for the whole request
  IF pol.quotes_over IS NOT NULL AND v_total > pol.quotes_over THEN
    hints := hints || jsonb_build_object('line', NULL, 'kind', 'quotes', 'tone', 'warn',
      'text', format('This is over %s, so once approved it needs quotes from %s suppliers before it can be ordered. A blanket order call-off is fine too.',
        round(pol.quotes_over, 2), pol.quotes_needed));
  END IF;

  RETURN hints;
END $$;

-- One "I need..." search over catalogues, stock items, blanket orders and things asked for before.
-- Each result carries a ready request line.
CREATE OR REPLACE FUNCTION procure.need_search(p_tenant uuid, p_query text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE q text := lower(nullif(btrim(coalesce(p_query, '')), ''));
BEGIN
  PERFORM procure.require_read(p_tenant);
  IF q IS NULL OR length(q) < 2 THEN RETURN '[]'::jsonb; END IF;
  IF length(q) > 100 THEN RAISE EXCEPTION 'Search for up to 100 characters'; END IF;
  RETURN coalesce((SELECT jsonb_agg(r ORDER BY (r->>'rank')::int, r->>'title') FROM (
    -- Blanket orders in force: already negotiated
    (SELECT jsonb_build_object('rank', 1, 'source', 'blanket', 'title', coalesce(i.name, bl.description),
       'sub', format('%s · %s · agreed price', procure.ref('BPO', b.number), v.name), 'price', bl.agreed_price,
       'line', jsonb_strip_nulls(jsonb_build_object('item_id', bl.item_id, 'description', CASE WHEN bl.item_id IS NULL THEN bl.description END,
         'account_id', CASE WHEN bl.item_id IS NULL THEN bl.account_id END, 'est_price', bl.agreed_price, 'vendor_id', b.vendor_id))) AS r
     FROM procure.blanket_orders b JOIN procure.blanket_lines bl ON bl.order_id = b.id
     JOIN accounting.vendors v ON v.id = b.vendor_id LEFT JOIN inventory.items i ON i.id = bl.item_id
     WHERE b.tenant_id = p_tenant AND b.status = 'active' AND current_date BETWEEN b.start_date AND b.end_date
       AND position(q IN lower(coalesce(i.name, '') || ' ' || coalesce(i.sku, '') || ' ' || coalesce(bl.description, ''))) > 0
     LIMIT 10)
    UNION ALL
    -- Catalogue items, contract prices first
    (SELECT jsonb_build_object('rank', CASE WHEN procure.cat_price(ci) IS DISTINCT FROM ci.price THEN 2 ELSE 3 END, 'source', 'catalogue',
       'title', ci.name, 'sub', concat_ws(' · ', v.name, ci.sku, CASE WHEN procure.cat_price(ci) IS DISTINCT FROM ci.price THEN 'contract price' END,
         CASE WHEN ci.lead_days IS NOT NULL THEN ci.lead_days || ' days' END), 'price', procure.cat_price(ci),
       'line', jsonb_strip_nulls(jsonb_build_object('item_id', ci.item_id, 'description', CASE WHEN ci.item_id IS NULL THEN ci.name END,
         'account_id', CASE WHEN ci.item_id IS NULL THEN ci.account_id END, 'est_price', procure.cat_price(ci), 'vendor_id', c.vendor_id,
         'quantity', greatest(coalesce(ci.min_qty, 1), 1)))) AS r
     FROM procure.catalogue_items ci JOIN procure.catalogues c ON c.id = ci.catalogue_id
     LEFT JOIN accounting.vendors v ON v.id = c.vendor_id
     WHERE ci.tenant_id = p_tenant AND ci.active AND c.active
       AND (c.valid_from IS NULL OR c.valid_from <= current_date) AND (c.valid_to IS NULL OR c.valid_to >= current_date)
       AND position(q IN lower(ci.sku || ' ' || ci.name || ' ' || coalesce(ci.description, '') || ' ' || coalesce(v.name, ''))) > 0
     ORDER BY procure.cat_price(ci) LIMIT 15)
    UNION ALL
    -- Stock items, at what was last paid, from whoever supplies them
    (SELECT jsonb_build_object('rank', 4, 'source', 'item', 'title', i.name,
       'sub', concat_ws(' · ', i.sku, i.quantity || ' in stock', v.name), 'price', coalesce(nullif(i.avg_cost, 0), i.price),
       'line', jsonb_strip_nulls(jsonb_build_object('item_id', i.id, 'est_price', coalesce(nullif(i.avg_cost, 0), i.price), 'vendor_id', i.vendor_id))) AS r
     FROM inventory.items i LEFT JOIN accounting.vendors v ON v.id = i.vendor_id
     WHERE i.tenant_id = p_tenant AND position(q IN lower(i.name || ' ' || coalesce(i.sku, '') || ' ' || coalesce(i.barcode, ''))) > 0
     LIMIT 10)
    UNION ALL
    -- Things asked for before that were not stock items
    (SELECT jsonb_build_object('rank', 5, 'source', 'before', 'title', x.description,
       'sub', concat_ws(' · ', 'asked for before', x.vendor, to_char(x.created_at, 'DD Mon YYYY')), 'price', x.est_price,
       'line', jsonb_strip_nulls(jsonb_build_object('description', x.description, 'account_id', x.account_id, 'est_price', x.est_price, 'vendor_id', x.vendor_id))) AS r
     FROM (SELECT DISTINCT ON (lower(rl.description)) rl.description, rl.account_id, rl.est_price, rl.vendor_id, v.name AS vendor, r.created_at
           FROM procure.request_lines rl JOIN procure.requests r ON r.id = rl.request_id
           LEFT JOIN accounting.vendors v ON v.id = rl.vendor_id
           WHERE rl.tenant_id = p_tenant AND rl.item_id IS NULL AND r.status NOT IN ('cancelled', 'rejected')
             AND position(q IN lower(rl.description)) > 0
           ORDER BY lower(rl.description), r.created_at DESC) x
     LIMIT 8)
  ) s), '[]'::jsonb);
END $$;

-- The hard rule: over the limit, a request is ordered only after asking enough suppliers for quotes,
-- or through a blanket order call-off. Checked whatever screen or automation does the ordering.
CREATE OR REPLACE FUNCTION procure.enforce_quotes_rule()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE pol procure.buying_policy;
BEGIN
  IF NEW.status <> 'ordered' OR OLD.status = 'ordered' THEN RETURN NEW; END IF;
  SELECT * INTO pol FROM procure.buying_policy WHERE tenant_id = NEW.tenant_id;
  IF pol.quotes_over IS NULL OR coalesce(NEW.total, 0) <= pol.quotes_over THEN RETURN NEW; END IF;
  IF EXISTS (SELECT 1 FROM procure.blanket_calloffs bc WHERE bc.request_id = NEW.id) THEN RETURN NEW; END IF;
  IF EXISTS (SELECT 1 FROM procure.rfqs q WHERE q.request_id = NEW.id AND q.status <> 'cancelled'
             AND (SELECT count(*) FROM procure.rfq_vendors rv WHERE rv.rfq_id = q.id) >= pol.quotes_needed) THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'This request is over %, so the company asks for quotes from % suppliers before ordering. Use Ask for quotes.',
    round(pol.quotes_over, 2), pol.quotes_needed USING ERRCODE = 'P0001';
END $$;

DROP TRIGGER IF EXISTS a_enforce_quotes_rule ON procure.requests;
CREATE TRIGGER a_enforce_quotes_rule BEFORE UPDATE OF status ON procure.requests
  FOR EACH ROW EXECUTE FUNCTION procure.enforce_quotes_rule();

REVOKE ALL ON FUNCTION procure.buying_policy_overview(uuid), procure.save_buying_policy(uuid, jsonb),
  procure.buying_hints(uuid, jsonb), procure.need_search(uuid, text), procure.enforce_quotes_rule() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION procure.buying_policy_overview(uuid), procure.save_buying_policy(uuid, jsonb),
  procure.buying_hints(uuid, jsonb), procure.need_search(uuid, text) TO authenticated;
