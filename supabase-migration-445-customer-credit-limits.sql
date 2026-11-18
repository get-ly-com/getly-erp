-- 445: Customer credit limits. accounting.customers.credit_limit (used by the credit agent, migration 165) can now be
-- set on the Customers page and from a customer import, and the list returns it next to the open balance so the
-- page and the invoice form can flag customers over their limit. A blank limit means no limit.
-- customer_list also returns tax_number, which the customer edit form already reads.

DROP FUNCTION IF EXISTS accounting.customer_list(uuid);
CREATE FUNCTION accounting.customer_list(p_tenant uuid)
 RETURNS TABLE(id uuid, name text, email text, phone text, address text, is_active boolean, balance numeric, credit_limit numeric, tax_number text)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT c.id, c.name, c.email, c.phone, c.address, c.is_active,
    coalesce(sum(i.base_amount - i.base_settled), 0), c.credit_limit, c.tax_number
  FROM accounting.customers c
  LEFT JOIN accounting.invoices i ON i.customer_id = c.id AND i.status IN ('sent', 'partial')
  WHERE c.tenant_id = p_tenant
  GROUP BY c.id
  ORDER BY c.name;
$function$;
REVOKE ALL ON FUNCTION accounting.customer_list(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.customer_list(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION accounting.customer_set_credit_limit(p_tenant uuid, p_customer uuid, p_limit numeric)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_limit IS NOT NULL AND p_limit < 0 THEN RAISE EXCEPTION 'A credit limit can''t be below zero'; END IF;
  UPDATE accounting.customers SET credit_limit = round(p_limit, 2) WHERE id = p_customer AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;
  RETURN round(p_limit, 2);
END;
$function$;
REVOKE ALL ON FUNCTION accounting.customer_set_credit_limit(uuid, uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.customer_set_credit_limit(uuid, uuid, numeric) TO authenticated;
