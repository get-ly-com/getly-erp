-- Accounts payable gap: supplier (vendor) self-service portal.
-- Migration 6341.
-- A vendor is external to the tenant: it never gets a public.tenant_members row and never signs in
-- through Supabase auth. A time-limited access token (hashed, never stored raw) stands in for a
-- session. The vendor-token-authed functions below are SECURITY DEFINER and are called with the
-- anon key from accounting-service/supplier-portal.js, which hashes the raw token first; they are
-- the ONLY way a vendor reaches this data; the tables themselves give anon nothing, since every RLS
-- policy below is scoped to `authenticated` tenant members only (owner/admin/accountant/viewer).
-- New: accounting.vendor_portal_tokens, vendor_portal_submissions, vendor_portal_messages, plus the
-- accounting.vendor_portal_* functions and a trigger that stamps who reviewed a submission.
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Vendor access tokens. Only the hash is stored; the raw token is shown once, to the admin who
--    issued it, and handed to the vendor outside this system (email, etc).
CREATE TABLE IF NOT EXISTS accounting.vendor_portal_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  token_hash TEXT NOT NULL UNIQUE,
  label TEXT CHECK (label IS NULL OR length(label) <= 120),
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL,
  revoked_at TIMESTAMPTZ,
  last_used_at TIMESTAMPTZ,
  CHECK (expires_at > created_at)
);
CREATE INDEX IF NOT EXISTS idx_vendor_portal_tokens_tenant ON accounting.vendor_portal_tokens (tenant_id);
CREATE INDEX IF NOT EXISTS idx_vendor_portal_tokens_vendor ON accounting.vendor_portal_tokens (vendor_id);

-- 2. Invoices a vendor submits through the portal. These stay out of accounting.bills (whose
--    status check and posting triggers assume an internally-prepared bill with real account lines)
--    until an accountant/admin maps each line to an account and approves it; approval creates the
--    real bill through the normal POST /bills path. This keeps the vendor-facing surface additive
--    and leaves accounting.bills untouched.
CREATE TABLE IF NOT EXISTS accounting.vendor_portal_submissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  token_id UUID REFERENCES accounting.vendor_portal_tokens(id) ON DELETE SET NULL,
  vendor_ref TEXT CHECK (vendor_ref IS NULL OR length(vendor_ref) <= 60),
  bill_date DATE,
  due_date DATE,
  currency TEXT CHECK (currency IS NULL OR currency ~ '^[A-Z]{3}$'),
  line_items JSONB NOT NULL,
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  notes TEXT CHECK (notes IS NULL OR length(notes) <= 2000),
  status TEXT NOT NULL DEFAULT 'pending_review' CHECK (status IN ('pending_review', 'approved', 'rejected')),
  bill_id UUID REFERENCES accounting.bills(id) ON DELETE SET NULL,
  reviewed_by UUID,
  reviewed_at TIMESTAMPTZ,
  review_note TEXT CHECK (review_note IS NULL OR length(review_note) <= 2000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_vendor_portal_submissions_tenant ON accounting.vendor_portal_submissions (tenant_id, status);
CREATE INDEX IF NOT EXISTS idx_vendor_portal_submissions_vendor ON accounting.vendor_portal_submissions (vendor_id);

-- Stamp who reviewed a submission (and when) the moment it leaves pending_review; keeps the node
-- layer from needing a separate round trip for the current user's id.
CREATE OR REPLACE FUNCTION accounting.vendor_portal_submission_reviewed()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
BEGIN
  IF NEW.status <> 'pending_review' AND NEW.status IS DISTINCT FROM OLD.status THEN
    NEW.reviewed_by := auth.uid();
    NEW.reviewed_at := now();
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS a_mark_reviewed ON accounting.vendor_portal_submissions;
CREATE TRIGGER a_mark_reviewed BEFORE UPDATE ON accounting.vendor_portal_submissions
  FOR EACH ROW EXECUTE FUNCTION accounting.vendor_portal_submission_reviewed();

-- 3. Messages / notes tied to a bill, either side of the conversation.
CREATE TABLE IF NOT EXISTS accounting.vendor_portal_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  bill_id UUID NOT NULL REFERENCES accounting.bills(id) ON DELETE CASCADE,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  token_id UUID REFERENCES accounting.vendor_portal_tokens(id) ON DELETE SET NULL,
  author_type TEXT NOT NULL CHECK (author_type IN ('vendor', 'internal')),
  author_id UUID,
  body TEXT NOT NULL CHECK (length(trim(body)) BETWEEN 1 AND 2000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_vendor_portal_messages_bill ON accounting.vendor_portal_messages (bill_id, created_at);
CREATE INDEX IF NOT EXISTS idx_vendor_portal_messages_tenant ON accounting.vendor_portal_messages (tenant_id);

-- 4. Row level security for the three tables above: tenant members only, same four roles as the
--    rest of accounting (roles from public.tenant_members: owner, admin, accountant, viewer).
--    A vendor is never a tenant_members row, so these policies give it nothing; the vendor's own
--    access is entirely through the SECURITY DEFINER functions in section 5, which bypass RLS by
--    running as the functions' owner and are reached only through their own, separate grants.
DO $$
DECLARE
  target TEXT;
BEGIN
  FOREACH target IN ARRAY ARRAY['vendor_portal_tokens', 'vendor_portal_submissions', 'vendor_portal_messages'] LOOP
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

-- 5. Vendor-token-authed functions. Each takes the SHA-256 hex of the vendor's raw token (hashed by
--    the node service, never the raw token itself) and does its own lookup; none of them go through
--    the tenant_members policies above. _vendor_portal_auth is not granted to anyone and only ever
--    runs inside another SECURITY DEFINER function here, as this function's owner.
CREATE OR REPLACE FUNCTION accounting._vendor_portal_auth(p_token_hash TEXT)
RETURNS TABLE (tenant_id UUID, vendor_id UUID, token_id UUID)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_row accounting.vendor_portal_tokens%ROWTYPE;
BEGIN
  IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'Invalid or expired access link' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_row FROM accounting.vendor_portal_tokens t
    WHERE t.token_hash = p_token_hash AND t.revoked_at IS NULL AND t.expires_at > now();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invalid or expired access link' USING ERRCODE = 'P0001';
  END IF;

  UPDATE accounting.vendor_portal_tokens SET last_used_at = now() WHERE id = v_row.id;
  RETURN QUERY SELECT v_row.tenant_id, v_row.vendor_id, v_row.id;
END;
$$;
REVOKE ALL ON FUNCTION accounting._vendor_portal_auth(TEXT) FROM PUBLIC, anon, authenticated;

-- Who the token belongs to, so the portal can show "signed in as <vendor>" without a second call.
CREATE OR REPLACE FUNCTION accounting.vendor_portal_whoami(p_token_hash TEXT)
RETURNS TABLE (vendor_id UUID, vendor_name TEXT, tenant_id UUID)
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT a.vendor_id, v.name, a.tenant_id
  FROM accounting._vendor_portal_auth(p_token_hash) a
  JOIN accounting.vendors v ON v.id = a.vendor_id;
$$;
REVOKE ALL ON FUNCTION accounting.vendor_portal_whoami(TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.vendor_portal_whoami(TEXT) TO anon;

-- The vendor's own bills and where they stand. Drafts are internal-only and never shown.
CREATE OR REPLACE FUNCTION accounting.vendor_portal_bills(p_token_hash TEXT)
RETURNS TABLE (id UUID, bill_number TEXT, vendor_ref TEXT, bill_date DATE, due_date DATE,
  currency TEXT, amount NUMERIC, amount_paid NUMERIC, status TEXT, created_at TIMESTAMPTZ)
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT b.id, b.bill_number, b.vendor_ref, b.bill_date, b.due_date, b.currency, b.amount, b.amount_paid, b.status, b.created_at
  FROM accounting.bills b, accounting._vendor_portal_auth(p_token_hash) a
  WHERE b.tenant_id = a.tenant_id AND b.vendor_id = a.vendor_id AND b.status <> 'draft'
  ORDER BY b.bill_date DESC, b.created_at DESC;
$$;
REVOKE ALL ON FUNCTION accounting.vendor_portal_bills(TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.vendor_portal_bills(TEXT) TO anon;

-- The vendor's own payment history, newest first.
CREATE OR REPLACE FUNCTION accounting.vendor_portal_payments(p_token_hash TEXT)
RETURNS TABLE (id UUID, bill_id UUID, bill_number TEXT, payment_date DATE, amount NUMERIC, reference TEXT)
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT p.id, p.bill_id, b.bill_number, p.payment_date, p.amount, p.reference
  FROM accounting.payments p
  JOIN accounting.bills b ON b.id = p.bill_id
  , accounting._vendor_portal_auth(p_token_hash) a
  WHERE p.tenant_id = a.tenant_id AND b.vendor_id = a.vendor_id AND p.voided_at IS NULL
  ORDER BY p.payment_date DESC, p.created_at DESC;
$$;
REVOKE ALL ON FUNCTION accounting.vendor_portal_payments(TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.vendor_portal_payments(TEXT) TO anon;

-- A new invoice from the vendor. Lands in vendor_portal_submissions, status pending_review; an
-- accountant/admin maps the lines to accounts and approves it into a real bill (see supplier-portal.js).
CREATE OR REPLACE FUNCTION accounting.vendor_portal_submit_invoice(p_token_hash TEXT, p_vendor_ref TEXT,
  p_bill_date DATE, p_due_date DATE, p_currency TEXT, p_line_items JSONB, p_amount NUMERIC, p_notes TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  a RECORD;
  v_id UUID;
BEGIN
  SELECT * INTO a FROM accounting._vendor_portal_auth(p_token_hash);
  INSERT INTO accounting.vendor_portal_submissions
    (tenant_id, vendor_id, token_id, vendor_ref, bill_date, due_date, currency, line_items, amount, notes)
  VALUES (a.tenant_id, a.vendor_id, a.token_id, p_vendor_ref, p_bill_date, p_due_date, p_currency, p_line_items, p_amount, p_notes)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION accounting.vendor_portal_submit_invoice(TEXT, TEXT, DATE, DATE, TEXT, JSONB, NUMERIC, TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.vendor_portal_submit_invoice(TEXT, TEXT, DATE, DATE, TEXT, JSONB, NUMERIC, TEXT) TO anon;

-- Messages on one of the vendor's own bills (never another vendor's, even by guessing an id).
CREATE OR REPLACE FUNCTION accounting.vendor_portal_messages_list(p_token_hash TEXT, p_bill_id UUID)
RETURNS TABLE (id UUID, author_type TEXT, body TEXT, created_at TIMESTAMPTZ)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  a RECORD;
BEGIN
  SELECT * INTO a FROM accounting._vendor_portal_auth(p_token_hash);
  IF NOT EXISTS (SELECT 1 FROM accounting.bills b WHERE b.id = p_bill_id AND b.tenant_id = a.tenant_id AND b.vendor_id = a.vendor_id) THEN
    RAISE EXCEPTION 'Bill not found' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY SELECT m.id, m.author_type, m.body, m.created_at
    FROM accounting.vendor_portal_messages m WHERE m.bill_id = p_bill_id ORDER BY m.created_at;
END;
$$;
REVOKE ALL ON FUNCTION accounting.vendor_portal_messages_list(TEXT, UUID) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.vendor_portal_messages_list(TEXT, UUID) TO anon;

CREATE OR REPLACE FUNCTION accounting.vendor_portal_messages_post(p_token_hash TEXT, p_bill_id UUID, p_body TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  a RECORD;
  v_id UUID;
BEGIN
  SELECT * INTO a FROM accounting._vendor_portal_auth(p_token_hash);
  IF NOT EXISTS (SELECT 1 FROM accounting.bills b WHERE b.id = p_bill_id AND b.tenant_id = a.tenant_id AND b.vendor_id = a.vendor_id) THEN
    RAISE EXCEPTION 'Bill not found' USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO accounting.vendor_portal_messages (tenant_id, bill_id, vendor_id, token_id, author_type, body)
  VALUES (a.tenant_id, p_bill_id, a.vendor_id, a.token_id, 'vendor', p_body)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION accounting.vendor_portal_messages_post(TEXT, UUID, TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION accounting.vendor_portal_messages_post(TEXT, UUID, TEXT) TO anon;
