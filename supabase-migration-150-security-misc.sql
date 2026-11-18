-- 150 Security and trust odds and ends
--
-- 1. Two-factor sign-in. Supabase Auth keeps the factors (auth.mfa_factors) and puts the level of the
--    sign-in in the token (aal1 = password, aal2 = password plus code). Here: a company policy
--    "everyone must use two-factor" on access.policy, a member status list for owners and admins, and
--    a reset for someone who lost their phone. Enrolling is always open to everyone, so turning the
--    policy on can never lock a person out: they are sent to set it up, not turned away.
-- 2. Marketplace seller verification (KYC): a status on each seller, documents in a private storage
--    bucket (one folder per company), reviewer notes, and payouts only to verified sellers.
-- 3. Supplier emissions survey: ask a supplier for its real figures through a private link. A submitted
--    or accepted answer replaces the spend-based estimate for that supplier over its period in Scope 3.

-- 1. Two-factor ----------------------------------------------------------------------------------

ALTER TABLE access.policy ADD COLUMN IF NOT EXISTS mfa_everyone boolean NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION public.security_member_role(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN v_role;
END $$;

-- What the signed-in person needs: is two-factor required here, have they set it up, is this sign-in using it
CREATE OR REPLACE FUNCTION public.security_status(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := public.security_member_role(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    'role', v_role,
    'required', coalesce((SELECT mfa_everyone FROM access.policy WHERE tenant_id = p_tenant), false),
    'enrolled', EXISTS (SELECT 1 FROM auth.mfa_factors f WHERE f.user_id = auth.uid() AND f.status = 'verified'),
    'aal', coalesce(auth.jwt() ->> 'aal', 'aal1'));
END $$;

-- For other database functions that want to insist on it: true when the policy is off or this sign-in used a code
CREATE OR REPLACE FUNCTION public.security_mfa_ok(p_tenant uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT NOT coalesce((SELECT mfa_everyone FROM access.policy WHERE tenant_id = p_tenant), false)
      OR coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2';
$$;

-- Owners and admins: who has two-factor on
CREATE OR REPLACE FUNCTION public.security_members(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := public.security_member_role(p_tenant);
BEGIN
  IF v_role NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can see this'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
      'user_id', m.user_id, 'email', u.email, 'role', m.role, 'is_me', m.user_id = auth.uid(),
      'enrolled', f.n > 0, 'factors', coalesce(f.n, 0), 'since', f.since, 'last_sign_in', u.last_sign_in_at)
      ORDER BY (m.role = 'owner') DESC, u.email)
    FROM public.tenant_members m
    JOIN auth.users u ON u.id = m.user_id
    LEFT JOIN LATERAL (SELECT count(*) AS n, min(created_at) AS since FROM auth.mfa_factors x
      WHERE x.user_id = m.user_id AND x.status = 'verified') f ON true
    WHERE m.tenant_id = p_tenant), '[]'::jsonb);
END $$;

-- Turn the company rule on or off. Turning it on needs the person doing it to have two-factor already,
-- so the rule is never switched on by someone who has not tried it.
CREATE OR REPLACE FUNCTION public.security_set_mfa_everyone(p_tenant uuid, p_on boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := public.security_member_role(p_tenant);
BEGIN
  IF v_role NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change this'; END IF;
  IF p_on AND NOT EXISTS (SELECT 1 FROM auth.mfa_factors f WHERE f.user_id = auth.uid() AND f.status = 'verified') THEN
    RAISE EXCEPTION 'Set up two-factor for yourself first, then you can ask everyone to use it';
  END IF;
  INSERT INTO access.policy (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  UPDATE access.policy SET mfa_everyone = coalesce(p_on, false), updated_by = auth.uid(), updated_at = now() WHERE tenant_id = p_tenant;
  PERFORM access.log(p_tenant, 'policy_saved', NULL, NULL, jsonb_build_object('mfa_everyone', coalesce(p_on, false)));
END $$;

-- Someone lost their phone: remove their factors so they can sign in with the password and set it up again.
-- Admins can reset members and admins; only an owner can reset another owner. Nobody resets themselves here
-- (they can remove their own factor from the Security page while signed in with it).
CREATE OR REPLACE FUNCTION public.security_reset_member_mfa(p_tenant uuid, p_user uuid) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := public.security_member_role(p_tenant); v_target text; v_n int;
BEGIN
  IF v_role NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can reset two-factor'; END IF;
  IF coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2'
     AND EXISTS (SELECT 1 FROM auth.mfa_factors f WHERE f.user_id = auth.uid() AND f.status = 'verified') THEN
    RAISE EXCEPTION 'Sign in with your code first';
  END IF;
  IF p_user = auth.uid() THEN RAISE EXCEPTION 'Use Remove on your own code instead'; END IF;
  SELECT role INTO v_target FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user;
  IF v_target IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_target = 'owner' AND v_role <> 'owner' THEN RAISE EXCEPTION 'Only an owner can reset another owner'; END IF;
  DELETE FROM auth.mfa_factors WHERE user_id = p_user;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  PERFORM access.log(p_tenant, 'mfa_reset', NULL, p_user, jsonb_build_object('factors', v_n));
  RETURN v_n;
END $$;

REVOKE ALL ON FUNCTION public.security_member_role(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.security_status(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.security_mfa_ok(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.security_members(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.security_set_mfa_everyone(uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.security_reset_member_mfa(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.security_status(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.security_mfa_ok(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.security_members(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.security_set_mfa_everyone(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.security_reset_member_mfa(uuid, uuid) TO authenticated;

-- 2. Seller verification -------------------------------------------------------------------------

ALTER TABLE market.sellers
  ADD COLUMN IF NOT EXISTS kyc_status text NOT NULL DEFAULT 'unverified',
  ADD COLUMN IF NOT EXISTS kyc_note text,
  ADD COLUMN IF NOT EXISTS kyc_submitted_at timestamptz,
  ADD COLUMN IF NOT EXISTS kyc_reviewed_at timestamptz,
  ADD COLUMN IF NOT EXISTS kyc_reviewed_by uuid;
DO $$ BEGIN
  ALTER TABLE market.sellers ADD CONSTRAINT sellers_kyc_status_check CHECK (kyc_status IN ('unverified', 'pending', 'verified', 'rejected'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  ALTER TABLE market.sellers ADD CONSTRAINT sellers_kyc_note_check CHECK (char_length(kyc_note) <= 2000);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS market.seller_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  seller_id uuid NOT NULL REFERENCES market.sellers(id) ON DELETE CASCADE,
  kind text NOT NULL DEFAULT 'other' CHECK (kind IN ('registration', 'id', 'address', 'bank', 'tax', 'other')),
  file_path text NOT NULL CHECK (char_length(file_path) <= 500),
  file_name text NOT NULL CHECK (char_length(file_name) <= 255),
  size_bytes bigint,
  uploaded_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS seller_documents_seller ON market.seller_documents (seller_id);
ALTER TABLE market.seller_documents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON market.seller_documents FROM PUBLIC, anon;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('seller-kyc', 'seller-kyc', false, 20971520,
        ARRAY['application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'image/heic'])
ON CONFLICT (id) DO NOTHING;

-- Files live under <company id>/<seller id>/...; members of that company add and read them
DROP POLICY IF EXISTS seller_kyc_insert ON storage.objects;
CREATE POLICY seller_kyc_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'seller-kyc' AND (storage.foldername(name))[1] IN
    (SELECT m.tenant_id::text FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid()) AND m.role <> 'viewer'));
DROP POLICY IF EXISTS seller_kyc_select ON storage.objects;
CREATE POLICY seller_kyc_select ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'seller-kyc' AND (storage.foldername(name))[1] IN
    (SELECT m.tenant_id::text FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS seller_kyc_delete ON storage.objects;
CREATE POLICY seller_kyc_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'seller-kyc' AND (storage.foldername(name))[1] IN
    (SELECT m.tenant_id::text FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid()) AND m.role <> 'viewer'));

CREATE OR REPLACE FUNCTION market.seller_kyc(p_tenant uuid, p_seller uuid) RETURNS json
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE result json;
BEGIN
  PERFORM market.require_reader(p_tenant);
  SELECT json_build_object('id', s.id, 'name', s.name, 'kyc_status', s.kyc_status, 'kyc_note', s.kyc_note,
    'kyc_submitted_at', s.kyc_submitted_at, 'kyc_reviewed_at', s.kyc_reviewed_at,
    'reviewer', (SELECT u.email FROM auth.users u WHERE u.id = s.kyc_reviewed_by),
    'documents', coalesce((SELECT json_agg(json_build_object('id', d.id, 'kind', d.kind, 'file_path', d.file_path, 'file_name', d.file_name,
        'size_bytes', d.size_bytes, 'created_at', d.created_at) ORDER BY d.created_at DESC)
      FROM market.seller_documents d WHERE d.seller_id = s.id), '[]'::json))
  INTO result FROM market.sellers s WHERE s.id = p_seller AND s.tenant_id = p_tenant;
  IF result IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION market.add_seller_document(p_tenant uuid, p_seller uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid; v_path text := btrim(coalesce(p_data ->> 'file_path', '')); v_kind text := coalesce(nullif(p_data ->> 'kind', ''), 'other');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM market.sellers WHERE id = p_seller AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_path NOT LIKE p_tenant::text || '/' || p_seller::text || '/%' THEN RAISE EXCEPTION 'Upload the file again'; END IF;
  IF v_kind NOT IN ('registration', 'id', 'address', 'bank', 'tax', 'other') THEN RAISE EXCEPTION 'Choose what the document is'; END IF;
  INSERT INTO market.seller_documents (tenant_id, seller_id, kind, file_path, file_name, size_bytes, uploaded_by)
  VALUES (p_tenant, p_seller, v_kind, v_path, left(coalesce(nullif(btrim(p_data ->> 'file_name'), ''), 'Document'), 255),
    nullif(p_data ->> 'size_bytes', '')::bigint, auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION market.remove_seller_document(p_tenant uuid, p_document uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_path text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM market.seller_documents WHERE id = p_document AND tenant_id = p_tenant RETURNING file_path INTO v_path;
  IF v_path IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN v_path;
END $$;

-- Anyone who can edit can send a seller for review; only owners and admins verify or reject.
CREATE OR REPLACE FUNCTION market.set_seller_kyc(p_tenant uuid, p_seller uuid, p_status text, p_note text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_note text := nullif(left(btrim(coalesce(p_note, '')), 2000), '');
BEGIN
  IF p_status IN ('verified', 'rejected', 'unverified') THEN PERFORM accounting.require_manager(p_tenant);
  ELSIF p_status = 'pending' THEN PERFORM accounting.require_member(p_tenant);
  ELSE RAISE EXCEPTION 'Choose a verification status'; END IF;
  IF p_status = 'pending' AND NOT EXISTS (SELECT 1 FROM market.seller_documents WHERE seller_id = p_seller AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Add at least one document before sending for review';
  END IF;
  IF p_status = 'rejected' AND v_note IS NULL THEN RAISE EXCEPTION 'Say why, so the seller knows what to fix'; END IF;
  UPDATE market.sellers SET kyc_status = p_status, kyc_note = coalesce(v_note, CASE WHEN p_status = 'pending' THEN kyc_note END),
    kyc_submitted_at = CASE WHEN p_status = 'pending' THEN now() ELSE kyc_submitted_at END,
    kyc_reviewed_at = CASE WHEN p_status IN ('verified', 'rejected') THEN now() ELSE kyc_reviewed_at END,
    kyc_reviewed_by = CASE WHEN p_status IN ('verified', 'rejected') THEN auth.uid() ELSE kyc_reviewed_by END,
    updated_at = now()
  WHERE id = p_seller AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

REVOKE ALL ON FUNCTION market.seller_kyc(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION market.add_seller_document(uuid, uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION market.remove_seller_document(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION market.set_seller_kyc(uuid, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION market.seller_kyc(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION market.add_seller_document(uuid, uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION market.remove_seller_document(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION market.set_seller_kyc(uuid, uuid, text, text) TO authenticated;

-- Seller list: same as before plus the verification fields
CREATE OR REPLACE FUNCTION market.seller_data(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  st market.settings := market.settings_for(p_tenant);
  result JSON;
BEGIN
  PERFORM market.require_reader(p_tenant);
  SELECT json_build_object(
    'currency', accounting.base_currency(p_tenant),
    'default_fee_pct', st.default_fee_pct,
    'payout_account_id', st.payout_account_id,
    'sellers', coalesce((SELECT json_agg(x ORDER BY x.status = 'removed', x.name) FROM (
      SELECT sl.id, sl.name, sl.contact_name, sl.email, sl.phone, sl.status, sl.details_done, sl.agreement_signed, sl.payout_ready,
        sl.fee_pct, sl.payout_method, sl.payout_note, sl.notes, sl.activated_at, sl.created_at,
        sl.kyc_status, sl.kyc_note, sl.kyc_reviewed_at,
        (SELECT count(*) FROM market.seller_documents d WHERE d.seller_id = sl.id) AS documents,
        (SELECT count(*) FROM market.listings l WHERE l.seller_id = sl.id AND l.status = 'live') AS live_listings,
        (SELECT count(*) FROM market.listings l WHERE l.seller_id = sl.id) AS listings,
        (SELECT coalesce(sum(ol.amount), 0) FROM market.order_lines ol JOIN market.orders o ON o.id = ol.order_id
          WHERE ol.seller_id = sl.id AND o.status = 'paid') AS gmv,
        (SELECT coalesce(sum(ol.fee), 0) FROM market.order_lines ol JOIN market.orders o ON o.id = ol.order_id
          WHERE ol.seller_id = sl.id AND o.status = 'paid') AS fees,
        (SELECT coalesce(sum(ol.seller_net), 0) FROM market.order_lines ol JOIN market.orders o ON o.id = ol.order_id
          WHERE ol.seller_id = sl.id AND o.status = 'paid' AND ol.payout_id IS NULL) AS balance,
        (SELECT coalesce(sum(po.net), 0) FROM market.payouts po WHERE po.seller_id = sl.id AND po.status = 'billed') AS paid_out
      FROM market.sellers sl WHERE sl.tenant_id = p_tenant) x), '[]'::json),
    'listings', coalesce((SELECT json_agg(json_build_object('id', l.id, 'seller_id', l.seller_id, 'seller', sl.name, 'title', l.title, 'sku', l.sku,
        'price', l.price, 'stock', l.stock, 'status', l.status, 'seller_status', sl.status) ORDER BY sl.name, l.title)
      FROM market.listings l JOIN market.sellers sl ON sl.id = l.seller_id WHERE l.tenant_id = p_tenant), '[]'::json),
    'orders', coalesce((SELECT json_agg(x ORDER BY x.order_date DESC, x.number DESC) FROM (
      SELECT o.id, o.number, o.buyer_name, o.buyer_email, o.order_date, o.status, o.total, o.currency, o.note, o.refunded_at,
        (SELECT coalesce(sum(fee), 0) FROM market.order_lines WHERE order_id = o.id) AS fees,
        (SELECT bool_or(payout_id IS NOT NULL) FROM market.order_lines WHERE order_id = o.id) AS paid_out,
        (SELECT json_agg(json_build_object('seller_id', g.seller_id, 'seller', g.seller, 'amount', g.amount, 'fee', g.fee, 'net', g.net,
            'lines', g.lines, 'paid_out', g.paid_out) ORDER BY g.seller)
          FROM (SELECT ol.seller_id, sl.name AS seller, sum(ol.amount) AS amount, sum(ol.fee) AS fee, sum(ol.seller_net) AS net,
              bool_and(ol.payout_id IS NOT NULL) AS paid_out,
              json_agg(json_build_object('description', ol.description, 'quantity', ol.quantity, 'unit_price', ol.unit_price, 'amount', ol.amount)) AS lines
            FROM market.order_lines ol JOIN market.sellers sl ON sl.id = ol.seller_id WHERE ol.order_id = o.id GROUP BY ol.seller_id, sl.name) g) AS split
      FROM market.orders o WHERE o.tenant_id = p_tenant ORDER BY o.order_date DESC LIMIT 500) x), '[]'::json),
    'payouts', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT po.id, po.number, po.seller_id, sl.name AS seller, po.run_date, po.period_end, po.gross, po.fees, po.net, po.currency, po.status,
        po.bill_id, b.bill_number, b.status AS bill_status, po.created_at
      FROM market.payouts po JOIN market.sellers sl ON sl.id = po.seller_id LEFT JOIN accounting.bills b ON b.id = po.bill_id
      WHERE po.tenant_id = p_tenant ORDER BY po.created_at DESC LIMIT 300) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$function$;

-- Payouts: unchanged, except a seller who is not verified is skipped (and named in the result)
CREATE OR REPLACE FUNCTION market.run_payouts(p_tenant uuid, p_until date)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  st market.settings := market.settings_for(p_tenant);
  v_until DATE := coalesce(p_until, current_date);
  home TEXT := accounting.base_currency(p_tenant);
  r RECORD;
  v_vendor UUID;
  v_payout UUID;
  v_number TEXT;
  v_bill UUID;
  made INT := 0;
  total NUMERIC := 0;
  v_held JSON;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM market.require_expense_account(p_tenant, st.payout_account_id, 'seller payouts');
  SELECT coalesce(json_agg(json_build_object('seller_id', h.id, 'name', h.name, 'kyc_status', h.kyc_status, 'net', h.net) ORDER BY h.name), '[]'::json)
  INTO v_held FROM (
    SELECT sl.id, sl.name, sl.kyc_status, sum(ol.seller_net) AS net
    FROM market.order_lines ol
    JOIN market.orders o ON o.id = ol.order_id AND o.status = 'paid' AND o.order_date <= v_until
    JOIN market.sellers sl ON sl.id = ol.seller_id
    WHERE ol.tenant_id = p_tenant AND ol.payout_id IS NULL AND sl.kyc_status <> 'verified'
    GROUP BY sl.id HAVING sum(ol.seller_net) > 0) h;
  FOR r IN
    SELECT sl.id, sl.name, sl.email, sl.phone, sl.vendor_id, sl.payout_note, sum(ol.amount) AS gross, sum(ol.fee) AS fees, sum(ol.seller_net) AS net
    FROM market.order_lines ol
    JOIN market.orders o ON o.id = ol.order_id AND o.status = 'paid' AND o.order_date <= v_until
    JOIN market.sellers sl ON sl.id = ol.seller_id
    WHERE ol.tenant_id = p_tenant AND ol.payout_id IS NULL AND sl.kyc_status = 'verified'
    GROUP BY sl.id
    HAVING sum(ol.seller_net) > 0
    ORDER BY sl.name
  LOOP
    v_vendor := r.vendor_id;
    IF v_vendor IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor) THEN
      v_vendor := market.vendor_for(p_tenant, r.name, r.email, r.phone);
      UPDATE market.sellers SET vendor_id = v_vendor WHERE id = r.id;
    END IF;
    v_number := market.next_number(p_tenant, 'payouts', 'SP-');
    INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, due_date, currency, exchange_rate, line_items, amount, notes)
    VALUES (p_tenant, v_vendor, v_number, current_date, current_date + 7, home, 1,
      jsonb_build_array(jsonb_build_object('description',
        'Marketplace payout ' || v_number || ': sales ' || to_char(r.gross, 'FM999,999,990.00') || ' less fees ' || to_char(r.fees, 'FM999,999,990.00'),
        'account_id', st.payout_account_id, 'amount', r.net)),
      r.net, 'Seller payout ' || v_number || coalesce('. Pay to: ' || r.payout_note, ''))
    RETURNING id INTO v_bill;
    INSERT INTO market.payouts (tenant_id, seller_id, number, period_end, gross, fees, net, currency, bill_id, created_by)
    VALUES (p_tenant, r.id, v_number, v_until, r.gross, r.fees, r.net, home, v_bill, auth.uid())
    RETURNING id INTO v_payout;
    UPDATE market.order_lines ol SET payout_id = v_payout
    FROM market.orders o
    WHERE o.id = ol.order_id AND o.status = 'paid' AND o.order_date <= v_until AND ol.seller_id = r.id AND ol.payout_id IS NULL;
    made := made + 1;
    total := total + r.net;
  END LOOP;
  RETURN json_build_object('payouts', made, 'total', total, 'held', v_held);
END;
$function$;

-- 3. Supplier emissions survey -------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS grc.supplier_emission_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_id uuid NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  contact_email text CHECK (char_length(contact_email) <= 254),
  period_from date NOT NULL,
  period_to date NOT NULL,
  token text NOT NULL UNIQUE,
  status text NOT NULL DEFAULT 'sent' CHECK (status IN ('sent', 'submitted', 'accepted', 'rejected', 'cancelled')),
  message text CHECK (char_length(message) <= 2000),
  scope1_t numeric CHECK (scope1_t >= 0),
  scope2_t numeric CHECK (scope2_t >= 0),
  scope3_t numeric CHECK (scope3_t >= 0),
  method text CHECK (method IN ('supplier_specific', 'hybrid', 'average_data', 'spend_based', 'other')),
  share_pct numeric CHECK (share_pct > 0 AND share_pct <= 100),
  evidence_url text CHECK (char_length(evidence_url) <= 500),
  evidence_note text CHECK (char_length(evidence_note) <= 2000),
  respondent text CHECK (char_length(respondent) <= 160),
  submitted_at timestamptz,
  review_note text CHECK (char_length(review_note) <= 2000),
  reviewed_by uuid,
  reviewed_at timestamptz,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (period_to >= period_from)
);
CREATE INDEX IF NOT EXISTS supplier_emission_requests_tenant ON grc.supplier_emission_requests (tenant_id, vendor_id);
ALTER TABLE grc.supplier_emission_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON grc.supplier_emission_requests FROM PUBLIC, anon;

-- What we count: the answer's total (tCO2e attributable to us) spread evenly over the months of its period.
-- If the supplier gave whole-company figures with a share, only our share counts.
CREATE OR REPLACE FUNCTION grc.supplier_answer_kg(r grc.supplier_emission_requests) RETURNS numeric
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT (coalesce(r.scope1_t, 0) + coalesce(r.scope2_t, 0) + coalesce(r.scope3_t, 0)) * 1000 * coalesce(r.share_pct, 100) / 100;
$$;

-- Emissions: as before, but a supplier with a submitted or accepted answer over a period has its bills in that
-- period taken out of the spend estimate, and its answer counted instead (Scope 3, source 'supplier').
CREATE OR REPLACE FUNCTION grc.emissions(p_tenant uuid, p_from date, p_to date)
 RETURNS TABLE(month date, scope smallint, source text, factor_id uuid, kg numeric)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
  WITH ans AS (
    SELECT r.vendor_id, r.period_from, r.period_to, grc.supplier_answer_kg(r) AS kg,
      (extract(year FROM age(date_trunc('month', r.period_to), date_trunc('month', r.period_from))) * 12
        + extract(month FROM age(date_trunc('month', r.period_to), date_trunc('month', r.period_from))) + 1)::int AS months
    FROM grc.supplier_emission_requests r
    WHERE r.tenant_id = p_tenant AND r.status IN ('submitted', 'accepted')
      AND r.period_from <= p_to AND r.period_to >= p_from
  )
  SELECT date_trunc('month', a.month)::date, f.scope, 'activity'::text, f.id, sum(a.quantity * f.kg_per_unit)
  FROM grc.carbon_activity a JOIN grc.carbon_factors f ON f.id = a.factor_id
  WHERE a.tenant_id = p_tenant AND a.month BETWEEN date_trunc('month', p_from)::date AND p_to
  GROUP BY 1, 2, 4
  UNION ALL
  SELECT date_trunc('month', s.day)::date, f.scope, 'spend', f.id, sum(s.kg)
  FROM grc.spend_lines(p_tenant, p_from, p_to) s JOIN grc.carbon_factors f ON f.id = s.factor_id
  WHERE NOT s.excluded
    AND NOT EXISTS (SELECT 1 FROM ans WHERE ans.vendor_id = s.vendor_id AND s.day BETWEEN ans.period_from AND ans.period_to)
  GROUP BY 1, 2, 4
  UNION ALL
  SELECT m::date, 3::smallint, 'supplier', NULL::uuid, sum(ans.kg / ans.months)
  FROM ans CROSS JOIN LATERAL generate_series(date_trunc('month', ans.period_from), date_trunc('month', ans.period_to), interval '1 month') m
  WHERE m::date BETWEEN date_trunc('month', p_from)::date AND p_to
  GROUP BY 1;
$function$;

CREATE OR REPLACE FUNCTION grc.emission_requests(p_tenant uuid) RETURNS json
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM grc.must_read(p_tenant);
  RETURN json_build_object(
    'requests', coalesce((SELECT json_agg(json_build_object('id', r.id, 'vendor_id', r.vendor_id, 'vendor', v.name, 'contact_email', r.contact_email,
        'period_from', r.period_from, 'period_to', r.period_to, 'token', r.token, 'status', r.status, 'message', r.message,
        'scope1_t', r.scope1_t, 'scope2_t', r.scope2_t, 'scope3_t', r.scope3_t, 'method', r.method, 'share_pct', r.share_pct,
        'evidence_url', r.evidence_url, 'evidence_note', r.evidence_note, 'respondent', r.respondent, 'submitted_at', r.submitted_at,
        'review_note', r.review_note, 'reviewed_at', r.reviewed_at, 'created_at', r.created_at,
        'counted_kg', CASE WHEN r.status IN ('submitted', 'accepted') THEN grc.supplier_answer_kg(r) END,
        'spend_kg', (SELECT coalesce(sum(s.kg), 0) FROM grc.spend_lines(p_tenant, r.period_from, r.period_to) s
          WHERE s.vendor_id = r.vendor_id AND NOT s.excluded))
      ORDER BY r.created_at DESC)
      FROM grc.supplier_emission_requests r JOIN accounting.vendors v ON v.id = r.vendor_id WHERE r.tenant_id = p_tenant), '[]'::json),
    'vendors', coalesce((SELECT json_agg(json_build_object('id', v.id, 'name', v.name, 'email', v.email) ORDER BY v.name)
      FROM accounting.vendors v WHERE v.tenant_id = p_tenant), '[]'::json));
END $$;

CREATE OR REPLACE FUNCTION grc.save_emission_request(p_tenant uuid, p_data jsonb) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid; v_token text; v_from date := nullif(p_data ->> 'period_from', '')::date; v_to date := nullif(p_data ->> 'period_to', '')::date;
  v_vendor uuid := nullif(p_data ->> 'vendor_id', '')::uuid; v_email text := nullif(lower(btrim(coalesce(p_data ->> 'contact_email', ''))), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_vendor IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a supplier'; END IF;
  IF v_from IS NULL OR v_to IS NULL OR v_to < v_from THEN RAISE EXCEPTION 'Choose the period the figures should cover'; END IF;
  IF v_to - v_from > 731 THEN RAISE EXCEPTION 'Keep the period to two years or less'; END IF;
  IF v_email IS NOT NULL AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  v_token := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  INSERT INTO grc.supplier_emission_requests (tenant_id, vendor_id, contact_email, period_from, period_to, token, message, created_by)
  VALUES (p_tenant, v_vendor, v_email, v_from, v_to, v_token, nullif(left(btrim(coalesce(p_data ->> 'message', '')), 2000), ''), auth.uid())
  RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id, 'token', v_token);
END $$;

-- accept / reject a supplier's answer, cancel a request, or reopen it so the supplier can change it
CREATE OR REPLACE FUNCTION grc.review_emission_request(p_tenant uuid, p_id uuid, p_status text, p_note text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_now text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT status INTO v_now FROM grc.supplier_emission_requests WHERE id = p_id AND tenant_id = p_tenant;
  IF v_now IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_status IN ('accepted', 'rejected') AND v_now NOT IN ('submitted', 'accepted', 'rejected') THEN RAISE EXCEPTION 'The supplier hasn''t answered yet'; END IF;
  IF p_status = 'rejected' AND btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Say why, so the supplier knows what to fix'; END IF;
  IF p_status NOT IN ('accepted', 'rejected', 'cancelled', 'sent') THEN RAISE EXCEPTION 'Choose what to do'; END IF;
  UPDATE grc.supplier_emission_requests SET status = p_status, review_note = nullif(left(btrim(coalesce(p_note, '')), 2000), ''),
    reviewed_by = auth.uid(), reviewed_at = now(), updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
END $$;

REVOKE ALL ON FUNCTION grc.supplier_answer_kg(grc.supplier_emission_requests) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION grc.emission_requests(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION grc.save_emission_request(uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION grc.review_emission_request(uuid, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION grc.supplier_answer_kg(grc.supplier_emission_requests) TO authenticated;
GRANT EXECUTE ON FUNCTION grc.emission_requests(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION grc.save_emission_request(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION grc.review_emission_request(uuid, uuid, text, text) TO authenticated;

-- Public link: no account. The token is the key and shows only this one request.
CREATE OR REPLACE FUNCTION public.emissions_survey(p_token text) RETURNS json
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE result json;
BEGIN
  IF p_token IS NULL OR length(p_token) < 32 THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  SELECT json_build_object('company', t.name, 'supplier', v.name, 'period_from', r.period_from, 'period_to', r.period_to,
    'message', r.message, 'status', r.status, 'open', r.status IN ('sent', 'submitted', 'rejected'),
    'review_note', CASE WHEN r.status = 'rejected' THEN r.review_note END,
    'answer', CASE WHEN r.submitted_at IS NOT NULL THEN json_build_object('scope1_t', r.scope1_t, 'scope2_t', r.scope2_t, 'scope3_t', r.scope3_t,
      'method', r.method, 'share_pct', r.share_pct, 'evidence_url', r.evidence_url, 'evidence_note', r.evidence_note,
      'respondent', r.respondent, 'submitted_at', r.submitted_at) END)
  INTO result
  FROM grc.supplier_emission_requests r JOIN public.tenants t ON t.id = r.tenant_id JOIN accounting.vendors v ON v.id = r.vendor_id
  WHERE r.token = p_token AND r.status <> 'cancelled';
  IF result IS NULL THEN RAISE EXCEPTION 'This link isn''t valid any more. Ask the company for a new one.'; END IF;
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION public.emissions_survey_submit(p_token text, p_data jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r grc.supplier_emission_requests; v_s1 numeric; v_s2 numeric; v_s3 numeric; v_share numeric; v_method text; v_url text;
BEGIN
  SELECT * INTO r FROM grc.supplier_emission_requests WHERE token = p_token AND p_token IS NOT NULL AND length(p_token) >= 32;
  IF r.id IS NULL OR r.status = 'cancelled' THEN RAISE EXCEPTION 'This link isn''t valid any more. Ask the company for a new one.'; END IF;
  IF r.status = 'accepted' THEN RAISE EXCEPTION 'Your answer has already been accepted. Ask the company if something needs to change.'; END IF;
  BEGIN
    v_s1 := nullif(p_data ->> 'scope1_t', '')::numeric; v_s2 := nullif(p_data ->> 'scope2_t', '')::numeric;
    v_s3 := nullif(p_data ->> 'scope3_t', '')::numeric; v_share := nullif(p_data ->> 'share_pct', '')::numeric;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter the figures as numbers'; END;
  IF coalesce(v_s1, 0) < 0 OR coalesce(v_s2, 0) < 0 OR coalesce(v_s3, 0) < 0 THEN RAISE EXCEPTION 'Figures can''t be negative'; END IF;
  IF v_s1 IS NULL AND v_s2 IS NULL AND v_s3 IS NULL THEN RAISE EXCEPTION 'Enter at least one figure'; END IF;
  IF coalesce(v_s1, 0) + coalesce(v_s2, 0) + coalesce(v_s3, 0) > 10000000 THEN RAISE EXCEPTION 'That total looks too large. Enter tonnes, not kilograms'; END IF;
  IF v_share IS NOT NULL AND (v_share <= 0 OR v_share > 100) THEN RAISE EXCEPTION 'The share must be between 0 and 100%%'; END IF;
  v_method := nullif(p_data ->> 'method', '');
  IF v_method IS NULL OR v_method NOT IN ('supplier_specific', 'hybrid', 'average_data', 'spend_based', 'other') THEN RAISE EXCEPTION 'Choose how the figures were worked out'; END IF;
  v_url := nullif(left(btrim(coalesce(p_data ->> 'evidence_url', '')), 500), '');
  IF v_url IS NOT NULL AND v_url !~* '^https?://' THEN RAISE EXCEPTION 'The evidence link should start with https://'; END IF;
  UPDATE grc.supplier_emission_requests SET scope1_t = v_s1, scope2_t = v_s2, scope3_t = v_s3, share_pct = v_share, method = v_method,
    evidence_url = v_url, evidence_note = nullif(left(btrim(coalesce(p_data ->> 'evidence_note', '')), 2000), ''),
    respondent = nullif(left(btrim(coalesce(p_data ->> 'respondent', '')), 160), ''),
    status = 'submitted', submitted_at = now(), updated_at = now()
  WHERE id = r.id;
END $$;

REVOKE ALL ON FUNCTION public.emissions_survey(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.emissions_survey_submit(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.emissions_survey(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.emissions_survey_submit(text, jsonb) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
