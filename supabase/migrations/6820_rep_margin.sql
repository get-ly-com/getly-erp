-- 6820 Margin by Salesperson.
--
-- Sales by person already exist in two places: HR > Commissions (hr.commission_lines) pays people on what they sell, and the
-- Discount Doctor (5710) shows how much discount each till operator gives. Neither says what each person's sales actually EARN.
-- A rep who sells a lot at thin margin can look like the best seller while earning less than a smaller seller. This adds:
--   per salesperson   sales, cost, gross margin and margin %, their share of all sales against their share of all margin,
--                     lines sold below cost, and the same margin % for the 90 days before
--   thin volume       a person with at least 15% of sales whose margin % is 5 or more points below the team's (and at least
--                     5 costed lines), i.e. who sells volume at thin margin
-- Who sold what is taken exactly as HR > Commissions takes it (reused, not duplicated): till and shop orders (commerce.orders
-- created_by; paid, packed or shipped; line net after returns) and van sales (inventory.van_sales.rep_user_id; invoice sent,
-- part-paid or paid). Invoices raised in the office do not record a salesperson, so they are left out, as in commissions.
-- Cost is inventory.items.avg_cost, the same cost the Margin Map, Quote margin (5352) and Discount Doctor use. Lines whose
-- product has no average cost are counted in sales but kept out of the margin %, and the share is shown ("costed share").
-- Window: the last 90 days against the 90 days before. Rules only, no AI. Read only, no new tables.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- Every sales line with a salesperson, in base currency, with cost when the product has one
create or replace function analytics.rpm6820_lines(p_tenant uuid, p_from date, p_to date)
returns table (user_id uuid, source text, ref text, d date, item_id uuid, item text, sales numeric, cost numeric)
language sql stable security definer set search_path to '' as $$
  select o.created_by, 'order', '#' || o.number, o.paid_at::date, ol.item_id, ol.name,
         ol.net * (ol.quantity - coalesce(ol.returned, 0)) / nullif(ol.quantity, 0),
         case when i.avg_cost > 0 then (ol.quantity - coalesce(ol.returned, 0)) * i.avg_cost end
    from commerce.orders o
    join commerce.order_lines ol on ol.order_id = o.id and ol.tenant_id = p_tenant
    left join inventory.items i on i.id = ol.item_id and i.tenant_id = p_tenant
   where o.tenant_id = p_tenant and o.status in ('paid', 'packed', 'shipped') and o.created_by is not null
     and o.paid_at::date between p_from and p_to and ol.quantity > coalesce(ol.returned, 0)
  union all
  select vs.rep_user_id, 'van', inv.invoice_number, inv.invoice_date, it.id, l->>'description',
         (l->>'quantity')::numeric * (l->>'unit_price')::numeric * coalesce(nullif(inv.exchange_rate, 0), 1),
         case when it.avg_cost > 0 then (l->>'quantity')::numeric * it.avg_cost end
    from inventory.van_sales vs
    join accounting.invoices inv on inv.id = vs.invoice_id and inv.tenant_id = p_tenant
    cross join lateral jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end) l
    left join inventory.items it on it.tenant_id = p_tenant
      and it.id = case when coalesce(l->>'item_id', '') ~ '^[0-9a-f-]{36}$' then (l->>'item_id')::uuid end
   where vs.tenant_id = p_tenant and vs.rep_user_id is not null and inv.status in ('sent', 'partial', 'paid')
     and inv.invoice_date between p_from and p_to
     and coalesce(l->>'quantity', '') ~ '^[0-9]+(\.[0-9]+)?$' and coalesce(l->>'unit_price', '') ~ '^[0-9]+(\.[0-9]+)?$'
     and (l->>'quantity')::numeric * (l->>'unit_price')::numeric > 0
$$;

-- The whole answer for one company. No role check: callers are rpm6820_report (checks) and the daily job.
create or replace function analytics.rpm6820_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_days constant int := 90;
  c_share constant numeric := 0.15;     -- "sells volume": at least 15% of all sales
  c_gap constant numeric := 5;          -- "thin": margin % at least 5 points under the team
  c_min_lines constant int := 5;        -- enough costed lines to judge
  v_from date := p_today - c_days + 1;
  v_prev date := p_today - 2 * c_days + 1;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_sales numeric; v_costed numeric; v_cost numeric; v_team numeric; v_people jsonb; v_thin jsonb; v_sentence text; v_n int;
begin
  select coalesce(sum(l.sales), 0), coalesce(sum(l.sales) filter (where l.cost is not null), 0), coalesce(sum(l.cost), 0)
    into v_sales, v_costed, v_cost from analytics.rpm6820_lines(p_tenant, v_from, p_today) l;

  if v_sales <= 0 then
    return jsonb_build_object('status', 'no_sales', 'currency', v_cur, 'from', v_from, 'to', p_today, 'days', c_days,
      'sentence', 'No sales with a salesperson in the last 90 days.', 'people', '[]'::jsonb, 'thin', '[]'::jsonb);
  end if;
  v_team := case when v_costed > 0 then round(100 * (v_costed - v_cost) / v_costed, 1) end;

  with t as (
    select l.user_id, l.d >= v_from cur, l.sales, l.cost from analytics.rpm6820_lines(p_tenant, v_prev, p_today) l),
  p as (
    select t.user_id,
           count(*) filter (where cur) lines, count(*) filter (where cur and cost is not null) costed_lines,
           coalesce(sum(sales) filter (where cur), 0) sales,
           coalesce(sum(sales) filter (where cur and cost is not null), 0) costed,
           coalesce(sum(cost) filter (where cur), 0) cost,
           count(*) filter (where cur and cost is not null and sales < cost) below_n,
           coalesce(sum(cost - sales) filter (where cur and cost is not null and sales < cost), 0) below_loss,
           coalesce(sum(sales) filter (where not cur and cost is not null), 0) p_costed,
           coalesce(sum(cost) filter (where not cur), 0) p_cost
      from t group by t.user_id),
  q as (
    select p.*, p.costed - p.cost margin,
           case when p.costed > 0 then round(100 * (p.costed - p.cost) / p.costed, 1) end margin_pct,
           case when p.p_costed > 0 then round(100 * (p.p_costed - p.p_cost) / p.p_costed, 1) end prev_pct,
           p.sales / v_sales sales_share
      from p where p.sales > 0),
  r as (
    select q.*, case when v_costed - v_cost <> 0 then q.margin / (v_costed - v_cost) end margin_share,
           (q.sales_share >= c_share and q.costed_lines >= c_min_lines and v_team is not null
              and q.margin_pct is not null and q.margin_pct <= v_team - c_gap) thin
      from q)
  select coalesce(jsonb_agg(jsonb_build_object(
           'user_id', r.user_id, 'name', inventory.rt_user_name(r.user_id),
           'lines', r.lines, 'sales', round(r.sales, 2), 'cost', round(r.cost, 2), 'margin', round(r.margin, 2),
           'margin_pct', r.margin_pct, 'prev_margin_pct', r.prev_pct,
           'sales_share_pct', round(100 * r.sales_share, 1),
           'margin_share_pct', case when r.margin_share is not null then round(100 * r.margin_share, 1) end,
           'costed_share_pct', round(100 * r.costed / r.sales, 1),
           'below_cost_lines', r.below_n, 'below_cost_loss', round(r.below_loss, 2),
           'thin', r.thin, 'gap_pts', case when r.margin_pct is not null and v_team is not null then round(v_team - r.margin_pct, 1) end)
           order by r.sales desc), '[]'::jsonb)
    into v_people from r;

  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_thin from jsonb_array_elements(v_people) x where (x->>'thin')::boolean;
  v_n := jsonb_array_length(v_thin);

  v_sentence := case
    when v_team is null then 'Products sold have no average cost yet, so margin per salesperson cannot be worked out.'
    when v_n = 0 then format('No one sells volume at thin margin. Team margin is %s%% over the last 90 days.', v_team)
    else format('%s sells %s%% of sales but at %s%% margin, against %s%% for the team.',
           v_thin->0->>'name', v_thin->0->>'sales_share_pct', v_thin->0->>'margin_pct', v_team)
         || case when v_n > 1 then format(' %s more salesperson%s also below.', v_n - 1, case when v_n = 2 then ' is' else 's are' end) else '' end
  end;

  return jsonb_build_object(
    'status', case when v_team is null then 'no_cost' when v_n > 0 then 'thin' else 'ok' end,
    'currency', v_cur, 'from', v_from, 'to', p_today, 'days', c_days,
    'sales', round(v_sales, 2), 'margin', round(v_costed - v_cost, 2), 'team_margin_pct', v_team,
    'costed_share_pct', round(100 * v_costed / v_sales, 1),
    'rules', jsonb_build_object('min_sales_share_pct', 100 * c_share, 'gap_pts', c_gap, 'min_costed_lines', c_min_lines),
    'people', v_people, 'thin', v_thin, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.rpm6820_report(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.rpm6820_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month about each salesperson selling volume at thin margin.
create or replace function analytics.rpm6820_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; x jsonb; n int := 0; c int; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from commerce.orders o where o.tenant_id = m.tenant_id and o.created_by is not null and o.paid_at >= current_date - 90)
            or exists (select 1 from inventory.van_sales v where v.tenant_id = m.tenant_id and v.created_at >= current_date - 90))
  loop
    begin
      g := analytics.rpm6820_build(t.tenant_id, current_date);
      for x in select * from jsonb_array_elements(coalesce(g->'thin', '[]'::jsonb)) loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               (x->>'name') || ' sells at thin margin',
               format('%s made %s%% of sales in the last 90 days at %s%% margin, against %s%% for the team.',
                      x->>'name', x->>'sales_share_pct', x->>'margin_pct', g->>'team_margin_pct'),
               '/dashboard/analytics/margin-map#rep-margin', 'rpm6820:thin:' || v_key || ':' || (x->>'user_id'), 'insights'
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

revoke all on function analytics.rpm6820_lines(uuid, date, date), analytics.rpm6820_build(uuid, date),
  analytics.rpm6820_notify_all() from public, anon, authenticated;
revoke all on function analytics.rpm6820_report(uuid) from public, anon;
grant execute on function analytics.rpm6820_report(uuid) to authenticated;

select cron.schedule('rpm6820-rep-margin-daily', '36 12 * * *', 'select analytics.rpm6820_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'rpm6820-rep-margin-daily');
