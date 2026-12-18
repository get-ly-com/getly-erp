-- 8631 Supplier self-registration, reachable without signing in. Anonymous visitors can't use the
-- accounting schema, so the public form calls these thin wrappers in public (like booking_by_token).
CREATE OR REPLACE FUNCTION public.supplier_signup_info(p_token text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.supplier_signup_info(p_token)
$$;
CREATE OR REPLACE FUNCTION public.supplier_signup_submit(p_token text, p_data jsonb)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.supplier_signup_submit(p_token, p_data)
$$;
REVOKE ALL ON FUNCTION public.supplier_signup_info(text), public.supplier_signup_submit(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.supplier_signup_info(text), public.supplier_signup_submit(text, jsonb) TO anon, authenticated;
