-- 6470 Utility cost per location.
--
-- Electricity, water, gas and internet/phone bills, per location (cost centre) per month, read from the posted ledger
-- (accounting.journal_lines, same filters as the P&L: expense accounts, closing entries left out). For the last full month:
--   * each location's utility bill against the same month last year,
--   * as a percentage of that location's sales in the same month (and last year's percentage),
--   * spikes, named: a kind of bill at a location that is 30% or more above its recent monthly average (the 3 months before,
--     counting only months that had a bill, at least 2 of them) AND, when the same month last year had a bill, 15% or more
--     above that too (so summer air-conditioning does not shout every year). The rise must also be at least 2% of what the
--     whole company spends on utilities in a typical recent month, so a 5 dollar wobble is never called a spike.
-- A line counts as a utility when the expense account name, the expense category, or the supplier on the bill (supplier names
-- have no category in the books, so the supplier name is the category rule) reads like one of the four kinds below. A specific
-- kind wins; a plain "Utilities" account is shown as "Utilities (not split)".
-- Location = the cost centre on the journal line ("Not assigned to a location" when the line has none), the same grouping the
-- margin map (5342) uses.
--
-- Not a copy of: the recurring spend audit (5640: repeating costs of every sort, rhythm and cancel/keep flags) or the
-- subscription leak (6260: software subscriptions, duplicates, price rises). This is per location, per month, against last year and
-- sales, and does not detect rhythm or subscriptions. Rules only, no AI. Read only: no new tables.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- Which kind of utility a piece of text names (null when none). Specific kinds only.
create or replace function analytics.uc_kind_of(p_text text)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_text is null or btrim(p_text) = '' then null
    when p_text ~* '(deprec|amorti[sz]|impairment|prepaid|deposit|refund)' then null
    when p_text ~* '(\melectricity\M|^\s*electric(s| bill| expense| charges)?\s*$|\melectric (bill|utility|company|power)|\mpower (bill|supply|company|expense)|\mdewa\M|\msewa\M|\mkahramaa\M|\mwapda\M|\mlesco\M|\mkesc\M|\mk-electric\M|\meskom\M|\mnational grid\M|\mcon ?edison\M)'
      then 'electricity'
    when p_text ~* '(\mnatural gas\M|\mlpg\M|\mpiped gas\M|\mgas (bill|supply|company|utility|charges)|\mgas and electric|\mgas & electric|^\s*gas\s*$|\msui (northern|southern)|\mcentrica\M|\mbritish gas\M)'
      and p_text !~* '(station|petrol|gasoline|vehicle|fuel|auto|truck|fleet|mileage)' then 'gas'
    when p_text ~* '\mwater\M'
      and p_text !~* '(cooler|bottle|mineral|filter|dispenser|tank|proofing|treatment|purif|heater|pump|feature|sports?|park|damage|leak|fountain|jet)' then 'water'
    when p_text ~* '(\minternet\M|\mbroadband\M|\mwi-?fi\M|\mfib(re|er)\M|\mtelephone\M|\mtelecom|\mlandline\M|\mmobile (phone|bill|plan|data)|\mphone (bill|expense|charges|line|service)|\mphones?\M|\metisalat\M|\mzain\M|\mooredoo\M|\mvodafone\M|\mptcl\M|\mstc\M|\mverizon\M|\mcomcast\M|\mbt (business|group)\M)'
      and p_text !~* '(case|accessor|purchase|equipment|repair|cover|screen|hardware|handset|software|hosting|domain|subscription)' then 'internet_phone'
    else null end
$$;

-- The kind for one ledger line: a specific kind from the account, then the expense category, then the supplier; else a plain "Utilities" account.
create or replace function analytics.uc_kind(p_account text, p_category text, p_vendor text)
returns text language sql immutable set search_path to '' as $$
  select coalesce(
    analytics.uc_kind_of(p_account), analytics.uc_kind_of(p_category), analytics.uc_kind_of(p_vendor),
    case when p_account ~* '(\mutilit(y|ies)\M)' and p_account !~* '(deprec|amorti[sz]|prepaid|deposit)' then 'utilities'
         when p_category ~* '(\mutilit(y|ies)\M)' then 'utilities' end)
$$;

-- Utility cost lines per month, location and kind for the months the report needs (m0, the 3 before it, and m0 a year earlier)
create or replace function analytics.uc_costs(p_tenant uuid, p_m0 date)
returns table (mo date, cc uuid, kind text, amount numeric)
language sql stable security definer set search_path to '' as $$
  select date_trunc('month', e.entry_date)::date, jl.cost_center_id, k.kind, sum(jl.debit - jl.credit)
  from accounting.journal_lines jl
  join accounting.journal_entries e on e.id = jl.entry_id
  join accounting.accounts a on a.id = jl.account_id
  left join accounting.bills b on e.source_type = 'bill' and b.id = e.source_id and b.tenant_id = p_tenant
  left join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = p_tenant
  left join accounting.expenses x on e.source_type = 'expense' and x.id = e.source_id and x.tenant_id = p_tenant,
  lateral (select analytics.uc_kind(a.name, x.category, v.name) as kind) k
  where jl.tenant_id = p_tenant and e.tenant_id = p_tenant
    and a.type = 'expense' and k.kind is not null and e.source_type <> 'closing'
    and ((e.entry_date >= (p_m0 - interval '3 months')::date and e.entry_date < (p_m0 + interval '1 month')::date)
      or (e.entry_date >= (p_m0 - interval '12 months')::date and e.entry_date < (p_m0 - interval '11 months')::date))
  group by 1, 2, 3
$$;

-- Sales per month and location for the same months (revenue accounts, interest, dividends and gains left out)
create or replace function analytics.uc_sales(p_tenant uuid, p_m0 date)
returns table (mo date, cc uuid, sales numeric)
language sql stable security definer set search_path to '' as $$
  select date_trunc('month', e.entry_date)::date, jl.cost_center_id, sum(jl.credit - jl.debit)
  from accounting.journal_lines jl
  join accounting.journal_entries e on e.id = jl.entry_id
  join accounting.accounts a on a.id = jl.account_id
  where jl.tenant_id = p_tenant and e.tenant_id = p_tenant
    and a.type = 'revenue' and a.name !~* '(\minterest\M|\mdividend|\mgain\M|other income)' and e.source_type <> 'closing'
    and ((e.entry_date >= (p_m0 - interval '3 months')::date and e.entry_date < (p_m0 + interval '1 month')::date)
      or (e.entry_date >= (p_m0 - interval '12 months')::date and e.entry_date < (p_m0 - interval '11 months')::date))
  group by 1, 2
$$;

-- Per location and kind: this month, same month last year, the average of the 3 months before, and whether it is a spike
create or replace function analytics.uc_kinds(p_tenant uuid, p_m0 date)
returns table (cc uuid, kind text, cur numeric, ly numeric, avg3 numeric, n3 int, spike boolean)
language sql stable security definer set search_path to '' as $$
  with c as (select * from analytics.uc_costs(p_tenant, p_m0)),
  scale as (  -- what the whole company spends on utilities in a typical recent month
    select coalesce(sum(amount), 0) / 3 as v from c where mo >= (p_m0 - interval '3 months')::date and mo < p_m0),
  k as (
    select c.cc, c.kind,
      coalesce(sum(amount) filter (where mo = p_m0), 0) as cur,
      coalesce(sum(amount) filter (where mo = (p_m0 - interval '12 months')::date), 0) as ly,
      coalesce(avg(amount) filter (where mo >= (p_m0 - interval '3 months')::date and mo < p_m0 and amount > 0), 0) as avg3,
      (count(*) filter (where mo >= (p_m0 - interval '3 months')::date and mo < p_m0 and amount > 0))::int as n3
    from c group by c.cc, c.kind)
  select k.cc, k.kind, k.cur, k.ly, k.avg3, k.n3,
         (k.n3 >= 2 and k.cur > 0 and k.avg3 > 0 and k.cur >= 1.30 * k.avg3
          and (k.cur - k.avg3) >= 0.02 * (select v from scale)
          and (k.ly <= 0 or k.cur >= 1.15 * k.ly))
  from k
$$;

-- The whole answer for one company. No role check: callers are utility_cost (checks) and the monthly job.
create or replace function analytics.uc_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_m0 date := date_trunc('month', p_today - interval '1 month')::date;
  v_ly date := (v_m0 - interval '12 months')::date;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_k jsonb; v_s jsonb; v_locs jsonb; v_spikes jsonb; v_tot jsonb; v_sentence text;
  v_cost numeric; v_ly_cost numeric; v_sales numeric; v_n int; v_top jsonb;
begin
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) into v_k from analytics.uc_kinds(p_tenant, v_m0) r;
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) into v_s from analytics.uc_sales(p_tenant, v_m0) r;

  select coalesce(sum(cur), 0), coalesce(sum(ly), 0) into v_cost, v_ly_cost
    from jsonb_to_recordset(v_k) as k(cc uuid, kind text, cur numeric, ly numeric, avg3 numeric, n3 int, spike boolean);
  select coalesce(sum(sales), 0) into v_sales
    from jsonb_to_recordset(v_s) as s(mo date, cc uuid, sales numeric) where s.mo = v_m0;

  select coalesce(jsonb_agg(jsonb_build_object(
      'cost_center_id', l.cc, 'name', coalesce(cc.name, 'Not assigned to a location'), 'code', cc.code, 'assigned', l.cc is not null,
      'cost', round(l.cur, 2), 'last_year', round(l.ly, 2),
      'yoy_pct', case when l.ly > 0 then round(100 * (l.cur - l.ly) / l.ly, 1) end,
      'sales', round(l.sales, 2), 'sales_last_year', round(l.sales_ly, 2),
      'pct_of_sales', case when l.sales > 0 then round(100 * l.cur / l.sales, 2) end,
      'pct_of_sales_last_year', case when l.sales_ly > 0 and l.ly > 0 then round(100 * l.ly / l.sales_ly, 2) end,
      'kinds', l.kinds, 'spikes', l.spikes)
    order by l.cur desc, l.ly desc), '[]'::jsonb)
  into v_locs
  from (
    select g.*,
      coalesce((select sum(s.sales) from jsonb_to_recordset(v_s) as s(mo date, cc uuid, sales numeric)
                 where s.cc is not distinct from g.cc and s.mo = v_m0), 0) as sales,
      coalesce((select sum(s.sales) from jsonb_to_recordset(v_s) as s(mo date, cc uuid, sales numeric)
                 where s.cc is not distinct from g.cc and s.mo = v_ly), 0) as sales_ly
    from (
      select k.cc, sum(k.cur) as cur, sum(k.ly) as ly,
        jsonb_agg(jsonb_build_object('kind', k.kind, 'cost', round(k.cur, 2), 'last_year', round(k.ly, 2),
                                     'yoy_pct', case when k.ly > 0 then round(100 * (k.cur - k.ly) / k.ly, 1) end)
                  order by k.cur desc) filter (where k.cur > 0 or k.ly > 0) as kinds,
        coalesce(jsonb_agg(jsonb_build_object('kind', k.kind, 'cost', round(k.cur, 2), 'average_before', round(k.avg3, 2),
                                              'last_year', round(k.ly, 2),
                                              'up_pct', round(100 * (k.cur - k.avg3) / k.avg3, 0),
                                              'extra', round(k.cur - k.avg3, 2))
                  order by k.cur - k.avg3 desc) filter (where k.spike), '[]'::jsonb) as spikes
      from jsonb_to_recordset(v_k) as k(cc uuid, kind text, cur numeric, ly numeric, avg3 numeric, n3 int, spike boolean)
      group by k.cc having sum(k.cur) > 0 or sum(k.ly) > 0
    ) g
    order by g.cur desc limit 15
  ) l
  left join accounting.cost_centers cc on cc.id = l.cc and cc.tenant_id = p_tenant;

  -- flat, named spike list (all locations, biggest extra cost first)
  select coalesce(jsonb_agg(jsonb_build_object(
      'location', coalesce(cc.name, 'Not assigned to a location'), 'kind', k.kind, 'cost', round(k.cur, 2),
      'average_before', round(k.avg3, 2), 'up_pct', round(100 * (k.cur - k.avg3) / k.avg3, 0), 'extra', round(k.cur - k.avg3, 2),
      'last_year', round(k.ly, 2)) order by k.cur - k.avg3 desc), '[]'::jsonb)
  into v_spikes
  from jsonb_to_recordset(v_k) as k(cc uuid, kind text, cur numeric, ly numeric, avg3 numeric, n3 int, spike boolean)
  left join accounting.cost_centers cc on cc.id = k.cc and cc.tenant_id = p_tenant
  where k.spike;
  v_n := jsonb_array_length(v_spikes);

  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_top from (select x from jsonb_array_elements(v_spikes) x limit 3) t;

  v_tot := jsonb_build_object(
    'cost', round(v_cost, 2), 'last_year', round(v_ly_cost, 2),
    'yoy_pct', case when v_ly_cost > 0 then round(100 * (v_cost - v_ly_cost) / v_ly_cost, 1) end,
    'sales', round(v_sales, 2), 'pct_of_sales', case when v_sales > 0 then round(100 * v_cost / v_sales, 2) end);

  v_sentence := case
    when v_cost = 0 and v_ly_cost = 0 then 'No utility bills were found for ' || to_char(v_m0, 'FMMonth YYYY') || '.'
    else format('Utilities cost %s in %s%s.', to_char(v_cost, 'FM999,999,999,990'), to_char(v_m0, 'FMMonth YYYY'),
         case when v_ly_cost > 0 then format(' (%s%s%% on the same month last year)', case when v_cost >= v_ly_cost then '+' else '' end,
              round(100 * (v_cost - v_ly_cost) / v_ly_cost, 0)) else '' end)
         || case when v_n > 0 then format(' %s spike%s: %s.', v_n, case when v_n = 1 then '' else 's' end,
              (select string_agg(format('%s %s +%s%%', s->>'location', replace(s->>'kind', '_', '/'), s->>'up_pct'), '; ')
                 from jsonb_array_elements(v_top) s)) else ' No spikes.' end end;

  return jsonb_build_object(
    'currency', v_cur, 'month', v_m0, 'last_year_month', v_ly,
    'totals', v_tot, 'locations', v_locs, 'spikes', v_spikes,
    'location_count', (select count(*) from jsonb_array_elements(v_locs) x where (x->>'assigned')::boolean),
    'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.utility_cost(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.uc_build(p_tenant, current_date);
end $$;

-- Monthly (5th, so the month's bills are in): tell the owners once about the spikes, if there are any.
create or replace function analytics.utility_cost_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.cost_centers c where c.tenant_id = m.tenant_id)
       and exists (select 1 from accounting.journal_entries e where e.tenant_id = m.tenant_id and e.entry_date >= current_date - 70)
  loop
    begin
      g := analytics.uc_build(t.tenant_id, current_date);
      if jsonb_array_length(g->'spikes') > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when jsonb_array_length(g->'spikes') = 1
                    then 'Utility bill spike at ' || (g->'spikes'->0->>'location')
                    else jsonb_array_length(g->'spikes') || ' utility bill spikes last month' end,
               g->>'sentence', '/dashboard/spend#utility-cost', 'utility-cost:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.uc_kind_of(text), analytics.uc_kind(text, text, text),
  analytics.uc_costs(uuid, date), analytics.uc_sales(uuid, date), analytics.uc_kinds(uuid, date), analytics.uc_build(uuid, date),
  analytics.utility_cost_notify_all() from public, anon, authenticated;
revoke all on function analytics.utility_cost(uuid) from public, anon;
grant execute on function analytics.utility_cost(uuid) to authenticated;

select cron.schedule('utility-cost-monthly', '44 10 5 * *', 'select analytics.utility_cost_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'utility-cost-monthly');
