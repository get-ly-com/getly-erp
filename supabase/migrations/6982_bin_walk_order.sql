-- 6982: one walk order for the shelves. Pick lists (wave and phone) walk bins by procure.bins.sort_order.
-- Until now nothing could set it, so it was just the order the codes were typed in (A10 before A2).
-- set_bin_walk puts a location's bins in the order given; walk_order tells the phone picker the same order.

CREATE OR REPLACE FUNCTION procure.set_bin_walk(p_tenant uuid, p_location uuid, p_bin_ids jsonb)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_ids uuid[];
  v_all int;
  n int;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF jsonb_typeof(coalesce(p_bin_ids, 'null'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Give the bins in walk order'; END IF;
  SELECT coalesce(array_agg(x::uuid), '{}') INTO v_ids FROM jsonb_array_elements_text(p_bin_ids) x;
  IF cardinality(v_ids) <> (SELECT count(DISTINCT u) FROM unnest(v_ids) u) THEN RAISE EXCEPTION 'A bin is listed twice'; END IF;
  SELECT count(*) INTO v_all FROM procure.bins WHERE tenant_id = p_tenant AND location_id = p_location;
  IF v_all <> cardinality(v_ids) THEN RAISE EXCEPTION 'List every bin at this location, once each'; END IF;
  UPDATE procure.bins b SET sort_order = o.pos
    FROM (SELECT u.id, u.n AS pos FROM unnest(v_ids) WITH ORDINALITY AS u(id, n)) o
   WHERE b.id = o.id AND b.tenant_id = p_tenant AND b.location_id = p_location;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION procure.walk_order(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('location_id', l.id, 'name', l.name, 'is_main', l.is_main,
      'bins', coalesce((SELECT json_agg(json_build_object('id', b.id, 'code', b.code) ORDER BY b.sort_order, b.code)
                        FROM procure.bins b WHERE b.location_id = l.id AND b.active), '[]'::json))
      ORDER BY CASE WHEN l.is_main THEN 0 ELSE 1 END, l.name)
    FROM inventory.locations l WHERE l.tenant_id = p_tenant), '[]'::json);
END $$;

REVOKE ALL ON FUNCTION procure.set_bin_walk(uuid, uuid, jsonb), procure.walk_order(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION procure.set_bin_walk(uuid, uuid, jsonb), procure.walk_order(uuid) TO authenticated;
