-- 1155: Field service live map and ETA
-- Tracks vehicle locations and calculates ETAs for field service stops.
-- Integrates telematics (GPS) data with field service trips and stops.

CREATE TABLE IF NOT EXISTS field.trip_locations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  trip_id UUID NOT NULL REFERENCES field.trips(id) ON DELETE CASCADE,
  latitude NUMERIC NOT NULL,
  longitude NUMERIC NOT NULL,
  accuracy_meters INTEGER,
  speed_kmh NUMERIC,
  heading INTEGER,
  recorded_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS trip_locations_trip ON field.trip_locations(trip_id, recorded_at DESC);
CREATE INDEX IF NOT EXISTS trip_locations_tenant ON field.trip_locations(tenant_id, recorded_at DESC);

ALTER TABLE field.trip_locations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON field.trip_locations FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION field.live_map_overview(p_tenant UUID)
 RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_now TIMESTAMPTZ := now();
BEGIN
  RETURN jsonb_build_object(
    'active_trips', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'id', t.id, 'number', t.trip_number, 'vehicle_id', t.vehicle_id,
        'vehicle_name', v.name, 'driver_name', (SELECT name FROM public.tenant_members m WHERE m.user_id = t.driver_user_id LIMIT 1),
        'status', t.trip_status, 'started_at', t.started_at,
        'latitude', COALESCE(l.latitude, 0), 'longitude', COALESCE(l.longitude, 0),
        'accuracy_meters', l.accuracy_meters, 'speed_kmh', COALESCE(l.speed_kmh, 0),
        'stops_count', (SELECT count(*) FROM field.trip_stops ts WHERE ts.trip_id = t.id),
        'stops_completed', (SELECT count(*) FROM field.trip_stops ts WHERE ts.trip_id = t.id AND ts.status = 'completed'),
        'next_stop_eta', COALESCE((
          SELECT ts.scheduled_arrival_time
          FROM field.trip_stops ts
          WHERE ts.trip_id = t.id AND ts.status NOT IN ('completed', 'cancelled')
          ORDER BY ts.sequence LIMIT 1
        ), t.scheduled_completion_time),
        'location_updated_at', l.recorded_at))
      FROM field.trips t
      LEFT JOIN field.vehicles v ON v.id = t.vehicle_id
      LEFT JOIN LATERAL (
        SELECT * FROM field.trip_locations WHERE trip_id = t.id
        ORDER BY recorded_at DESC LIMIT 1
      ) l ON TRUE
      WHERE t.tenant_id = p_tenant AND t.trip_status IN ('in_progress', 'waiting')
      ORDER BY t.started_at DESC), '[]'::JSONB),
    'completed_today', coalesce((
      SELECT count(*) FROM field.trips t
      WHERE t.tenant_id = p_tenant AND t.trip_status = 'completed'
        AND DATE(t.started_at) = CURRENT_DATE
    ), 0));
END;
$function$;

CREATE OR REPLACE FUNCTION field.trip_location_add(p_tenant UUID, p_trip_id UUID, p_latitude NUMERIC, p_longitude NUMERIC, p_accuracy_meters INTEGER DEFAULT NULL, p_speed_kmh NUMERIC DEFAULT NULL, p_heading INTEGER DEFAULT NULL)
 RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id UUID;
BEGIN
  INSERT INTO field.trip_locations (tenant_id, trip_id, latitude, longitude, accuracy_meters, speed_kmh, heading, recorded_at)
  VALUES (p_tenant, p_trip_id, p_latitude, p_longitude, p_accuracy_meters, p_speed_kmh, p_heading, now())
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION field.trip_stops_with_eta(p_tenant UUID, p_trip_id UUID)
 RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  RETURN jsonb_build_object(
    'stops', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'id', ts.id, 'sequence', ts.sequence, 'location_id', ts.location_id,
        'location_name', COALESCE(l.location_name, 'Stop ' || ts.sequence),
        'latitude', l.latitude, 'longitude', l.longitude,
        'status', ts.status, 'scheduled_arrival', ts.scheduled_arrival_time,
        'scheduled_departure', ts.scheduled_departure_time,
        'actual_arrival', ts.actual_arrival_time, 'actual_departure', ts.actual_departure_time,
        'notes', ts.notes))
      FROM field.trip_stops ts
      LEFT JOIN field.route_stops l ON l.id = ts.location_id
      WHERE ts.trip_id = p_trip_id AND ts.tenant_id = p_tenant
      ORDER BY ts.sequence), '[]'::JSONB));
END;
$function$;

REVOKE ALL ON FUNCTION field.live_map_overview(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION field.trip_location_add(UUID, UUID, NUMERIC, NUMERIC, INTEGER, NUMERIC, INTEGER) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION field.trip_stops_with_eta(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION field.live_map_overview(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION field.trip_location_add(UUID, UUID, NUMERIC, NUMERIC, INTEGER, NUMERIC, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION field.trip_stops_with_eta(UUID, UUID) TO authenticated;
