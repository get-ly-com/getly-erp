-- 761: School fee structures per grade + bulk term invoicing with sibling discount + arrears list.
-- Grade = learning.school_classes.name (all sections of "Grade 5" share one structure).
-- Bills go through accounting.issue_invoice_from_lines to each student's fee account
-- (crm.contacts.customer_id, set via learning.school_set_fee_account). Students sharing a
-- fee account are siblings: one family invoice per term, discount on the 2nd child onward.

CREATE TABLE IF NOT EXISTS learning.school_fee_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  grade TEXT NOT NULL,
  name TEXT NOT NULL,
  amount NUMERIC(12,2) NOT NULL CHECK (amount >= 0),
  sibling_discount BOOLEAN NOT NULL DEFAULT true,
  position INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, grade, name)
);

CREATE TABLE IF NOT EXISTS learning.school_fee_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  sibling_pct NUMERIC(5,2) NOT NULL DEFAULT 10 CHECK (sibling_pct BETWEEN 0 AND 100),
  due_days INT NOT NULL DEFAULT 14 CHECK (due_days BETWEEN 0 AND 120),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS learning.school_fee_bills (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  term_id UUID NOT NULL REFERENCES learning.school_terms(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL,
  customer_id UUID NOT NULL,
  invoice_id UUID,
  gross NUMERIC(12,2) NOT NULL, discount NUMERIC(12,2) NOT NULL DEFAULT 0,
  created_by UUID, created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (term_id, contact_id)
);

ALTER TABLE learning.school_fee_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_fee_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_fee_bills ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON learning.school_fee_items, learning.school_fee_settings, learning.school_fee_bills FROM anon, authenticated;

CREATE OR REPLACE FUNCTION learning.school_fees(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  RETURN jsonb_build_object(
    'currency', (SELECT i.currency FROM accounting.invoices i WHERE i.tenant_id = p_tenant ORDER BY i.created_at DESC LIMIT 1),
    'settings', coalesce((SELECT to_jsonb(s) FROM learning.school_fee_settings s WHERE s.tenant_id = p_tenant), jsonb_build_object('sibling_pct', 10, 'due_days', 14)),
    'grades', coalesce((SELECT jsonb_agg(g ORDER BY g) FROM (SELECT DISTINCT name AS g FROM learning.school_classes WHERE tenant_id = p_tenant AND is_active
       UNION SELECT DISTINCT grade FROM learning.school_fee_items WHERE tenant_id = p_tenant) x), '[]'::jsonb),
    'items', coalesce((SELECT jsonb_agg(to_jsonb(f) ORDER BY f.grade, f.position, f.name) FROM learning.school_fee_items f WHERE f.tenant_id = p_tenant), '[]'::jsonb),
    'students', (SELECT count(DISTINCT e.contact_id) FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id AND c.is_active WHERE e.tenant_id = p_tenant),
    'no_account', coalesce((SELECT jsonb_agg(DISTINCT k.name) FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id AND c.is_active
       JOIN crm.contacts k ON k.id = e.contact_id WHERE e.tenant_id = p_tenant AND k.customer_id IS NULL), '[]'::jsonb),
    'terms', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'starts_on', t.starts_on,
        'billed', (SELECT count(*) FROM learning.school_fee_bills b WHERE b.term_id = t.id),
        'total', (SELECT coalesce(sum(b.gross - b.discount), 0) FROM learning.school_fee_bills b WHERE b.term_id = t.id),
        'discount', (SELECT coalesce(sum(b.discount), 0) FROM learning.school_fee_bills b WHERE b.term_id = t.id)) ORDER BY t.starts_on NULLS LAST)
      FROM learning.school_terms t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    -- Arrears: open fee invoices (any school fee account) past their due date
    'arrears', coalesce((SELECT jsonb_agg(a ORDER BY a->>'oldest_due') FROM (
      SELECT jsonb_build_object('customer_id', cu.id, 'account', cu.name,
        'students', (SELECT jsonb_agg(DISTINCT k.name) FROM crm.contacts k WHERE k.tenant_id = p_tenant AND k.customer_id = cu.id
                     AND EXISTS (SELECT 1 FROM learning.school_enrolments e WHERE e.contact_id = k.id)),
        'invoices', count(*), 'due', sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)),
        'oldest_due', min(i.due_date), 'days_overdue', current_date - min(i.due_date)) a
      FROM accounting.invoices i JOIN accounting.customers cu ON cu.id = i.customer_id
      WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date
        AND i.id IN (SELECT invoice_id FROM learning.school_fee_bills WHERE tenant_id = p_tenant
                     UNION SELECT invoice_id FROM learning.school_transport_bills WHERE tenant_id = p_tenant)
      GROUP BY cu.id, cu.name) z), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION learning.school_fee_item_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data ->> 'id', '')::uuid; v_grade TEXT := nullif(btrim(p_data ->> 'grade'), ''); v_name TEXT := nullif(btrim(p_data ->> 'name'), '');
  v_amt NUMERIC := round(nullif(p_data ->> 'amount', '')::numeric, 2);
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF coalesce((p_data ->> 'delete')::boolean, false) THEN
    DELETE FROM learning.school_fee_items WHERE id = v_id AND tenant_id = p_tenant; RETURN v_id;
  END IF;
  IF v_grade IS NULL THEN RAISE EXCEPTION 'Choose the grade'; END IF;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Name the fee'; END IF;
  IF v_amt IS NULL OR v_amt < 0 THEN RAISE EXCEPTION 'Enter the fee amount'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.school_fee_items (tenant_id, grade, name, amount) VALUES (p_tenant, left(v_grade, 80), left(v_name, 120), v_amt)
    ON CONFLICT (tenant_id, grade, name) DO UPDATE SET amount = EXCLUDED.amount RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM learning.school_fee_items WHERE id = v_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE learning.school_fee_items SET grade = left(v_grade, 80), name = left(v_name, 120), amount = v_amt,
    sibling_discount = coalesce(nullif(p_data ->> 'sibling_discount', '')::boolean, true), position = coalesce(nullif(p_data ->> 'position', '')::int, 0)
  WHERE id = v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION learning.school_fee_settings_save(p_tenant UUID, p_sibling_pct NUMERIC, p_due_days INT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF p_sibling_pct IS NULL OR p_sibling_pct < 0 OR p_sibling_pct > 100 THEN RAISE EXCEPTION 'Sibling discount must be between 0 and 100%%'; END IF;
  IF p_due_days IS NULL OR p_due_days < 0 OR p_due_days > 120 THEN RAISE EXCEPTION 'Days to pay must be between 0 and 120'; END IF;
  INSERT INTO learning.school_fee_settings (tenant_id, sibling_pct, due_days) VALUES (p_tenant, p_sibling_pct, p_due_days)
  ON CONFLICT (tenant_id) DO UPDATE SET sibling_pct = EXCLUDED.sibling_pct, due_days = EXCLUDED.due_days, updated_at = now();
END $$;

-- Bill a term: one invoice per family fee account; the eldest-grade child pays full, each further sibling
-- gets sibling_pct off the fees marked for sibling discount. Skips students already billed for the term.
CREATE OR REPLACE FUNCTION learning.school_fee_bill_term(p_tenant UUID, p_term UUID, p_confirm BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t learning.school_terms; v_pct NUMERIC; v_days INT; fam RECORD; kid RECORD; f RECORD; v_lines JSONB; v_rank INT; v_gross NUMERIC; v_disc NUMERIC;
  v_kid_gross NUMERIC; v_kid_disc NUMERIC; inv UUID; n INT := 0; v_total NUMERIC := 0; v_discount NUMERIC := 0; done INT := 0; no_fee INT := 0;
  no_account JSONB := '[]'::jsonb; v_billed JSONB;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM learning.school_terms WHERE id = p_term AND tenant_id = p_tenant;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Choose a term'; END IF;
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the term invoices first'; END IF;
  SELECT coalesce(max(sibling_pct), 10), coalesce(max(due_days), 14) INTO v_pct, v_days FROM learning.school_fee_settings WHERE tenant_id = p_tenant;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'school_fee_bill_term', 0));

  SELECT coalesce(jsonb_agg(DISTINCT k.name), '[]'::jsonb) INTO no_account
  FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id AND c.is_active JOIN crm.contacts k ON k.id = e.contact_id
  WHERE e.tenant_id = p_tenant AND (k.customer_id IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers cu WHERE cu.id = k.customer_id AND cu.is_active));

  FOR fam IN
    SELECT k.customer_id FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id AND c.is_active JOIN crm.contacts k ON k.id = e.contact_id
    JOIN accounting.customers cu ON cu.id = k.customer_id AND cu.is_active WHERE e.tenant_id = p_tenant GROUP BY k.customer_id
  LOOP
    v_lines := '[]'::jsonb; v_rank := 0; v_gross := 0; v_disc := 0; v_billed := '[]'::jsonb;
    FOR kid IN
      SELECT * FROM (
        SELECT DISTINCT ON (k.id) k.id, k.name, c.name AS grade, c.section,
          (SELECT coalesce(sum(fi.amount), 0) FROM learning.school_fee_items fi WHERE fi.tenant_id = p_tenant AND fi.grade = c.name) AS fees
        FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id AND c.is_active JOIN crm.contacts k ON k.id = e.contact_id
        WHERE e.tenant_id = p_tenant AND k.customer_id = fam.customer_id ORDER BY k.id, c.name) s
      ORDER BY s.fees DESC, s.name
    LOOP
      IF EXISTS (SELECT 1 FROM learning.school_fee_bills WHERE term_id = t.id AND contact_id = kid.id) THEN done := done + 1; v_rank := v_rank + 1; CONTINUE; END IF;
      IF kid.fees <= 0 THEN no_fee := no_fee + 1; CONTINUE; END IF;
      v_rank := v_rank + 1; v_kid_gross := 0; v_kid_disc := 0;
      FOR f IN SELECT * FROM learning.school_fee_items WHERE tenant_id = p_tenant AND grade = kid.grade ORDER BY position, name LOOP
        IF f.amount <= 0 THEN CONTINUE; END IF;
        v_lines := v_lines || jsonb_build_array(jsonb_build_object('description', left(t.name || ': ' || f.name || ', ' || kid.name || ' (' || kid.grade || coalesce(' ' || kid.section, '') || ')', 500), 'quantity', 1, 'unit_price', f.amount));
        v_kid_gross := v_kid_gross + f.amount;
        IF v_rank > 1 AND f.sibling_discount AND v_pct > 0 THEN v_kid_disc := v_kid_disc + round(f.amount * v_pct / 100, 2); END IF;
      END LOOP;
      IF v_kid_disc > 0 THEN
        v_lines := v_lines || jsonb_build_array(jsonb_build_object('description', left('Sibling discount ' || trim(to_char(v_pct, 'FM990.##')) || '%: ' || kid.name, 500), 'quantity', 1, 'unit_price', -v_kid_disc));
      END IF;
      v_gross := v_gross + v_kid_gross; v_disc := v_disc + v_kid_disc;
      v_billed := v_billed || jsonb_build_array(jsonb_build_object('id', kid.id, 'gross', v_kid_gross, 'disc', v_kid_disc));
    END LOOP;
    IF jsonb_array_length(v_billed) = 0 THEN CONTINUE; END IF;
    inv := accounting.issue_invoice_from_lines(p_tenant, fam.customer_id, current_date, current_date + v_days, NULL, NULL, NULL, v_lines,
      left('School fees ' || t.name, 500), true);
    INSERT INTO learning.school_fee_bills (tenant_id, term_id, contact_id, customer_id, invoice_id, gross, discount, created_by)
    SELECT p_tenant, t.id, (b ->> 'id')::uuid, fam.customer_id, inv, (b ->> 'gross')::numeric, (b ->> 'disc')::numeric, auth.uid() FROM jsonb_array_elements(v_billed) b;
    n := n + 1; v_total := v_total + v_gross - v_disc; v_discount := v_discount + v_disc;
  END LOOP;
  RETURN jsonb_build_object('term', t.name, 'invoices', n, 'total', v_total, 'sibling_discount', v_discount, 'already_billed', done, 'no_fee', no_fee, 'no_fee_account', no_account);
END $$;

REVOKE ALL ON FUNCTION learning.school_fees(UUID), learning.school_fee_item_save(UUID, JSONB), learning.school_fee_settings_save(UUID, NUMERIC, INT),
  learning.school_fee_bill_term(UUID, UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION learning.school_fees(UUID), learning.school_fee_item_save(UUID, JSONB), learning.school_fee_settings_save(UUID, NUMERIC, INT),
  learning.school_fee_bill_term(UUID, UUID, BOOLEAN) TO authenticated;
