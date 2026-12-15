-- 6460 Complaint trends.
--
-- Which products do customers complain about, why, and is it getting worse? This reads three places a complaint can be
-- recorded and shows them by product, reason and month, with complaints per 100 units sold and a warning for products
-- whose complaints are rising:
--   chat.tickets              support tickets (helpdesk). A ticket counts as a complaint when it is an incident or a problem,
--                             or its subject/text names a fault (broken, wrong item, late, refund, rude ...). Plain questions,
--                             tasks and tickets merged into another one are left out. The tickets table has no product column,
--                             so the product is found by rule: a ticket custom field called "product" that equals an item name
--                             or SKU, else the longest item name or SKU (4+ characters) that appears as whole words in the
--                             subject, text or tags. No match = "Not tied to a product".
--   commerce.reviews          shop reviews of 1 or 2 stars that were not hidden by moderation (the item is on the review)
--   accounting.invoice_disputes  customer disputes about damage, quality, goods not received or wrong quantity (pricing,
--                             duplicate and other billing disputes are left out: those are not product complaints). Disputes on
--                             named lines are tied to the invoice line's item; whole-invoice disputes are "Not tied to a product".
-- Not included on purpose: grc.speakup_cases (staff speak-up reports are confidential and anonymous, about people and conduct,
-- not products) and hr.cases. Returns and refunds are the returns analyzer (5880): this one counts what customers COMPLAINED
-- about, that one counts the money handed back. They do not share output.
-- Units sold = shop/till orders that were paid, packed, shipped or refunded, plus sent, part-paid and paid invoices that did not
-- come from a shop order (same sales basis as 5880, written separately here).
-- Rising rule (named thresholds, also returned to the card): recent window = last N days (default 90), compared with the N days
-- before it. A product is flagged when it has at least CT_MIN_RECENT = 3 complaints in the recent window and either
--   new     no complaints in the earlier window, or
--   rising  at least CT_RISE_FACTOR = 1.5 times the earlier count and at least CT_MIN_RISE = 2 more complaints;
-- and, when at least CT_MIN_UNITS = 10 units were sold in both windows, its complaints per 100 units also rose by at least
-- CT_RATE_FACTOR = 1.25 times (so a product that simply sold more is not flagged).
-- Read only, no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view. Rules only, no AI.

-- Free text becomes one of a few reason groups
create or replace function analytics.ct_reason(p_text text, p_default text default 'Other')
returns text language sql immutable set search_path to '' as $$
  select case
    when p_text is null or btrim(p_text) = '' then p_default
    when p_text ~* '(wrong (item|size|colou?r|product|model|part|order|quantity)|incorrect (item|size|product|order)|not what i ordered|mix-?up|short(age)? (delivery|shipment)|missing (item|part)s?)' then 'Wrong or missing item'
    when p_text ~* '(damag|broken|defect|faulty|crack|leak|spoil|expired|not working|stopped working|torn|stain|malfunction|dead on arrival)' then 'Damaged or faulty'
    when p_text ~* '(not as described|different from|does(n.t| not) match|poor quality|low quality|misleading|not as advertised|fake|cheap(ly)? made|fell apart)' then 'Poor quality'
    when p_text ~* '(late|delay|never arrived|did(n.t| not) arrive|not (delivered|received)|still waiting|lost (parcel|package|order))' then 'Late or not delivered'
    when p_text ~* '(rude|unhelpful|ignored|no reply|no response|attitude|unprofessional|bad service|poor service|staff)' then 'Service or staff'
    when p_text ~* '(overcharg|charged twice|double charge|billing|invoice|price|refund)' then 'Billing or price'
    else p_default end
$$;

-- Does this text read like a complaint rather than a question or a request?
create or replace function analytics.ct_is_complaint_text(p_text text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_text ~* '(complain|unhappy|disappoint|unacceptable|terrible|awful|angry|furious|broken|damag|defect|faulty|crack|leak|not working|stopped working|malfunction|expired|wrong (item|size|colou?r|product|model|part|order|quantity)|incorrect|missing|never arrived|did(n.t| not) arrive|not (delivered|received)|late delivery|still waiting|overcharg|charged twice|double charge|poor quality|not as described|rude|refund)', false)
$$;

-- Every complaint in a date range, one row per product it touched (item_key '~' = not tied to a product)
create or replace function analytics.ct_rows(p_tenant uuid, p_from date, p_to date)
returns table (src text, ref uuid, d date, item_key text, item_name text, reason text)
language sql stable security definer set search_path to '' as $$
  with tk as (
    select t.id, t.created_at::date d, t.type, lower(btrim(coalesce(t.custom->>'product', ''))) cp,
           t.subject || ' ' || t.description txt,
           ' ' || btrim(regexp_replace(lower(t.subject || ' ' || t.description || ' ' || array_to_string(t.tags, ' ')), '[^a-z0-9]+', ' ', 'g')) || ' ' padded
      from chat.tickets t
     where t.tenant_id = p_tenant and t.created_at::date between p_from and p_to
       and t.merged_into is null and t.type <> 'task'
  ),
  cmp as (select * from tk where type in ('incident', 'problem') or analytics.ct_is_complaint_text(txt)),
  ticket_rows as (
    select 'ticket'::text src, c.id ref, c.d, coalesce(m.id::text, '~') item_key, coalesce(m.name, 'Not tied to a product') item_name,
           analytics.ct_reason(c.txt) reason
      from cmp c
      left join lateral (
        select i.id, i.name
          from inventory.items i
         where i.tenant_id = p_tenant
           and ((c.cp <> '' and (lower(btrim(i.name)) = c.cp or lower(btrim(coalesce(i.sku, ''))) = c.cp))
             or (length(btrim(i.name)) >= 4
                 and position(' ' || btrim(regexp_replace(lower(i.name), '[^a-z0-9]+', ' ', 'g')) || ' ' in c.padded) > 0)
             or (length(btrim(coalesce(i.sku, ''))) >= 4
                 and position(' ' || btrim(regexp_replace(lower(i.sku), '[^a-z0-9]+', ' ', 'g')) || ' ' in c.padded) > 0))
         order by (c.cp <> '' and (lower(btrim(i.name)) = c.cp or lower(btrim(coalesce(i.sku, ''))) = c.cp)) desc, length(i.name) desc, i.id
         limit 1) m on true
  ),
  review_rows as (
    select 'review'::text src, r.id ref, r.created_at::date d, coalesce(r.item_id::text, '~'),
           coalesce(it.name, 'Not tied to a product'),
           analytics.ct_reason(coalesce(r.title, '') || ' ' || coalesce(r.body, ''), 'Poor review, no reason given')
      from commerce.reviews r
      left join inventory.items it on it.id = r.item_id and it.tenant_id = p_tenant
     where r.tenant_id = p_tenant and r.rating <= 2 and r.status <> 'hidden' and r.created_at::date between p_from and p_to
  ),
  disp as (
    select d.id, d.raised_on, d.scope, d.lines, d.invoice_id,
           case d.reason when 'damaged' then 'Damaged or faulty' when 'quality' then 'Poor quality'
                         when 'not_received' then 'Late or not delivered' else 'Wrong or missing item' end reason
      from accounting.invoice_disputes d
     where d.tenant_id = p_tenant and d.status <> 'withdrawn' and d.reason in ('damaged', 'quality', 'not_received', 'quantity')
       and d.raised_on between p_from and p_to
  ),
  dispute_lines as (
    select x.id, x.raised_on, x.reason,
           case when li->>'item_id' ~ '^[0-9a-fA-F-]{36}$' then li->>'item_id' else 'n:' || lower(coalesce(nullif(btrim(li->>'description'), ''), l->>'description', '')) end ik,
           coalesce(it.name, li->>'description', l->>'description') nm
      from disp x
      cross join lateral jsonb_array_elements(case when x.scope = 'lines' and jsonb_typeof(x.lines) = 'array' then x.lines else '[]'::jsonb end) l
      left join accounting.invoices inv on inv.id = x.invoice_id and inv.tenant_id = p_tenant
      left join lateral (select e.v li from jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end)
                                 with ordinality e(v, ord)
                          where e.ord - 1 = case when l->>'index' ~ '^[0-9]+$' then (l->>'index')::int else -1 end) q on true
      left join inventory.items it on it.id = case when li->>'item_id' ~ '^[0-9a-fA-F-]{36}$' then (li->>'item_id')::uuid end and it.tenant_id = p_tenant
  ),
  dispute_rows as (
    select 'dispute'::text src, dl.id ref, dl.raised_on d, dl.ik, dl.nm, dl.reason from dispute_lines dl where dl.ik <> 'n:'
    union all
    select 'dispute', x.id, x.raised_on, '~', 'Not tied to a product', x.reason
      from disp x where not exists (select 1 from dispute_lines dl where dl.id = x.id and dl.ik <> 'n:')
  )
  select * from ticket_rows union all select * from review_rows union all select * from dispute_rows
$$;

-- What was sold in a date range, units per product line
create or replace function analytics.ct_sales(p_tenant uuid, p_from date, p_to date)
returns table (d date, item_key text, units numeric)
language sql stable security definer set search_path to '' as $$
  select o.created_at::date, coalesce(ol.item_id::text, 'n:' || lower(ol.name)), ol.quantity::numeric
    from commerce.orders o
    join commerce.order_lines ol on ol.order_id = o.id and ol.tenant_id = p_tenant
   where o.tenant_id = p_tenant and o.status in ('paid', 'packed', 'shipped', 'refunded')
     and o.created_at::date between p_from and p_to
  union all
  select coalesce(i.invoice_date, i.created_at::date),
         case when l->>'item_id' ~ '^[0-9a-fA-F-]{36}$' then l->>'item_id' else 'n:' || lower(coalesce(l->>'description', '')) end,
         case when l->>'quantity' ~ '^-?[0-9.]+$' then (l->>'quantity')::numeric else 0 end
    from accounting.invoices i
    cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) l
   where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
     and coalesce(i.invoice_date, i.created_at::date) between p_from and p_to
     and not exists (select 1 from commerce.orders o where o.invoice_id = i.id and o.tenant_id = p_tenant)
$$;

-- The whole answer for one company. No role check: callers are complaint_trends (checks) and the weekly job.
create or replace function analytics.ct_build(p_tenant uuid, p_days int default 90, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  CT_MIN_RECENT constant int := 3;
  CT_RISE_FACTOR constant numeric := 1.5;
  CT_MIN_RISE constant int := 2;
  CT_MIN_UNITS constant int := 10;
  CT_RATE_FACTOR constant numeric := 1.25;
  v_days int := least(greatest(coalesce(p_days, 90), 30), 365);
  v_from date := p_today - v_days + 1;
  v_pfrom date := p_today - 2 * v_days + 1;
  v_mfrom date := (date_trunc('month', p_today) - interval '5 months')::date;
  v_low date;
  v_out jsonb;
begin
  v_low := least(v_pfrom, v_mfrom);
  with r as materialized (select * from analytics.ct_rows(p_tenant, v_low, p_today)),
  s as materialized (select * from analytics.ct_sales(p_tenant, v_low, p_today)),
  tot as (
    select count(distinct ref) filter (where d between v_from and p_today) rec,
           count(distinct ref) filter (where d between v_pfrom and v_from - 1) pri,
           count(distinct ref) filter (where d between v_from and p_today and item_key <> '~') tied,
           count(distinct ref) filter (where d between v_from and p_today and src = 'ticket') tickets,
           count(distinct ref) filter (where d between v_from and p_today and src = 'review') reviews,
           count(distinct ref) filter (where d between v_from and p_today and src = 'dispute') disputes
      from r
  ),
  unit_tot as (
    select coalesce(sum(units) filter (where d between v_from and p_today), 0) rec,
           coalesce(sum(units) filter (where d between v_pfrom and v_from - 1), 0) pri
      from s
  ),
  months as (
    select m::date mon from generate_series(v_mfrom, date_trunc('month', p_today)::date, interval '1 month') m
  ),
  by_month as (
    select jsonb_agg(jsonb_build_object('month', to_char(mo.mon, 'YYYY-MM'), 'complaints', x.n, 'tickets', x.tk, 'reviews', x.rv,
             'disputes', x.dp, 'units_sold', x.u,
             'per_100_units', case when x.u > 0 then round(100 * x.n_tied / x.u, 2) end) order by mo.mon) j
      from months mo,
      lateral (select (select count(distinct ref) from r where date_trunc('month', d) = mo.mon) n,
                      (select count(distinct ref) from r where date_trunc('month', d) = mo.mon and item_key <> '~') n_tied,
                      (select count(distinct ref) from r where date_trunc('month', d) = mo.mon and src = 'ticket') tk,
                      (select count(distinct ref) from r where date_trunc('month', d) = mo.mon and src = 'review') rv,
                      (select count(distinct ref) from r where date_trunc('month', d) = mo.mon and src = 'dispute') dp,
                      coalesce((select sum(units) from s where date_trunc('month', d) = mo.mon), 0) u) x
  ),
  prod as (
    select rr.item_key, max(rr.item_name) nm,
           count(distinct rr.ref) filter (where rr.d between v_from and p_today) rec,
           count(distinct rr.ref) filter (where rr.d between v_pfrom and v_from - 1) pri,
           (select coalesce(sum(units), 0) from s where s.item_key = rr.item_key and s.d between v_from and p_today) ru,
           (select coalesce(sum(units), 0) from s where s.item_key = rr.item_key and s.d between v_pfrom and v_from - 1) pu
      from r rr where rr.item_key <> '~' group by rr.item_key
  ),
  prod_x as (
    select p.*,
           case when p.ru > 0 then 100.0 * p.rec / p.ru end rrate,
           case when p.pu > 0 then 100.0 * p.pri / p.pu end prate,
           case
             when p.rec < CT_MIN_RECENT then null
             when p.pri = 0 then 'new'
             when p.rec >= CT_RISE_FACTOR * p.pri and p.rec - p.pri >= CT_MIN_RISE
                  and (p.ru < CT_MIN_UNITS or p.pu < CT_MIN_UNITS or 100.0 * p.rec / p.ru >= CT_RATE_FACTOR * 100.0 * p.pri / p.pu) then 'rising'
           end kind
      from prod p
     where p.rec > 0 or p.pri > 0
  ),
  reasons as (
    select reason, count(distinct ref) filter (where d between v_from and p_today) rec,
           count(distinct ref) filter (where d between v_pfrom and v_from - 1) pri
      from r group by reason
  )
  select jsonb_build_object(
    'days', v_days, 'from', v_from, 'to', p_today,
    'complaints', t.rec, 'prior_complaints', t.pri, 'tied_to_product', t.tied,
    'by_source', jsonb_build_object('tickets', t.tickets, 'reviews', t.reviews, 'disputes', t.disputes),
    'units_sold', u.rec, 'prior_units_sold', u.pri,
    'per_100_units', case when u.rec > 0 then round(100.0 * t.tied / u.rec, 2) end,
    'prior_per_100_units', case when u.pri > 0 then round(100.0 * (select count(distinct ref) from r where d between v_pfrom and v_from - 1 and item_key <> '~') / u.pri, 2) end,
    'by_month', coalesce((select j from by_month), '[]'::jsonb),
    'by_product', coalesce((select jsonb_agg(jsonb_build_object('key', item_key, 'name', nm, 'recent', rec, 'prior', pri,
          'units_sold', ru, 'per_100_units', case when rrate is not null then round(rrate, 2) end,
          'prior_per_100_units', case when prate is not null then round(prate, 2) end, 'flag', kind) order by rec desc, pri desc)
        from (select * from prod_x where rec > 0 order by rec desc, pri desc, item_key limit 8) q), '[]'::jsonb),
    'by_reason', coalesce((select jsonb_agg(jsonb_build_object('reason', reason, 'recent', rec, 'prior', pri,
          'share_pct', case when t.rec > 0 then round(100.0 * rec / t.rec, 1) end) order by rec desc, reason)
        from reasons where rec > 0), '[]'::jsonb),
    'rising', coalesce((select jsonb_agg(jsonb_build_object('key', item_key, 'name', nm, 'kind', kind, 'recent', rec, 'prior', pri,
          'units_sold', ru, 'per_100_units', case when rrate is not null then round(rrate, 2) end,
          'prior_per_100_units', case when prate is not null then round(prate, 2) end) order by rec desc, item_key)
        from prod_x where kind is not null), '[]'::jsonb),
    'thresholds', jsonb_build_object('min_recent', CT_MIN_RECENT, 'rise_factor', CT_RISE_FACTOR, 'min_rise', CT_MIN_RISE,
                                     'min_units', CT_MIN_UNITS, 'rate_factor', CT_RATE_FACTOR)
  ) into v_out from tot t, unit_tot u;
  return v_out;
end $$;

-- What the card calls
create or replace function analytics.complaint_trends(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ct_build(p_tenant, p_days, current_date);
end $$;

-- Weekly: tell the owners once a month per product when its complaints are rising.
create or replace function analytics.complaint_trends_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; h jsonb; n int := 0; c int; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from chat.tickets x where x.tenant_id = m.tenant_id and x.created_at >= current_date - 100)
         or exists (select 1 from commerce.reviews x where x.tenant_id = m.tenant_id and x.created_at >= current_date - 100 and x.rating <= 2)
         or exists (select 1 from accounting.invoice_disputes x where x.tenant_id = m.tenant_id and x.raised_on >= current_date - 100))
  loop
    begin
      g := analytics.ct_build(t.tenant_id, 90, current_date);
      for h in select * from jsonb_array_elements(g->'rising') loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when h->>'kind' = 'new' then 'New complaints about ' || (h->>'name') else 'Complaints rising on ' || (h->>'name') end,
               format('%s: %s complaints in the last %s days, against %s before.', h->>'name', h->>'recent', g->>'days', h->>'prior'),
               '/dashboard/chat/tickets#complaints', 'complaints:rising:' || (h->>'key') || ':' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics c = row_count;
        n := n + c;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.ct_reason(text, text), analytics.ct_is_complaint_text(text),
  analytics.ct_rows(uuid, date, date), analytics.ct_sales(uuid, date, date),
  analytics.ct_build(uuid, int, date), analytics.complaint_trends_notify_all() from public, anon, authenticated;
revoke all on function analytics.complaint_trends(uuid, int) from public, anon;
grant execute on function analytics.complaint_trends(uuid, int) to authenticated;

select cron.schedule('complaint-trends-weekly', '42 10 * * 1', 'select analytics.complaint_trends_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'complaint-trends-weekly');
