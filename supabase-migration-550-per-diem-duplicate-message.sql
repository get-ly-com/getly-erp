-- 550: revenue.save_per_diem raised a raw unique-violation (uq_revenue_per_diem) when a rate
-- for the same country + city already existed. Give the user a clear message instead.
CREATE OR REPLACE FUNCTION revenue.save_per_diem(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $fn$
DECLARE
  v_country TEXT := upper(btrim(coalesce(p_data->>'country', '')));
  v_city TEXT := nullif(btrim(coalesce(p_data->>'city', '')), '');
  new_id UUID := p_id;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Enter the two-letter country code, such as GB'; END IF;
  IF length(btrim(coalesce(p_data->>'country_name', ''))) = 0 THEN RAISE EXCEPTION 'Enter the country name'; END IF;
  IF coalesce(nullif(p_data->>'daily_rate', '')::numeric, -1) < 0 THEN RAISE EXCEPTION 'Enter a daily rate of zero or more'; END IF;
  IF EXISTS (SELECT 1 FROM revenue.travel_per_diems
             WHERE tenant_id = p_tenant AND country = v_country
               AND lower(coalesce(city, '')) = lower(coalesce(v_city, ''))
               AND (p_id IS NULL OR id <> p_id)) THEN
    RAISE EXCEPTION 'There is already a daily rate for %. Edit that one instead.', coalesce(v_city || ', ', '') || btrim(p_data->>'country_name');
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO revenue.travel_per_diems (tenant_id, country, country_name, city, daily_rate)
    VALUES (p_tenant, v_country, btrim(p_data->>'country_name'), v_city, (p_data->>'daily_rate')::numeric)
    RETURNING id INTO new_id;
  ELSE
    UPDATE revenue.travel_per_diems SET country = v_country, country_name = btrim(p_data->>'country_name'),
      city = v_city, daily_rate = (p_data->>'daily_rate')::numeric
    WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Rate not found'; END IF;
  END IF;
  RETURN new_id;
END;
$fn$;
