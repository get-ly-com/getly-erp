-- 8380 BI data mart: one small monthly summary table across modules, so analytics screens read a few hundred rows
-- instead of scanning every invoice, bill, expense and register sale each time.
--   sales      accounting.invoices (sent, partial, paid; base_amount, else amount) by invoice_date
--              plus register sales commerce.orders channel 'pos' not cancelled/refunded, total less refunded, by created_at
--              (register sales are not invoiced, so the two never count the same sale twice)
--   purchases  accounting.bills not void or draft (base_amount, else amount) by bill_date
--   expenses   accounting.expenses amount > 0 by expense_date
-- Last 24 months. Rebuilt nightly and on demand (owners, admins, accountants via analytics.ceo_role). Rules only, no AI.

create table if not exists analytics.bi_month_mart (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  month date not null,
  module text not null check (module in ('sales', 'purchases', 'expenses')),
  amount numeric not null default 0,
  docs int not null default 0,
  refreshed_at timestamptz not null default now(),
  primary key (tenant_id, month, module)
);

alter table analytics.bi_month_mart enable row level security;
drop policy if exists bi_month_mart_read on analytics.bi_month_mart;
create policy bi_month_mart_read on analytics.bi_month_mart for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = bi_month_mart.tenant_id and m.user_id = auth.uid()));
revoke all on analytics.bi_month_mart from public, anon;
grant select on analytics.bi_month_mart to authenticated;

-- Internal: rebuild one company's mart.
create or replace function analytics.bi8380_build(p_tenant uuid)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  c_months constant int := 24;
  v_from date := (date_trunc('month', current_date) - make_interval(months => c_months - 1))::date;
  n int;
begin
  delete from analytics.bi_month_mart where tenant_id = p_tenant;
  insert into analytics.bi_month_mart (tenant_id, month, module, amount, docs)
  select p_tenant, x.m, x.module, round(sum(x.amt), 2), count(*)::int
    from (
      select date_trunc('month', coalesce(i.invoice_date, i.created_at::date))::date m, 'sales' module,
             coalesce(i.base_amount, i.amount, 0) amt
        from accounting.invoices i
       where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
         and coalesce(i.invoice_date, i.created_at::date) >= v_from
      union all
      select date_trunc('month', o.created_at)::date, 'sales', greatest(coalesce(o.total, 0) - coalesce(o.refunded, 0), 0)
        from commerce.orders o
       where o.tenant_id = p_tenant and o.channel = 'pos' and o.status not in ('cancelled', 'refunded') and o.created_at >= v_from
      union all
      select date_trunc('month', b.bill_date)::date, 'purchases', coalesce(b.base_amount, b.amount, 0)
        from accounting.bills b
       where b.tenant_id = p_tenant and b.status not in ('void', 'draft') and b.bill_date >= v_from
      union all
      select date_trunc('month', e.expense_date)::date, 'expenses', e.amount
        from accounting.expenses e
       where e.tenant_id = p_tenant and e.amount > 0 and e.expense_date >= v_from
    ) x
   group by x.m, x.module;
  get diagnostics n = row_count;
  return n;
end $$;

-- Rebuild now (button on the screen).
create or replace function analytics.bi8380_refresh(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare n int;
begin
  perform analytics.ceo_role(p_tenant);
  n := analytics.bi8380_build(p_tenant);
  return jsonb_build_object('rows', n, 'refreshed_at', now());
end $$;

-- Cross-module view: month by month sales, purchases, expenses and what is left, with a plain Why? for the latest change.
create or replace function analytics.bi8380_overview(p_tenant uuid, p_months int default 12)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_months int := least(greatest(coalesce(p_months, 12), 3), 24);
  v_rows jsonb; v_at timestamptz; v_why text; a record; b record;
begin
  perform analytics.ceo_role(p_tenant);
  select max(refreshed_at) into v_at from analytics.bi_month_mart where tenant_id = p_tenant;

  with months as (
    select (date_trunc('month', current_date) - make_interval(months => g))::date m from generate_series(0, v_months - 1) g
  ), piv as (
    select mo.m,
           coalesce(sum(t.amount) filter (where t.module = 'sales'), 0) sales,
           coalesce(sum(t.amount) filter (where t.module = 'purchases'), 0) purchases,
           coalesce(sum(t.amount) filter (where t.module = 'expenses'), 0) expenses,
           coalesce(sum(t.docs), 0)::int docs
      from months mo left join analytics.bi_month_mart t on t.tenant_id = p_tenant and t.month = mo.m
     group by mo.m
  )
  select coalesce(jsonb_agg(jsonb_build_object('month', m, 'sales', sales, 'purchases', purchases, 'expenses', expenses,
           'left_over', sales - purchases - expenses, 'docs', docs) order by m desc), '[]'::jsonb)
    into v_rows from piv;

  -- Why?: compare last full month with the month before, name the biggest mover.
  select (x->>'sales')::numeric s, (x->>'purchases')::numeric p, (x->>'expenses')::numeric e, x->>'month' m into a
    from jsonb_array_elements(v_rows) with ordinality j(x, k) where k = 2;
  select (x->>'sales')::numeric s, (x->>'purchases')::numeric p, (x->>'expenses')::numeric e into b
    from jsonb_array_elements(v_rows) with ordinality j(x, k) where k = 3;
  if a.m is not null and b.s is not null then
    v_why := case
      when abs(a.s - b.s) >= greatest(abs(a.p - b.p), abs(a.e - b.e)) then
        format('Sales moved most in %s: %s vs %s the month before.', to_char(a.m::date, 'FMMonth YYYY'), round(a.s, 2), round(b.s, 2))
      when abs(a.p - b.p) >= abs(a.e - b.e) then
        format('Purchases moved most in %s: %s vs %s the month before.', to_char(a.m::date, 'FMMonth YYYY'), round(a.p, 2), round(b.p, 2))
      else
        format('Expenses moved most in %s: %s vs %s the month before.', to_char(a.m::date, 'FMMonth YYYY'), round(a.e, 2), round(b.e, 2))
    end;
  end if;

  return jsonb_build_object('refreshed_at', v_at, 'months', v_rows, 'why', coalesce(v_why, 'Not enough history yet to compare months.'),
    'rule', 'Left over = sales minus purchases minus expenses. Sales = invoices sent or paid plus register sales. Last full month vs the one before.');
end $$;

create or replace function analytics.bi8380_refresh_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; n int := 0;
begin
  for t in select distinct m.tenant_id from public.tenant_members m where m.role = 'owner' loop
    begin
      perform analytics.bi8380_build(t.tenant_id);
      n := n + 1;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.bi8380_build(uuid), analytics.bi8380_refresh_all() from public, anon, authenticated;
revoke all on function analytics.bi8380_refresh(uuid), analytics.bi8380_overview(uuid, int) from public, anon;
grant execute on function analytics.bi8380_refresh(uuid), analytics.bi8380_overview(uuid, int) to authenticated;

select cron.schedule('bi-month-mart-nightly', '17 2 * * *', 'select analytics.bi8380_refresh_all()')
 where not exists (select 1 from cron.job where jobname = 'bi-month-mart-nightly');
