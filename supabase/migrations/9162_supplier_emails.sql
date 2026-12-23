-- 9162 Email purchase orders and requests for quotes to suppliers, through the same queue as invoices and receipts.
-- An order email carries a private link to confirm the order; a request carries a private link to send prices.

create or replace function pg_temp.patch(p_fn regprocedure, p_find text, p_new text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  if position(p_new in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times: %', p_fn, n, left(p_find, 80); end if;
  execute replace(d, p_find, p_new);
end $$;

alter table accounting.receipt_emails
  add column if not exists order_id uuid references accounting.purchase_orders(id) on delete cascade,
  add column if not exists rfq_id uuid references procure.rfqs(id) on delete cascade;
create index if not exists idx_receipt_emails_order on accounting.receipt_emails (order_id) where order_id is not null;
create index if not exists idx_receipt_emails_rfq on accounting.receipt_emails (rfq_id) where rfq_id is not null;
alter table accounting.receipt_emails drop constraint if exists receipt_emails_kind_check;
alter table accounting.receipt_emails add constraint receipt_emails_kind_check
  check (kind in ('receipt', 'invoice', 'quote', 'statement', 'credit_note', 'remittance', 'purchase_order', 'rfq'));
alter table accounting.receipt_emails drop constraint if exists receipt_emails_kind_ref_check;
alter table accounting.receipt_emails add constraint receipt_emails_kind_ref_check check (
  (kind = 'receipt' and payment_id is not null) or (kind = 'invoice' and invoice_id is not null) or (kind = 'credit_note' and credit_note_id is not null)
  or (kind = 'quote' and quote_id is not null) or (kind = 'statement' and customer_id is not null)
  or (kind = 'remittance' and run_id is not null and vendor_id is not null)
  or (kind = 'purchase_order' and order_id is not null and vendor_id is not null) or (kind = 'rfq' and rfq_id is not null and vendor_id is not null));

-- Companies that send short emails still get the link the supplier needs
select pg_temp.patch('accounting.short_doc_text(uuid,text)'::regprocedure,
  $a$RETURN v_org || ' sent you a payment advice for bills it has paid.' || v_tail;$a$,
  $b$RETURN v_org || ' sent you a payment advice for bills it has paid.' || v_tail;
  ELSIF e.kind = 'purchase_order' THEN
    RETURN v_org || ' sent you a purchase order.' || coalesce(E'\n\nView and confirm it here: ' || (e.details->>'link'), '') || v_tail;
  ELSIF e.kind = 'rfq' THEN
    RETURN v_org || ' asked you for a quote.' || coalesce(E'\n\nSee the request and send your prices here: ' || (e.details->>'link'), '') || v_tail;$b$);

create or replace function accounting.order_email_body(p_doc jsonb, p_link text) returns text
language plpgsql stable set search_path to '' as $$
declare v_cur text := p_doc->>'currency'; l jsonb; n int := 0; v_lines text := ''; v_more int;
begin
  for l in select x from jsonb_array_elements(p_doc->'lines') x where not (x->>'shipping')::boolean loop
    n := n + 1;
    continue when n > 50;
    v_lines := v_lines || format(E'- %s: %s x %s%s = %s\n', coalesce(l->>'description', 'Item'), trim_scale((l->>'quantity')::numeric),
      trim_scale(round(coalesce(l->>'list_price', l->>'unit_price')::numeric, 6)),
      case when l->>'discount_pct' is not null then ' less ' || trim_scale((l->>'discount_pct')::numeric) || '%' else '' end,
      accounting.doc_money((l->>'amount')::numeric, null));
  end loop;
  v_more := n - 50;
  return format(E'Order: %s\nDate: %s', p_doc->>'number', to_char((p_doc->>'order_date')::date, 'DD Mon YYYY'))
    || coalesce(E'\nDeliver by: ' || to_char((p_doc->>'expected_date')::date, 'DD Mon YYYY'), '')
    || coalesce(E'\nDeliver to: ' || (p_doc->>'ship_to'), '')
    || coalesce(E'\nDelivery terms: ' || nullif(concat_ws(' ', p_doc->>'incoterm', p_doc->>'incoterm_place'), ''), '')
    || coalesce(E'\nPayment terms: ' || (p_doc->>'payment_terms'), '')
    || E'\n\n' || v_lines || case when v_more > 0 then format(E'- and %s more lines\n', v_more) else '' end
    || case when (p_doc->>'shipping')::numeric > 0 then E'\nShipping: ' || accounting.doc_money((p_doc->>'shipping')::numeric, v_cur) else '' end
    || case when (p_doc->>'tax')::numeric > 0 then E'\nTax: ' || accounting.doc_money((p_doc->>'tax')::numeric, v_cur) else '' end
    || E'\nTotal: ' || accounting.doc_money((p_doc->>'total')::numeric, v_cur)
    || coalesce(E'\n\n' || (p_doc->>'notes'), '') || coalesce(E'\n\nTerms:\n' || (p_doc->>'terms'), '')
    || E'\n\nView and confirm the order here: ' || p_link
    || format(E'\n\nPlease quote %s on your delivery note and invoice.', p_doc->>'number');
end $$;

-- One supplier's email, ready to show or queue. p_link is the private link, or a note in its place in the preview.
create or replace function accounting.supplier_email_build(p_tenant uuid, p_kind text, p_ref uuid, p_vendor uuid, p_link text) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare
  v_company text := coalesce((accounting.document_branding_core(p_tenant))->>'legal_name', (select name from public.tenants where id = p_tenant));
  v accounting.vendors; d jsonb; q procure.rfqs; v_lines text; v_body text; v_subject text; v_intro text;
begin
  select * into v from accounting.vendors where id = p_vendor and tenant_id = p_tenant;
  if v.id is null then raise exception 'Supplier not found'; end if;
  if p_kind = 'purchase_order' then
    d := accounting.document_purchase_order(p_tenant, p_ref);
    if not (d->>'approved')::boolean then raise exception 'Get the order approved before you email it'; end if;
    v_subject := format('Purchase order %s from %s', d->>'number', v_company);
    v_intro := 'Please find our purchase order below.';
    v_body := accounting.order_email_body(d, p_link);
  elsif p_kind = 'rfq' then
    select * into q from procure.rfqs where id = p_ref and tenant_id = p_tenant;
    if q.id is null then raise exception 'Not found'; end if;
    if q.status <> 'open' then raise exception 'This request for quotes is closed'; end if;
    select string_agg(format('- %s: %s', coalesce(l.description, i.name, 'Item'), trim_scale(l.quantity)), E'\n' order by l.line_no) into v_lines
      from procure.rfq_lines l left join inventory.items i on i.id = l.item_id where l.rfq_id = q.id;
    v_subject := format('Request for a quote from %s: %s', v_company, q.title);
    v_intro := 'Please send us your best price for the items below.';
    v_body := format('Request: %s', q.title) || coalesce(E'\nQuotes due by: ' || to_char(q.due_date, 'DD Mon YYYY'), '')
      || E'\n\n' || coalesce(v_lines, '') || coalesce(E'\n\n' || nullif(btrim(q.notes), ''), '')
      || E'\n\nSend your prices here, no account needed: ' || p_link;
  else
    raise exception 'Choose a purchase order or a request for quotes';
  end if;
  return jsonb_build_object('kind', p_kind, 'vendor_id', v.id, 'name', v.name, 'to', nullif(btrim(v.email), ''),
    'subject', regexp_replace(v_subject, '\s+', ' ', 'g'), 'intro', v_intro, 'body_main', v_body || accounting.doc_email_footer(p_tenant, false));
end $$;

create or replace function accounting.supplier_email_compose(p_tenant uuid, p_kind text, p_ref uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_ids uuid[]; d jsonb;
begin
  if not accounting.is_member_of(p_tenant) then raise exception 'Not found'; end if;
  if p_kind = 'purchase_order' then
    select array[vendor_id] into v_ids from accounting.purchase_orders where id = p_ref and tenant_id = p_tenant;
  else
    select array_agg(rv.vendor_id order by v.name) into v_ids from procure.rfq_vendors rv join accounting.vendors v on v.id = rv.vendor_id
      where rv.rfq_id = p_ref and rv.tenant_id = p_tenant;
  end if;
  if v_ids is null or v_ids[1] is null then raise exception 'There is no supplier to email'; end if;
  d := accounting.supplier_email_build(p_tenant, p_kind, p_ref, v_ids[1], '(a private link, added when it is sent)');
  return jsonb_build_object('kind', p_kind, 'subject', d->>'subject', 'intro', d->>'intro', 'body', accounting.doc_email_text(d, null),
    'blocked', accounting.doc_email_blocker(p_tenant),
    'recipients', (select jsonb_agg(jsonb_build_object('vendor_id', v.id, 'name', v.name, 'to', nullif(btrim(v.email), ''),
        'quoted', p_kind = 'rfq' and exists (select 1 from procure.quotes q where q.rfq_id = p_ref and q.vendor_id = v.id),
        'emailed', exists (select 1 from accounting.receipt_emails e where e.tenant_id = p_tenant and e.kind = p_kind and e.vendor_id = v.id
          and p_ref in (e.order_id, e.rfq_id) and e.status <> 'failed')) order by v.name)
      from accounting.vendors v where v.id = any (v_ids) and v.tenant_id = p_tenant),
    'history', coalesce((select jsonb_agg(jsonb_build_object('to', e.to_address, 'status', e.status, 'error', e.error, 'at', coalesce(e.sent_at, e.created_at),
        'subject', e.subject) order by e.created_at desc)
      from (select * from accounting.receipt_emails x where x.tenant_id = p_tenant and x.kind = p_kind and p_ref in (x.order_id, x.rfq_id)
        order by x.created_at desc limit 20) e), '[]'::jsonb));
end $$;

-- p_recipients: [{"vendor_id": ..., "to": "name@example.com"}]. All of them are queued, or none.
create or replace function accounting.supplier_email_send(p_tenant uuid, p_kind text, p_ref uuid, p_recipients jsonb, p_message text default null) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_block text; r jsonb; v_vendor uuid; v_to text; v_link text; d jsonb; n int := 0;
begin
  perform accounting.require_member(p_tenant);
  if coalesce(p_kind, '') not in ('purchase_order', 'rfq') then raise exception 'Choose a purchase order or a request for quotes'; end if;
  v_block := accounting.doc_email_blocker(p_tenant);
  if v_block is not null then raise exception '%', v_block; end if;
  if length(p_message) > 2000 then raise exception 'Keep the message under 2,000 characters'; end if;
  if jsonb_typeof(p_recipients) is distinct from 'array' or jsonb_array_length(p_recipients) not between 1 and 30 then raise exception 'Choose 1 to 30 suppliers'; end if;
  if (select count(*) <> count(distinct x->>'vendor_id') from jsonb_array_elements(p_recipients) x) then raise exception 'Choose each supplier once'; end if;

  for r in select x from jsonb_array_elements(p_recipients) x loop
    select v.id, lower(btrim(coalesce(nullif(btrim(r->>'to'), ''), v.email, ''))) into v_vendor, v_to
      from accounting.vendors v where v.id::text = r->>'vendor_id' and v.tenant_id = p_tenant;
    if v_vendor is null
      or (p_kind = 'purchase_order' and not exists (select 1 from accounting.purchase_orders o where o.id = p_ref and o.tenant_id = p_tenant and o.vendor_id = v_vendor))
      or (p_kind = 'rfq' and not exists (select 1 from procure.rfq_vendors rv where rv.rfq_id = p_ref and rv.tenant_id = p_tenant and rv.vendor_id = v_vendor)) then
      raise exception 'That supplier is not on this request or order';
    end if;
    if not accounting.doc_email_valid(v_to) then
      raise exception 'Add an email address for % first', (select name from accounting.vendors where id = v_vendor);
    end if;
    if (select count(*) from accounting.receipt_emails e where e.tenant_id = p_tenant and e.kind = p_kind and e.to_address = v_to
        and p_ref in (e.order_id, e.rfq_id) and e.created_at > now() - interval '10 minutes') >= 3 then
      raise exception 'This was just sent to %. Try again in a few minutes.', v_to;
    end if;
    v_link := accounting.app_url() || case when p_kind = 'purchase_order' then '/supplier/po/' || procure.po_ack_link(p_tenant, p_ref)
      else '/supplier/' || procure.supplier_link(p_tenant, p_ref, v_vendor) end;
    d := accounting.supplier_email_build(p_tenant, p_kind, p_ref, v_vendor, v_link);
    insert into accounting.receipt_emails (tenant_id, kind, to_address, subject, body, requested_by, vendor_id, order_id, rfq_id, details)
      values (p_tenant, p_kind, v_to, left(d->>'subject', 200), accounting.doc_email_text(d, p_message), auth.uid(), v_vendor,
        case when p_kind = 'purchase_order' then p_ref end, case when p_kind = 'rfq' then p_ref end, jsonb_build_object('link', v_link));
    n := n + 1;
  end loop;
  return jsonb_build_object('queued', n);
end $$;

revoke all on function accounting.order_email_body(jsonb, text), accounting.supplier_email_build(uuid, text, uuid, uuid, text),
  accounting.supplier_email_compose(uuid, text, uuid), accounting.supplier_email_send(uuid, text, uuid, jsonb, text) from public, anon, authenticated;
grant execute on function accounting.supplier_email_compose(uuid, text, uuid), accounting.supplier_email_send(uuid, text, uuid, jsonb, text) to authenticated;
