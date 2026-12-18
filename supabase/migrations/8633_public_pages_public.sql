-- 8633 The other public link pages (permit applications, subscription cancel, member banking, policyholder,
-- insurance quotes) work without signing in. Anonymous visitors can't use the accounting schema, so each page
-- calls a thin wrapper in public with the same name and arguments.

CREATE OR REPLACE FUNCTION public.fin_member_portal(p_token text)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.fin_member_portal(p_token)
$$;
CREATE OR REPLACE FUNCTION public.fin_member_request(p_token text, p_kind text, p_message text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.fin_member_request(p_token, p_kind, p_message)
$$;
CREATE OR REPLACE FUNCTION public.ins_policyholder_portal(p_token text)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ins_policyholder_portal(p_token)
$$;
CREATE OR REPLACE FUNCTION public.ins_portal_claim(p_token text, p_data jsonb)
RETURNS integer LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ins_portal_claim(p_token, p_data)
$$;
CREATE OR REPLACE FUNCTION public.ins_public_accept(p_quote_token text)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ins_public_accept(p_quote_token)
$$;
CREATE OR REPLACE FUNCTION public.ins_public_catalog(p_token text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ins_public_catalog(p_token)
$$;
CREATE OR REPLACE FUNCTION public.ins_public_quote(p_token text, p_data jsonb, p_save boolean)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ins_public_quote(p_token, p_data, p_save)
$$;
CREATE OR REPLACE FUNCTION public.ps_permit_portal(p_token text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ps_permit_portal(p_token)
$$;
CREATE OR REPLACE FUNCTION public.ps_permit_portal_apply(p_token text, p_data jsonb)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ps_permit_portal_apply(p_token, p_data)
$$;
CREATE OR REPLACE FUNCTION public.ps_permit_portal_status(p_token text, p_number text, p_email text)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ps_permit_portal_status(p_token, p_number, p_email)
$$;
CREATE OR REPLACE FUNCTION public.sub_portal_cancel_info(p_token text)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.sub_portal_cancel_info(p_token)
$$;
CREATE OR REPLACE FUNCTION public.sub_portal_cancel_offer(p_token text, p_reason text)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.sub_portal_cancel_offer(p_token, p_reason)
$$;
CREATE OR REPLACE FUNCTION public.sub_portal_cancel_respond(p_token text, p_offer uuid, p_reason text, p_accept boolean, p_note text)
RETURNS json LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.sub_portal_cancel_respond(p_token, p_offer, p_reason, p_accept, p_note)
$$;

REVOKE ALL ON FUNCTION public.fin_member_portal(text), public.fin_member_request(text, text, text), public.ins_policyholder_portal(text), public.ins_portal_claim(text, jsonb), public.ins_public_accept(text), public.ins_public_catalog(text), public.ins_public_quote(text, jsonb, boolean), public.ps_permit_portal(text), public.ps_permit_portal_apply(text, jsonb), public.ps_permit_portal_status(text, text, text), public.sub_portal_cancel_info(text), public.sub_portal_cancel_offer(text, text), public.sub_portal_cancel_respond(text, uuid, text, boolean, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fin_member_portal(text), public.fin_member_request(text, text, text), public.ins_policyholder_portal(text), public.ins_portal_claim(text, jsonb), public.ins_public_accept(text), public.ins_public_catalog(text), public.ins_public_quote(text, jsonb, boolean), public.ps_permit_portal(text), public.ps_permit_portal_apply(text, jsonb), public.ps_permit_portal_status(text, text, text), public.sub_portal_cancel_info(text), public.sub_portal_cancel_offer(text, text), public.sub_portal_cancel_respond(text, uuid, text, boolean, text) TO anon, authenticated;
NOTIFY pgrst, 'reload schema';
