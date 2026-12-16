-- Undo 8260: quote comments are removed, quotes leave the comment record types.
DROP TRIGGER IF EXISTS trg_record_comments_cleanup ON crm.quotes;
DELETE FROM core.record_comments WHERE record_type = 'quote';

CREATE OR REPLACE FUNCTION core.comment_type_ok(p_type text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT coalesce(p_type IN ('invoice', 'bill', 'purchase_order', 'item'), false); $$;

CREATE OR REPLACE FUNCTION core.comment_record_label(p_type text, p_id uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE p_type
    WHEN 'invoice' THEN 'invoice ' || coalesce((SELECT nullif(invoice_number, '') FROM accounting.invoices WHERE id = p_id), '')
    WHEN 'bill' THEN 'bill ' || coalesce((SELECT nullif(bill_number, '') FROM accounting.bills WHERE id = p_id), '')
    WHEN 'purchase_order' THEN 'purchase order ' || coalesce((SELECT nullif(po_number, '') FROM accounting.purchase_orders WHERE id = p_id), '')
    WHEN 'item' THEN 'item ' || coalesce((SELECT nullif(name, '') FROM inventory.items WHERE id = p_id), '')
  END;
$$;

CREATE OR REPLACE FUNCTION core.comment_record_link(p_type text, p_id uuid)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_type
    WHEN 'invoice' THEN '/saas/accounting/invoice/' || p_id || '#comments'
    WHEN 'bill' THEN '/saas/accounting/bills?open=' || p_id
    WHEN 'purchase_order' THEN '/saas/accounting/purchase-orders?open=' || p_id
    WHEN 'item' THEN '/saas/inventory?open=' || p_id
  END;
$$;

ALTER TABLE core.record_comments DROP CONSTRAINT IF EXISTS record_comments_record_type_check;
ALTER TABLE core.record_comments ADD CONSTRAINT record_comments_record_type_check
  CHECK (record_type IN ('invoice', 'bill', 'purchase_order', 'item'));
