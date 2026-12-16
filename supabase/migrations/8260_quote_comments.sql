-- 8260 Quote collaboration: comments and @mentions on quotes.
-- Reuses the record comments built in 917 (core.record_comments + core.comment_* functions, shown by the
-- RecordComments component). Quotes were not one of its record types; this adds them. Who can read and comment is
-- the same rule attachments on quotes already use (883/901: module 'crm', the quote's own company), so nothing new
-- is invented. Mentioning a teammate rings their bell with a link to the quote. Deleting a quote deletes its comments.
-- Rules only, no AI. Undo: supabase/rollback/8260_quote_comments_down.sql

ALTER TABLE core.record_comments DROP CONSTRAINT IF EXISTS record_comments_record_type_check;
ALTER TABLE core.record_comments ADD CONSTRAINT record_comments_record_type_check
  CHECK (record_type IN ('invoice', 'bill', 'purchase_order', 'item', 'quote'));

CREATE OR REPLACE FUNCTION core.comment_type_ok(p_type text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT coalesce(p_type IN ('invoice', 'bill', 'purchase_order', 'item', 'quote'), false); $$;

CREATE OR REPLACE FUNCTION core.comment_record_label(p_type text, p_id uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE p_type
    WHEN 'invoice' THEN 'invoice ' || coalesce((SELECT nullif(invoice_number, '') FROM accounting.invoices WHERE id = p_id), '')
    WHEN 'bill' THEN 'bill ' || coalesce((SELECT nullif(bill_number, '') FROM accounting.bills WHERE id = p_id), '')
    WHEN 'purchase_order' THEN 'purchase order ' || coalesce((SELECT nullif(po_number, '') FROM accounting.purchase_orders WHERE id = p_id), '')
    WHEN 'item' THEN 'item ' || coalesce((SELECT nullif(name, '') FROM inventory.items WHERE id = p_id), '')
    WHEN 'quote' THEN 'quote ' || coalesce((SELECT nullif(quote_number, '') FROM crm.quotes WHERE id = p_id), '')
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
    WHEN 'quote' THEN '/dashboard/crm/quote/' || p_id
  END;
$$;

DROP TRIGGER IF EXISTS trg_record_comments_cleanup ON crm.quotes;
CREATE TRIGGER trg_record_comments_cleanup AFTER DELETE ON crm.quotes
  FOR EACH ROW EXECUTE FUNCTION core.record_comments_cleanup('quote');
