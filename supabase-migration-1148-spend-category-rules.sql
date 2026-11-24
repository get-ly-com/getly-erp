-- 1148: Card charges categorise themselves. Rules only, no AI.
--  1. Category rules a person sets: "merchant contains X" (optionally on one card, within an amount range) → category,
--     and optionally "post it straight away".
--  2. With no rule, Get-ly suggests the category this company last posted for the same merchant (learned).
-- Suggestions only pre-fill the category; nothing is posted unless a rule says auto-post.

ALTER TABLE spend.card_transactions ADD COLUMN IF NOT EXISTS category_source text CHECK (category_source IN ('rule', 'learned', 'person'));
ALTER TABLE spend.card_transactions ADD COLUMN IF NOT EXISTS category_rule_id uuid;

CREATE TABLE IF NOT EXISTS spend.category_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  match_text text NOT NULL CHECK (length(btrim(match_text)) BETWEEN 2 AND 80),
  card_id uuid REFERENCES spend.cards (id) ON DELETE CASCADE,
  min_amount numeric(14,2),
  max_amount numeric(14,2),
  category_id uuid NOT NULL REFERENCES hr.expense_categories (id) ON DELETE CASCADE,
  auto_post boolean NOT NULL DEFAULT false,
  hits integer NOT NULL DEFAULT 0,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS category_rules_tenant ON spend.category_rules (tenant_id);
ALTER TABLE spend.category_rules ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON spend.category_rules FROM PUBLIC, anon, authenticated;

-- "STARBUCKS #1234 LONDON" → "starbucks london": letters only, so store numbers don't split one merchant
CREATE OR REPLACE FUNCTION spend.merchant_key(p text)
 RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT btrim(regexp_replace(lower(coalesce(p, '')), '[^a-z]+', ' ', 'g')) $$;

-- The rule for one charge: the most specific one wins (a card-only rule, then the longest match text)
CREATE OR REPLACE FUNCTION spend.rule_for(p_tenant uuid, p_card uuid, p_merchant text, p_amount numeric)
 RETURNS spend.category_rules LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT r.* FROM spend.category_rules r
  WHERE r.tenant_id = p_tenant
    AND (r.card_id IS NULL OR r.card_id = p_card)
    AND spend.merchant_key(p_merchant) LIKE '%' || spend.merchant_key(r.match_text) || '%'
    AND (r.min_amount IS NULL OR abs(p_amount) >= r.min_amount)
    AND (r.max_amount IS NULL OR abs(p_amount) <= r.max_amount)
  ORDER BY (r.card_id IS NOT NULL) DESC, length(r.match_text) DESC, r.created_at
  LIMIT 1
$$;

-- Post one charge to the books (same entry as review_card_txn); used by auto-post rules, which can run from
-- the Stripe Issuing webhook where nobody is signed in
CREATE OR REPLACE FUNCTION spend.post_card_txn_by_rule(p_txn uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t spend.card_transactions; v_expense uuid;
BEGIN
  SELECT * INTO t FROM spend.card_transactions WHERE id = p_txn FOR UPDATE;
  IF NOT FOUND OR t.status <> 'open' OR t.claim_id IS NOT NULL OR t.category_id IS NULL THEN RETURN; END IF;
  SELECT coalesce(c.account_id, accounting.account_by_code(t.tenant_id, '6000')) INTO v_expense
    FROM hr.expense_categories c WHERE c.id = t.category_id AND c.tenant_id = t.tenant_id;
  IF v_expense IS NULL THEN RETURN; END IF;
  PERFORM accounting.sync_entry(t.tenant_id, 'spend_card_txn', t.id, spend.open_date(t.tenant_id, t.txn_date), 'Card: ' || t.merchant,
    jsonb_build_array(
      jsonb_build_object('account_id', v_expense, 'debit', greatest(t.amount, 0), 'credit', greatest(-t.amount, 0)),
      jsonb_build_object('account_id', spend.card_account(t.tenant_id, t.card_id), 'debit', greatest(-t.amount, 0), 'credit', greatest(t.amount, 0))));
  UPDATE spend.card_transactions SET status = 'posted' WHERE id = t.id;
END;
$function$;

-- Before a new charge is saved: pick its category from a rule, else from what this merchant was posted to before
CREATE OR REPLACE FUNCTION spend.categorise_new_txn()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r spend.category_rules; v_cat uuid;
BEGIN
  IF NEW.category_id IS NOT NULL OR NEW.status <> 'open' THEN RETURN NEW; END IF;
  r := spend.rule_for(NEW.tenant_id, NEW.card_id, NEW.merchant, NEW.amount);
  IF r.id IS NOT NULL THEN
    NEW.category_id := r.category_id; NEW.category_source := 'rule'; NEW.category_rule_id := r.id;
    UPDATE spend.category_rules SET hits = hits + 1 WHERE id = r.id;
    RETURN NEW;
  END IF;
  SELECT t.category_id INTO v_cat FROM spend.card_transactions t
   WHERE t.tenant_id = NEW.tenant_id AND t.status = 'posted' AND t.category_id IS NOT NULL
     AND spend.merchant_key(t.merchant) = spend.merchant_key(NEW.merchant) AND spend.merchant_key(NEW.merchant) <> ''
   ORDER BY t.txn_date DESC, t.created_at DESC LIMIT 1;
  IF v_cat IS NOT NULL THEN NEW.category_id := v_cat; NEW.category_source := 'learned'; END IF;
  RETURN NEW;
END;
$function$;
DROP TRIGGER IF EXISTS categorise_new_txn ON spend.card_transactions;
CREATE TRIGGER categorise_new_txn BEFORE INSERT ON spend.card_transactions FOR EACH ROW EXECUTE FUNCTION spend.categorise_new_txn();

-- After it is saved: auto-post when its rule says so
CREATE OR REPLACE FUNCTION spend.autopost_new_txn()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NEW.category_source = 'rule' AND EXISTS (SELECT 1 FROM spend.category_rules WHERE id = NEW.category_rule_id AND auto_post) THEN
    PERFORM spend.post_card_txn_by_rule(NEW.id);
  END IF;
  RETURN NULL;
END;
$function$;
DROP TRIGGER IF EXISTS autopost_new_txn ON spend.card_transactions;
CREATE TRIGGER autopost_new_txn AFTER INSERT ON spend.card_transactions FOR EACH ROW EXECUTE FUNCTION spend.autopost_new_txn();

-- Rules screen
CREATE OR REPLACE FUNCTION spend.category_rules_list(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM spend.require_handler(p_tenant);
  RETURN jsonb_build_object(
    'rules', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'match_text', r.match_text, 'card_id', r.card_id, 'min_amount', r.min_amount,
        'max_amount', r.max_amount, 'category_id', r.category_id, 'category', c.name, 'auto_post', r.auto_post, 'hits', r.hits) ORDER BY r.match_text)
      FROM spend.category_rules r JOIN hr.expense_categories c ON c.id = r.category_id WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'sources', coalesce((SELECT jsonb_object_agg(t.id, t.category_source) FROM spend.card_transactions t
      WHERE t.tenant_id = p_tenant AND t.category_source IS NOT NULL AND t.status IN ('open', 'posted')), '{}'::jsonb));
END;
$function$;

-- Save a rule; with p_apply it also fills in open charges that have no category yet (or only a learned guess)
CREATE OR REPLACE FUNCTION spend.save_category_rule(p_tenant uuid, p_rule uuid, p_data jsonb, p_apply boolean DEFAULT true)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid; v_text text := btrim(coalesce(p_data->>'match_text', ''));
  v_cat uuid := nullif(p_data->>'category_id', '')::uuid; v_card uuid := nullif(p_data->>'card_id', '')::uuid;
  v_min numeric := nullif(p_data->>'min_amount', '')::numeric; v_max numeric := nullif(p_data->>'max_amount', '')::numeric;
  v_auto boolean := coalesce((p_data->>'auto_post')::boolean, false);
  t record; n int := 0; posted int := 0; r spend.category_rules;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  IF length(spend.merchant_key(v_text)) < 2 THEN RAISE EXCEPTION 'Type at least two letters of the merchant name'; END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.expense_categories WHERE id = v_cat AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a category'; END IF;
  IF v_card IS NOT NULL AND NOT EXISTS (SELECT 1 FROM spend.cards WHERE id = v_card AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Card not found'; END IF;
  IF v_min IS NOT NULL AND v_max IS NOT NULL AND v_min > v_max THEN RAISE EXCEPTION 'The lowest amount is above the highest'; END IF;
  IF p_rule IS NULL THEN
    INSERT INTO spend.category_rules (tenant_id, match_text, card_id, min_amount, max_amount, category_id, auto_post, created_by)
    VALUES (p_tenant, left(v_text, 80), v_card, v_min, v_max, v_cat, v_auto, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE spend.category_rules SET match_text = left(v_text, 80), card_id = v_card, min_amount = v_min, max_amount = v_max, category_id = v_cat, auto_post = v_auto
     WHERE id = p_rule AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Rule not found'; END IF;
  END IF;
  IF p_apply THEN
    FOR t IN SELECT id, card_id, merchant, amount FROM spend.card_transactions
              WHERE tenant_id = p_tenant AND status = 'open' AND claim_id IS NULL AND (category_id IS NULL OR category_source IN ('learned', 'rule')) LOOP
      r := spend.rule_for(p_tenant, t.card_id, t.merchant, t.amount);
      IF r.id = v_id THEN
        UPDATE spend.card_transactions SET category_id = r.category_id, category_source = 'rule', category_rule_id = r.id WHERE id = t.id;
        n := n + 1;
        IF r.auto_post THEN PERFORM spend.post_card_txn_by_rule(t.id); posted := posted + 1; END IF;
      END IF;
    END LOOP;
    UPDATE spend.category_rules SET hits = hits + n WHERE id = v_id;
  END IF;
  RETURN jsonb_build_object('id', v_id, 'applied', n, 'posted', posted);
END;
$function$;

CREATE OR REPLACE FUNCTION spend.delete_category_rule(p_tenant uuid, p_rule uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM spend.require_handler(p_tenant);
  DELETE FROM spend.category_rules WHERE id = p_rule AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
END;
$function$;

-- A person choosing a category is remembered as theirs (so a later rule change doesn't overwrite it)
CREATE OR REPLACE FUNCTION spend.mark_person_category()
 RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $function$
BEGIN
  IF NEW.category_id IS DISTINCT FROM OLD.category_id AND NEW.category_source IS NOT DISTINCT FROM OLD.category_source THEN
    NEW.category_source := 'person'; NEW.category_rule_id := NULL;
  END IF;
  RETURN NEW;
END;
$function$;
DROP TRIGGER IF EXISTS mark_person_category ON spend.card_transactions;
CREATE TRIGGER mark_person_category BEFORE UPDATE OF category_id ON spend.card_transactions FOR EACH ROW EXECUTE FUNCTION spend.mark_person_category();

REVOKE ALL ON FUNCTION spend.rule_for(uuid, uuid, text, numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.post_card_txn_by_rule(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.categorise_new_txn() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.autopost_new_txn() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.mark_person_category() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.category_rules_list(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.save_category_rule(uuid, uuid, jsonb, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.delete_category_rule(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION spend.category_rules_list(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.save_category_rule(uuid, uuid, jsonb, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.delete_category_rule(uuid, uuid) TO authenticated;
