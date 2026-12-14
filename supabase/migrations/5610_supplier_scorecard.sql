-- 5610 Supplier scorecard: backups, credit notes and a daily watch.
-- The Inventory screen "Supplier Performance" already scores every supplier (procure.supplier_scorecard, 1633:
-- on time 50, returns and rejects 30, price on orders 20). This does not make a second score. It uses that score
-- as the single source and adds what the screen does not have:
--   * credit notes: supplier credits (accounting.vendor_credits) as a share of what was billed in the last 12 months;
--   * price rises on bills, taken from Price creep (analytics.price_creep, 5400/5401), not re-worked here;
--   * backups: for each supplier, the other suppliers who billed the same items, best score first;
--   * trend: the score a week or more ago, kept by a daily job, and a warning to the owner when a supplier turns
--     red or drops 15+ points.
-- Rules only, no AI. Same access as the CEO view (owner, admin, accountant).

create table if not exists analytics.supplier_score_snapshots (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  vendor_id uuid not null references accounting.vendors(id) on delete cascade,
  snap_date date not null default current_date,
  score numeric not null,
  risk text,
  primary key (tenant_id, vendor_id, snap_date)
);
alter table analytics.supplier_score_snapshots enable row level security;
revoke all on analytics.supplier_score_snapshots from public, anon, authenticated;

create or replace function analytics.supplier_score_board(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_from date := current_date - 365; v_rows jsonb; v_creep jsonb;
begin
  v_creep := analytics.price_creep(p_tenant, 12, 3, false) -> 'items';

  with sc as (
    select s.vendor_id, s.name, s.score, s.on_time_pct, s.timed_deliveries, s.return_pct, s.risk_level, s.spend, s.last_delivery
      from procure.supplier_scorecard(p_tenant) s
  ), keys as (
    select distinct b.vendor_id,
           coalesce(nullif(x->>'item_id', ''), lower(regexp_replace(btrim(x->>'description'), '\s+', ' ', 'g'))) item_key
      from accounting.bills b
      cross join lateral jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) x
     where b.tenant_id = p_tenant and b.bill_date >= v_from and b.vendor_id is not null
       and coalesce(b.status, '') not in ('void', 'cancelled', 'draft')
       and coalesce(nullif(x->>'item_id', ''), btrim(x->>'description'), '') <> ''
  ), billed as (
    select b.vendor_id, sum(coalesce(b.base_amount, b.amount)) amt
      from accounting.bills b
     where b.tenant_id = p_tenant and b.bill_date >= v_from and coalesce(b.status, '') not in ('void', 'cancelled', 'draft')
     group by 1
  ), cr as (
    select b.vendor_id, count(*) n, sum(coalesce(c.base_amount, c.amount)) amt
      from accounting.vendor_credits c join accounting.bills b on b.id = c.bill_id
     where c.tenant_id = p_tenant and c.voided_at is null and c.credit_date >= v_from
     group by 1
  ), creep as (
    select (e->>'vendor_id')::uuid vendor_id, count(*) items, max((e->>'rise_pct')::numeric) worst_pct,
           sum((e->>'next_year')::numeric) next_year,
           (array_agg(e->>'item' order by (e->>'next_year')::numeric desc))[1] worst_item
      from jsonb_array_elements(coalesce(v_creep, '[]'::jsonb)) e group by 1
  ), prev as (
    select distinct on (p.vendor_id) p.vendor_id, p.score, p.snap_date
      from analytics.supplier_score_snapshots p
     where p.tenant_id = p_tenant and p.snap_date <= current_date - 7 and p.snap_date >= current_date - 90
     order by p.vendor_id, p.snap_date desc
  ), base as (
    select sc.*, coalesce(bd.amt, 0) billed, cr.n credit_notes, coalesce(cr.amt, 0) credited,
           case when bd.amt > 0 then round(100 * coalesce(cr.amt, 0) / bd.amt, 1) end credit_pct,
           coalesce(cp.items, 0) rising_items, cp.worst_pct, cp.worst_item, coalesce(cp.next_year, 0) rise_cost_next_year,
           pv.score prev_score, pv.snap_date prev_date
      from sc left join billed bd using (vendor_id) left join cr using (vendor_id)
              left join creep cp using (vendor_id) left join prev pv using (vendor_id)
     where sc.score is not null or coalesce(sc.spend, 0) > 0 or bd.amt > 0
  ), top as (
    select * from base order by (risk_level = 'red') desc nulls last, spend desc nulls last limit 200
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'vendor_id', t.vendor_id, 'name', t.name, 'score', t.score, 'risk', t.risk_level,
           'on_time_pct', t.on_time_pct, 'timed_deliveries', t.timed_deliveries, 'return_pct', t.return_pct,
           'spend', round(coalesce(t.spend, 0), 2), 'billed', round(t.billed, 2), 'last_delivery', t.last_delivery,
           'credit_notes', coalesce(t.credit_notes, 0), 'credited', round(t.credited, 2), 'credit_pct', t.credit_pct,
           'rising_items', t.rising_items, 'worst_rise_pct', t.worst_pct, 'worst_item', t.worst_item,
           'rise_cost_next_year', round(t.rise_cost_next_year, 2),
           'prev_score', t.prev_score, 'prev_date', t.prev_date,
           'change', case when t.score is not null and t.prev_score is not null then round(t.score - t.prev_score, 1) end,
           'backups', (select coalesce(jsonb_agg(jsonb_build_object('vendor_id', z.vendor_id, 'name', z.name, 'score', z.score,
                                'risk', z.risk_level, 'shared_items', z.shared) order by z.score desc, z.shared desc), '[]'::jsonb)
                         from (select o.vendor_id, osc.name, osc.score, osc.risk_level, count(*) shared
                                 from keys a join keys o on o.item_key = a.item_key and o.vendor_id <> a.vendor_id
                                 join sc osc on osc.vendor_id = o.vendor_id and osc.score is not null
                                where a.vendor_id = t.vendor_id
                                group by o.vendor_id, osc.name, osc.score, osc.risk_level
                                order by osc.score desc, count(*) desc limit 3) z)
         ) order by (t.risk_level = 'red') desc nulls last, t.spend desc nulls last), '[]'::jsonb)
    into v_rows from top t;

  return jsonb_build_object(
    'role', v_role, 'base', accounting.base_currency(p_tenant), 'from', v_from, 'suppliers', v_rows,
    'summary', jsonb_build_object(
      'scored', (select count(*) from jsonb_array_elements(v_rows) s where s->>'score' is not null),
      'red', (select count(*) from jsonb_array_elements(v_rows) s where s->>'risk' = 'red'),
      'yellow', (select count(*) from jsonb_array_elements(v_rows) s where s->>'risk' = 'yellow'),
      'green', (select count(*) from jsonb_array_elements(v_rows) s where s->>'risk' = 'green'),
      'spend_on_red', (select coalesce(sum((s->>'spend')::numeric), 0) from jsonb_array_elements(v_rows) s where s->>'risk' = 'red'),
      'credited', (select coalesce(sum((s->>'credited')::numeric), 0) from jsonb_array_elements(v_rows) s),
      'rise_cost_next_year', (select coalesce(sum((s->>'rise_cost_next_year')::numeric), 0) from jsonb_array_elements(v_rows) s),
      'with_backup', (select count(*) from jsonb_array_elements(v_rows) s where jsonb_array_length(s->'backups') > 0 and s->>'risk' = 'red')));
end $$;

-- Daily: keep today's scores, then warn each owner (at most 5 per company) about a supplier that turned red since
-- the last run or lost 15+ points against a snapshot a week or more old. Names the best backup when there is one.
create or replace function analytics.supplier_score_watch_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; s jsonb; n int := 0; k int; v_board jsonb; v_prev record; v_wk record; v_why text; v_bk jsonb;
begin
  delete from analytics.supplier_score_snapshots where snap_date < current_date - 400;
  for t in
    select distinct on (m.tenant_id) m.tenant_id, m.user_id
      from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id and b.bill_date >= current_date - 365)
     order by m.tenant_id, m.user_id
  loop
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', t.user_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
      perform set_config('request.jwt.claim.sub', t.user_id::text, true);
      v_board := analytics.supplier_score_board(t.tenant_id);
      k := 0;
      for s in select x from jsonb_array_elements(v_board->'suppliers') x where x->>'score' is not null loop
        select p.score, p.risk into v_prev from analytics.supplier_score_snapshots p
         where p.tenant_id = t.tenant_id and p.vendor_id = (s->>'vendor_id')::uuid and p.snap_date < current_date
         order by p.snap_date desc limit 1;
        v_why := null;
        if s->>'risk' = 'red' and (v_prev.score is null or v_prev.risk is distinct from 'red') then
          v_why := 'now rated red';
        elsif s->>'prev_score' is not null and (s->>'prev_score')::numeric - (s->>'score')::numeric >= 15 then
          v_why := 'down ' || round((s->>'prev_score')::numeric - (s->>'score')::numeric) || ' points since ' || to_char((s->>'prev_date')::date, 'FMDD Mon');
        end if;
        if v_why is not null and k < 5 and coalesce((s->>'spend')::numeric, 0) > 0 then
          v_bk := s->'backups'->0;
          insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
          select t.tenant_id, m.user_id,
                 'Supplier ' || (s->>'name') || ' is ' || v_why,
                 'Score ' || (s->>'score') || ' of 100.'
                   || case when v_bk is not null then ' Backup on the same items: ' || (v_bk->>'name') || ' (score ' || (v_bk->>'score') || ').'
                           else ' No other supplier has billed the same items yet.' end,
                 '/dashboard/inventory/supplier-performance#backups',
                 'supscore:' || (s->>'vendor_id') || ':' || to_char(current_date, 'IYYY-IW'), 'insights'
            from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
          on conflict do nothing;
          k := k + 1; n := n + 1;
        end if;
        insert into analytics.supplier_score_snapshots (tenant_id, vendor_id, snap_date, score, risk)
        values (t.tenant_id, (s->>'vendor_id')::uuid, current_date, (s->>'score')::numeric, s->>'risk')
        on conflict (tenant_id, vendor_id, snap_date) do update set score = excluded.score, risk = excluded.risk;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  return n;
end $$;

revoke all on function analytics.supplier_score_watch_all() from public, anon, authenticated;
revoke all on function analytics.supplier_score_board(uuid) from public, anon;
grant execute on function analytics.supplier_score_board(uuid) to authenticated;

select cron.schedule('supplier-score-daily', '30 6 * * *', 'select analytics.supplier_score_watch_all()')
 where not exists (select 1 from cron.job where jobname = 'supplier-score-daily');
