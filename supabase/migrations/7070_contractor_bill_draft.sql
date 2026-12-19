-- 7070: contractor bill becomes a DRAFT supplier bill in accounting (never posted).
-- Posting stays a manual step in accounting. If the company has no supplier for the contractor
-- or no expense account, the bill falls back to "to enter" as before.
BEGIN;

ALTER TABLE field.contractor_offers ADD COLUMN IF NOT EXISTS bill_id uuid REFERENCES accounting.bills(id) ON DELETE SET NULL;
ALTER TABLE field.contractor_offers DROP CONSTRAINT IF EXISTS contractor_offers_bill_status_check;
ALTER TABLE field.contractor_offers ADD CONSTRAINT contractor_offers_bill_status_check
  CHECK (bill_status = ANY (ARRAY['none'::text, 'to_enter'::text, 'drafted'::text, 'entered'::text, 'rejected'::text]));

CREATE OR REPLACE FUNCTION field.contractor_bill(p_token text, p_amount numeric, p_reference text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  o field.contractor_offers;
  k text;
  v_vendor uuid;
  v_account uuid;
  v_title text;
  v_bill uuid;
  v_ref text := nullif(left(btrim(coalesce(p_reference, '')), 100), '');
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link is not available'; END IF;
  o := field.offer_for_token(p_token);
  IF o.id IS NULL THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT * INTO o FROM field.contractor_offers WHERE id = o.id FOR UPDATE;
  IF o.status <> 'done' THEN RAISE EXCEPTION 'Finish the job before you send your bill'; END IF;
  IF o.bill_status IN ('entered') THEN RAISE EXCEPTION 'Your bill has already been entered. Contact the office to change it'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount > 10000000 THEN RAISE EXCEPTION 'Enter the bill amount'; END IF;
  SELECT company, vendor_id INTO k, v_vendor FROM field.contractors WHERE id = o.contractor_id;
  SELECT title INTO v_title FROM field.jobs WHERE id = o.job_id;

  UPDATE field.contractor_offers SET bill_amount = round(p_amount, 2), bill_reference = v_ref,
    bill_status = 'to_enter', billed_at = now()
  WHERE id = o.id;

  -- Draft supplier bill: only when the contractor has a supplier record and the company has an expense account
  SELECT id INTO v_account FROM accounting.accounts
    WHERE tenant_id = o.tenant_id AND type = 'expense' AND NOT is_cash AND code NOT IN ('1200', '1590')
    ORDER BY (name ILIKE '%subcontract%' OR name ILIKE '%contract%' OR name ILIKE '%repair%') DESC, code
    LIMIT 1;
  IF v_vendor IS NOT NULL AND v_account IS NOT NULL THEN
    INSERT INTO accounting.bills (tenant_id, vendor_id, bill_number, vendor_ref, bill_date, status, line_items, amount,
      currency, from_portal, notes)
    VALUES (o.tenant_id, v_vendor, 'DRAFT', v_ref, current_date, 'draft',
      jsonb_build_array(jsonb_build_object('description', left('Contractor work: ' || coalesce(v_title, 'job'), 200),
        'account_id', v_account, 'amount', round(p_amount, 2))),
      round(p_amount, 2), accounting.base_currency(o.tenant_id), true,
      left('Draft from contractor bill for ' || coalesce(v_title, 'job') || ' (offer ' || o.id || ')', 500))
    RETURNING id INTO v_bill;
    UPDATE field.contractor_offers SET bill_id = v_bill, bill_status = 'drafted' WHERE id = o.id;
  END IF;

  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT o.tenant_id, m.user_id, left('Contractor bill from ' || k, 200),
    CASE WHEN v_bill IS NOT NULL
      THEN 'Amount ' || round(p_amount, 2)::text || '. A draft supplier bill is waiting. Review it in accounting and post it.'
      ELSE 'Amount ' || round(p_amount, 2)::text || '. Enter it as a supplier bill, then mark it entered on the Contractors page.' END,
    '/dashboard/field/contractors', 'field-contractor-bill:' || o.id || ':' || extract(epoch FROM now())::bigint
  FROM public.tenant_members m WHERE m.tenant_id = o.tenant_id AND m.role IN ('owner', 'admin')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  RETURN field.contractor_by_token(p_token);
END $function$;

COMMIT;
