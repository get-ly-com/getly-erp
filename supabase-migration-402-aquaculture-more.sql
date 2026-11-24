-- 402: Aquaculture pack, the rest of it
--   Feed drawn from stock: a feed log can take bags/kg out of an inventory item at its average cost.
--   Water quality: readings per pond or cage from a sensor feed token (migration 400), CSV or by hand,
--     checked against the farm's own safe ranges.
--   Biological assets at fair value (IAS 41): value a growing batch at biomass x price less costs to sell;
--     the change goes to 1450 Biological Assets / 4950 Fair Value Gains. At harvest the fish go into stock
--     at fair value and the biological asset is cleared.
--   Grading at harvest: split a harvest into size classes, each into its own stock item.
--   Hatchery: broodstock register, spawning records and stocking a batch from a spawn.
-- Additive only.

ALTER TABLE projects.aqua_logs ADD COLUMN IF NOT EXISTS item_id uuid REFERENCES inventory.items(id);
ALTER TABLE projects.aqua_logs ADD COLUMN IF NOT EXISTS item_units int;
ALTER TABLE projects.aqua_batches ADD COLUMN IF NOT EXISTS spawn_id uuid;
ALTER TABLE projects.aqua_batches ADD COLUMN IF NOT EXISTS fair_value numeric(14,2);

CREATE TABLE IF NOT EXISTS projects.aqua_water_limits (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  param text NOT NULL CHECK (param IN ('temp_c','do_mg_l','ph','ammonia_mg_l','nitrite_mg_l','salinity_ppt','turbidity_ntu')),
  min_value numeric(10,3),
  max_value numeric(10,3),
  PRIMARY KEY (tenant_id, param)
);
CREATE TABLE IF NOT EXISTS projects.aqua_water_readings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  unit_id uuid NOT NULL REFERENCES projects.aqua_units(id),
  at timestamptz NOT NULL,
  temp_c numeric(6,2), do_mg_l numeric(6,2), ph numeric(4,2), ammonia_mg_l numeric(8,3),
  nitrite_mg_l numeric(8,3), salinity_ppt numeric(6,2), turbidity_ntu numeric(8,2),
  source text NOT NULL DEFAULT 'manual' CHECK (source IN ('manual','csv','feed')),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (unit_id, at)
);
CREATE INDEX IF NOT EXISTS aqua_water_idx ON projects.aqua_water_readings (tenant_id, unit_id, at DESC);
CREATE TABLE IF NOT EXISTS projects.aqua_fair_values (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  batch_id uuid NOT NULL REFERENCES projects.aqua_batches(id),
  valued_on date NOT NULL,
  biomass_kg numeric(14,2) NOT NULL,
  price_per_kg numeric(14,4) NOT NULL,
  costs_to_sell_pct numeric(6,3) NOT NULL DEFAULT 0,
  fair_value numeric(14,2) NOT NULL,
  carrying_before numeric(14,2) NOT NULL,
  change numeric(14,2) NOT NULL,
  at_harvest boolean NOT NULL DEFAULT false,
  entry_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.aqua_harvest_grades (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  batch_id uuid NOT NULL REFERENCES projects.aqua_batches(id),
  grade text NOT NULL,
  kg numeric(12,2) NOT NULL CHECK (kg > 0),
  fish_count int,
  item_id uuid NOT NULL REFERENCES inventory.items(id),
  value numeric(14,2) NOT NULL,
  cost_per_kg numeric(14,4) NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.aqua_broodstock (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  tag text NOT NULL,
  species text NOT NULL,
  sex text NOT NULL DEFAULT 'unknown' CHECK (sex IN ('female','male','unknown')),
  unit_id uuid REFERENCES projects.aqua_units(id),
  source text,
  acquired_on date,
  weight_g numeric(10,1),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','retired','dead')),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, tag)
);
CREATE TABLE IF NOT EXISTS projects.aqua_spawns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  spawned_on date NOT NULL,
  species text NOT NULL,
  females uuid[] NOT NULL DEFAULT '{}',
  males uuid[] NOT NULL DEFAULT '{}',
  eggs bigint CHECK (eggs >= 0),
  fertilised_pct numeric(5,2) CHECK (fertilised_pct BETWEEN 0 AND 100),
  hatched bigint CHECK (hatched >= 0),
  fry_count bigint CHECK (fry_count >= 0),
  cost numeric(14,2) NOT NULL DEFAULT 0 CHECK (cost >= 0),
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------- feed from stock
-- p_units: whole units of the stock item (bags, or kg when the item is kept in kg).
-- Feed kg = units x the item's weight in kg (or units when no weight is set). Cost = what left stock.
CREATE OR REPLACE FUNCTION projects.aqua_feed_from_stock(p_tenant uuid, p_batch uuid, p_item uuid, p_units int, p_date date, p_note text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b projects.aqua_batches; it inventory.items; before numeric; after inventory.items; cost numeric; feed_kg numeric;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO b FROM projects.aqua_batches WHERE id = p_batch AND tenant_id = p_tenant FOR UPDATE;
  IF b.id IS NULL THEN RAISE EXCEPTION 'Batch not found'; END IF;
  IF b.status <> 'growing' THEN RAISE EXCEPTION 'This batch is closed'; END IF;
  SELECT * INTO it FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF it.id IS NULL THEN RAISE EXCEPTION 'Choose the feed stock item'; END IF;
  IF coalesce(p_units, 0) <= 0 THEN RAISE EXCEPTION 'Enter how many units of feed were used'; END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < b.stocked_on THEN RAISE EXCEPTION 'Date must be between stocking and today'; END IF;
  IF it.quantity < p_units THEN RAISE EXCEPTION 'Only % % of % in stock', it.quantity, coalesce(it.unit, 'units'), it.name; END IF;
  before := coalesce(it.stock_value, 0);
  after := inventory.adjust_stock(p_tenant, p_item, -p_units, format('Feed for %s batch stocked %s', b.species, b.stocked_on), NULL, false, NULL);
  cost := round(before - coalesce(after.stock_value, 0), 2);
  feed_kg := p_units * coalesce(nullif(it.weight_kg, 0), 1);
  INSERT INTO projects.aqua_logs (tenant_id, batch_id, log_date, kind, qty, cost, note, created_by, item_id, item_units)
    VALUES (p_tenant, b.id, p_date, 'feed', feed_kg, greatest(cost, 0), coalesce(nullif(btrim(p_note), ''), 'From stock: ' || it.name), auth.uid(), it.id, p_units);
  RETURN projects.aqua_batch_figures(b.id) || jsonb_build_object('feed_kg_logged', feed_kg, 'feed_cost', cost);
END $$;

-- Removing a log line that drew feed from stock puts the feed back at the same cost
CREATE OR REPLACE FUNCTION projects.aqua_log_remove(p_tenant uuid, p_log uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l projects.aqua_logs;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO l FROM projects.aqua_logs WHERE id = p_log AND tenant_id = p_tenant FOR UPDATE;
  IF l.id IS NULL THEN RAISE EXCEPTION 'Log line not found'; END IF;
  IF EXISTS (SELECT 1 FROM projects.aqua_batches WHERE id = l.batch_id AND status <> 'growing') THEN RAISE EXCEPTION 'This batch is closed'; END IF;
  IF l.item_id IS NOT NULL AND coalesce(l.item_units, 0) > 0 THEN
    PERFORM inventory.adjust_stock(p_tenant, l.item_id, l.item_units, 'Feed log removed, put back in stock', round(l.cost / l.item_units, 4), false, NULL);
  END IF;
  DELETE FROM projects.aqua_logs WHERE id = l.id;
END $$;

-- ---------------------------------------------------------------- water quality
-- rows: [{unit (name) | unit_id, at, temp_c, do_mg_l, ph, ammonia_mg_l, nitrite_mg_l, salinity_ppt, turbidity_ntu}]
CREATE OR REPLACE FUNCTION projects.aqua_water_take(p_tenant uuid, p_rows jsonb, p_source text) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x jsonb; u uuid; n int := 0; i int := 0; key text;
BEGIN
  FOR x IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    i := i + 1;
    key := btrim(coalesce(x->>'unit_id', x->>'unit', x->>'pond', ''));
    SELECT id INTO u FROM projects.aqua_units WHERE tenant_id = p_tenant AND (id::text = key OR lower(name) = lower(key)) LIMIT 1;
    IF u IS NULL THEN RAISE EXCEPTION 'Row %: no pond or cage matches "%"', i, key; END IF;
    IF num_nonnulls(nullif(x->>'temp_c',''), nullif(x->>'do_mg_l',''), nullif(x->>'ph',''), nullif(x->>'ammonia_mg_l',''),
        nullif(x->>'nitrite_mg_l',''), nullif(x->>'salinity_ppt',''), nullif(x->>'turbidity_ntu','')) = 0 THEN
      RAISE EXCEPTION 'Row %: no readings', i;
    END IF;
    INSERT INTO projects.aqua_water_readings (tenant_id, unit_id, at, temp_c, do_mg_l, ph, ammonia_mg_l, nitrite_mg_l, salinity_ppt, turbidity_ntu, source, created_by)
      VALUES (p_tenant, u, coalesce(nullif(x->>'at', '')::timestamptz, now()), nullif(x->>'temp_c','')::numeric, nullif(x->>'do_mg_l','')::numeric,
        nullif(x->>'ph','')::numeric, nullif(x->>'ammonia_mg_l','')::numeric, nullif(x->>'nitrite_mg_l','')::numeric,
        nullif(x->>'salinity_ppt','')::numeric, nullif(x->>'turbidity_ntu','')::numeric, p_source, auth.uid())
      ON CONFLICT (unit_id, at) DO UPDATE SET temp_c = EXCLUDED.temp_c, do_mg_l = EXCLUDED.do_mg_l, ph = EXCLUDED.ph,
        ammonia_mg_l = EXCLUDED.ammonia_mg_l, nitrite_mg_l = EXCLUDED.nitrite_mg_l, salinity_ppt = EXCLUDED.salinity_ppt, turbidity_ntu = EXCLUDED.turbidity_ntu;
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION projects.aqua_water_import(p_tenant uuid, p_rows jsonb) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'There are no readings to add'; END IF;
  RETURN projects.aqua_water_take(p_tenant, p_rows, CASE WHEN jsonb_array_length(p_rows) = 1 THEN 'manual' ELSE 'csv' END);
END $$;

-- p_limits: {param: {min, max}}
CREATE OR REPLACE FUNCTION projects.aqua_water_limits_save(p_tenant uuid, p_limits jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k text; v jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOR k, v IN SELECT * FROM jsonb_each(coalesce(p_limits, '{}')) LOOP
    IF nullif(v->>'min','') IS NULL AND nullif(v->>'max','') IS NULL THEN
      DELETE FROM projects.aqua_water_limits WHERE tenant_id = p_tenant AND param = k;
    ELSE
      IF (v->>'min')::numeric > (v->>'max')::numeric THEN RAISE EXCEPTION 'The low limit for % is above the high limit', k; END IF;
      INSERT INTO projects.aqua_water_limits (tenant_id, param, min_value, max_value) VALUES (p_tenant, k, nullif(v->>'min','')::numeric, nullif(v->>'max','')::numeric)
      ON CONFLICT (tenant_id, param) DO UPDATE SET min_value = EXCLUDED.min_value, max_value = EXCLUDED.max_value;
    END IF;
  END LOOP;
END $$;

-- Which readings of a row are outside the farm's safe range
CREATE OR REPLACE FUNCTION projects.aqua_water_alerts(r projects.aqua_water_readings) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('param', l.param, 'value', v.val, 'min', l.min_value, 'max', l.max_value)), '[]')
  FROM projects.aqua_water_limits l
  JOIN LATERAL (SELECT (to_jsonb(r)->>l.param)::numeric AS val) v ON true
  WHERE l.tenant_id = r.tenant_id AND v.val IS NOT NULL AND (v.val < l.min_value OR v.val > l.max_value)
$$;

-- ---------------------------------------------------------------- IAS 41 fair value
CREATE OR REPLACE FUNCTION projects.aqua_bio_accounts(p_tenant uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.migration_ensure_account(p_tenant, '1450', 'Biological Assets', 'asset');
  PERFORM accounting.migration_ensure_account(p_tenant, '4950', 'Fair Value Gains on Biological Assets', 'revenue');
END $$;

-- Values a batch: biomass (or p_kg) x price per kg, less costs to sell. Posts the change in value when p_post.
CREATE OR REPLACE FUNCTION projects.aqua_fair_value_run(p_tenant uuid, p_batch uuid, p_date date, p_price numeric, p_cts_pct numeric,
  p_post boolean DEFAULT false, p_kg numeric DEFAULT NULL, p_at_harvest boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b projects.aqua_batches; kg numeric; fv numeric; before numeric; chg numeric; je uuid; v uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM projects.aqua_batches WHERE id = p_batch AND tenant_id = p_tenant FOR UPDATE;
  IF b.id IS NULL THEN RAISE EXCEPTION 'Batch not found'; END IF;
  IF b.status <> 'growing' THEN RAISE EXCEPTION 'Only growing batches are valued'; END IF;
  IF coalesce(p_price, 0) <= 0 THEN RAISE EXCEPTION 'Enter the market price per kg'; END IF;
  IF coalesce(p_cts_pct, 0) < 0 OR coalesce(p_cts_pct, 0) >= 100 THEN RAISE EXCEPTION 'Costs to sell must be between 0 and 100 percent'; END IF;
  IF p_date IS NULL OR p_date > current_date THEN RAISE EXCEPTION 'Enter the valuation date'; END IF;
  kg := coalesce(p_kg, ((projects.aqua_batch_figures(b.id))->>'biomass_kg')::numeric, 0);
  fv := round(kg * p_price * (1 - coalesce(p_cts_pct, 0) / 100), 2);
  before := coalesce(b.fair_value, 0);
  chg := fv - before;
  IF NOT p_post THEN
    RETURN jsonb_build_object('biomass_kg', kg, 'fair_value', fv, 'carrying_before', before, 'change', chg);
  END IF;
  PERFORM projects.aqua_bio_accounts(p_tenant);
  IF chg <> 0 THEN
    je := accounting.insert_entry(p_tenant, p_date, format('Fair value of %s batch stocked %s (%s kg at %s less %s%%)', b.species, b.stocked_on, kg, p_price, coalesce(p_cts_pct, 0)),
      'manual', b.id, NULL, CASE WHEN chg > 0 THEN accounting.transfer_lines(p_tenant, '1450', '4950', chg) ELSE accounting.transfer_lines(p_tenant, '4950', '1450', -chg) END);
  END IF;
  INSERT INTO projects.aqua_fair_values (tenant_id, batch_id, valued_on, biomass_kg, price_per_kg, costs_to_sell_pct, fair_value, carrying_before, change, at_harvest, entry_id, created_by)
    VALUES (p_tenant, b.id, p_date, kg, p_price, coalesce(p_cts_pct, 0), fv, before, chg, p_at_harvest, je, auth.uid()) RETURNING id INTO v;
  UPDATE projects.aqua_batches SET fair_value = fv WHERE id = b.id;
  RETURN jsonb_build_object('id', v, 'biomass_kg', kg, 'fair_value', fv, 'carrying_before', before, 'change', chg, 'entry_id', je);
END $$;

-- ---------------------------------------------------------------- harvest (graded), replacing the single-item harvest
-- p_grades: [{grade, kg, item_id, count, price_per_kg (optional, splits value by market worth)}]
-- Batches carried at fair value are revalued at harvest (p_price, else the last price) and go into stock at
-- fair value less costs to sell; the biological asset is cleared. Otherwise stock is valued at full cost.
CREATE OR REPLACE FUNCTION projects.aqua_harvest_graded(p_tenant uuid, p_batch uuid, p_grades jsonb, p_date date DEFAULT current_date, p_price numeric DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b projects.aqua_batches; g jsonb; total_kg numeric := 0; weight_sum numeric := 0; hv numeric; last projects.aqua_fair_values;
  alloc numeric; whole int; per_kg numeric; first_item uuid; gout jsonb := '[]'; fv jsonb; at_fv boolean := false; i int := 0; done numeric := 0; n int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM projects.aqua_batches WHERE id = p_batch AND tenant_id = p_tenant;
  IF b.id IS NULL THEN RAISE EXCEPTION 'Batch not found'; END IF;
  IF b.status <> 'growing' THEN RAISE EXCEPTION 'This batch has already been closed'; END IF;
  IF jsonb_typeof(p_grades) <> 'array' OR jsonb_array_length(p_grades) = 0 THEN RAISE EXCEPTION 'Enter at least one size class'; END IF;
  n := jsonb_array_length(p_grades);
  FOR g IN SELECT * FROM jsonb_array_elements(p_grades) LOOP
    IF coalesce(nullif(g->>'kg','')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Each size class needs its weight in kg'; END IF;
    IF round((g->>'kg')::numeric) < 1 THEN RAISE EXCEPTION 'Each size class needs at least 1 kg'; END IF;
    IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = nullif(g->>'item_id','')::uuid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a stock item for each size class'; END IF;
    total_kg := total_kg + (g->>'kg')::numeric;
    weight_sum := weight_sum + (g->>'kg')::numeric * coalesce(nullif(g->>'price_per_kg','')::numeric, 1);
  END LOOP;
  SELECT * INTO last FROM projects.aqua_fair_values WHERE batch_id = b.id ORDER BY valued_on DESC, created_at DESC LIMIT 1;
  IF last.id IS NOT NULL THEN
    at_fv := true;
    fv := projects.aqua_fair_value_run(p_tenant, b.id, coalesce(p_date, current_date), coalesce(p_price, last.price_per_kg), last.costs_to_sell_pct, true, total_kg, true);
    hv := (fv->>'fair_value')::numeric;
  ELSE
    hv := ((projects.aqua_batch_figures(b.id))->>'total_cost')::numeric;
  END IF;
  FOR g IN SELECT * FROM jsonb_array_elements(p_grades) LOOP
    i := i + 1;
    alloc := CASE WHEN i = n THEN hv - done
      ELSE round(hv * (g->>'kg')::numeric * coalesce(nullif(g->>'price_per_kg','')::numeric, 1) / weight_sum, 2) END;
    done := done + alloc;
    whole := round((g->>'kg')::numeric)::int;
    per_kg := round(alloc / whole, 4);
    PERFORM inventory.adjust_stock(p_tenant, (g->>'item_id')::uuid, whole,
      format('Harvest %s: %s batch stocked %s', coalesce(nullif(btrim(g->>'grade'), ''), 'ungraded'), b.species, b.stocked_on), per_kg, false, NULL);
    INSERT INTO projects.aqua_harvest_grades (tenant_id, batch_id, grade, kg, fish_count, item_id, value, cost_per_kg)
      VALUES (p_tenant, b.id, coalesce(nullif(btrim(g->>'grade'), ''), 'Ungraded'), (g->>'kg')::numeric, nullif(g->>'count','')::int, (g->>'item_id')::uuid, alloc, per_kg);
    first_item := coalesce(first_item, (g->>'item_id')::uuid);
    gout := gout || jsonb_build_array(jsonb_build_object('grade', coalesce(nullif(btrim(g->>'grade'), ''), 'Ungraded'), 'kg', (g->>'kg')::numeric, 'value', alloc, 'per_kg', per_kg));
  END LOOP;
  -- Stock went in with Dr Inventory / Cr Stock Adjustments; at fair value the biological asset is what is being used up
  IF at_fv AND hv > 0 THEN
    PERFORM accounting.insert_entry(p_tenant, coalesce(p_date, current_date), format('Harvest of %s batch stocked %s out of biological assets', b.species, b.stocked_on),
      'manual', b.id, NULL, accounting.transfer_lines(p_tenant, '5100', '1450', hv));
  END IF;
  UPDATE projects.aqua_batches SET status = 'harvested', harvested_on = coalesce(p_date, current_date), harvested_kg = total_kg,
    harvest_item_id = first_item, cost_per_kg = round(hv / total_kg, 4), fair_value = CASE WHEN at_fv THEN 0 ELSE fair_value END WHERE id = b.id;
  RETURN projects.aqua_batch_figures(b.id) || jsonb_build_object('grades', gout, 'value', hv, 'at_fair_value', at_fv, 'cost_per_kg', round(hv / total_kg, 4),
    'stocked_kg_into_item', (SELECT sum(round((x->>'kg')::numeric)) FROM jsonb_array_elements(p_grades) x));
END $$;

-- The single-item harvest keeps its signature and goes through the graded harvest
CREATE OR REPLACE FUNCTION projects.aqua_harvest(p_tenant uuid, p_batch uuid, p_kg numeric, p_item uuid, p_date date DEFAULT current_date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_kg IS NULL OR round(p_kg) <= 0 THEN RAISE EXCEPTION 'Enter the harvested weight in kg'; END IF;
  RETURN projects.aqua_harvest_graded(p_tenant, p_batch, jsonb_build_array(jsonb_build_object('grade', 'Ungraded', 'kg', p_kg, 'item_id', p_item)), p_date, NULL);
END $$;

-- ---------------------------------------------------------------- hatchery and broodstock
CREATE OR REPLACE FUNCTION projects.aqua_brood_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; u uuid := nullif(p_data->>'unit_id','')::uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF coalesce(btrim(p_data->>'tag'), '') = '' THEN RAISE EXCEPTION 'Enter the fish''s tag or PIT number'; END IF;
  IF coalesce(btrim(p_data->>'species'), '') = '' THEN RAISE EXCEPTION 'Enter the species'; END IF;
  IF u IS NOT NULL AND NOT EXISTS (SELECT 1 FROM projects.aqua_units WHERE id = u AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pond or tank not found'; END IF;
  IF EXISTS (SELECT 1 FROM projects.aqua_broodstock WHERE tenant_id = p_tenant AND tag = upper(btrim(p_data->>'tag')) AND id IS DISTINCT FROM v) THEN
    RAISE EXCEPTION 'Tag % is already used', upper(btrim(p_data->>'tag'));
  END IF;
  IF v IS NULL THEN
    INSERT INTO projects.aqua_broodstock (tenant_id, tag, species) VALUES (p_tenant, upper(btrim(p_data->>'tag')), btrim(p_data->>'species')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.aqua_broodstock WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Broodfish not found'; END IF;
  UPDATE projects.aqua_broodstock SET tag = upper(btrim(p_data->>'tag')), species = left(btrim(p_data->>'species'), 80),
    sex = coalesce(nullif(p_data->>'sex',''), 'unknown'), unit_id = u, source = nullif(btrim(p_data->>'source'), ''),
    acquired_on = nullif(p_data->>'acquired_on','')::date, weight_g = nullif(p_data->>'weight_g','')::numeric,
    status = coalesce(nullif(p_data->>'status',''), 'active'), notes = nullif(btrim(p_data->>'notes'), '')
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.aqua_spawn_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; fem uuid[]; mal uuid[];
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF nullif(p_data->>'spawned_on','') IS NULL OR (p_data->>'spawned_on')::date > current_date THEN RAISE EXCEPTION 'Enter the spawning date'; END IF;
  IF coalesce(btrim(p_data->>'species'), '') = '' THEN RAISE EXCEPTION 'Enter the species'; END IF;
  fem := coalesce((SELECT array_agg(x::uuid) FROM jsonb_array_elements_text(coalesce(p_data->'females', '[]')) x), '{}');
  mal := coalesce((SELECT array_agg(x::uuid) FROM jsonb_array_elements_text(coalesce(p_data->'males', '[]')) x), '{}');
  IF EXISTS (SELECT 1 FROM unnest(fem || mal) x WHERE NOT EXISTS (SELECT 1 FROM projects.aqua_broodstock b WHERE b.id = x AND b.tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'One of the parent fish was not found';
  END IF;
  IF v IS NULL THEN
    INSERT INTO projects.aqua_spawns (tenant_id, spawned_on, species, created_by) VALUES (p_tenant, (p_data->>'spawned_on')::date, btrim(p_data->>'species'), auth.uid()) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.aqua_spawns WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Spawning record not found'; END IF;
  UPDATE projects.aqua_spawns SET spawned_on = (p_data->>'spawned_on')::date, species = left(btrim(p_data->>'species'), 80), females = fem, males = mal,
    eggs = nullif(p_data->>'eggs','')::bigint, fertilised_pct = nullif(p_data->>'fertilised_pct','')::numeric,
    hatched = nullif(p_data->>'hatched','')::bigint, fry_count = nullif(p_data->>'fry_count','')::bigint,
    cost = coalesce(nullif(p_data->>'cost','')::numeric, 0), notes = nullif(btrim(p_data->>'notes'), '')
  WHERE id = v;
  RETURN v;
END $$;

-- Stocks fry from a spawn into a pond or cage as a new growing batch; the spawn's cost is split by fish moved
CREATE OR REPLACE FUNCTION projects.aqua_spawn_to_batch(p_tenant uuid, p_spawn uuid, p_unit uuid, p_count int, p_avg_g numeric, p_date date DEFAULT current_date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s projects.aqua_spawns; moved bigint; v uuid; share numeric;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO s FROM projects.aqua_spawns WHERE id = p_spawn AND tenant_id = p_tenant FOR UPDATE;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Spawning record not found'; END IF;
  IF coalesce(s.fry_count, 0) = 0 THEN RAISE EXCEPTION 'Enter how many fry this spawn gave first'; END IF;
  SELECT coalesce(sum(stocked_count), 0) INTO moved FROM projects.aqua_batches WHERE spawn_id = s.id;
  IF p_count IS NULL OR p_count <= 0 OR moved + p_count > s.fry_count THEN RAISE EXCEPTION 'Only % fry are left from this spawn', s.fry_count - moved; END IF;
  share := round(s.cost * p_count / s.fry_count, 2);
  v := projects.aqua_batch_stock(p_tenant, p_unit, s.species, coalesce(p_date, current_date), p_count, coalesce(p_avg_g, 0), share, 'From spawn of ' || s.spawned_on);
  UPDATE projects.aqua_batches SET spawn_id = s.id WHERE id = v;
  RETURN v;
END $$;

-- ---------------------------------------------------------------- one call for the page
CREATE OR REPLACE FUNCTION projects.aqua_more(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE my_role text := projects.require_member(p_tenant);
BEGIN
  RETURN jsonb_build_object('can_manage', my_role IN ('owner','admin'),
    'units', coalesce((SELECT jsonb_agg(jsonb_build_object('id', u.id, 'name', u.name, 'kind', u.kind,
        'last', (SELECT to_jsonb(r) || jsonb_build_object('alerts', projects.aqua_water_alerts(r)) FROM projects.aqua_water_readings r WHERE r.unit_id = u.id ORDER BY r.at DESC LIMIT 1)) ORDER BY u.name)
      FROM projects.aqua_units u WHERE u.tenant_id = p_tenant), '[]'),
    'readings', coalesce((SELECT jsonb_agg(to_jsonb(r) || jsonb_build_object('unit', u.name, 'alerts', projects.aqua_water_alerts(r)) ORDER BY r.at DESC)
      FROM (SELECT * FROM projects.aqua_water_readings WHERE tenant_id = p_tenant ORDER BY at DESC LIMIT 200) r JOIN projects.aqua_units u ON u.id = r.unit_id), '[]'),
    'limits', coalesce((SELECT jsonb_object_agg(param, jsonb_build_object('min', min_value, 'max', max_value)) FROM projects.aqua_water_limits WHERE tenant_id = p_tenant), '{}'),
    'batches', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'species', b.species, 'unit', u.name, 'stocked_on', b.stocked_on, 'status', b.status,
        'fair_value', b.fair_value, 'spawn_id', b.spawn_id) || projects.aqua_batch_figures(b.id)
        || jsonb_build_object('valuations', coalesce((SELECT jsonb_agg(to_jsonb(f) ORDER BY f.valued_on DESC, f.created_at DESC) FROM projects.aqua_fair_values f WHERE f.batch_id = b.id), '[]'),
          'grades', coalesce((SELECT jsonb_agg(jsonb_build_object('grade', g.grade, 'kg', g.kg, 'fish_count', g.fish_count, 'item', i.name, 'value', g.value, 'cost_per_kg', g.cost_per_kg) ORDER BY g.created_at)
            FROM projects.aqua_harvest_grades g JOIN inventory.items i ON i.id = g.item_id WHERE g.batch_id = b.id), '[]')) ORDER BY b.stocked_on DESC)
      FROM projects.aqua_batches b JOIN projects.aqua_units u ON u.id = b.unit_id WHERE b.tenant_id = p_tenant), '[]'),
    'broodstock', coalesce((SELECT jsonb_agg(to_jsonb(b) || jsonb_build_object('unit', u.name) ORDER BY b.status, b.tag)
      FROM projects.aqua_broodstock b LEFT JOIN projects.aqua_units u ON u.id = b.unit_id WHERE b.tenant_id = p_tenant), '[]'),
    'spawns', coalesce((SELECT jsonb_agg(to_jsonb(s) || jsonb_build_object(
        'female_tags', (SELECT string_agg(tag, ', ') FROM projects.aqua_broodstock WHERE id = ANY(s.females)),
        'male_tags', (SELECT string_agg(tag, ', ') FROM projects.aqua_broodstock WHERE id = ANY(s.males)),
        'moved', (SELECT coalesce(sum(stocked_count), 0) FROM projects.aqua_batches WHERE spawn_id = s.id)) ORDER BY s.spawned_on DESC)
      FROM projects.aqua_spawns s WHERE s.tenant_id = p_tenant), '[]'),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'unit', i.unit, 'quantity', i.quantity, 'weight_kg', i.weight_kg, 'avg_cost', i.avg_cost) ORDER BY i.name)
      FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'));
END $$;

-- ---------------------------------------------------------------- RLS and grants
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['projects.aqua_water_limits','projects.aqua_water_readings','projects.aqua_fair_values','projects.aqua_harvest_grades',
    'projects.aqua_broodstock','projects.aqua_spawns'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'projects' AND p.proname IN ('aqua_feed_from_stock','aqua_log_remove','aqua_water_take','aqua_water_import','aqua_water_limits_save',
      'aqua_water_alerts','aqua_bio_accounts','aqua_fair_value_run','aqua_harvest_graded','aqua_harvest','aqua_brood_save','aqua_spawn_save','aqua_spawn_to_batch','aqua_more')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    IF f.proname IN ('aqua_water_take','aqua_water_alerts','aqua_bio_accounts') THEN
      EXECUTE format('REVOKE ALL ON FUNCTION %s FROM authenticated', f.sig);
    ELSE
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
