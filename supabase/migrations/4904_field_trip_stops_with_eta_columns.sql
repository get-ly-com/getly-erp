-- 4904: module 7 check (Field service).
-- Bug: field.trip_stops_with_eta reads columns that field.trip_stops does not have
-- (sequence, location_id, status, scheduled_*/actual_* times) and joins field.route_stops on
-- them, so every call fails with "column ts.location_id does not exist". No screen calls it
-- and only the database owner may run it, so nobody hits it today; fixed so it works when a
-- route screen starts using it. Rewrite it on the table's real columns
-- (seq, label, address, lat, lng, is_depot, notes, done_at), keeping the same signature,
-- the member check and the same output keys where they still mean something.

CREATE OR REPLACE FUNCTION field.trip_stops_with_eta(p_tenant uuid, p_trip_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object(
    'stops', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'id', ts.id, 'sequence', ts.seq,
        'location_name', coalesce(nullif(btrim(ts.label), ''), 'Stop ' || ts.seq),
        'address', ts.address, 'latitude', ts.lat, 'longitude', ts.lng,
        'is_depot', ts.is_depot,
        'status', CASE WHEN ts.done_at IS NOT NULL THEN 'done' ELSE 'pending' END,
        'actual_departure', ts.done_at,
        'notes', ts.notes) ORDER BY ts.seq)
      FROM field.trip_stops ts
      WHERE ts.trip_id = p_trip_id AND ts.tenant_id = p_tenant), '[]'::jsonb));
END;
$function$;
