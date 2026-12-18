-- 8681: new companies start with the credit guard on (over-limit blocking + 60-day overdue hold).
-- Existing companies were switched on 2026-12-18. Each company can still turn it off in Collections.
CREATE OR REPLACE FUNCTION accounting.coll_settings_default_on()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  BEGIN
    INSERT INTO accounting.collection_settings (tenant_id, hold_enabled, hold_days, block_over_limit)
    VALUES (NEW.id, true, 60, true)
    ON CONFLICT (tenant_id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    -- Never stop a company being created over this setting.
    RAISE WARNING 'credit guard default not set for %: %', NEW.id, SQLERRM;
  END;
  RETURN NULL;
END $function$;

REVOKE ALL ON FUNCTION accounting.coll_settings_default_on() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS z_coll_settings_default_on ON public.tenants;
CREATE TRIGGER z_coll_settings_default_on
  AFTER INSERT ON public.tenants
  FOR EACH ROW EXECUTE FUNCTION accounting.coll_settings_default_on();
