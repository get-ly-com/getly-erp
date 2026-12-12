-- 4900: two Accounting bugs found by the module-by-module check (plpgsql_check, then confirmed by running them).
-- Block 4900-4999 is for fixes from the 27-module check.
--
-- 1. statement_pay_token called gen_random_bytes() unqualified under search_path '', so it always failed with
--    42883. It feeds statement_pay_link and coll_send: sending a collections chase failed for every company with
--    online payments on. Now extensions.gen_random_bytes, as 104 other functions already write it.
-- 2. deposit_statement put a window function (running balance) inside jsonb_agg, which Postgres refuses (42803),
--    so the customer deposit statement never loaded. The running balance is now worked out in a subquery first.

CREATE OR REPLACE FUNCTION accounting.statement_pay_token(p_tenant uuid, p_customer uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE t TEXT;
BEGIN
  SELECT token INTO t FROM accounting.statement_links WHERE customer_id = p_customer AND tenant_id = p_tenant;
  IF t IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
    INSERT INTO accounting.statement_links (tenant_id, customer_id, token, created_by)
      VALUES (p_tenant, p_customer, encode(extensions.gen_random_bytes(32), 'hex'), auth.uid())
      ON CONFLICT (customer_id) DO NOTHING;
    SELECT token INTO t FROM accounting.statement_links WHERE customer_id = p_customer;
  END IF;
  RETURN t;
END $function$;

CREATE OR REPLACE FUNCTION accounting.deposit_statement(p_tenant uuid, p_account uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.deposit_accounts WHERE id = p_account AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Account not found'; END IF;
  RETURN jsonb_build_object(
    'txns', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'amount', x.amount, 'txn_date', x.txn_date, 'status', x.status,
        'reference', x.reference, 'running', CASE WHEN x.status = 'posted' THEN x.running END) ORDER BY x.txn_date DESC, x.created_at DESC)
      FROM (SELECT t.*, sum(CASE WHEN t.status <> 'posted' THEN 0 WHEN t.kind = 'withdrawal' THEN -t.amount ELSE t.amount END)
                          OVER (ORDER BY t.txn_date, t.created_at) AS running
              FROM accounting.deposit_txns t WHERE t.account_id = p_account) x), '[]'),
    'accruals', coalesce((SELECT jsonb_agg(jsonb_build_object('from_date', from_date, 'to_date', to_date, 'rate', rate, 'amount', amount) ORDER BY to_date DESC)
      FROM accounting.deposit_accruals WHERE account_id = p_account), '[]'));
END;
$function$;
