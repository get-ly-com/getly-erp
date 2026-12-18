-- 8632 Public tender page, reachable without signing in. Anonymous visitors can't use the accounting
-- schema, so /tenders/[token] calls these thin wrappers in public.
CREATE OR REPLACE FUNCTION public.ps_public_tenders(p_token text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ps_public_tenders(p_token)
$$;
CREATE OR REPLACE FUNCTION public.ps_tender_bid(p_token text, p_tender uuid, p_data jsonb)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ps_tender_bid(p_token, p_tender, p_data)
$$;
CREATE OR REPLACE FUNCTION public.ps_tender_withdraw(p_token text, p_receipt text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ps_tender_withdraw(p_token, p_receipt)
$$;
REVOKE ALL ON FUNCTION public.ps_public_tenders(text), public.ps_tender_bid(text, uuid, jsonb), public.ps_tender_withdraw(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.ps_public_tenders(text), public.ps_tender_bid(text, uuid, jsonb), public.ps_tender_withdraw(text, text) TO anon, authenticated;
NOTIFY pgrst, 'reload schema';
