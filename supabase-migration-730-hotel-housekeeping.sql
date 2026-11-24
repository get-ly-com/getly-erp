-- 730: Hotel housekeeping and room status board
-- Each room has one housekeeping status (clean, dirty, inspected, out of order) and an optional attendant
-- (an hr.employees row). Checking a guest out turns the room dirty automatically. Every change is logged.

CREATE TABLE IF NOT EXISTS scheduler.hotel_room_status (
  room_id UUID PRIMARY KEY REFERENCES scheduler.hotel_rooms(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,
  status TEXT NOT NULL DEFAULT 'clean' CHECK (status IN ('clean', 'dirty', 'inspected', 'out_of_order')),
  attendant_id UUID REFERENCES hr.employees(id) ON DELETE SET NULL,
  note TEXT CHECK (char_length(note) <= 300),
  out_until DATE,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS hotel_room_status_tenant ON scheduler.hotel_room_status (tenant_id, status);

CREATE TABLE IF NOT EXISTS scheduler.hotel_housekeeping_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  room_id UUID NOT NULL REFERENCES scheduler.hotel_rooms(id) ON DELETE CASCADE,
  from_status TEXT,
  to_status TEXT NOT NULL,
  attendant_id UUID,
  note TEXT,
  reason TEXT NOT NULL DEFAULT 'manual',
  changed_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS hotel_housekeeping_log_room ON scheduler.hotel_housekeeping_log (tenant_id, room_id, created_at DESC);

ALTER TABLE scheduler.hotel_room_status ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.hotel_housekeeping_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON scheduler.hotel_room_status, scheduler.hotel_housekeeping_log FROM anon, authenticated;

-- Auto-dirty on check-out
CREATE OR REPLACE FUNCTION scheduler.hotel_housekeeping_on_checkout()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE prev TEXT;
BEGIN
  IF NEW.status = 'checked_out' AND OLD.status IS DISTINCT FROM 'checked_out' AND NEW.room_id IS NOT NULL THEN
    SELECT status INTO prev FROM scheduler.hotel_room_status WHERE room_id = NEW.room_id;
    IF prev IS DISTINCT FROM 'out_of_order' THEN
      INSERT INTO scheduler.hotel_room_status (room_id, tenant_id, status, updated_by, updated_at)
        VALUES (NEW.room_id, NEW.tenant_id, 'dirty', auth.uid(), now())
        ON CONFLICT (room_id) DO UPDATE SET status = 'dirty', updated_by = auth.uid(), updated_at = now();
      INSERT INTO scheduler.hotel_housekeeping_log (tenant_id, room_id, from_status, to_status, reason, changed_by)
        VALUES (NEW.tenant_id, NEW.room_id, coalesce(prev, 'clean'), 'dirty', 'Guest checked out (stay #' || NEW.number || ')', auth.uid());
    END IF;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION scheduler.hotel_housekeeping_on_checkout() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS hotel_housekeeping_checkout ON scheduler.hotel_reservations;
CREATE TRIGGER hotel_housekeeping_checkout AFTER UPDATE OF status ON scheduler.hotel_reservations
  FOR EACH ROW EXECUTE FUNCTION scheduler.hotel_housekeeping_on_checkout();

-- The board: every room with its status, attendant, who is in it and who arrives today
CREATE OR REPLACE FUNCTION scheduler.hotel_housekeeping_board(p_tenant UUID)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF scheduler.role_of(p_tenant) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'today', current_date,
    'rooms', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', r.id, 'number', r.number, 'room_type', r.room_type, 'floor', r.floor, 'property_id', r.property_id,
        'status', coalesce(hs.status, 'clean'), 'attendant_id', hs.attendant_id,
        'attendant_name', nullif(btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), ''),
        'note', hs.note, 'out_until', hs.out_until, 'updated_at', hs.updated_at,
        'occupied', EXISTS (SELECT 1 FROM scheduler.hotel_reservations x WHERE x.room_id = r.id AND x.status = 'checked_in'),
        'arriving', (SELECT x.guest_name FROM scheduler.hotel_reservations x WHERE x.room_id = r.id AND x.status = 'booked' AND x.check_in = current_date LIMIT 1),
        'departing', EXISTS (SELECT 1 FROM scheduler.hotel_reservations x WHERE x.room_id = r.id AND x.status = 'checked_in' AND x.check_out <= current_date)
      ) ORDER BY r.floor NULLS LAST, r.number)
      FROM scheduler.hotel_rooms r
      LEFT JOIN scheduler.hotel_room_status hs ON hs.room_id = r.id
      LEFT JOIN hr.employees e ON e.id = hs.attendant_id
      WHERE r.tenant_id = p_tenant AND r.is_active), '[]'),
    'attendants', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title) ORDER BY e.first_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'),
    'log', coalesce((SELECT jsonb_agg(x ORDER BY x->>'created_at' DESC) FROM (
      SELECT jsonb_build_object('room_number', r.number, 'from_status', l.from_status, 'to_status', l.to_status, 'reason', l.reason, 'note', l.note, 'created_at', l.created_at) x
      FROM scheduler.hotel_housekeeping_log l JOIN scheduler.hotel_rooms r ON r.id = l.room_id
      WHERE l.tenant_id = p_tenant ORDER BY l.created_at DESC LIMIT 30) q), '[]'));
END $$;

-- Set status (and optionally attendant/note) for one or more rooms
CREATE OR REPLACE FUNCTION scheduler.hotel_set_room_status(p_tenant UUID, p_rooms UUID[], p_status TEXT, p_note TEXT DEFAULT NULL, p_out_until DATE DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE rid UUID; prev TEXT; n INT := 0;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF p_status NOT IN ('clean', 'dirty', 'inspected', 'out_of_order') THEN RAISE EXCEPTION 'Choose clean, dirty, inspected or out of order'; END IF;
  IF p_rooms IS NULL OR cardinality(p_rooms) = 0 THEN RAISE EXCEPTION 'Choose at least one room'; END IF;
  IF char_length(coalesce(p_note, '')) > 300 THEN RAISE EXCEPTION 'Keep the note under 300 characters'; END IF;
  IF p_status = 'out_of_order' AND coalesce(btrim(p_note), '') = '' THEN RAISE EXCEPTION 'Say why the room is out of order'; END IF;
  FOREACH rid IN ARRAY p_rooms LOOP
    IF NOT EXISTS (SELECT 1 FROM scheduler.hotel_rooms WHERE id = rid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Room not found'; END IF;
    SELECT status INTO prev FROM scheduler.hotel_room_status WHERE room_id = rid FOR UPDATE;
    IF p_status = 'inspected' AND coalesce(prev, 'clean') NOT IN ('clean', 'inspected') THEN
      RAISE EXCEPTION 'Clean the room before it is inspected';
    END IF;
    INSERT INTO scheduler.hotel_room_status (room_id, tenant_id, status, note, out_until, updated_by, updated_at)
      VALUES (rid, p_tenant, p_status, nullif(btrim(p_note), ''), CASE WHEN p_status = 'out_of_order' THEN p_out_until END, auth.uid(), now())
      ON CONFLICT (room_id) DO UPDATE SET status = p_status, note = nullif(btrim(p_note), ''),
        out_until = CASE WHEN p_status = 'out_of_order' THEN p_out_until END, updated_by = auth.uid(), updated_at = now();
    INSERT INTO scheduler.hotel_housekeeping_log (tenant_id, room_id, from_status, to_status, note, reason, changed_by)
      VALUES (p_tenant, rid, coalesce(prev, 'clean'), p_status, nullif(btrim(p_note), ''), 'manual', auth.uid());
    n := n + 1;
  END LOOP;
  RETURN jsonb_build_object('updated', n);
END $$;

-- Assign (or clear, with NULL) the attendant for rooms
CREATE OR REPLACE FUNCTION scheduler.hotel_assign_attendant(p_tenant UUID, p_rooms UUID[], p_employee UUID)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE rid UUID; n INT := 0;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF p_rooms IS NULL OR cardinality(p_rooms) = 0 THEN RAISE EXCEPTION 'Choose at least one room'; END IF;
  IF p_employee IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Attendant not found';
  END IF;
  FOREACH rid IN ARRAY p_rooms LOOP
    IF NOT EXISTS (SELECT 1 FROM scheduler.hotel_rooms WHERE id = rid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Room not found'; END IF;
    INSERT INTO scheduler.hotel_room_status (room_id, tenant_id, attendant_id, updated_by, updated_at)
      VALUES (rid, p_tenant, p_employee, auth.uid(), now())
      ON CONFLICT (room_id) DO UPDATE SET attendant_id = p_employee, updated_by = auth.uid(), updated_at = now();
    n := n + 1;
  END LOOP;
  RETURN jsonb_build_object('updated', n);
END $$;

REVOKE ALL ON FUNCTION scheduler.hotel_housekeeping_board(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION scheduler.hotel_set_room_status(UUID, UUID[], TEXT, TEXT, DATE) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION scheduler.hotel_assign_attendant(UUID, UUID[], UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION scheduler.hotel_housekeeping_board(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.hotel_set_room_status(UUID, UUID[], TEXT, TEXT, DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.hotel_assign_attendant(UUID, UUID[], UUID) TO authenticated;
