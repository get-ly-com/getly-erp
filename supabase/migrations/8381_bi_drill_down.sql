-- 8381 BI drill-down: from a month total on the cross-module view (8380) down to who it was with, then to the documents.
--   level 'who'   top 25 customers (sales), suppliers (purchases) or categories (expenses) for that month, with share of month
--   level 'docs'  up to 100 invoices, register sales, bills or expenses for that month and that name
-- Same rules as 8380 so the numbers add up to the mart. Owners, admins and accountants (analytics.ceo_role). Rules only.

-- Internal: every line behind one module and month, with its grouping name.
create or replace function analytics.bi8381_lines(p_tenant uuid, p_module text, p_month date)
returns table (who text, ref text, on_date date, amount numeric, kind text)
language sql stable security definer set search_path to '' as $f$
  select coalesce(nullif(btrim(i.customer_name), ''), 'Unnamed customer'), coalesce(i.invoice_number, 'Invoice'),
         coalesce(i.invoice_date, i.created_at::date), coalesce(i.base_amount, i.amount, 0), 'Invoice'
    from accounting.invoices i
   where p_module = 'sales' and i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
     and date_trunc('month', coalesce(i.invoice_date, i.created_at::date))::date = p_month
  union all
  select 'Register sales', 'Sale ' || left(o.id::text, 8), o.created_at::date, greatest(coalesce(o.total, 0) - coalesce(o.refunded, 0), 0), 'Register sale'
    from commerce.orders o
   where p_module = 'sales' and o.tenant_id = p_tenant and o.channel = 'pos' and o.status not in ('cancelled', 'refunded')
     and date_trunc('month', o.created_at)::date = p_month
  union all
  select coalesce(v.name, 'Unnamed supplier'), coalesce(b.bill_number, 'Bill'), b.bill_date, coalesce(b.base_amount, b.amount, 0), 'Bill'
    from accounting.bills b left join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = b.tenant_id
   where p_module = 'purchases' and b.tenant_id = p_tenant and b.status not in ('void', 'draft')
     and date_trunc('month', b.bill_date)::date = p_month
  union all
  select coalesce(nullif(btrim(e.category), ''), 'No category'), coalesce(nullif(btrim(e.description), ''), 'Expense'), e.expense_date, e.amount, 'Expense'
    from accounting.expenses e
   where p_module = 'expenses' and e.tenant_id = p_tenant and e.amount > 0 and date_trunc('month', e.expense_date)::date = p_month
$f$;

create or replace function analytics.bi8381_drill(p_tenant uuid, p_module text, p_month date, p_who text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_total numeric; v_rows jsonb; v_month date;
begin
  perform analytics.ceo_role(p_tenant);
  if p_module not in ('sales', 'purchases', 'expenses') then raise exception 'Pick sales, purchases or expenses'; end if;
  if p_month is null then raise exception 'Pick a month'; end if;
  v_month := date_trunc('month', p_month)::date;

  select coalesce(sum(amount), 0) into v_total from analytics.bi8381_lines(p_tenant, p_module, v_month);

  if p_who is null then
    select coalesce(jsonb_agg(jsonb_build_object('who', who, 'amount', round(amt, 2), 'docs', n,
             'share', round(amt / nullif(v_total, 0), 4)) order by amt desc), '[]'::jsonb)
      into v_rows
      from (select who, sum(amount) amt, count(*)::int n from analytics.bi8381_lines(p_tenant, p_module, v_month)
             group by who order by sum(amount) desc limit 25) g;
    return jsonb_build_object('level', 'who', 'module', p_module, 'month', v_month, 'total', round(v_total, 2), 'rows', v_rows);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('ref', ref, 'date', on_date, 'amount', round(amount, 2), 'kind', kind)
           order by on_date, ref), '[]'::jsonb)
    into v_rows
    from (select * from analytics.bi8381_lines(p_tenant, p_module, v_month) where who = p_who order by amount desc limit 100) d;
  return jsonb_build_object('level', 'docs', 'module', p_module, 'month', v_month, 'who', p_who, 'total', round(v_total, 2), 'rows', v_rows);
end $$;

revoke all on function analytics.bi8381_lines(uuid, text, date) from public, anon, authenticated;
revoke all on function analytics.bi8381_drill(uuid, text, date, text) from public, anon;
grant execute on function analytics.bi8381_drill(uuid, text, date, text) to authenticated;
