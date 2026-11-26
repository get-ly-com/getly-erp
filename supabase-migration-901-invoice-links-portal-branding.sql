-- 901: Round 11 follow-ups for the invoice page and the customer portal.
--
-- 1. Invoices take file attachments (migration 883): 'invoice' is appended to core.attachments.record_type, and
--    core.attachment_module / core.attachment_record_tenant learn the invoice branch (module 'accounting', so the
--    same accounting.view / accounting.edit / accounting.delete rules as bills and purchase orders apply).
--    The check constraint is rebuilt from its live list plus 'invoice' (append only, never a fixed list).
-- 2. The customer portal invoice prints on the company's letterhead (migration 870). The letterhead build moves into
--    accounting.document_branding_core(p_tenant) (internal, no grants). accounting.document_branding keeps its exact
--    output (membership check, then the core plus can_edit). marketing.portal_branding(p_session) gives a signed-in
--    portal customer or supplier their company's letterhead, and marketing.portal_invoice now also returns
--    'branding', the buyer's tax number and the signed e-invoice QR when there is one. Everything else in
--    portal_invoice is unchanged.
-- No UPDATE or DELETE statements (pg_safeupdate).

-- 1. Attachments on invoices ---------------------------------------------------------------------------------------

DO $$
DECLARE
  v_def text;
  v_list text[];
BEGIN
  SELECT pg_get_constraintdef(oid) INTO v_def FROM pg_constraint
  WHERE conrelid = 'core.attachments'::regclass AND conname = 'attachments_record_type_check';
  SELECT coalesce(array_agg(m[1] ORDER BY n), '{}') INTO v_list
  FROM regexp_matches(coalesce(v_def, ''), '''([a-z_]+)''', 'g') WITH ORDINALITY AS r(m, n);
  IF NOT ('invoice' = ANY (v_list)) THEN
    v_list := v_list || 'invoice'::text;
    ALTER TABLE core.attachments DROP CONSTRAINT IF EXISTS attachments_record_type_check;
    EXECUTE format('ALTER TABLE core.attachments ADD CONSTRAINT attachments_record_type_check CHECK (record_type = ANY (%L::text[]))', v_list);
  END IF;
END $$;

CREATE OR REPLACE FUNCTION core.attachment_module(p_type text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_type
    WHEN 'customer' THEN 'accounting' WHEN 'vendor' THEN 'accounting' WHEN 'purchase_order' THEN 'accounting'
    WHEN 'bill' THEN 'accounting' WHEN 'invoice' THEN 'accounting'
    WHEN 'deal' THEN 'crm' WHEN 'quote' THEN 'crm' WHEN 'item' THEN 'inventory' END;
$$;

CREATE OR REPLACE FUNCTION core.attachment_record_tenant(p_type text, p_id uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE p_type
    WHEN 'customer' THEN (SELECT tenant_id FROM accounting.customers WHERE id = p_id)
    WHEN 'vendor' THEN (SELECT tenant_id FROM accounting.vendors WHERE id = p_id)
    WHEN 'deal' THEN (SELECT tenant_id FROM crm.deals WHERE id = p_id)
    WHEN 'quote' THEN (SELECT tenant_id FROM crm.quotes WHERE id = p_id)
    WHEN 'purchase_order' THEN (SELECT tenant_id FROM accounting.purchase_orders WHERE id = p_id)
    WHEN 'item' THEN (SELECT tenant_id FROM inventory.items WHERE id = p_id)
    WHEN 'bill' THEN (SELECT tenant_id FROM accounting.bills WHERE id = p_id)
    WHEN 'invoice' THEN (SELECT tenant_id FROM accounting.invoices WHERE id = p_id)
  END;
$$;

REVOKE ALL ON FUNCTION core.attachment_module(text), core.attachment_record_tenant(text, uuid) FROM public, anon, authenticated;

-- 2. Letterhead for the portal ---------------------------------------------------------------------------------------

-- The letterhead without any caller check. Internal only: callers check who is asking first.
CREATE OR REPLACE FUNCTION accounting.document_branding_core(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE b accounting.document_branding; ep record; v_defaults jsonb := accounting.document_option_defaults();
  v_opts jsonb := '{}'::jsonb; k text; v_addr text;
BEGIN
  SELECT * INTO b FROM accounting.document_branding WHERE tenant_id = p_tenant;
  SELECT p.seller_name, p.vat_number, p.seller_id, p.street, p.building, p.district, p.city, p.postal_code
    INTO ep FROM einvoice.profiles p WHERE p.tenant_id = p_tenant ORDER BY p.updated_at DESC NULLS LAST LIMIT 1;
  v_addr := nullif(concat_ws(', ', nullif(btrim(concat_ws(' ', ep.building, ep.street)), ''), ep.district,
    nullif(btrim(concat_ws(' ', ep.city, ep.postal_code)), '')), '');

  FOR k IN SELECT jsonb_object_keys(v_defaults) LOOP
    v_opts := v_opts || jsonb_build_object(k, (v_defaults->k) || coalesce(b.options->k, '{}'::jsonb));
  END LOOP;

  RETURN jsonb_build_object(
    'saved', b.tenant_id IS NOT NULL,
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'legal_name', coalesce(nullif(b.legal_name, ''), nullif(ep.seller_name, ''), (SELECT name FROM public.tenants WHERE id = p_tenant)),
    'address', coalesce(nullif(b.address, ''), v_addr),
    'tax_label', coalesce(b.tax_label, CASE WHEN ep.vat_number IS NOT NULL THEN 'VAT number' ELSE 'Tax number' END),
    'tax_number', coalesce(nullif(b.tax_number, ''), nullif(ep.vat_number, '')),
    'registration_number', coalesce(nullif(b.registration_number, ''), nullif(ep.seller_id, '')),
    'phone', b.phone, 'email', b.email, 'website', b.website,
    'bank_details', b.bank_details, 'payment_terms', b.payment_terms, 'footer_note', b.footer_note,
    'accent_color', coalesce(b.accent_color, '#1f2937'),
    'logo_path', b.logo_path,
    'paper', coalesce(b.paper, 'A4'),
    'options', v_opts,
    'updated_at', b.updated_at);
END $$;

-- Same output as before (migration 870): members only, plus can_edit for owners and admins
CREATE OR REPLACE FUNCTION accounting.document_branding(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN accounting.document_branding_core(p_tenant) || jsonb_build_object('can_edit', v_role IN ('owner', 'admin'));
END $$;

-- What a portal visitor may see of the letterhead: the printed fields, not the settings bookkeeping
CREATE OR REPLACE FUNCTION marketing.portal_branding_for(p_tenant uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT accounting.document_branding_core(p_tenant) - 'saved' - 'updated_at';
$$;

-- The signed-in portal customer's (or supplier's) company letterhead
CREATE OR REPLACE FUNCTION marketing.portal_branding(p_session text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  RETURN marketing.portal_branding_for(me.w_tenant);
END $$;

CREATE OR REPLACE FUNCTION marketing.portal_invoice(p_session text, p_id uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me RECORD;
  i accounting.invoices;
  cu accounting.customers;
  v_einvoice json;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  SELECT * INTO i FROM accounting.invoices
  WHERE id = p_id AND tenant_id = me.w_tenant AND customer_id = me.w_customer AND me.w_kind = 'customer' AND status IN ('sent', 'partial', 'paid');
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  SELECT * INTO cu FROM accounting.customers WHERE id = i.customer_id;
  -- The signed e-invoice QR (same rule as accounting.document_einvoice), so it prints on the portal copy too
  SELECT json_build_object('number', d.number, 'qr', d.qr) INTO v_einvoice FROM einvoice.documents d
   WHERE d.tenant_id = me.w_tenant AND d.source_type = 'invoice' AND d.source_id = i.id
     AND d.status IN ('cleared', 'reported', 'demo') AND d.qr IS NOT NULL
   ORDER BY d.created_at DESC LIMIT 1;
  RETURN json_build_object('id', i.id, 'number', i.invoice_number, 'date', i.invoice_date, 'due', i.due_date, 'status', i.status,
    'description', i.description, 'lines', coalesce(i.line_items, '[]'::jsonb), 'subtotal', coalesce(i.subtotal, i.amount), 'tax', coalesce(i.tax_amount, 0),
    'amount', i.amount, 'paid', i.amount_paid + i.amount_credited, 'balance', i.amount - i.amount_paid - i.amount_credited,
    'currency', coalesce(nullif(i.currency, ''), accounting.base_currency(me.w_tenant)),
    'customer', json_build_object('name', coalesce(cu.name, i.customer_name), 'email', coalesce(cu.email, i.customer_email), 'address', cu.address,
      'tax_number', cu.tax_number),
    'company', marketing.company_name(me.w_tenant),
    'company_address', (SELECT physical_address FROM marketing.settings WHERE tenant_id = me.w_tenant),
    'pay_url', CASE WHEN accounting.online_payments_on(me.w_tenant) AND i.status IN ('sent', 'partial') AND i.amount - i.amount_paid - i.amount_credited > 0
      THEN '/pay/' || accounting.pay_token(me.w_tenant, i.id) END,
    'branding', marketing.portal_branding_for(me.w_tenant),
    'einvoice', v_einvoice);
END;
$function$;

REVOKE ALL ON FUNCTION accounting.document_branding_core(uuid), marketing.portal_branding_for(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.document_branding(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.document_branding(uuid) TO authenticated;
-- Session-token gated like the other portal_* functions
REVOKE ALL ON FUNCTION marketing.portal_branding(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION marketing.portal_branding(text), marketing.portal_invoice(text, uuid) TO anon, authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
