-- Billing & invoicing gap: customer self-service portal (competitive gap register item 4,
-- "Customer self-service portal - MEDIUM"). Migration 6401.
--
-- Checked live before writing this (read-only, project tgnlwebvbuppafytztym):
--   - accounting.invoices (customer_id, status, due_date, base_amount, base_settled, currency) and
--     accounting.customers (id, name, email) already exist live, as does accounting.ar_receipts
--     (customer_id, invoice_id, kind, amount, entry_date, reference) for a customer's payment history.
--   - The AP side already has exactly this shape for vendors: accounting.vendor_portal_tokens /
--     vendor_portal_submissions / vendor_portal_messages plus accounting.vendor_portal_* SECURITY
--     DEFINER functions (migration 6341, confirmed live). Nothing equivalent exists for customers:
--     no customer_portal_* table or routine anywhere live, and no customer-facing route in any
--     backend service. accounting.invoice_disputes (customer disputes/chargebacks, also confirmed
--     live) is a separate, already-closed register item and is not touched here.
--   - public.tenant_members has exactly four roles live: owner, admin, accountant, viewer. No role
--     outside that set is referenced anywhere in this migration.
--
-- This migration mirrors 6341's shape on the AR side: a customer never gets a tenant_members row and
-- never signs in through Supabase auth, so a time-limited, hashed access token stands in for a
-- session. There is no customer-submitted-invoice table here (unlike the vendor side, a customer does
-- not submit AR invoices) - only a read view of the customer's own invoices and receipts, plus a
-- message thread per invoice for questions. The token-authed functions are the ONLY way a customer
-- reaches this data; the tables themselves give anon nothing, since every RLS policy below is scoped
-- to `authenticated` tenant members only (owner/admin/accountant/viewer).
--
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Customer access tokens. Only the hash is stored; the raw token is shown once, to the admin who
--    issued it, and handed to the customer outside this system (email, etc).
CREATE TABLE IF NOT EXISTS accounting.customer_portal_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  token_hash TEXT NOT NULL UNIQUE,
  label TEXT CHECK (label IS NULL OR length(label) <= 120),
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL,
  revoked_at TIMESTAMPTZ,
  last_used_at TIMESTAMPTZ,
  CHECK (expires_at > created_at)
);
CREATE INDEX IF NOT EXISTS idx_customer_portal_tokens_tenant ON accounting.customer_portal_tokens (tenant_id);
CREATE INDEX IF NOT EXISTS idx_customer_portal_tokens_customer ON accounting.customer_portal_tokens (customer_id);

-- 2. Messages / notes tied to an invoice, either side of the conversation ("why is this line billed",
--    "can I get a copy of the PO", etc). This is a question thread only -- it never changes the
--    invoice itself; a genuine dispute still goes through accounting.invoice_disputes.
CREATE TABLE IF NOT EXISTS accounting.customer_portal_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  token_id UUID REFERENCES accounting.customer_portal_tokens(id) ON DELETE SET NULL,
  author_type TEXT NOT NULL CHECK (author_type IN ('customer', 'internal')),
  author_id UUID,
  body TEXT NOT NULL CHECK (length(trim(body)) BETWEEN 1 AND 2000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_customer_portal_messages_invoice ON accounting.customer_portal_messages (invoice_id, created_at);
CREATE INDEX IF NOT EXISTS idx_customer_portal_messages_tenant ON accounting.customer_portal_messages (tenant_id);

-- 3. Row level security for the two tables above: tenant members only, same four roles as the rest
--    of accounting (roles from public.tenant_members: owner, admin, accountant, viewer). A customer
--    is never a tenant_members row, so these policies give it nothing; the customer's own access is
--    entirely through the SECURITY DEFINER functions in section 4, which bypass RLS by running as
--    the functions' owner and are reached only through their own, separate grants.
DO $$
DECLARE
  target TEXT;
BEGIN
  FOREACH target IN ARRAY ARRAY['customer_portal_tokens', 'customer_portal_messages'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_view', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR SELECT TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'', ''viewer'')))',
      target || '_view', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_insert', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR INSERT TO authenticated
         WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_insert', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_update', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR UPDATE TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))
         WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_update', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_delete', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR DELETE TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_delete', target);
    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.%I TO authenticated', target);
  END LOOP;
END;
$$;

-- 4. Customer-token-authed functions. Each takes the SHA-256 hex of the customer's raw token (hashed
--    by the node service, never the raw token itself) and does its own lookup; none of them go
--    through the tenant_members policies above. _customer_portal_auth is not granted to anyone and
--    only ever runs inside another SECURITY DEFINER function here, as this function's owner.
CREATE OR REPLACE FUNCTION accounting._customer_portal_auth(p_token_hash TEXT)
RETURNS TABLE (tenant_id UUID, customer_id UUID, token_id UUID)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_row accounting.customer_portal_tokens%ROWTYPE;
BEGIN
  IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'Invalid or expired access link' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_row FROM accounting.customer_portal_tokens t
    WHERE t.token_hash = p_token_hash AND t.revoked_at IS NULL AND t.expires_at > now();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invalid or expired access link' USING ERRCODE = 'P0001';
  END IF;

  UPDATE accounting.customer_portal_tokens SET last_used_at = now() WHERE id = v_row.id;
  RETURN QUERY SELECT v_row.tenant_id, v_row.customer_id, v_row.id;
END;
$$;
REVOKE ALL ON FUNCTION accounting._customer_portal_auth(TEXT) FROM PUBLIC, anon, authenticated;

-- Who the token belongs to, so the portal can show "signed in as <customer>" without a second call.
CREATE OR REPLACE FUNCTION accounting.customer_portal_whoami(p_token_hash TEXT)
RETURNS TABLE (customer_id UUID, customer_name TEXT, tenant_id UUID)
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT a.customer_id, c.name, a.tenant_id
  FROM accounting._customer_portal_auth(p_token_hash) a
  JOIN accounting.customers c ON c.id = a.customer_id;
$$;
REVOKE ALL ON FUNCTION accounting.customer_portal_whoami(TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.customer_portal_whoami(TEXT) TO anon;

-- The customer's own invoices and where they stand. Drafts are internal-only and never shown.
CREATE OR REPLACE FUNCTION accounting.customer_portal_invoices(p_token_hash TEXT)
RETURNS TABLE (id UUID, invoice_number TEXT, invoice_date DATE, due_date DATE, currency TEXT,
  amount NUMERIC, amount_paid NUMERIC, base_amount NUMERIC, base_settled NUMERIC, status TEXT, created_at TIMESTAMP)
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT i.id, i.invoice_number, i.invoice_date, i.due_date, i.currency,
         i.amount, i.amount_paid, i.base_amount, i.base_settled, i.status, i.created_at
  FROM accounting.invoices i, accounting._customer_portal_auth(p_token_hash) a
  WHERE i.tenant_id = a.tenant_id AND i.customer_id = a.customer_id AND i.status <> 'draft'
  ORDER BY i.invoice_date DESC, i.created_at DESC;
$$;
REVOKE ALL ON FUNCTION accounting.customer_portal_invoices(TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.customer_portal_invoices(TEXT) TO anon;

-- The customer's own receipt/payment history, newest first.
CREATE OR REPLACE FUNCTION accounting.customer_portal_receipts(p_token_hash TEXT)
RETURNS TABLE (id UUID, invoice_id UUID, invoice_number TEXT, entry_date DATE, amount NUMERIC, kind TEXT, reference TEXT)
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT r.id, r.invoice_id, i.invoice_number, r.entry_date, r.amount, r.kind, r.reference
  FROM accounting.ar_receipts r
  JOIN accounting.invoices i ON i.id = r.invoice_id
  , accounting._customer_portal_auth(p_token_hash) a
  WHERE r.tenant_id = a.tenant_id AND r.customer_id = a.customer_id AND r.voided_at IS NULL
  ORDER BY r.entry_date DESC, r.created_at DESC;
$$;
REVOKE ALL ON FUNCTION accounting.customer_portal_receipts(TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.customer_portal_receipts(TEXT) TO anon;

-- Messages on one of the customer's own invoices (never another customer's, even by guessing an id).
CREATE OR REPLACE FUNCTION accounting.customer_portal_messages_list(p_token_hash TEXT, p_invoice_id UUID)
RETURNS TABLE (id UUID, author_type TEXT, body TEXT, created_at TIMESTAMPTZ)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  a RECORD;
BEGIN
  SELECT * INTO a FROM accounting._customer_portal_auth(p_token_hash);
  IF NOT EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = p_invoice_id AND i.tenant_id = a.tenant_id AND i.customer_id = a.customer_id) THEN
    RAISE EXCEPTION 'Invoice not found' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY SELECT m.id, m.author_type, m.body, m.created_at
    FROM accounting.customer_portal_messages m WHERE m.invoice_id = p_invoice_id ORDER BY m.created_at;
END;
$$;
REVOKE ALL ON FUNCTION accounting.customer_portal_messages_list(TEXT, UUID) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.customer_portal_messages_list(TEXT, UUID) TO anon;

CREATE OR REPLACE FUNCTION accounting.customer_portal_messages_post(p_token_hash TEXT, p_invoice_id UUID, p_body TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  a RECORD;
  v_id UUID;
BEGIN
  SELECT * INTO a FROM accounting._customer_portal_auth(p_token_hash);
  IF NOT EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = p_invoice_id AND i.tenant_id = a.tenant_id AND i.customer_id = a.customer_id) THEN
    RAISE EXCEPTION 'Invoice not found' USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO accounting.customer_portal_messages (tenant_id, invoice_id, customer_id, token_id, author_type, body)
  VALUES (a.tenant_id, p_invoice_id, a.customer_id, a.token_id, 'customer', p_body)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION accounting.customer_portal_messages_post(TEXT, UUID, TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.customer_portal_messages_post(TEXT, UUID, TEXT) TO anon;
