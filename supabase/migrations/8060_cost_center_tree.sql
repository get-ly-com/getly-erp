-- 8060 Cost center tree, cost rollup and profit by cost center.
--
-- Competitor gap (register section 7): cost center hierarchies, cost rollup, profitability analysis.
-- Cost centers (accounting.cost_centers, migration 009) were a flat list. This adds an optional parent so a company can
-- build a tree (Company > Region > Branch > Department) and see income, costs and profit for each center, both on its
-- own and rolled up with everything under it.
--
--   own figures    posted ledger lines tagged with the center (accounting.journal_lines.cost_center_id), closing entries
--                  left out, between the chosen dates. Income = credit - debit on revenue accounts, cost = debit - credit
--                  on expense accounts. Same filters as accounting.budget_month_variance and 6990 budget overrun.
--   rolled up      own figures plus those of every center below it.
--   status (rules) loss when rolled-up profit is below zero, thin when margin is under 10 percent, cost only when there
--                  is cost but no income (a support department), otherwise healthy. Each row carries a plain Why? line.
--
-- Reused, not rebuilt: allocations (110) move shared costs into centers first; this only reads the posted result.
-- Reads: owners, admins and accountants (analytics.ceo_role). Moving a center in the tree: accounting.require_manager.
-- A center can never be its own ancestor (checked on every move). Undo: supabase/rollback/8060_cost_center_tree_down.sql

alter table accounting.cost_centers add column if not exists parent_id uuid references accounting.cost_centers(id) on delete set null;
alter table accounting.cost_centers drop constraint if exists cost_centers_parent_not_self;
alter table accounting.cost_centers add constraint cost_centers_parent_not_self check (parent_id is null or parent_id <> id);
create index if not exists ix_cost_centers_parent on accounting.cost_centers (parent_id);

-- Move a center under another one (or to the top with p_parent = null).
create or replace function accounting.cc8060_set_parent(p_tenant uuid, p_center uuid, p_parent uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_hit boolean;
begin
  perform accounting.require_manager(p_tenant);
  if not exists (select 1 from accounting.cost_centers where id = p_center and tenant_id = p_tenant) then
    raise exception 'Cost center not found' using errcode = 'P0002';
  end if;
  if p_parent is not null then
    if not exists (select 1 from accounting.cost_centers where id = p_parent and tenant_id = p_tenant) then
      raise exception 'Parent cost center not found' using errcode = 'P0002';
    end if;
    -- Walk up from the new parent; meeting the center means the move would make a loop.
    with recursive up as (
      select c.id, c.parent_id, 1 lvl from accounting.cost_centers c where c.id = p_parent and c.tenant_id = p_tenant
      union all
      select c.id, c.parent_id, up.lvl + 1 from accounting.cost_centers c join up on c.id = up.parent_id
       where c.tenant_id = p_tenant and up.lvl < 50)
    select exists (select 1 from up where up.id = p_center) into v_hit;
    if v_hit then
      raise exception 'A cost center cannot sit under itself or under one of its own sub-centers' using errcode = '22023';
    end if;
  end if;
  update accounting.cost_centers set parent_id = p_parent where id = p_center and tenant_id = p_tenant;
  return jsonb_build_object('id', p_center, 'parent_id', p_parent);
end $$;

-- Own and rolled-up income, cost and profit per center. No role check (callers do it).
create or replace function accounting.cc8060_rows(p_tenant uuid, p_from date, p_to date)
returns table (id uuid, code text, name text, parent_id uuid, depth int, path text, is_active boolean,
               own_revenue numeric, own_cost numeric, revenue numeric, cost numeric, children int)
language sql stable security definer set search_path to '' as $$
  with recursive cc as (
    select c.id, c.code, c.name, c.parent_id, c.is_active from accounting.cost_centers c where c.tenant_id = p_tenant
  ), tree as (
    select cc.id, 0 depth, cc.code::text path from cc where cc.parent_id is null
    union all
    select cc.id, tree.depth + 1, tree.path || ' / ' || cc.code from cc join tree on cc.parent_id = tree.id where tree.depth < 50
  ), pairs as (   -- (ancestor, descendant), every center is its own descendant
    select cc.id anc, cc.id des, 0 lvl from cc
    union all
    select pairs.anc, cc.id, pairs.lvl + 1 from pairs join cc on cc.parent_id = pairs.des where pairs.lvl < 50
  ), own as (
    select jl.cost_center_id cid,
           coalesce(sum(jl.credit - jl.debit) filter (where a.type = 'revenue'), 0) rev,
           coalesce(sum(jl.debit - jl.credit) filter (where a.type = 'expense'), 0) cst
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.source_type <> 'closing'
       and jl.cost_center_id is not null and e.entry_date between p_from and p_to
     group by jl.cost_center_id
  )
  select cc.id, cc.code, cc.name, cc.parent_id, coalesce(t.depth, 0), coalesce(t.path, cc.code), cc.is_active,
         coalesce(o.rev, 0), coalesce(o.cst, 0),
         coalesce((select sum(o2.rev) from pairs p join own o2 on o2.cid = p.des where p.anc = cc.id), 0),
         coalesce((select sum(o2.cst) from pairs p join own o2 on o2.cid = p.des where p.anc = cc.id), 0),
         (select count(*)::int from cc k where k.parent_id = cc.id)
    from cc left join tree t on t.id = cc.id left join own o on o.cid = cc.id
$$;

-- What the Cost center profit page reads.
create or replace function accounting.cost_center_profit(p_tenant uuid, p_from date default null, p_to date default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_from date := coalesce(p_from, date_trunc('year', current_date)::date); v_to date := coalesce(p_to, current_date);
  v_out jsonb; v_untagged jsonb; v_total_cost numeric;
begin
  perform analytics.ceo_role(p_tenant);
  if v_to < v_from then raise exception 'The end date is before the start date' using errcode = '22023'; end if;
  if v_to - v_from > 3660 then raise exception 'Pick a range of ten years or less' using errcode = '22023'; end if;

  select coalesce(sum(r.own_cost), 0) into v_total_cost from accounting.cc8060_rows(p_tenant, v_from, v_to) r;

  select jsonb_build_object(
      'revenue', coalesce(sum(jl.credit - jl.debit) filter (where a.type = 'revenue'), 0),
      'cost', coalesce(sum(jl.debit - jl.credit) filter (where a.type = 'expense'), 0))
    into v_untagged
    from accounting.journal_lines jl
    join accounting.journal_entries e on e.id = jl.entry_id
    join accounting.accounts a on a.id = jl.account_id
   where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.source_type <> 'closing'
     and jl.cost_center_id is null and e.entry_date between v_from and v_to;

  with r as (
    select x.*, x.revenue - x.cost profit,
           case when x.revenue > 0 then round(100 * (x.revenue - x.cost) / x.revenue, 1) end margin,
           case when x.revenue = 0 and x.cost = 0 then 'quiet'
                when x.revenue = 0 then 'cost only'
                when x.revenue - x.cost < 0 then 'loss'
                when (x.revenue - x.cost) / x.revenue < 0.10 then 'thin'
                else 'healthy' end status
      from accounting.cc8060_rows(p_tenant, v_from, v_to) x)
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'from', v_from, 'to', v_to,
    'untagged', v_untagged,
    'centers', coalesce(jsonb_agg(jsonb_build_object(
        'id', r.id, 'code', r.code, 'name', r.name, 'parent_id', r.parent_id, 'depth', r.depth, 'path', r.path,
        'is_active', r.is_active, 'children', r.children,
        'own_revenue', round(r.own_revenue, 2), 'own_cost', round(r.own_cost, 2),
        'revenue', round(r.revenue, 2), 'cost', round(r.cost, 2), 'profit', round(r.profit, 2), 'margin_pct', r.margin,
        'cost_share_pct', case when v_total_cost > 0 then round(100 * r.cost / v_total_cost, 1) end,
        'status', r.status,
        'why', case r.status
          when 'quiet' then 'Nothing was posted to this center' || case when r.children > 0 then ' or the centers under it' else '' end || ' in these dates.'
          when 'cost only' then format('Costs of %s and no income. Normal for a support department; check that its costs are shared out under Allocations.', to_char(r.cost, 'FM999,999,999,990.00'))
          when 'loss' then format('Costs (%s) are more than income (%s), a loss of %s.', to_char(r.cost, 'FM999,999,999,990.00'), to_char(r.revenue, 'FM999,999,999,990.00'), to_char(r.cost - r.revenue, 'FM999,999,999,990.00'))
          when 'thin' then format('Keeps %s of every 100 earned. Under 10 is marked thin.', round(100 * r.profit / r.revenue, 1))
          else format('Keeps %s of every 100 earned.', round(100 * r.profit / r.revenue, 1)) end
          || case when r.children > 0 then format(' Includes %s center%s below it.', r.children, case when r.children = 1 then '' else 's' end) else '' end)
      order by r.path), '[]'::jsonb))
    into v_out from r;
  return v_out;
end $$;

revoke all on function accounting.cc8060_rows(uuid, date, date) from public, anon, authenticated;
revoke all on function accounting.cc8060_set_parent(uuid, uuid, uuid), accounting.cost_center_profit(uuid, date, date) from public, anon;
grant execute on function accounting.cc8060_set_parent(uuid, uuid, uuid), accounting.cost_center_profit(uuid, date, date) to authenticated;
