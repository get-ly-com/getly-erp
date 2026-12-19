-- Rollback for 4507: removes the public trade-search wrapper used by erpjoy.com.
DROP FUNCTION IF EXISTS public.erpjoy_find_trade(text);
