-- 5100: module 19 follow-up (Spend, schema spend).
-- Gap: card transactions post their full amount to the expense account. A UAE company paying AED 105
-- by card, VAT included, books 105 of expense and never reclaims the AED 5 input VAT.
-- Card statements carry no VAT detail, so the reviewer marks the VAT from the receipt:
--   * spend.card_transactions.tax_rate_id (new, optional): the VAT on that charge.
--   * spend.set_card_txn_tax(tenant, txn, tax_rate): sets or clears it on a charge still to review.
--   * Posting (spend.review_card_txn and spend.post_card_txn_by_rule) splits the gross amount into net
--     expense and input VAT (account 2100, as bills use) through spend.card_entry_lines.
-- A charge with no rate posts exactly as before. Refunds (negative amounts) reverse the same way.

ALTER TABLE spend.card_transactions
  ADD COLUMN IF NOT EXISTS tax_rate_id uuid REFERENCES accounting.tax_rates(id) ON DELETE SET NULL;

-- Journal lines for one card charge: net to the expense, VAT to 2100, gross against the card
CREATE OR REPLACE FUNCTION spend.card_entry_lines(p_tenant uuid, p_amount numeric, p_expense uuid, p_card_acct uuid, p_tax_rate uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_rate numeric := 0;
  v_vat numeric := 0;
  v_net numeric;
  v_vat_acct uuid;
  v_lines jsonb;
BEGIN
  IF p_tax_rate IS NOT NULL THEN
    SELECT r.rate INTO v_rate FROM accounting.tax_rates r WHERE r.id = p_tax_rate AND r.tenant_id = p_tenant;
    v_rate := coalesce(v_rate, 0);
  END IF;
  IF v_rate > 0 THEN
    v_vat := round(p_amount - p_amount / (1 + v_rate / 100), 2);
  END IF;
  v_net := p_amount - v_vat;

  v_lines := jsonb_build_array(
    jsonb_build_object('account_id', p_expense, 'debit', greatest(v_net, 0), 'credit', greatest(-v_net, 0)));
  IF v_vat <> 0 THEN
    v_vat_acct := accounting.account_by_code(p_tenant, '2100');
    IF v_vat_acct IS NULL THEN
      RAISE EXCEPTION 'Add a tax account (code 2100) in Accounting before posting VAT on card charges';
    END IF;
    v_lines := v_lines || jsonb_build_object('account_id', v_vat_acct, 'debit', greatest(v_vat, 0), 'credit', greatest(-v_vat, 0));
  END IF;
  RETURN v_lines || jsonb_build_object('account_id', p_card_acct, 'debit', greatest(-p_amount, 0), 'credit', greatest(p_amount, 0));
END;
$function$;

REVOKE ALL ON FUNCTION spend.card_entry_lines(uuid, numeric, uuid, uuid, uuid) FROM PUBLIC, anon, authenticated;

-- Set or clear the VAT on a charge that is still to review
CREATE OR REPLACE FUNCTION spend.set_card_txn_tax(p_tenant uuid, p_txn uuid, p_tax_rate uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  t spend.card_transactions;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  SELECT * INTO t FROM spend.card_transactions WHERE id = p_txn AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;
  IF t.status <> 'open' THEN
    RAISE EXCEPTION 'Unpost this charge before changing its VAT';
  END IF;
  IF p_tax_rate IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM accounting.tax_rates r WHERE r.id = p_tax_rate AND r.tenant_id = p_tenant AND r.is_active) THEN
    RAISE EXCEPTION 'Choose an active tax rate';
  END IF;
  UPDATE spend.card_transactions SET tax_rate_id = p_tax_rate WHERE id = p_txn;
END;
$function$;

REVOKE ALL ON FUNCTION spend.set_card_txn_tax(uuid, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION spend.set_card_txn_tax(uuid, uuid, uuid) TO authenticated;

-- Posting uses the split; the overview returns the rate to the screen
DO $fix$
DECLARE
  fixes text[][] := ARRAY[
    ARRAY['spend.review_card_txn(uuid,uuid,text,uuid,text)',
          E'      jsonb_build_array(\n        jsonb_build_object(''account_id'', v_expense, ''debit'', greatest(v_amt, 0), ''credit'', greatest(-v_amt, 0)),\n        jsonb_build_object(''account_id'', v_card_acct, ''debit'', greatest(-v_amt, 0), ''credit'', greatest(v_amt, 0))\n      ));',
          E'      spend.card_entry_lines(p_tenant, v_amt, v_expense, v_card_acct, t.tax_rate_id));'],
    ARRAY['spend.post_card_txn_by_rule(uuid)',
          E'    jsonb_build_array(\n      jsonb_build_object(''account_id'', v_expense, ''debit'', greatest(t.amount, 0), ''credit'', greatest(-t.amount, 0)),\n      jsonb_build_object(''account_id'', spend.card_account(t.tenant_id, t.card_id), ''debit'', greatest(-t.amount, 0), ''credit'', greatest(t.amount, 0))));',
          E'    spend.card_entry_lines(t.tenant_id, t.amount, v_expense, spend.card_account(t.tenant_id, t.card_id), t.tax_rate_id));'],
    ARRAY['spend.overview(uuid)',
          E'''status'', t.status, ''category_id'', t.category_id, ''note'', t.note,',
          E'''status'', t.status, ''category_id'', t.category_id, ''tax_rate_id'', t.tax_rate_id, ''note'', t.note,']
  ];
  i int;
  def text;
BEGIN
  FOR i IN 1 .. array_length(fixes, 1) LOOP
    def := pg_get_functiondef(fixes[i][1]::regprocedure);
    IF strpos(def, fixes[i][3]) > 0 THEN
      CONTINUE; -- already fixed
    END IF;
    IF (length(def) - length(replace(def, fixes[i][2], ''))) / length(fixes[i][2]) <> 1 THEN
      RAISE EXCEPTION '5100: anchor in % not found exactly once', fixes[i][1];
    END IF;
    EXECUTE replace(def, fixes[i][2], fixes[i][3]);
  END LOOP;
END
$fix$;
