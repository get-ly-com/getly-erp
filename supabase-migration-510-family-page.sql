-- 510: Family page (childcare "Parent app")
--   A private, expiring web page per customer (parent): their child's recent register entries
--   (any industry record linked to that customer) and their open invoices with pay links.
--   Works on any phone, no account. Built on the records engine; any pack can use it.
-- Additive only.

CREATE TABLE IF NOT EXISTS commerce.ir_family_links (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  token text NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, customer_id)
);
ALTER TABLE commerce.ir_family_links ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.ir_family_links FROM PUBLIC, anon, authenticated;

-- Staff: create, extend (p_days) or turn off (p_days NULL) a customer's family page
CREATE OR REPLACE FUNCTION commerce.ir_family_share(p_tenant uuid, p_customer uuid, p_days int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l commerce.ir_family_links;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;
  IF p_days IS NULL THEN
    DELETE FROM commerce.ir_family_links WHERE tenant_id = p_tenant AND customer_id = p_customer;
    RETURN jsonb_build_object('token', NULL, 'expires', NULL);
  END IF;
  IF p_days NOT BETWEEN 1 AND 365 THEN RAISE EXCEPTION 'Share for 1 to 365 days'; END IF;
  INSERT INTO commerce.ir_family_links (tenant_id, customer_id, token, expires_at, created_by)
  VALUES (p_tenant, p_customer, encode(extensions.gen_random_bytes(18), 'hex'), now() + make_interval(days => p_days), auth.uid())
  ON CONFLICT (tenant_id, customer_id) DO UPDATE SET expires_at = EXCLUDED.expires_at
  RETURNING * INTO l;
  RETURN jsonb_build_object('token', l.token, 'expires', l.expires_at);
END $$;

CREATE OR REPLACE FUNCTION commerce.ir_family_get(p_tenant uuid, p_customer uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN (SELECT jsonb_build_object('token', token, 'expires', expires_at) FROM commerce.ir_family_links
          WHERE tenant_id = p_tenant AND customer_id = p_customer AND expires_at > now());
END $$;

-- Public: what the family page shows. Only this customer's records and invoices.
CREATE OR REPLACE FUNCTION public.ir_family(p_token text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE l commerce.ir_family_links; who text; company text;
BEGIN
  IF p_token IS NULL OR length(p_token) <> 36 THEN RAISE EXCEPTION 'This link is not valid'; END IF;
  SELECT * INTO l FROM commerce.ir_family_links WHERE token = p_token AND expires_at > now();
  IF l.token IS NULL THEN RAISE EXCEPTION 'This link has expired or is not valid'; END IF;
  SELECT split_part(name, ' ', 1) INTO who FROM accounting.customers WHERE id = l.customer_id;
  SELECT name INTO company FROM public.tenants WHERE id = l.tenant_id;
  RETURN jsonb_build_object('company', company, 'for', who, 'expires', l.expires_at,
    'records', coalesce((SELECT jsonb_agg(x ORDER BY x.created_at DESC) FROM (
        SELECT r.type_code, r.number, r.title, r.status, r.created_at,
               coalesce(t.def->>'name', r.type_code) AS type_name,
               coalesce((SELECT jsonb_agg(jsonb_build_object('label', f->>'label', 'value', r.data->>(f->>'key')))
                          FROM jsonb_array_elements(coalesce(t.def->'fields', '[]')) f
                          WHERE coalesce(r.data->>(f->>'key'), '') <> ''), '[]') AS fields
        FROM commerce.ir_records r
        LEFT JOIN LATERAL (
          SELECT rt AS def FROM accounting.industry_packs ip
          CROSS JOIN LATERAL jsonb_array_elements(coalesce(ip.pack->'record_types', '[]')) rt
          WHERE rt->>'code' = r.type_code
            AND ip.code IN (SELECT code FROM accounting.tenant_packs WHERE tenant_id = r.tenant_id AND kind = 'industry'
                            UNION SELECT code FROM core.tenant_industry WHERE tenant_id = r.tenant_id)
          LIMIT 1) t ON true
        -- only record types a pack marks as safe to show the family ("family": true)
        WHERE r.tenant_id = l.tenant_id AND r.customer_id = l.customer_id AND r.status <> 'cancelled'
          AND coalesce((t.def->>'family')::boolean, false)
        ORDER BY r.created_at DESC LIMIT 60) x), '[]'),
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('number', i.invoice_number, 'date', i.invoice_date, 'due', i.due_date,
        'amount', i.amount, 'balance', i.amount - i.amount_paid - i.amount_credited, 'currency', i.currency, 'status', i.status,
        'pay_token', (SELECT token FROM accounting.payment_links pl WHERE pl.invoice_id = i.id)) ORDER BY i.invoice_date DESC)
      FROM accounting.invoices i WHERE i.tenant_id = l.tenant_id AND i.customer_id = l.customer_id
        AND i.status NOT IN ('draft','void','cancelled') AND i.invoice_date > current_date - 365), '[]'));
END $$;

REVOKE ALL ON FUNCTION commerce.ir_family_share(uuid, uuid, int) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.ir_family_get(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.ir_family(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.ir_family_share(uuid, uuid, int) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.ir_family_get(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.ir_family(text) TO anon, authenticated;

UPDATE accounting.industry_packs SET version = version + 1, updated_at = now(),
  pack = pack || jsonb_build_object('coming', '[]'::jsonb,
    'record_types', (SELECT jsonb_agg(CASE WHEN rt->>'code' = 'attendance' THEN rt || '{"family": true}' ELSE rt END)
                     FROM jsonb_array_elements(pack->'record_types') rt),
    'ready', coalesce(pack->'ready', '[]'::jsonb) || jsonb_build_array('Parent page: a private link for each parent showing the daily register and fees to pay, on any phone'))
WHERE code = 'childcare';

NOTIFY pgrst, 'reload schema';
