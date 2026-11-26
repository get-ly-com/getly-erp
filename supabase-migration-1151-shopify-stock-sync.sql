-- 1151: two-way Shopify stock sync. Get-ly holds the stock count:
--   Shopify → Get-ly  each new Shopify order takes its items off Get-ly stock once (by variant); a cancelled order
--                     puts them back once
--   Get-ly → Shopify  every stock change here (sales, bills, counts, transfers, Shopify orders) is pushed to the chosen
--                     Shopify location within a minute, from the database with pg_net, so nothing needs a server
-- Items are linked to Shopify variants by SKU (Integrations → Connectors → Shopify → Stock sync).
-- A stock edit made in the Shopify admin is overwritten by the next push; change stock in Get-ly instead.

CREATE TABLE IF NOT EXISTS planning.shopify_stock (
  connection_id uuid PRIMARY KEY REFERENCES planning.connections (id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL,
  enabled boolean NOT NULL DEFAULT false,
  location_id bigint,
  location_name text,
  take_orders boolean NOT NULL DEFAULT true,
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS planning.shopify_stock_links (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  connection_id uuid NOT NULL REFERENCES planning.connections (id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items (id) ON DELETE CASCADE,
  variant_id bigint NOT NULL,
  inventory_item_id bigint NOT NULL,
  shopify_name text,
  pending boolean NOT NULL DEFAULT true,
  request_id bigint,
  sent_quantity integer,
  last_pushed integer,
  last_pushed_at timestamptz,
  last_error text,
  UNIQUE (connection_id, item_id),
  UNIQUE (connection_id, variant_id)
);
CREATE INDEX IF NOT EXISTS shopify_stock_links_item ON planning.shopify_stock_links (item_id);
CREATE INDEX IF NOT EXISTS shopify_stock_links_pending ON planning.shopify_stock_links (connection_id) WHERE pending OR request_id IS NOT NULL;
CREATE TABLE IF NOT EXISTS planning.shopify_stock_orders (
  connection_id uuid NOT NULL REFERENCES planning.connections (id) ON DELETE CASCADE,
  order_id text NOT NULL,
  tenant_id uuid NOT NULL,
  order_name text,
  lines jsonb NOT NULL DEFAULT '[]',
  problems text,
  applied_at timestamptz NOT NULL DEFAULT now(),
  cancelled_at timestamptz,
  PRIMARY KEY (connection_id, order_id)
);
ALTER TABLE planning.shopify_stock ENABLE ROW LEVEL SECURITY;
ALTER TABLE planning.shopify_stock_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE planning.shopify_stock_orders ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON planning.shopify_stock, planning.shopify_stock_links, planning.shopify_stock_orders FROM PUBLIC, anon, authenticated;

-- Any stock change marks the item's Shopify links to push
CREATE OR REPLACE FUNCTION planning.shopify_stock_mark()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NEW.quantity IS DISTINCT FROM OLD.quantity THEN
    UPDATE planning.shopify_stock_links SET pending = true WHERE item_id = NEW.id AND NOT pending;
  END IF;
  RETURN NULL;
END;
$function$;
DROP TRIGGER IF EXISTS zz_shopify_stock_mark ON inventory.items;
CREATE TRIGGER zz_shopify_stock_mark AFTER UPDATE OF quantity ON inventory.items FOR EACH ROW EXECUTE FUNCTION planning.shopify_stock_mark();

-- A Shopify order takes its linked items off stock (once); p_cancel puts back what that order took
CREATE OR REPLACE FUNCTION planning.shopify_stock_order(p_connection uuid, p_order jsonb, p_cancel boolean)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  s planning.shopify_stock; o planning.shopify_stock_orders; li jsonb; l planning.shopify_stock_links;
  v_lines jsonb := '[]'; v_problems text := ''; v_qty int; v_name text := coalesce(p_order->>'name', '#' || (p_order->>'order_number'));
BEGIN
  SELECT * INTO s FROM planning.shopify_stock WHERE connection_id = p_connection;
  IF NOT FOUND OR NOT s.enabled OR NOT s.take_orders OR p_order->>'id' IS NULL THEN RETURN; END IF;
  SELECT * INTO o FROM planning.shopify_stock_orders WHERE connection_id = p_connection AND order_id = p_order->>'id' FOR UPDATE;
  IF p_cancel THEN
    IF NOT FOUND OR o.cancelled_at IS NOT NULL THEN RETURN; END IF;
    FOR li IN SELECT * FROM jsonb_array_elements(o.lines) LOOP
      BEGIN
        PERFORM inventory.move_stock(s.tenant_id, (li->>'item_id')::uuid, (li->>'quantity')::int, NULL, 'Shopify order ' || coalesce(o.order_name, '') || ' cancelled', NULL, NULL);
      EXCEPTION WHEN others THEN v_problems := v_problems || SQLERRM || '; ';
      END;
    END LOOP;
    UPDATE planning.shopify_stock_orders SET cancelled_at = now(), problems = nullif(concat_ws('; ', problems, nullif(v_problems, '')), '')
      WHERE connection_id = p_connection AND order_id = o.order_id;
    RETURN;
  END IF;
  IF FOUND THEN RETURN; END IF;  -- already taken off
  -- An order Shopify sends already cancelled takes nothing
  IF p_order->>'cancelled_at' IS NOT NULL THEN RETURN; END IF;
  FOR li IN SELECT * FROM jsonb_array_elements(coalesce(p_order->'line_items', '[]')) LOOP
    SELECT * INTO l FROM planning.shopify_stock_links WHERE connection_id = p_connection AND variant_id = nullif(li->>'variant_id', '')::bigint;
    v_qty := coalesce((li->>'quantity')::int, 0);
    IF l.id IS NULL OR v_qty <= 0 THEN CONTINUE; END IF;
    BEGIN
      PERFORM inventory.move_stock(s.tenant_id, l.item_id, -v_qty, NULL, 'Shopify order ' || v_name, NULL, NULL);
      v_lines := v_lines || jsonb_build_object('item_id', l.item_id, 'quantity', v_qty);
    EXCEPTION WHEN others THEN v_problems := v_problems || coalesce(l.shopify_name, 'An item') || ': ' || SQLERRM || '; ';
    END;
  END LOOP;
  INSERT INTO planning.shopify_stock_orders (connection_id, order_id, tenant_id, order_name, lines, problems)
  VALUES (p_connection, p_order->>'id', s.tenant_id, v_name, v_lines, nullif(v_problems, ''));
END;
$function$;

-- The Shopify webhook: also accept orders/cancelled, and apply orders to stock when stock sync is on
DO $$
DECLARE def text := pg_get_functiondef('planning.shopify_webhook(uuid,text,text,text)'::regprocedure);
BEGIN
  IF position('shopify_stock_order' in def) = 0 THEN
    def := replace(def, $a$IF p_topic NOT IN ('orders/create', 'orders/paid', 'products/create', 'products/update', 'app/uninstalled') THEN$a$,
                        $a$IF p_topic NOT IN ('orders/create', 'orders/paid', 'orders/cancelled', 'products/create', 'products/update', 'app/uninstalled') THEN$a$);
    def := replace(def, $a$    ON CONFLICT (connection_id, topic, external_id) DO UPDATE SET payload = excluded.payload, received_at = now();
  RETURN json_build_object('status', 200);$a$,
      $a$    ON CONFLICT (connection_id, topic, external_id) DO UPDATE SET payload = excluded.payload, received_at = now();
  -- Stock: new orders come off Get-ly stock, cancelled ones go back
  IF p_topic IN ('orders/create', 'orders/paid', 'orders/cancelled') THEN
    PERFORM planning.shopify_stock_order(c.id, body, p_topic = 'orders/cancelled');
  END IF;
  RETURN json_build_object('status', 200);$a$);
    IF position('shopify_stock_order' in def) = 0 OR position('orders/cancelled' in def) = 0 THEN RAISE EXCEPTION 'shopify_webhook changed; check it by hand'; END IF;
    EXECUTE def;
  END IF;
END $$;

-- Every minute: read the answers to the last pushes, then push what changed (40 per store a minute, inside Shopify's limit)
CREATE OR REPLACE FUNCTION planning.shopify_stock_push()
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE l record; r record; v_token text; v_conn uuid := NULL; v_req bigint; v_qty int;
BEGIN
  -- 1. Answers
  FOR l IN SELECT k.id, k.request_id, k.sent_quantity FROM planning.shopify_stock_links k WHERE k.request_id IS NOT NULL LOOP
    SELECT status_code, left(coalesce(content, error_msg, ''), 300) AS body INTO r FROM net._http_response WHERE id = l.request_id;
    IF NOT FOUND THEN CONTINUE; END IF;  -- not back yet
    IF r.status_code BETWEEN 200 AND 299 THEN
      UPDATE planning.shopify_stock_links SET request_id = NULL, last_pushed = sent_quantity, last_pushed_at = now(), last_error = NULL WHERE id = l.id;
    ELSE
      UPDATE planning.shopify_stock_links SET request_id = NULL, pending = true,
        last_error = CASE WHEN r.status_code IS NULL THEN 'Shopify didn’t answer' WHEN r.status_code IN (401, 403) THEN 'Shopify refused the stock update: reconnect Shopify and allow inventory access'
          WHEN r.status_code = 404 THEN 'Shopify doesn’t know this product at that location' ELSE 'Shopify answered ' || r.status_code || ': ' || r.body END
      WHERE id = l.id;
    END IF;
  END LOOP;
  -- 2. Pushes
  FOR l IN
    SELECT k.id, k.connection_id, k.inventory_item_id, i.quantity, s.location_id, c.shop_domain, c.token_secret_id,
           row_number() OVER (PARTITION BY k.connection_id ORDER BY k.last_pushed_at NULLS FIRST) AS n
    FROM planning.shopify_stock_links k
    JOIN planning.shopify_stock s ON s.connection_id = k.connection_id AND s.enabled AND s.location_id IS NOT NULL
    JOIN planning.connections c ON c.id = k.connection_id AND c.status = 'connected'
    JOIN inventory.items i ON i.id = k.item_id
    WHERE k.pending AND k.request_id IS NULL
      -- a link that keeps failing waits 10 minutes between tries
      AND (k.last_error IS NULL OR k.last_pushed_at IS NULL OR k.last_pushed_at < now() - interval '10 minutes' OR k.last_error NOT LIKE 'Shopify%')
    ORDER BY k.connection_id
  LOOP
    IF l.n > 40 THEN CONTINUE; END IF;
    IF v_conn IS DISTINCT FROM l.connection_id THEN
      v_conn := l.connection_id;
      v_token := (planning.read_secret(l.token_secret_id))::jsonb->>'access_token';
    END IF;
    IF v_token IS NULL THEN CONTINUE; END IF;
    v_qty := greatest(coalesce(l.quantity, 0), 0);
    v_req := net.http_post(
      url := 'https://' || l.shop_domain || '/admin/api/2025-01/inventory_levels/set.json',
      body := jsonb_build_object('location_id', l.location_id, 'inventory_item_id', l.inventory_item_id, 'available', v_qty),
      headers := jsonb_build_object('Content-Type', 'application/json', 'X-Shopify-Access-Token', v_token),
      timeout_milliseconds := 15000);
    UPDATE planning.shopify_stock_links SET pending = false, request_id = v_req, sent_quantity = v_qty, last_pushed_at = coalesce(last_pushed_at, now()) WHERE id = l.id;
  END LOOP;
END;
$function$;
REVOKE ALL ON FUNCTION planning.shopify_stock_push() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION planning.shopify_stock_order(uuid, jsonb, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION planning.shopify_stock_mark() FROM PUBLIC, anon, authenticated;
SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'shopify-stock-push';
SELECT cron.schedule('shopify-stock-push', '* * * * *', $$SELECT planning.shopify_stock_push()$$);

-- Settings screen
CREATE OR REPLACE FUNCTION planning.shopify_stock_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE c planning.connections; s planning.shopify_stock;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM planning.connections WHERE tenant_id = p_tenant AND provider = 'shopify';
  IF NOT FOUND THEN RETURN jsonb_build_object('connected', false); END IF;
  SELECT * INTO s FROM planning.shopify_stock WHERE connection_id = c.id;
  RETURN jsonb_build_object('connected', c.status = 'connected', 'shop', c.shop_domain,
    'enabled', coalesce(s.enabled, false), 'location_id', s.location_id, 'location_name', s.location_name, 'take_orders', coalesce(s.take_orders, true),
    'links', coalesce((SELECT jsonb_agg(jsonb_build_object('item_id', k.item_id, 'sku', i.sku, 'name', i.name, 'quantity', i.quantity,
        'shopify_name', k.shopify_name, 'last_pushed', k.last_pushed, 'last_pushed_at', k.last_pushed_at, 'waiting', k.pending OR k.request_id IS NOT NULL,
        'error', k.last_error) ORDER BY (k.last_error IS NULL), i.name)
      FROM planning.shopify_stock_links k JOIN inventory.items i ON i.id = k.item_id WHERE k.connection_id = c.id), '[]'::jsonb),
    'orders', coalesce((SELECT jsonb_agg(jsonb_build_object('name', o.order_name, 'lines', jsonb_array_length(o.lines), 'problems', o.problems,
        'applied_at', o.applied_at, 'cancelled_at', o.cancelled_at) ORDER BY o.applied_at DESC)
      FROM (SELECT * FROM planning.shopify_stock_orders WHERE connection_id = c.id ORDER BY applied_at DESC LIMIT 20) o), '[]'::jsonb));
END;
$function$;

-- Save the location and switches, and the SKU matches (replacing the old ones); everything linked pushes once
CREATE OR REPLACE FUNCTION planning.shopify_stock_save(p_tenant uuid, p_data jsonb, p_links jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE c planning.connections; v_enabled boolean := coalesce((p_data->>'enabled')::boolean, false); n int := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM planning.connections WHERE tenant_id = p_tenant AND provider = 'shopify';
  IF NOT FOUND OR c.status <> 'connected' THEN RAISE EXCEPTION 'Connect Shopify first'; END IF;
  IF v_enabled AND nullif(p_data->>'location_id', '') IS NULL THEN RAISE EXCEPTION 'Choose the Shopify location to keep in step'; END IF;
  INSERT INTO planning.shopify_stock (connection_id, tenant_id, enabled, location_id, location_name, take_orders, updated_by)
  VALUES (c.id, p_tenant, v_enabled, nullif(p_data->>'location_id', '')::bigint, left(p_data->>'location_name', 120), coalesce((p_data->>'take_orders')::boolean, true), auth.uid())
  ON CONFLICT (connection_id) DO UPDATE SET enabled = excluded.enabled, location_id = excluded.location_id, location_name = excluded.location_name,
    take_orders = excluded.take_orders, updated_by = excluded.updated_by, updated_at = now();
  IF p_links IS NOT NULL THEN
    IF jsonb_typeof(p_links) <> 'array' OR jsonb_array_length(p_links) > 5000 THEN RAISE EXCEPTION 'Too many products'; END IF;
    DELETE FROM planning.shopify_stock_links WHERE connection_id = c.id
      AND item_id NOT IN (SELECT (e->>'item_id')::uuid FROM jsonb_array_elements(p_links) e);
    INSERT INTO planning.shopify_stock_links (tenant_id, connection_id, item_id, variant_id, inventory_item_id, shopify_name)
    SELECT p_tenant, c.id, i.id, (e->>'variant_id')::bigint, (e->>'inventory_item_id')::bigint, left(e->>'shopify_name', 200)
    FROM jsonb_array_elements(p_links) e JOIN inventory.items i ON i.id = (e->>'item_id')::uuid AND i.tenant_id = p_tenant
    ON CONFLICT (connection_id, item_id) DO UPDATE SET variant_id = excluded.variant_id, inventory_item_id = excluded.inventory_item_id,
      shopify_name = excluded.shopify_name, pending = true, last_error = NULL;
  END IF;
  UPDATE planning.shopify_stock_links SET pending = true, last_error = NULL WHERE connection_id = c.id;
  SELECT count(*) INTO n FROM planning.shopify_stock_links WHERE connection_id = c.id;
  RETURN jsonb_build_object('linked', n, 'enabled', v_enabled);
END;
$function$;
REVOKE ALL ON FUNCTION planning.shopify_stock_overview(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.shopify_stock_save(uuid, jsonb, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.shopify_stock_overview(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION planning.shopify_stock_save(uuid, jsonb, jsonb) TO authenticated;
