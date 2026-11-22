-- Run after supabase-migration-072.
-- The demo reset moves every date by the days since the snapshot. Columns that must be the first of
-- a month (month, start_month, end_month) or a Monday (week_start) are moved and then put back on
-- the month or week, so their check constraints hold (analytics.goals, crm.targets, comp.pay_items,
-- grc.esg_entries, workforce.timesheets).
DO $$
DECLARE
  def TEXT := pg_get_functiondef('demo.reset()'::regprocedure);
  old_case TEXT := $q$when a.atttypid = 'date'::regtype then format('%I + %s', a.attname, shift)$q$;
  new_case TEXT := $q$when a.atttypid = 'date'::regtype and a.attname ~ '(^|_)month$' then format('date_trunc(''month'', %I + %s)::date', a.attname, shift)
             when a.atttypid = 'date'::regtype and a.attname = 'week_start' then format('date_trunc(''week'', %I + %s)::date', a.attname, shift)
             when a.atttypid = 'date'::regtype then format('%I + %s', a.attname, shift)$q$;
BEGIN
  IF position(old_case IN def) = 0 THEN
    RAISE EXCEPTION 'demo.reset() has changed; patch it by hand';
  END IF;
  EXECUTE replace(def, old_case, new_case);
END;
$$;
