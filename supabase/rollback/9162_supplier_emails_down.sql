-- Undo 9162. The record of emails sent to suppliers for orders and quote requests is lost.
create or replace function pg_temp.unpatch(p_fn regprocedure, p_find text, p_old text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times. Undo the later change first', p_fn, n; end if;
  execute replace(d, p_find, p_old);
end $$;
drop function if exists accounting.supplier_email_send(uuid, text, uuid, jsonb, text), accounting.supplier_email_compose(uuid, text, uuid),
  accounting.supplier_email_build(uuid, text, uuid, uuid, text), accounting.order_email_body(jsonb, text);
select pg_temp.unpatch('accounting.short_doc_text(uuid,text)'::regprocedure,
  $b$RETURN v_org || ' sent you a payment advice for bills it has paid.' || v_tail;
  ELSIF e.kind = 'purchase_order' THEN
    RETURN v_org || ' sent you a purchase order.' || coalesce(E'\n\nView and confirm it here: ' || (e.details->>'link'), '') || v_tail;
  ELSIF e.kind = 'rfq' THEN
    RETURN v_org || ' asked you for a quote.' || coalesce(E'\n\nSee the request and send your prices here: ' || (e.details->>'link'), '') || v_tail;$b$,
  $a$RETURN v_org || ' sent you a payment advice for bills it has paid.' || v_tail;$a$);
delete from accounting.receipt_emails where kind in ('purchase_order', 'rfq');
alter table accounting.receipt_emails drop constraint if exists receipt_emails_kind_ref_check, drop constraint if exists receipt_emails_kind_check;
alter table accounting.receipt_emails add constraint receipt_emails_kind_check check (kind in ('receipt', 'invoice', 'quote', 'statement', 'credit_note', 'remittance'));
alter table accounting.receipt_emails add constraint receipt_emails_kind_ref_check check (
  (kind = 'receipt' and payment_id is not null) or (kind = 'invoice' and invoice_id is not null) or (kind = 'credit_note' and credit_note_id is not null)
  or (kind = 'quote' and quote_id is not null) or (kind = 'statement' and customer_id is not null)
  or (kind = 'remittance' and run_id is not null and vendor_id is not null));
alter table accounting.receipt_emails drop column if exists order_id, drop column if exists rfq_id;
