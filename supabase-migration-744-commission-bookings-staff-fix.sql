-- 744: hr.commission_lines matched bookings on scheduler.staff.id, but bookings.staff_id holds the
-- auth user id, so appointment commissions never appeared. Match on the user instead.
DO $$
DECLARE d TEXT := pg_get_functiondef('hr.commission_lines(uuid,date,date)'::regprocedure);
BEGIN
  d := replace(d, 'JOIN scheduler.staff st ON st.id = b.staff_id', 'JOIN scheduler.staff st ON st.user_id = b.staff_id AND st.tenant_id = b.tenant_id');
  EXECUTE d;
END $$;
