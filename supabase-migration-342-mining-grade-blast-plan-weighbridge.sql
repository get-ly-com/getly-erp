-- 342: Mining and quarrying pack, the features that were "coming":
--   * Ore grade control and reconciliation: grade-control blocks (model tonnes and grade), haulage by destination
--     (mill, stockpile, waste), mill feed with head grade and recovery, stockpiles, and model / grade control / mill factors
--   * Blast and explosives magazine register: magazines, receipts, issues, returns, destruction, running balance per product,
--     blasts with powder factor, and no issue beyond stock
--   * Mine plan by month (ore, waste, grade, mill feed) against actual
--   * Weighbridge tickets: typed in, imported from the weighbridge CSV, or pulled from a connected device; posted as production
-- Reserves reporting, royalty returns and HSE report formats are in 343 (shared with oil and gas).

CREATE TABLE IF NOT EXISTS mfg.mn_blocks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  name text NOT NULL,
  kind text NOT NULL DEFAULT 'ore' CHECK (kind IN ('ore','waste')),
  bench text,
  model_tonnes numeric(16,2) NOT NULL DEFAULT 0 CHECK (model_tonnes >= 0),
  model_grade numeric(12,4) NOT NULL DEFAULT 0 CHECK (model_grade >= 0),
  status text NOT NULL DEFAULT 'planned' CHECK (status IN ('planned','mining','mined')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.mn_stockpiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  name text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.mn_hauls (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  haul_date date NOT NULL,
  block_id uuid REFERENCES mfg.mn_blocks(id),
  from_stockpile_id uuid REFERENCES mfg.mn_stockpiles(id),
  destination text NOT NULL CHECK (destination IN ('mill','stockpile','waste')),
  to_stockpile_id uuid REFERENCES mfg.mn_stockpiles(id),
  loads int,
  tonnes numeric(14,2) NOT NULL CHECK (tonnes > 0),
  grade numeric(12,4) NOT NULL DEFAULT 0 CHECK (grade >= 0),
  shift text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((block_id IS NULL) <> (from_stockpile_id IS NULL))
);
CREATE TABLE IF NOT EXISTS mfg.mn_mill (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  mill_date date NOT NULL,
  tonnes numeric(14,2) NOT NULL CHECK (tonnes > 0),
  head_grade numeric(12,4) NOT NULL CHECK (head_grade >= 0),
  recovery_pct numeric(6,2) NOT NULL CHECK (recovery_pct BETWEEN 0 AND 100),
  metal_recovered numeric(16,4) NOT NULL DEFAULT 0,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (site_id, mill_date)
);

ALTER TABLE mfg.res_sites ADD COLUMN IF NOT EXISTS grade_unit text;

CREATE TABLE IF NOT EXISTS mfg.mn_magazines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid REFERENCES mfg.res_sites(id),
  name text NOT NULL,
  licence_no text,
  licence_expires date,
  capacity_kg numeric(12,2) CHECK (capacity_kg > 0),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.mn_blasts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  blasted_on date NOT NULL,
  location text NOT NULL,
  holes int CHECK (holes >= 0),
  shotfirer text NOT NULL,
  tonnes_broken numeric(14,2) CHECK (tonnes_broken >= 0),
  misfires int NOT NULL DEFAULT 0 CHECK (misfires >= 0),
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.mn_explosive_moves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  magazine_id uuid NOT NULL REFERENCES mfg.mn_magazines(id),
  moved_on date NOT NULL,
  product text NOT NULL,
  unit text NOT NULL DEFAULT 'kg' CHECK (unit IN ('kg','each','m')),
  kind text NOT NULL CHECK (kind IN ('received','issued','returned','destroyed','adjusted')),
  quantity numeric(14,3) NOT NULL CHECK (quantity <> 0),
  blast_id uuid REFERENCES mfg.mn_blasts(id),
  person text NOT NULL,
  reference text,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS mn_explosive_moves_idx ON mfg.mn_explosive_moves (tenant_id, magazine_id, product, moved_on);

CREATE TABLE IF NOT EXISTS mfg.mn_plan (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  month date NOT NULL,
  ore_tonnes numeric(16,2) NOT NULL DEFAULT 0 CHECK (ore_tonnes >= 0),
  waste_tonnes numeric(16,2) NOT NULL DEFAULT 0 CHECK (waste_tonnes >= 0),
  grade numeric(12,4) NOT NULL DEFAULT 0 CHECK (grade >= 0),
  mill_tonnes numeric(16,2) NOT NULL DEFAULT 0 CHECK (mill_tonnes >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (site_id, month)
);

CREATE TABLE IF NOT EXISTS mfg.mn_weigh_tickets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  ticket_no text NOT NULL,
  weighed_at timestamp NOT NULL,
  direction text NOT NULL DEFAULT 'out' CHECK (direction IN ('out','in')),
  vehicle text,
  product text,
  customer_id uuid REFERENCES accounting.customers(id),
  gross_kg numeric(14,2) NOT NULL CHECK (gross_kg >= 0),
  tare_kg numeric(14,2) NOT NULL DEFAULT 0 CHECK (tare_kg >= 0),
  net_kg numeric(14,2) GENERATED ALWAYS AS (gross_kg - tare_kg) STORED,
  source text NOT NULL DEFAULT 'manual' CHECK (source IN ('manual','import','device')),
  production_id uuid REFERENCES mfg.res_production(id),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (gross_kg >= tare_kg),
  UNIQUE (site_id, ticket_no)
);
ALTER TABLE mfg.res_sites ADD COLUMN IF NOT EXISTS wb_device_id uuid REFERENCES iot.devices(id);
ALTER TABLE mfg.res_sites ADD COLUMN IF NOT EXISTS wb_metric text;
ALTER TABLE mfg.res_sites ADD COLUMN IF NOT EXISTS wb_synced_to timestamptz;

-- ---------------------------------------------------------------- grade control
CREATE OR REPLACE FUNCTION mfg.mn_block_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, true);
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Name the block'; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.mn_blocks (tenant_id, site_id, name) VALUES (p_tenant, (p_data->>'site_id')::uuid, trim(p_data->>'name')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.mn_blocks WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Block not found';
  END IF;
  UPDATE mfg.mn_blocks SET site_id = (p_data->>'site_id')::uuid, name = left(trim(p_data->>'name'),80), kind = COALESCE(NULLIF(p_data->>'kind',''),'ore'),
    bench = NULLIF(trim(p_data->>'bench'),''), model_tonnes = COALESCE(NULLIF(p_data->>'model_tonnes','')::numeric,0),
    model_grade = COALESCE(NULLIF(p_data->>'model_grade','')::numeric,0), status = COALESCE(NULLIF(p_data->>'status',''),'planned')
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.mn_stockpile_save(p_tenant uuid, p_site uuid, p_name text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, p_site, true);
  IF COALESCE(trim(p_name),'') = '' THEN RAISE EXCEPTION 'Name the stockpile'; END IF;
  INSERT INTO mfg.mn_stockpiles (tenant_id, site_id, name) VALUES (p_tenant, p_site, left(trim(p_name),80)) RETURNING id INTO v;
  RETURN v;
END $$;

-- Stockpile balance: tonnes in less out, grade weighted by tonnes in
CREATE OR REPLACE FUNCTION mfg.mn_stockpile_balance(p_pile uuid, p_to date DEFAULT NULL) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('tonnes', COALESCE(i.t,0) - COALESCE(o.t,0), 'grade', round(COALESCE(i.g / NULLIF(i.t,0), 0), 4))
  FROM (SELECT sum(tonnes) t, sum(tonnes * grade) g FROM mfg.mn_hauls WHERE to_stockpile_id = p_pile AND haul_date <= COALESCE(p_to, 'infinity'::date)) i,
       (SELECT sum(tonnes) t FROM mfg.mn_hauls WHERE from_stockpile_id = p_pile AND haul_date <= COALESCE(p_to, 'infinity'::date)) o
$$;

CREATE OR REPLACE FUNCTION mfg.mn_haul_log(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; b mfg.mn_blocks; fp uuid := NULLIF(p_data->>'from_stockpile_id','')::uuid; tp uuid := NULLIF(p_data->>'to_stockpile_id','')::uuid;
  dest text := p_data->>'destination'; t numeric := NULLIF(p_data->>'tonnes','')::numeric; g numeric := NULLIF(p_data->>'grade','')::numeric; site uuid; bal jsonb;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  IF COALESCE(dest,'') NOT IN ('mill','stockpile','waste') THEN RAISE EXCEPTION 'Choose where the load went'; END IF;
  IF t IS NULL OR t <= 0 THEN RAISE EXCEPTION 'Enter the tonnes'; END IF;
  IF NULLIF(p_data->>'block_id','') IS NOT NULL THEN
    SELECT * INTO b FROM mfg.mn_blocks WHERE id = (p_data->>'block_id')::uuid AND tenant_id = p_tenant;
    IF b.id IS NULL THEN RAISE EXCEPTION 'Block not found'; END IF;
    site := b.site_id; fp := NULL;
    IF g IS NULL THEN g := CASE WHEN b.kind = 'waste' THEN 0 ELSE b.model_grade END; END IF;
    UPDATE mfg.mn_blocks SET status = 'mining' WHERE id = b.id AND status = 'planned';
  ELSIF fp IS NOT NULL THEN
    SELECT site_id INTO site FROM mfg.mn_stockpiles WHERE id = fp AND tenant_id = p_tenant;
    IF site IS NULL THEN RAISE EXCEPTION 'Stockpile not found'; END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(fp::text, 19342));
    bal := mfg.mn_stockpile_balance(fp);
    IF t > (bal->>'tonnes')::numeric THEN RAISE EXCEPTION 'The stockpile only holds % tonnes', bal->>'tonnes'; END IF;
    IF g IS NULL THEN g := (bal->>'grade')::numeric; END IF;
    IF dest = 'stockpile' AND tp = fp THEN RAISE EXCEPTION 'Choose a different stockpile'; END IF;
  ELSE RAISE EXCEPTION 'Choose the block or stockpile the load came from';
  END IF;
  IF dest = 'stockpile' THEN
    IF tp IS NULL OR NOT EXISTS (SELECT 1 FROM mfg.mn_stockpiles WHERE id = tp AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the stockpile it went to'; END IF;
  ELSE tp := NULL; END IF;
  INSERT INTO mfg.mn_hauls (tenant_id, site_id, haul_date, block_id, from_stockpile_id, destination, to_stockpile_id, loads, tonnes, grade, shift, created_by)
  VALUES (p_tenant, site, COALESCE(NULLIF(p_data->>'haul_date','')::date, current_date), b.id, fp, dest, tp, NULLIF(p_data->>'loads','')::int, t, COALESCE(g,0),
    NULLIF(trim(p_data->>'shift'),''), auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.mn_haul_remove(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE h mfg.mn_hauls;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  SELECT * INTO h FROM mfg.mn_hauls WHERE id = p_id AND tenant_id = p_tenant;
  IF h.id IS NULL THEN RAISE EXCEPTION 'Load not found'; END IF;
  IF h.to_stockpile_id IS NOT NULL AND ((mfg.mn_stockpile_balance(h.to_stockpile_id))->>'tonnes')::numeric < h.tonnes THEN
    RAISE EXCEPTION 'Some of this load has already been taken from the stockpile';
  END IF;
  DELETE FROM mfg.mn_hauls WHERE id = h.id;
END $$;

CREATE OR REPLACE FUNCTION mfg.mn_mill_log(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; t numeric := NULLIF(p_data->>'tonnes','')::numeric; g numeric := NULLIF(p_data->>'head_grade','')::numeric; rec numeric := NULLIF(p_data->>'recovery_pct','')::numeric;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, true);
  IF t IS NULL OR t <= 0 OR g IS NULL OR rec IS NULL THEN RAISE EXCEPTION 'Enter tonnes milled, head grade and recovery'; END IF;
  INSERT INTO mfg.mn_mill (tenant_id, site_id, mill_date, tonnes, head_grade, recovery_pct, metal_recovered, created_by)
  VALUES (p_tenant, (p_data->>'site_id')::uuid, COALESCE(NULLIF(p_data->>'mill_date','')::date, current_date), t, g, rec,
    COALESCE(NULLIF(p_data->>'metal_recovered','')::numeric, round(t * g * rec / 100, 4)), auth.uid())
  ON CONFLICT (site_id, mill_date) DO UPDATE SET tonnes = EXCLUDED.tonnes, head_grade = EXCLUDED.head_grade, recovery_pct = EXCLUDED.recovery_pct, metal_recovered = EXCLUDED.metal_recovered
  RETURNING id INTO v;
  RETURN v;
END $$;

-- Mine-to-mill reconciliation for a period. Contained metal = tonnes x grade (in the site's grade unit).
--   F1 = grade control / model on blocks mined;  F2 = mill / grade control delivered to the mill;  F3 = F1 x F2
CREATE OR REPLACE FUNCTION mfg.mn_reconcile(p_tenant uuid, p_site uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s mfg.res_sites; model record; gc record; tomill record; mill record; f1t numeric; f1g numeric; f1m numeric; f2t numeric; f2m numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  s := mfg.res_site_check(p_tenant, p_site, true);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a period'; END IF;
  -- Model and grade control on ore blocks finished in the period (whole block compared)
  SELECT COALESCE(sum(b.model_tonnes),0) t, COALESCE(sum(b.model_tonnes * b.model_grade),0) m INTO model
  FROM mfg.mn_blocks b WHERE b.site_id = s.id AND b.kind = 'ore' AND b.status = 'mined'
    AND EXISTS (SELECT 1 FROM mfg.mn_hauls h WHERE h.block_id = b.id AND h.haul_date BETWEEN p_from AND p_to);
  SELECT COALESCE(sum(h.tonnes),0) t, COALESCE(sum(h.tonnes * h.grade),0) m INTO gc
  FROM mfg.mn_hauls h JOIN mfg.mn_blocks b ON b.id = h.block_id
  WHERE b.site_id = s.id AND b.kind = 'ore' AND b.status = 'mined' AND h.destination <> 'waste'
    AND EXISTS (SELECT 1 FROM mfg.mn_hauls h2 WHERE h2.block_id = b.id AND h2.haul_date BETWEEN p_from AND p_to);
  SELECT COALESCE(sum(tonnes),0) t, COALESCE(sum(tonnes * grade),0) m INTO tomill FROM mfg.mn_hauls WHERE site_id = s.id AND destination = 'mill' AND haul_date BETWEEN p_from AND p_to;
  SELECT COALESCE(sum(tonnes),0) t, COALESCE(sum(tonnes * head_grade),0) m, COALESCE(sum(metal_recovered),0) rec INTO mill FROM mfg.mn_mill WHERE site_id = s.id AND mill_date BETWEEN p_from AND p_to;
  f1t := round(gc.t / NULLIF(model.t,0), 3); f1m := round(gc.m / NULLIF(model.m,0), 3);
  f1g := round((gc.m / NULLIF(gc.t,0)) / NULLIF(model.m / NULLIF(model.t,0), 0), 3);
  f2t := round(mill.t / NULLIF(tomill.t,0), 3); f2m := round(mill.m / NULLIF(tomill.m,0), 3);
  RETURN jsonb_build_object('site', s.name, 'grade_unit', COALESCE(s.grade_unit, 'g/t'), 'from', p_from, 'to', p_to,
    'model', jsonb_build_object('tonnes', model.t, 'grade', round(model.m / NULLIF(model.t,0), 4), 'contained', round(model.m, 2)),
    'grade_control', jsonb_build_object('tonnes', gc.t, 'grade', round(gc.m / NULLIF(gc.t,0), 4), 'contained', round(gc.m, 2)),
    'delivered_to_mill', jsonb_build_object('tonnes', tomill.t, 'grade', round(tomill.m / NULLIF(tomill.t,0), 4), 'contained', round(tomill.m, 2)),
    'mill', jsonb_build_object('tonnes', mill.t, 'grade', round(mill.m / NULLIF(mill.t,0), 4), 'contained', round(mill.m, 2), 'recovered', mill.rec,
      'recovery_pct', round(100 * mill.rec / NULLIF(mill.m,0), 2)),
    'f1', jsonb_build_object('tonnes', f1t, 'grade', f1g, 'metal', f1m),
    'f2', jsonb_build_object('tonnes', f2t, 'metal', f2m),
    'f3_metal', round(f1m * f2m, 3),
    'stockpiles', (SELECT COALESCE(jsonb_agg(jsonb_build_object('name', p.name) || mfg.mn_stockpile_balance(p.id, p_to) ORDER BY p.name), '[]') FROM mfg.mn_stockpiles p WHERE p.site_id = s.id),
    'waste_tonnes', (SELECT COALESCE(sum(tonnes),0) FROM mfg.mn_hauls WHERE site_id = s.id AND destination = 'waste' AND haul_date BETWEEN p_from AND p_to));
END $$;

-- ---------------------------------------------------------------- explosives register
CREATE OR REPLACE FUNCTION mfg.mn_magazine_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, false);
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Name the magazine'; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.mn_magazines (tenant_id, name) VALUES (p_tenant, trim(p_data->>'name')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.mn_magazines WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Magazine not found';
  END IF;
  UPDATE mfg.mn_magazines SET name = left(trim(p_data->>'name'),80), site_id = NULLIF(p_data->>'site_id','')::uuid,
    licence_no = NULLIF(trim(p_data->>'licence_no'),''), licence_expires = NULLIF(p_data->>'licence_expires','')::date,
    capacity_kg = NULLIF(p_data->>'capacity_kg','')::numeric WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.mn_explosive_stock(p_magazine uuid, p_product text DEFAULT NULL) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT COALESCE(sum(CASE WHEN kind IN ('received','returned','adjusted') THEN quantity ELSE -quantity END), 0)
  FROM mfg.mn_explosive_moves WHERE magazine_id = p_magazine AND (p_product IS NULL OR lower(product) = lower(p_product))
$$;

CREATE OR REPLACE FUNCTION mfg.mn_blast_save(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, true);
  IF COALESCE(trim(p_data->>'location'),'') = '' OR COALESCE(trim(p_data->>'shotfirer'),'') = '' THEN RAISE EXCEPTION 'Enter where the blast was and who fired it'; END IF;
  INSERT INTO mfg.mn_blasts (tenant_id, site_id, blasted_on, location, holes, shotfirer, tonnes_broken, misfires, notes, created_by)
  VALUES (p_tenant, (p_data->>'site_id')::uuid, COALESCE(NULLIF(p_data->>'blasted_on','')::date, current_date), left(trim(p_data->>'location'),120),
    NULLIF(p_data->>'holes','')::int, left(trim(p_data->>'shotfirer'),120), NULLIF(p_data->>'tonnes_broken','')::numeric,
    COALESCE(NULLIF(p_data->>'misfires','')::int,0), NULLIF(trim(p_data->>'notes'),''), auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

-- Every movement in or out of a magazine. Issues and destruction cannot take a product below zero; receipts respect capacity.
CREATE OR REPLACE FUNCTION mfg.mn_explosive_move(p_tenant uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE mg mfg.mn_magazines; k text := p_data->>'kind'; q numeric := NULLIF(p_data->>'quantity','')::numeric; prod text := trim(p_data->>'product');
  u text := COALESCE(NULLIF(p_data->>'unit',''),'kg'); bl uuid := NULLIF(p_data->>'blast_id','')::uuid; bal numeric; v uuid; kg_now numeric;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  SELECT * INTO mg FROM mfg.mn_magazines WHERE id = NULLIF(p_data->>'magazine_id','')::uuid AND tenant_id = p_tenant;
  IF mg.id IS NULL THEN RAISE EXCEPTION 'Choose the magazine'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(mg.id::text, 19343));
  IF COALESCE(k,'') NOT IN ('received','issued','returned','destroyed','adjusted') THEN RAISE EXCEPTION 'Choose what happened'; END IF;
  IF COALESCE(prod,'') = '' THEN RAISE EXCEPTION 'Enter the product, for example ANFO or detonators'; END IF;
  IF q IS NULL OR q = 0 OR (k <> 'adjusted' AND q < 0) THEN RAISE EXCEPTION 'Enter the quantity'; END IF;
  IF COALESCE(trim(p_data->>'person'),'') = '' THEN RAISE EXCEPTION 'Enter who handled it'; END IF;
  IF mg.licence_expires IS NOT NULL AND mg.licence_expires < COALESCE(NULLIF(p_data->>'moved_on','')::date, current_date) AND k = 'received' THEN
    RAISE EXCEPTION 'The licence for this magazine expired on %', mg.licence_expires;
  END IF;
  IF bl IS NOT NULL AND NOT EXISTS (SELECT 1 FROM mfg.mn_blasts WHERE id = bl AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Blast not found'; END IF;
  IF k = 'issued' AND bl IS NULL THEN RAISE EXCEPTION 'Choose the blast the explosives were issued for'; END IF;
  IF EXISTS (SELECT 1 FROM mfg.mn_explosive_moves WHERE magazine_id = mg.id AND lower(product) = lower(prod) AND unit <> u) THEN
    RAISE EXCEPTION 'This product is counted in a different unit in this magazine';
  END IF;
  bal := mfg.mn_explosive_stock(mg.id, prod);
  IF (k IN ('issued','destroyed') AND q > bal) OR (k = 'adjusted' AND bal + q < 0) THEN
    RAISE EXCEPTION 'Only % % of % in this magazine', bal, u, prod;
  END IF;
  IF k = 'received' AND u = 'kg' AND mg.capacity_kg IS NOT NULL THEN
    SELECT COALESCE(sum(CASE WHEN kind IN ('received','returned','adjusted') THEN quantity ELSE -quantity END),0) INTO kg_now FROM mfg.mn_explosive_moves WHERE magazine_id = mg.id AND unit = 'kg';
    IF kg_now + q > mg.capacity_kg THEN RAISE EXCEPTION 'This would put % kg in a magazine licensed for % kg', kg_now + q, mg.capacity_kg; END IF;
  END IF;
  IF k = 'returned' AND bl IS NOT NULL AND q > COALESCE((SELECT sum(CASE WHEN kind = 'issued' THEN quantity ELSE -quantity END) FROM mfg.mn_explosive_moves WHERE blast_id = bl AND lower(product) = lower(prod) AND kind IN ('issued','returned')),0) THEN
    RAISE EXCEPTION 'More is being returned than was issued for that blast';
  END IF;
  INSERT INTO mfg.mn_explosive_moves (tenant_id, magazine_id, moved_on, product, unit, kind, quantity, blast_id, person, reference, notes, created_by)
  VALUES (p_tenant, mg.id, COALESCE(NULLIF(p_data->>'moved_on','')::date, current_date), left(prod,80), u, k, q, bl, left(trim(p_data->>'person'),120),
    NULLIF(trim(p_data->>'reference'),''), NULLIF(trim(p_data->>'notes'),''), auth.uid()) RETURNING id INTO v;
  RETURN jsonb_build_object('id', v, 'balance', mfg.mn_explosive_stock(mg.id, prod));
END $$;

-- The register as an inspector reads it: every movement with the running balance of that product in that magazine
CREATE OR REPLACE FUNCTION mfg.mn_explosive_register(p_tenant uuid, p_magazine uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM mfg.mn_magazines WHERE id = p_magazine AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Magazine not found'; END IF;
  RETURN (SELECT COALESCE(jsonb_agg(x ORDER BY x->>'moved_on', x->>'created_at'), '[]') FROM (
    SELECT jsonb_build_object('moved_on', m.moved_on, 'created_at', m.created_at, 'product', m.product, 'unit', m.unit, 'kind', m.kind, 'quantity', m.quantity,
      'person', m.person, 'reference', m.reference, 'blast', b.location,
      'balance', sum(CASE WHEN m.kind IN ('received','returned','adjusted') THEN m.quantity ELSE -m.quantity END)
                 OVER (PARTITION BY lower(m.product) ORDER BY m.moved_on, m.created_at)) x, m.moved_on
    FROM mfg.mn_explosive_moves m LEFT JOIN mfg.mn_blasts b ON b.id = m.blast_id WHERE m.magazine_id = p_magazine) q
    WHERE q.moved_on BETWEEN COALESCE(p_from, '-infinity'::date) AND COALESCE(p_to, 'infinity'::date));
END $$;

-- ---------------------------------------------------------------- mine plan
CREATE OR REPLACE FUNCTION mfg.mn_plan_save(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; mon date := date_trunc('month', NULLIF(p_data->>'month','')::date)::date;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, true);
  IF mon IS NULL THEN RAISE EXCEPTION 'Choose the month'; END IF;
  INSERT INTO mfg.mn_plan (tenant_id, site_id, month, ore_tonnes, waste_tonnes, grade, mill_tonnes)
  VALUES (p_tenant, (p_data->>'site_id')::uuid, mon, COALESCE(NULLIF(p_data->>'ore_tonnes','')::numeric,0), COALESCE(NULLIF(p_data->>'waste_tonnes','')::numeric,0),
    COALESCE(NULLIF(p_data->>'grade','')::numeric,0), COALESCE(NULLIF(p_data->>'mill_tonnes','')::numeric,0))
  ON CONFLICT (site_id, month) DO UPDATE SET ore_tonnes = EXCLUDED.ore_tonnes, waste_tonnes = EXCLUDED.waste_tonnes, grade = EXCLUDED.grade, mill_tonnes = EXCLUDED.mill_tonnes
  RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.mn_plan_vs_actual(p_tenant uuid, p_site uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, p_site, true);
  RETURN (SELECT COALESCE(jsonb_agg(jsonb_build_object('month', m.mon,
      'plan_ore', COALESCE(p.ore_tonnes,0), 'plan_waste', COALESCE(p.waste_tonnes,0), 'plan_grade', COALESCE(p.grade,0), 'plan_mill', COALESCE(p.mill_tonnes,0),
      'plan_strip', round(p.waste_tonnes / NULLIF(p.ore_tonnes,0), 2),
      'actual_ore', COALESCE(a.ore,0), 'actual_waste', COALESCE(a.waste,0), 'actual_grade', round(a.metal / NULLIF(a.ore,0), 4), 'actual_mill', COALESCE(ml.t,0),
      'actual_strip', round(a.waste / NULLIF(a.ore,0), 2),
      'ore_pct_of_plan', round(100 * a.ore / NULLIF(p.ore_tonnes,0), 1), 'mill_pct_of_plan', round(100 * ml.t / NULLIF(p.mill_tonnes,0), 1)) ORDER BY m.mon), '[]')
    FROM generate_series(date_trunc('month', p_from), date_trunc('month', p_to), interval '1 month') AS m(mon)
    LEFT JOIN mfg.mn_plan p ON p.site_id = p_site AND p.month = m.mon::date
    LEFT JOIN LATERAL (SELECT sum(h.tonnes) FILTER (WHERE h.destination <> 'waste' AND h.block_id IS NOT NULL) ore,
                              sum(h.tonnes * h.grade) FILTER (WHERE h.destination <> 'waste' AND h.block_id IS NOT NULL) metal,
                              sum(h.tonnes) FILTER (WHERE h.destination = 'waste') waste
                       FROM mfg.mn_hauls h WHERE h.site_id = p_site AND date_trunc('month', h.haul_date) = m.mon) a ON true
    LEFT JOIN LATERAL (SELECT sum(tonnes) t FROM mfg.mn_mill WHERE site_id = p_site AND date_trunc('month', mill_date) = m.mon) ml ON true);
END $$;

-- ---------------------------------------------------------------- weighbridge
CREATE OR REPLACE FUNCTION mfg.mn_weigh_save(p_tenant uuid, p_data jsonb, p_source text DEFAULT 'manual') RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; s mfg.res_sites; cust uuid := NULLIF(p_data->>'customer_id','')::uuid; gross numeric := NULLIF(p_data->>'gross_kg','')::numeric; tare numeric := COALESCE(NULLIF(p_data->>'tare_kg','')::numeric,0);
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  SELECT * INTO s FROM mfg.res_sites WHERE tenant_id = p_tenant AND (id::text = p_data->>'site_id' OR lower(name) = lower(trim(p_data->>'site')));
  IF s.id IS NULL THEN RAISE EXCEPTION 'Choose the site'; END IF;
  IF cust IS NULL AND NULLIF(trim(p_data->>'customer'),'') IS NOT NULL THEN
    SELECT id INTO cust FROM accounting.customers WHERE tenant_id = p_tenant AND lower(name) = lower(trim(p_data->>'customer')) LIMIT 1;
  ELSIF cust IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found';
  END IF;
  IF COALESCE(trim(p_data->>'ticket_no'),'') = '' THEN RAISE EXCEPTION 'Enter the ticket number'; END IF;
  IF gross IS NULL OR gross < tare THEN RAISE EXCEPTION 'Gross weight must be at least the tare weight'; END IF;
  INSERT INTO mfg.mn_weigh_tickets (tenant_id, site_id, ticket_no, weighed_at, direction, vehicle, product, customer_id, gross_kg, tare_kg, source, created_by)
  VALUES (p_tenant, s.id, left(trim(p_data->>'ticket_no'),40), COALESCE(NULLIF(p_data->>'weighed_at','')::timestamp, localtimestamp(0)),
    COALESCE(NULLIF(lower(p_data->>'direction'),''),'out'), NULLIF(trim(p_data->>'vehicle'),''), NULLIF(trim(p_data->>'product'),''), cust, gross, tare, p_source, auth.uid())
  RETURNING id INTO v;
  RETURN v;
END $$;

-- p_rows from the weighbridge CSV: [{site, ticket_no, weighed_at, direction, vehicle, product, customer, gross_kg, tare_kg}]
CREATE OR REPLACE FUNCTION mfg.mn_weigh_import(p_tenant uuid, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; i int := 0; ok int := 0; dup int := 0; errs jsonb := '[]'::jsonb;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no rows'; END IF;
  IF jsonb_array_length(p_rows) > 20000 THEN RAISE EXCEPTION 'Import at most 20,000 tickets at a time'; END IF;
  FOR r IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
    i := i + 1;
    BEGIN
      PERFORM mfg.mn_weigh_save(p_tenant, r, 'import');
      ok := ok + 1;
    EXCEPTION WHEN unique_violation THEN dup := dup + 1;
      WHEN OTHERS THEN IF jsonb_array_length(errs) < 50 THEN errs := errs || jsonb_build_object('row', i, 'error', SQLERRM); END IF;
    END;
  END LOOP;
  RETURN jsonb_build_object('added', ok, 'duplicates', dup, 'failed', i - ok - dup, 'errors', errs);
END $$;

CREATE OR REPLACE FUNCTION mfg.mn_weigh_device(p_tenant uuid, p_site uuid, p_device uuid, p_metric text DEFAULT 'net_kg') RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, p_site, true);
  IF p_device IS NOT NULL AND NOT EXISTS (SELECT 1 FROM iot.devices WHERE id = p_device AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Device not found'; END IF;
  UPDATE mfg.res_sites SET wb_device_id = p_device, wb_metric = CASE WHEN p_device IS NULL THEN NULL ELSE COALESCE(NULLIF(lower(trim(p_metric)),''),'net_kg') END WHERE id = p_site;
END $$;

-- Each net weight the weighbridge posted to its connected device becomes an outbound ticket
CREATE OR REPLACE FUNCTION mfg.mn_weigh_pull(p_tenant uuid, p_site uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s mfg.res_sites; n int; last_ts timestamptz;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  SELECT * INTO s FROM mfg.res_sites WHERE id = p_site AND tenant_id = p_tenant FOR UPDATE;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Site not found'; END IF;
  IF s.wb_device_id IS NULL THEN RAISE EXCEPTION 'Connect the weighbridge device first'; END IF;
  SELECT max(ts) INTO last_ts FROM iot.readings WHERE device_id = s.wb_device_id AND metric = s.wb_metric AND tenant_id = p_tenant;
  INSERT INTO mfg.mn_weigh_tickets (tenant_id, site_id, ticket_no, weighed_at, direction, gross_kg, tare_kg, source, created_by)
  SELECT p_tenant, s.id, 'DEV-' || r.id::text, r.ts AT TIME ZONE 'UTC', 'out', GREATEST(r.value,0)::numeric, 0, 'device', auth.uid()
  FROM iot.readings r WHERE r.device_id = s.wb_device_id AND r.metric = s.wb_metric AND r.tenant_id = p_tenant AND NOT r.simulated
    AND (s.wb_synced_to IS NULL OR r.ts > s.wb_synced_to)
  ON CONFLICT (site_id, ticket_no) DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  UPDATE mfg.res_sites SET wb_synced_to = COALESCE(last_ts, wb_synced_to) WHERE id = s.id;
  RETURN jsonb_build_object('added', n);
END $$;

-- Outbound tickets not yet in production become one production line per day, in tonnes, valued at the site's price
CREATE OR REPLACE FUNCTION mfg.mn_weigh_post(p_tenant uuid, p_site uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s mfg.res_sites; d record; pid uuid; n int := 0; tot numeric := 0;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  s := mfg.res_site_check(p_tenant, p_site, true);
  PERFORM pg_advisory_xact_lock(hashtextextended(s.id::text, 19344));
  FOR d IN SELECT weighed_at::date dd, sum(net_kg) / 1000 t, count(*) c FROM mfg.mn_weigh_tickets
           WHERE site_id = s.id AND direction = 'out' AND production_id IS NULL AND weighed_at::date BETWEEN p_from AND p_to GROUP BY 1 ORDER BY 1 LOOP
    CONTINUE WHEN d.t <= 0;
    INSERT INTO mfg.res_production (tenant_id, site_id, log_date, quantity, unit, value, notes, created_by)
    VALUES (p_tenant, s.id, d.dd, round(d.t, 3), 'tonne', round(d.t * COALESCE(CASE WHEN s.unit = 'tonne' THEN s.unit_price END, 0), 2),
      format('From %s weighbridge tickets', d.c), auth.uid()) RETURNING id INTO pid;
    UPDATE mfg.mn_weigh_tickets SET production_id = pid WHERE site_id = s.id AND direction = 'out' AND production_id IS NULL AND weighed_at::date = d.dd;
    n := n + 1; tot := tot + d.t;
  END LOOP;
  IF n = 0 THEN RAISE EXCEPTION 'No outbound tickets waiting in this period'; END IF;
  RETURN jsonb_build_object('days', n, 'tonnes', round(tot,3));
END $$;

CREATE OR REPLACE FUNCTION mfg.mn_weigh_remove(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  DELETE FROM mfg.mn_weigh_tickets WHERE id = p_id AND tenant_id = p_tenant AND production_id IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found or already in production'; END IF;
END $$;

-- ---------------------------------------------------------------- one call for the page
CREATE OR REPLACE FUNCTION mfg.mn_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'sites', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind, 'unit', unit, 'grade_unit', grade_unit, 'wb_device_id', wb_device_id, 'wb_metric', wb_metric) ORDER BY name), '[]') FROM mfg.res_sites WHERE tenant_id = p_tenant),
    'customers', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name), '[]') FROM accounting.customers WHERE tenant_id = p_tenant AND is_active IS NOT FALSE),
    'devices', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name), '[]') FROM iot.devices WHERE tenant_id = p_tenant AND active),
    'blocks', (SELECT COALESCE(jsonb_agg(to_jsonb(b) || jsonb_build_object('site', s.name,
        'hauled', (SELECT COALESCE(sum(tonnes),0) FROM mfg.mn_hauls h WHERE h.block_id = b.id)) ORDER BY b.status, b.name), '[]')
      FROM mfg.mn_blocks b JOIN mfg.res_sites s ON s.id = b.site_id WHERE b.tenant_id = p_tenant),
    'stockpiles', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'site_id', p.site_id, 'site', s.name) || mfg.mn_stockpile_balance(p.id) ORDER BY p.name), '[]')
      FROM mfg.mn_stockpiles p JOIN mfg.res_sites s ON s.id = p.site_id WHERE p.tenant_id = p_tenant),
    'hauls', (SELECT COALESCE(jsonb_agg(to_jsonb(h) || jsonb_build_object('block', b.name, 'from_pile', fp.name, 'to_pile', tp.name) ORDER BY h.haul_date DESC, h.created_at DESC), '[]')
      FROM (SELECT * FROM mfg.mn_hauls WHERE tenant_id = p_tenant ORDER BY haul_date DESC, created_at DESC LIMIT 200) h
      LEFT JOIN mfg.mn_blocks b ON b.id = h.block_id LEFT JOIN mfg.mn_stockpiles fp ON fp.id = h.from_stockpile_id LEFT JOIN mfg.mn_stockpiles tp ON tp.id = h.to_stockpile_id),
    'mill', (SELECT COALESCE(jsonb_agg(to_jsonb(m) || jsonb_build_object('site', s.name) ORDER BY m.mill_date DESC), '[]')
      FROM (SELECT * FROM mfg.mn_mill WHERE tenant_id = p_tenant ORDER BY mill_date DESC LIMIT 120) m JOIN mfg.res_sites s ON s.id = m.site_id),
    'magazines', (SELECT COALESCE(jsonb_agg(to_jsonb(g) || jsonb_build_object('stock', (SELECT COALESCE(jsonb_agg(jsonb_build_object('product', x.product, 'unit', x.unit, 'balance', x.bal) ORDER BY x.product), '[]')
        FROM (SELECT min(product) product, min(unit) unit, sum(CASE WHEN kind IN ('received','returned','adjusted') THEN quantity ELSE -quantity END) bal
              FROM mfg.mn_explosive_moves WHERE magazine_id = g.id GROUP BY lower(product)) x)) ORDER BY g.name), '[]')
      FROM mfg.mn_magazines g WHERE g.tenant_id = p_tenant),
    'blasts', (SELECT COALESCE(jsonb_agg(to_jsonb(b) || jsonb_build_object('site', s.name,
        'explosive_kg', e.kg, 'powder_factor', round(e.kg / NULLIF(b.tonnes_broken,0), 4)) ORDER BY b.blasted_on DESC), '[]')
      FROM (SELECT * FROM mfg.mn_blasts WHERE tenant_id = p_tenant ORDER BY blasted_on DESC LIMIT 200) b JOIN mfg.res_sites s ON s.id = b.site_id
      LEFT JOIN LATERAL (SELECT COALESCE(sum(CASE WHEN kind = 'issued' THEN quantity WHEN kind = 'returned' THEN -quantity ELSE 0 END),0) kg
                         FROM mfg.mn_explosive_moves WHERE blast_id = b.id AND unit = 'kg') e ON true),
    'plan', (SELECT COALESCE(jsonb_agg(to_jsonb(p) || jsonb_build_object('site', s.name) ORDER BY p.month), '[]') FROM mfg.mn_plan p JOIN mfg.res_sites s ON s.id = p.site_id WHERE p.tenant_id = p_tenant),
    'tickets', (SELECT COALESCE(jsonb_agg(to_jsonb(t) || jsonb_build_object('site', s.name, 'customer', c.name) ORDER BY t.weighed_at DESC), '[]')
      FROM (SELECT * FROM mfg.mn_weigh_tickets WHERE tenant_id = p_tenant ORDER BY weighed_at DESC LIMIT 300) t JOIN mfg.res_sites s ON s.id = t.site_id LEFT JOIN accounting.customers c ON c.id = t.customer_id)
  );
END $$;

CREATE OR REPLACE FUNCTION mfg.mn_site_grade_unit(p_tenant uuid, p_site uuid, p_unit text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, p_site, true);
  UPDATE mfg.res_sites SET grade_unit = NULLIF(left(trim(p_unit),12),'') WHERE id = p_site;
END $$;

-- ---------------------------------------------------------------- RLS and grants
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['mfg.mn_blocks','mfg.mn_stockpiles','mfg.mn_hauls','mfg.mn_mill','mfg.mn_magazines','mfg.mn_blasts','mfg.mn_explosive_moves','mfg.mn_plan','mfg.mn_weigh_tickets'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_read ON %s', t);
    EXECUTE format('CREATE POLICY tenant_read ON %s FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'mfg' AND p.proname LIKE 'mn\_%'
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    IF f.proname NOT IN ('mn_stockpile_balance','mn_explosive_stock') THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
