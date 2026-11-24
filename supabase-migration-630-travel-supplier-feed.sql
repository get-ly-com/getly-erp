-- 630: Travel agency "Supplier feed" - flight fares and hotel rates by CSV import.
-- Adds a supplier_rate record type to the travel_agency pack, an import RPC that previews
-- (row errors, insert vs update) and then saves, upserting on supplier + rate key.
-- Moves "Flight and hotel supplier feeds" from coming to ready.

-- 1. Record type
UPDATE accounting.industry_packs
SET pack = jsonb_set(pack, '{record_types}',
  (SELECT coalesce(jsonb_agg(rt), '[]') FROM jsonb_array_elements(coalesce(pack->'record_types', '[]')) rt WHERE rt->>'code' <> 'supplier_rate')
  || jsonb_build_array(jsonb_build_object(
    'code', 'supplier_rate', 'name', 'Supplier rate', 'link', 'none', 'sign', false, 'photos', false,
    'feed', 'supplier',
    'fields', jsonb_build_array(
      jsonb_build_object('key','supplier','type','text','label','Supplier','required',true),
      jsonb_build_object('key','kind','type','select','label','Type','options',jsonb_build_array('Flight','Hotel'),'required',true),
      jsonb_build_object('key','route_or_property','type','text','label','Route or property','required',true),
      jsonb_build_object('key','class_or_room','type','text','label','Class or room','required',true),
      jsonb_build_object('key','valid_from','type','date','label','Valid from','required',true),
      jsonb_build_object('key','valid_to','type','date','label','Valid to'),
      jsonb_build_object('key','currency','type','text','label','Currency','required',true),
      jsonb_build_object('key','net_cost','type','number','label','Net cost','required',true),
      jsonb_build_object('key','sell_price','type','number','label','Sell price','required',true),
      jsonb_build_object('key','availability','type','number','label','Availability (seats or rooms)'),
      jsonb_build_object('key','rate_key','type','text','label','Rate key')
    ))))
WHERE code = 'travel_agency';

-- 2. Fast lookup for re-imports
CREATE INDEX IF NOT EXISTS ir_records_supplier_rate_idx ON commerce.ir_records
  (tenant_id, lower(data->>'supplier'), (data->>'rate_key')) WHERE type_code = 'supplier_rate';

-- 3. Import: p_commit false = preview only; true = save the good rows
CREATE OR REPLACE FUNCTION commerce.tr_feed_import(p_tenant uuid, p_rows jsonb, p_commit boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  rw jsonb; n int := 0; out jsonb := '[]'; errs text[]; kind text; sup text; place text; cls text;
  vf date; vt date; cur text; net numeric; sell numeric; avail numeric; k text; existing uuid;
  seen jsonb := '{}'; d jsonb; ins int := 0; upd int := 0; bad int := 0; action text; title text;
BEGIN
  PERFORM commerce.ir_gate(p_tenant, 'supplier_rate', 'create');
  PERFORM commerce.ir_gate(p_tenant, 'supplier_rate', 'edit');
  PERFORM commerce.ind3_staff(p_tenant);
  IF commerce.ir_type(p_tenant, 'supplier_rate') IS NULL THEN RAISE EXCEPTION 'Supplier rates are part of the travel agency pack. Install it first.'; END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) > 2000 THEN RAISE EXCEPTION 'Send up to 2000 rows at a time'; END IF;
  IF p_commit THEN PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'supplier_rate_feed', 0)); END IF;

  FOR rw IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    n := n + 1; errs := '{}'; vf := NULL; vt := NULL; net := NULL; sell := NULL; avail := NULL; existing := NULL;
    sup := nullif(btrim(rw->>'supplier'), '');
    kind := initcap(lower(nullif(btrim(rw->>'type'), '')));
    place := nullif(btrim(rw->>'route_or_property'), '');
    cls := nullif(btrim(rw->>'class_or_room'), '');
    cur := upper(nullif(btrim(rw->>'currency'), ''));
    IF sup IS NULL THEN errs := errs || text 'supplier is empty'; END IF;
    IF kind IS NULL OR kind NOT IN ('Flight','Hotel') THEN errs := errs || format('type must be flight or hotel (got %s)', coalesce(rw->>'type', 'nothing')); END IF;
    IF place IS NULL THEN errs := errs || text 'route_or_property is empty'; END IF;
    IF kind = 'Flight' AND place IS NOT NULL AND place !~* '^[A-Z]{3}\s*[-–>/]\s*[A-Z]{3}$' THEN errs := errs || format('flight route must look like DXB-LHR (got %s)', place); END IF;
    IF cls IS NULL THEN errs := errs || text 'class_or_room is empty'; END IF;
    BEGIN vf := nullif(btrim(rw->>'valid_from'), '')::date; EXCEPTION WHEN others THEN errs := errs || format('valid_from is not a date (got %s)', rw->>'valid_from'); END;
    IF vf IS NULL AND NOT EXISTS (SELECT 1 FROM unnest(errs) e WHERE e LIKE 'valid_from%') THEN errs := errs || text 'valid_from is empty'; END IF;
    BEGIN vt := nullif(btrim(rw->>'valid_to'), '')::date; EXCEPTION WHEN others THEN errs := errs || format('valid_to is not a date (got %s)', rw->>'valid_to'); END;
    IF vf IS NOT NULL AND vt IS NOT NULL AND vt < vf THEN errs := errs || text 'valid_to is before valid_from'; END IF;
    IF cur IS NULL OR cur !~ '^[A-Z]{3}$' THEN errs := errs || format('currency must be a 3-letter code like USD (got %s)', coalesce(rw->>'currency', 'nothing')); END IF;
    BEGIN net := replace(nullif(btrim(rw->>'net_cost'), ''), ',', '')::numeric; EXCEPTION WHEN others THEN errs := errs || format('net_cost is not a number (got %s)', rw->>'net_cost'); END;
    BEGIN sell := replace(nullif(btrim(rw->>'sell_price'), ''), ',', '')::numeric; EXCEPTION WHEN others THEN errs := errs || format('sell_price is not a number (got %s)', rw->>'sell_price'); END;
    IF net IS NULL AND NOT EXISTS (SELECT 1 FROM unnest(errs) e WHERE e LIKE 'net_cost%') THEN errs := errs || text 'net_cost is empty'; END IF;
    IF sell IS NULL AND NOT EXISTS (SELECT 1 FROM unnest(errs) e WHERE e LIKE 'sell_price%') THEN errs := errs || text 'sell_price is empty'; END IF;
    IF net < 0 THEN errs := errs || text 'net_cost cannot be negative'; END IF;
    IF sell < 0 THEN errs := errs || text 'sell_price cannot be negative'; END IF;
    BEGIN avail := nullif(btrim(rw->>'availability'), '')::numeric; EXCEPTION WHEN others THEN errs := errs || format('availability is not a number (got %s)', rw->>'availability'); END;
    IF avail IS NOT NULL AND (avail < 0 OR avail <> trunc(avail)) THEN errs := errs || text 'availability must be a whole number, 0 or more'; END IF;

    IF kind = 'Flight' AND place IS NOT NULL THEN place := upper(regexp_replace(place, '\s*[-–>/]\s*', '-')); END IF;
    k := lower(concat_ws('|', kind, place, cls, vf::text, coalesce(vt::text, '')));

    IF cardinality(errs) = 0 THEN
      IF seen ? (lower(sup) || '#' || k) THEN
        errs := errs || format('same supplier, route/property, class/room and dates as row %s', seen->>(lower(sup) || '#' || k));
      ELSE
        seen := seen || jsonb_build_object(lower(sup) || '#' || k, n);
      END IF;
    END IF;

    IF cardinality(errs) > 0 THEN
      bad := bad + 1;
      out := out || jsonb_build_object('row', n, 'action', 'error', 'errors', to_jsonb(errs));
      CONTINUE;
    END IF;

    SELECT id INTO existing FROM commerce.ir_records
      WHERE tenant_id = p_tenant AND type_code = 'supplier_rate' AND lower(data->>'supplier') = lower(sup) AND data->>'rate_key' = k
        AND status <> 'cancelled' ORDER BY created_at DESC LIMIT 1;
    action := CASE WHEN existing IS NULL THEN 'insert' ELSE 'update' END;

    IF p_commit THEN
      d := jsonb_strip_nulls(jsonb_build_object('supplier', sup, 'kind', kind, 'route_or_property', place, 'class_or_room', cls,
        'valid_from', vf::text, 'valid_to', vt::text, 'currency', cur, 'net_cost', net, 'sell_price', sell, 'availability', avail, 'rate_key', k));
      title := concat_ws(' · ', sup, place, cls);
      BEGIN
        PERFORM commerce.ir_save(p_tenant, existing, 'supplier_rate', NULL, NULL, title, d,
          CASE WHEN avail = 0 THEN 'done' ELSE 'open' END, coalesce(vt, vf));
      EXCEPTION WHEN others THEN
        bad := bad + 1;
        out := out || jsonb_build_object('row', n, 'action', 'error', 'errors', jsonb_build_array(SQLERRM));
        CONTINUE;
      END;
    END IF;
    IF action = 'insert' THEN ins := ins + 1; ELSE upd := upd + 1; END IF;
    out := out || jsonb_build_object('row', n, 'action', action, 'supplier', sup, 'kind', kind, 'route_or_property', place,
      'class_or_room', cls, 'currency', cur, 'net_cost', net, 'sell_price', sell);
  END LOOP;

  RETURN jsonb_build_object('rows', n, 'committed', p_commit, 'inserted', ins, 'updated', upd, 'failed', bad, 'lines', out);
END $$;

REVOKE ALL ON FUNCTION commerce.tr_feed_import(uuid, jsonb, boolean) FROM public, anon;
GRANT EXECUTE ON FUNCTION commerce.tr_feed_import(uuid, jsonb, boolean) TO authenticated;

-- 4. Feature moves from coming to ready
UPDATE accounting.industry_packs
SET pack = jsonb_set(jsonb_set(pack, '{coming}',
      coalesce((SELECT jsonb_agg(c) FROM jsonb_array_elements(pack->'coming') c WHERE c #>> '{}' <> 'Flight and hotel supplier feeds'), '[]')),
    '{ready}', coalesce(pack->'ready', '[]') - 'Supplier rates by CSV import (live GDS feeds not included)'
      || '["Supplier rates by CSV import (live GDS feeds not included)"]'::jsonb)
WHERE code = 'travel_agency';
