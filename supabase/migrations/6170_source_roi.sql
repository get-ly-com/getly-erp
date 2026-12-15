-- 6170 Lead Source ROI.
--
-- Marketing attribution (marketing.attribution) follows won deals to the campaign that touched them, and says nothing about
-- the money that actually arrived. This follows the whole road, per lead source and per campaign, over the last 12 months:
--   first lead  ->  deal won  ->  the customer's paid invoices  ->  margin  ->  against what the campaign cost
--
-- Where a lead comes from (analytics.sr_entries): every CRM lead (crm.leads.source and .campaign), plus every contact that has a
--   source or campaign and did not come from a lead (crm.contacts.source and .campaign). Source is lower-cased with spaces
--   tidied ("Cold email" and "cold  email" are one); an empty source is "unknown". Campaign names go through marketing.utm_key,
--   the same key marketing.attribution and marketing.spend use, so "Spring Sale" and "spring-sale" meet.
-- Which customer it became (analytics.sr_links): the lead's converted contact, company or deal, and from there the customer on
--   crm.contacts.customer_id / crm.companies.customer_id; or a customer whose e-mail is the lead's e-mail.
-- Which lead gets the credit: the customer's earliest lead or contact. A customer who was already invoiced BEFORE that lead
--   was created is an existing customer, not a win, and is left out. Only leads created in the last 12 months count.
-- Revenue: money actually received on the customer's sent / part-paid / paid invoices (net of tax, base currency), invoices
--   dated on or after the lead. Margin = that revenue less the stock cost of what was sold (same cost lookup as
--   intelligence.customer_profit_core: stock movements for the invoice, else item average cost). It is shown only when at least
--   half of the revenue has a known stock cost, otherwise the row says "cost unknown" instead of a guess.
-- Cost: marketing.spend rows plus marketing.campaigns.cost in the 12 months (exactly the spend marketing.attribution counts).
--   A campaign's cost is shared between sources by how many of its leads each source brought. Cold email and social have no
--   cost columns of their own: they show as sources (and campaigns, when their leads carry a campaign name) with cost only if
--   a marketing.spend row names that campaign.
-- Verdict per row: pays (margin covers cost), loses (cost is more than margin, or more than revenue when margin is unknown),
--   no_sales (cost recorded, nobody has paid yet), cost_unknown (paid, margin unknown, revenue above cost), free (no cost recorded).
-- Rules only, no AI. Read only, no new tables. Owners, admins and accountants (analytics.ceo_role).

create or replace function analytics.sr_norm(p_source text)
returns text language sql immutable set search_path to '' as $$
  select coalesce(nullif(regexp_replace(lower(btrim(coalesce(p_source, ''))), '\s+', ' ', 'g'), ''), 'unknown')
$$;

-- Every lead and every contact that carries a source or campaign, all dates (the window is applied later)
create or replace function analytics.sr_entries(p_tenant uuid)
returns table (entry_id uuid, kind text, entry_on date, src text, camp text, contact_id uuid, company_id uuid, deal_id uuid, email text)
language sql stable security definer set search_path to '' as $$
  select l.id, 'lead', l.created_at::date, analytics.sr_norm(l.source), marketing.utm_key(l.campaign),
         l.converted_contact_id, l.converted_company_id, l.converted_deal_id, nullif(lower(btrim(l.email)), '')
    from crm.leads l where l.tenant_id = p_tenant
  union all
  select c.id, 'contact', c.created_at::date, analytics.sr_norm(c.source), marketing.utm_key(c.campaign),
         c.id, c.company_id, null::uuid, nullif(lower(btrim(c.email)), '')
    from crm.contacts c
   where c.tenant_id = p_tenant and (nullif(btrim(c.source), '') is not null or marketing.utm_key(c.campaign) is not null)
     and not exists (select 1 from crm.leads l2 where l2.tenant_id = p_tenant and l2.converted_contact_id = c.id)
$$;

-- Entry -> customer
create or replace function analytics.sr_links(p_tenant uuid)
returns table (entry_id uuid, customer_id uuid)
language sql stable security definer set search_path to '' as $$
  with e as (select * from analytics.sr_entries(p_tenant))
  select e.entry_id, ct.customer_id from e join crm.contacts ct on ct.tenant_id = p_tenant and ct.id = e.contact_id where ct.customer_id is not null
  union select e.entry_id, co.customer_id from e join crm.contacts ct on ct.tenant_id = p_tenant and ct.id = e.contact_id
         join crm.companies co on co.tenant_id = p_tenant and co.id = ct.company_id where co.customer_id is not null
  union select e.entry_id, co.customer_id from e join crm.companies co on co.tenant_id = p_tenant and co.id = e.company_id where co.customer_id is not null
  union select e.entry_id, ct.customer_id from e join crm.deals d on d.tenant_id = p_tenant and d.id = e.deal_id
         join crm.contacts ct on ct.tenant_id = p_tenant and ct.id = d.contact_id where ct.customer_id is not null
  union select e.entry_id, co.customer_id from e join crm.deals d on d.tenant_id = p_tenant and d.id = e.deal_id
         join crm.companies co on co.tenant_id = p_tenant and co.id = d.company_id where co.customer_id is not null
  union select e.entry_id, cu.id from e join accounting.customers cu on cu.tenant_id = p_tenant and lower(btrim(cu.email)) = e.email
   where e.email is not null
$$;

-- Customers won from a lead created in the window, with what they paid and what it cost to serve them
create or replace function analytics.sr_customers(p_tenant uuid, p_from date, p_today date)
returns table (customer_id uuid, entry_id uuid, entry_on date, src text, camp text, invoices int, revenue numeric, cogs numeric, costed numeric)
language sql stable security definer set search_path to '' as $$
  with inv as (
    select i.id, i.customer_id, coalesce(i.invoice_date, i.created_at::date) d,
           coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1)) b, i.amount, i.subtotal, i.line_items,
           case when i.status = 'paid' then 1::numeric else least(greatest(coalesce(i.amount_paid, 0) / i.amount, 0), 1) end frac,
           coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), coalesce(nullif(i.exchange_rate, 0), 1)) fx
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0 and i.customer_id is not null
       and coalesce(i.invoice_date, i.created_at::date) <= p_today),
  net as (select inv.*, b * coalesce(nullif(subtotal, 0), amount) / amount sales_net from inv),
  moved as (select m.invoice_id, -sum(m.cost) cost from inventory.movements m join inv on inv.id = m.invoice_id
             where m.tenant_id = p_tenant group by m.invoice_id),
  lines as (
    select inv.id, x->>'item_id' item_id, coalesce((x->>'quantity')::numeric, 1) qty,
           coalesce((x->>'quantity')::numeric, 1) * coalesce((x->>'unit_price')::numeric, 0) * inv.fx line_b
      from inv, jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end) x),
  linecost as (
    select l.id,
           sum(l.line_b) filter (where l.item_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') costed_sales,
           sum(l.qty * coalesce(it.avg_cost, 0)) filter (where it.id is not null) fallback_cost
      from lines l left join inventory.items it on it.tenant_id = p_tenant
           and l.item_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' and it.id = l.item_id::uuid
     group by l.id),
  per_c as (
    select n.customer_id, count(*)::int invoices, min(n.d) first_inv,
           sum(n.sales_net * n.frac) revenue,
           sum(coalesce(m.cost, lc.fallback_cost, 0) * n.frac) cogs,
           sum(least(coalesce(lc.costed_sales, 0), n.sales_net) * n.frac) costed
      from net n left join moved m on m.invoice_id = n.id left join linecost lc on lc.id = n.id
     group by n.customer_id),
  org as (
    select distinct on (l.customer_id) l.customer_id, e.entry_id, e.entry_on, e.src, e.camp
      from analytics.sr_links(p_tenant) l join analytics.sr_entries(p_tenant) e on e.entry_id = l.entry_id
     order by l.customer_id, e.entry_on, e.entry_id)
  select o.customer_id, o.entry_id, o.entry_on, o.src, o.camp, p.invoices, round(p.revenue, 2), round(p.cogs, 2), round(p.costed, 2)
    from org o join per_c p on p.customer_id = o.customer_id
   where o.entry_on between p_from and p_today and p.first_inv >= o.entry_on and p.revenue > 0
$$;

-- One row of the table (a source or a campaign)
create or replace function analytics.sr_row(p_key text, p_label text, p_leads int, p_won int, p_deals int, p_deals_value numeric,
                                            p_rev numeric, p_cogs numeric, p_costed numeric, p_spend numeric)
returns jsonb language sql immutable set search_path to '' as $$
  with x as (
    select coalesce(p_rev, 0) rev, coalesce(p_spend, 0) spend,
           coalesce(p_rev, 0) > 0 and coalesce(p_costed, 0) >= 0.5 * coalesce(p_rev, 0) as known),
  y as (select x.*, case when known then p_rev - coalesce(p_cogs, 0) end margin from x)
  select jsonb_build_object(
    'key', p_key, 'label', coalesce(p_label, p_key), 'leads', p_leads, 'customers', p_won,
    'conversion_pct', case when p_leads > 0 then round(100.0 * p_won / p_leads, 1) end,
    'deals_won', p_deals, 'deals_value', round(coalesce(p_deals_value, 0), 2),
    'revenue', round(rev, 2), 'margin', round(margin, 2),
    'margin_pct', case when margin is not null then round(100 * margin / rev, 1) end,
    'cost_known_pct', case when rev > 0 then round(least(100, 100 * coalesce(p_costed, 0) / rev)) end,
    'spend', round(spend, 2),
    'cost_per_lead', case when spend > 0 and p_leads > 0 then round(spend / p_leads, 2) end,
    'cost_per_customer', case when spend > 0 and p_won > 0 then round(spend / p_won, 2) end,
    'roi_pct', case when spend > 0 and margin is not null then round(100 * (margin - spend) / spend) end,
    'revenue_roi_pct', case when spend > 0 then round(100 * (rev - spend) / spend) end,
    'verdict', case
      when spend <= 0 then 'free'
      when rev <= 0 then 'no_sales'
      when margin is not null then case when margin >= spend then 'pays' else 'loses' end
      when rev < spend then 'loses'
      else 'cost_unknown' end)
  from y
$$;

-- The whole answer for one company. No role check: callers are source_roi (checks) and the monthly job.
create or replace function analytics.sr_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := p_today - 365;
  v_src jsonb; v_camp jsonb; v_tot jsonb; v_unmatched numeric; v_sentence text;
  v_best jsonb; v_worst jsonb;
begin
  with ent as (select * from analytics.sr_entries(p_tenant) where entry_on between v_from and p_today),
  won as (select * from analytics.sr_customers(p_tenant, v_from, p_today)),
  -- won deals that can be traced from a lead (its own deal, or any deal of its contact or company)
  dl as (
    select e.src, e.camp, d.id deal_id, coalesce(d.value, 0) val
      from ent e join crm.deals d on d.tenant_id = p_tenant and d.id = e.deal_id
      join crm.stages s on s.id = d.stage_id and s.kind = 'won'
    union
    select e.src, e.camp, d.id, coalesce(d.value, 0)
      from ent e join crm.deals d on d.tenant_id = p_tenant and d.contact_id = e.contact_id
      join crm.stages s on s.id = d.stage_id and s.kind = 'won'
    union
    select e.src, e.camp, d.id, coalesce(d.value, 0)
      from ent e join crm.deals d on d.tenant_id = p_tenant and d.company_id = e.company_id
      join crm.stages s on s.id = d.stage_id and s.kind = 'won'),
  spend as (
    select marketing.utm_key(sp.utm_campaign) key, sum(sp.amount) amount from marketing.spend sp
     where sp.tenant_id = p_tenant and sp.spent_on between v_from and p_today group by 1
    union all
    select coalesce(marketing.utm_key(c.utm_campaign), marketing.utm_key(c.name)), sum(c.cost) from marketing.campaigns c
     where c.tenant_id = p_tenant and c.cost > 0 and coalesce(c.sent_at, c.started_at, c.created_at)::date between v_from and p_today group by 1),
  spend_k as (select key, sum(amount) amount from spend group by key),
  camp_n as (select camp key, src, count(*)::numeric n from ent where camp is not null group by camp, src),
  camp_t as (select key, sum(n) n from camp_n group by key),
  src_spend as (
    select cn.src key, sum(sk.amount * cn.n / ct.n) amount
      from spend_k sk join camp_n cn on cn.key = sk.key join camp_t ct on ct.key = sk.key group by cn.src),
  s_leads as (select src key, count(*)::int n from ent group by src),
  s_won as (select src key, count(*)::int n, sum(revenue) rev, sum(cogs) cogs, sum(costed) costed from won group by src),
  s_deals as (select src key, count(distinct deal_id)::int n, sum(val) val from (select distinct src, deal_id, val from dl) z group by src),
  c_leads as (select camp key, count(*)::int n from ent where camp is not null group by camp),
  c_won as (select camp key, count(*)::int n, sum(revenue) rev, sum(cogs) cogs, sum(costed) costed from won where camp is not null group by camp),
  c_deals as (select camp key, count(distinct deal_id)::int n, sum(val) val from (select distinct camp, deal_id, val from dl where camp is not null) z group by camp),
  c_keys as (select key from c_leads union select key from spend_k where key is not null),
  c_label as (
    select distinct on (k) k, nm from (
      select coalesce(marketing.utm_key(c.utm_campaign), marketing.utm_key(c.name)) k, c.name nm, c.created_at
        from marketing.campaigns c where c.tenant_id = p_tenant) q order by k, created_at desc),
  s_rows as (
    select analytics.sr_row(l.key, initcap(l.key), l.n, coalesce(w.n, 0), coalesce(d.n, 0), d.val, w.rev, w.cogs, w.costed, ss.amount) r,
           coalesce(w.rev, 0) rev, coalesce(ss.amount, 0) spend
      from s_leads l left join s_won w on w.key = l.key left join s_deals d on d.key = l.key left join src_spend ss on ss.key = l.key),
  c_rows as (
    select analytics.sr_row(k.key, cl.nm, coalesce(l.n, 0), coalesce(w.n, 0), coalesce(d.n, 0), d.val, w.rev, w.cogs, w.costed, sk.amount) r,
           coalesce(w.rev, 0) rev, coalesce(sk.amount, 0) spend
      from c_keys k left join c_leads l on l.key = k.key left join c_won w on w.key = k.key left join c_deals d on d.key = k.key
      left join spend_k sk on sk.key = k.key left join c_label cl on cl.k = k.key)
  select
    coalesce((select jsonb_agg(r order by rev desc, spend desc, r->>'key') from (select * from s_rows order by rev desc, spend desc limit 15) a), '[]'::jsonb),
    coalesce((select jsonb_agg(r order by rev desc, spend desc, r->>'key') from (select * from c_rows order by rev desc, spend desc limit 20) b), '[]'::jsonb),
    coalesce((select sum(amount) from spend_k where key is null or key not in (select key from camp_t)), 0),
    jsonb_build_object('leads', (select count(*) from ent), 'customers', (select count(*) from won),
      'revenue', coalesce((select round(sum(revenue), 2) from won), 0),
      'spend', coalesce((select round(sum(amount), 2) from spend_k), 0),
      'deals_won', (select count(distinct deal_id) from dl))
    into v_src, v_camp, v_unmatched, v_tot;

  v_tot := v_tot || jsonb_build_object('spend_without_leads', round(v_unmatched, 2));

  -- the sentence: the source that paid most, and the worst cost-to-return among rows with a recorded cost
  select r into v_best from jsonb_array_elements(v_src) r where (r->>'revenue')::numeric > 0
    order by (r->>'margin')::numeric desc nulls last, (r->>'revenue')::numeric desc limit 1;
  select r into v_worst from jsonb_array_elements(v_camp) r where r->>'verdict' in ('loses', 'no_sales')
    order by (r->>'spend')::numeric - coalesce((r->>'margin')::numeric, (r->>'revenue')::numeric) desc limit 1;

  v_sentence := case
    when (v_tot->>'leads')::int = 0 then 'No leads with a source were recorded in the last 12 months.'
    when v_best is null then format('%s leads in the last 12 months and none has paid an invoice yet.', v_tot->>'leads')
    else format('%s brought in the most: %s from %s customer%s.', v_best->>'label', to_char((v_best->>'revenue')::numeric, 'FM999,999,999,990'),
                v_best->>'customers', case when v_best->>'customers' = '1' then '' else 's' end) end
    || case when v_worst is not null then
         format(' "%s" cost %s and %s.', v_worst->>'label', to_char((v_worst->>'spend')::numeric, 'FM999,999,999,990'),
                case when v_worst->>'verdict' = 'no_sales' then 'has not brought a paying customer yet'
                     else 'has not paid for itself' end)
       else '' end;

  return jsonb_build_object('currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'from', v_from, 'to', p_today,
    'totals', v_tot, 'sources', v_src, 'campaigns', v_camp, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.source_roi(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.sr_build(p_tenant, current_date);
end $$;

-- Monthly: tell the owners, once a month, about campaigns and sources that cost more than they brought back
create or replace function analytics.source_roi_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; k int; v_key text := to_char(current_date, 'YYYY-MM'); v_lines text; v_count int;
begin
  for t in
    select distinct x.tenant_id from (
      select tenant_id from marketing.spend where spent_on >= current_date - 365
      union select tenant_id from marketing.campaigns where cost > 0 and created_at >= current_date - 365) x
     where exists (select 1 from public.tenant_members m where m.tenant_id = x.tenant_id and m.role = 'owner')
  loop
    begin
      g := analytics.sr_build(t.tenant_id, current_date);
      select count(*), string_agg(format('%s (cost %s, %s)', r->>'label', to_char((r->>'spend')::numeric, 'FM999,999,999,990'),
               case r->>'verdict' when 'no_sales' then 'no paying customer yet'
                    else 'brought back ' || to_char(coalesce((r->>'margin')::numeric, (r->>'revenue')::numeric), 'FM999,999,999,990') end), '; ')
        into v_count, v_lines
        from (select r from jsonb_array_elements(g->'campaigns') r where r->>'verdict' in ('loses', 'no_sales')
               order by (r->>'spend')::numeric desc limit 3) q;
      if v_count > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Marketing that has not paid for itself',
               left('Over the last 12 months: ' || v_lines || '. See Lead source ROI on the CRM page.', 2000),
               '/dashboard/crm#source-roi', 'sourceroi:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      raise warning 'source_roi_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.sr_norm(text), analytics.sr_entries(uuid), analytics.sr_links(uuid),
  analytics.sr_customers(uuid, date, date),
  analytics.sr_row(text, text, int, int, int, numeric, numeric, numeric, numeric, numeric),
  analytics.sr_build(uuid, date), analytics.source_roi_notify_all() from public, anon, authenticated;
revoke all on function analytics.source_roi(uuid) from public, anon;
grant execute on function analytics.source_roi(uuid) to authenticated;

select cron.schedule('source-roi-monthly', '14 9 1 * *', 'select analytics.source_roi_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'source-roi-monthly');
