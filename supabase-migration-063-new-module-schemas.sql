-- Run after supabase-migration-062a.
-- Schemas for the next modules, created and exposed in one step so parallel builds never race
-- on the API's schema list.
CREATE SCHEMA IF NOT EXISTS commerce;   -- online shop, point of sale
CREATE SCHEMA IF NOT EXISTS market;     -- seller marketplace, app marketplace, partners
CREATE SCHEMA IF NOT EXISTS learning;   -- courses, training, certificates
CREATE SCHEMA IF NOT EXISTS einvoice;   -- government e-invoicing
CREATE SCHEMA IF NOT EXISTS grc;        -- compliance, audit, governance, sustainability
CREATE SCHEMA IF NOT EXISTS procure;    -- requisitions, RFQs, warehousing, supply planning
CREATE SCHEMA IF NOT EXISTS revenue;    -- pricing rules, revenue allocation, contracts, travel
CREATE SCHEMA IF NOT EXISTS marketing;  -- email campaigns, landing pages, attribution, portal
CREATE SCHEMA IF NOT EXISTS planning;   -- forecasting, planning, agents, connectors
GRANT USAGE ON SCHEMA commerce, market, learning, einvoice, grc, procure, revenue, marketing, planning TO authenticated;
GRANT USAGE ON SCHEMA commerce, market, marketing TO anon;

DO $$
DECLARE
  current_list TEXT;
  s TEXT;
BEGIN
  SELECT substr(setting, length('pgrst.db_schemas=') + 1) INTO current_list
  FROM pg_roles, unnest(rolconfig) AS setting
  WHERE rolname = 'authenticator' AND setting LIKE 'pgrst.db_schemas=%';
  current_list := coalesce(nullif(current_list, ''), 'public, graphql_public');
  FOREACH s IN ARRAY ARRAY['commerce', 'market', 'learning', 'einvoice', 'grc', 'procure', 'revenue', 'marketing', 'planning'] LOOP
    IF NOT (s = ANY (SELECT trim(x) FROM unnest(string_to_array(current_list, ',')) AS x)) THEN
      current_list := current_list || ', ' || s;
    END IF;
  END LOOP;
  EXECUTE format('ALTER ROLE authenticator SET pgrst.db_schemas = %L', current_list);
END;
$$;
NOTIFY pgrst, 'reload config';
NOTIFY pgrst, 'reload schema';
