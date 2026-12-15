-- 6690 Asset register vs ledger.
--
-- The fixed asset register (accounting.fixed_assets and its depreciation lines) and the general ledger are kept apart: an asset
-- can be registered without its purchase being booked, bought straight to an expense account, disposed of in the register
-- without the disposal entry, or depreciation entries can be reversed. This compares, per asset class (one class per asset
-- account, for example 1500), cost, accumulated depreciation and book value in the register against the ledger balances, and
-- names the likely cause of each difference from what the books actually show. Rules only, no AI. Read only: no new tables.
--
-- Register side, active assets only (a disposed asset has left both books once its disposal is posted):
--   cost         fixed_assets.cost
--   accumulated  depreciation_lines.amount + asset_impairments.amount (impairments are booked to the accumulated account)
-- Ledger side, posted entries dated up to today (accounting.journal_lines):
--   cost         debit - credit on the asset account
--   accumulated  credit - debit on the accumulated accounts used by that class
-- Likely causes (each is checked against the ledger, not guessed):
--   bought_to_expense      active asset whose purchase entry is not on the asset account, but an expense line of exactly its cost
--                          sits within 60 days of its start date
--   purchase_not_posted    active asset with no purchase entry on the asset account and no matching expense line
--   disposal_not_posted    asset marked disposed in the register, purchase booked, but no disposal entry credits the asset account
--   depreciation_reversed  a depreciation line whose journal entry has been reversed (the register still counts it)
-- Anything left over is shown as "not explained" (manual journals on the asset accounts, opening balances and similar).
-- Shown separately and not counted in the difference: depreciation that is due but has not been run (months from the start
-- date up to last month end with no depreciation line), which makes book value too high in BOTH books.
-- An accumulated account shared by two asset classes cannot be split, so for those classes only cost is compared.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view. All functions are prefixed arl_.

-- One row per asset with the ledger facts each rule needs
create or replace function analytics.arl_assets(p_tenant uuid, p_today date)
returns table (id uuid, name text, cost numeric, salvage numeric, life_months int, start_date date, status text,
               asset_account_id uuid, accumulated_account_id uuid,
               dep_booked numeric, dep_lines int, impaired numeric,
               purchase_posted boolean, disposal_posted boolean, expense_match boolean, reversed_dep numeric)
language sql stable security definer set search_path to '' as $$
  select a.id, a.name, a.cost, a.salvage, a.life_months, a.start_date, a.status, a.asset_account_id, a.accumulated_account_id,
    coalesce(d.amt, 0), coalesce(d.n, 0)::int, coalesce(i.amt, 0),
    exists (select 1 from accounting.journal_lines jl join accounting.journal_entries e on e.id = jl.entry_id
             where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and jl.account_id = a.asset_account_id
               and e.source_type = 'asset' and e.source_id = a.id and jl.debit > 0 and e.entry_date <= p_today),
    exists (select 1 from accounting.journal_lines jl join accounting.journal_entries e on e.id = jl.entry_id
             where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and jl.account_id = a.asset_account_id
               and e.source_type = 'asset' and e.source_id = a.id and jl.credit > 0 and e.entry_date <= p_today),
    exists (select 1 from accounting.journal_lines jl join accounting.journal_entries e on e.id = jl.entry_id
              join accounting.accounts x on x.id = jl.account_id
             where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and x.type = 'expense' and jl.debit = a.cost
               and e.source_type not in ('depreciation', 'impairment', 'asset', 'closing')
               and e.entry_date between a.start_date - 60 and a.start_date + 60 and e.entry_date <= p_today),
    coalesce(d.rev, 0)
  from accounting.fixed_assets a
  left join lateral (
    select sum(dl.amount) amt, count(*) n,
           sum(dl.amount) filter (where exists (select 1 from accounting.journal_entries r
                                                 where r.reversal_of = dl.entry_id and r.entry_date <= p_today)) rev
      from accounting.depreciation_lines dl
     where dl.asset_id = a.id and dl.period <= p_today) d on true
  left join lateral (
    select sum(im.amount) amt from accounting.asset_impairments im
     where im.asset_id = a.id and im.test_date <= p_today) i on true
  where a.tenant_id = p_tenant and a.start_date <= p_today
$$;

-- Ledger balance (debit - credit) of a set of accounts up to a date
create or replace function analytics.arl_balance(p_tenant uuid, p_accounts uuid[], p_today date)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(sum(jl.debit - jl.credit), 0)
    from accounting.journal_lines jl join accounting.journal_entries e on e.id = jl.entry_id
   where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and jl.account_id = any(p_accounts) and e.entry_date <= p_today
$$;

-- The whole answer for one company. No role check: callers are asset_register_ledger (checks) and the daily job.
create or replace function analytics.arl_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_last_month_end date := (date_trunc('month', p_today)::date - 1);
  v_def_asset uuid; v_def_accum uuid;
  v_classes jsonb := '[]'::jsonb; v_n int := 0; v_diff int := 0;
  v_overdue_total numeric := 0; v_sentence text; v_worst text; v_worst_abs numeric := 0;
  c record; v_acc uuid[]; v_shared boolean;
  r_cost numeric; r_acc numeric; r_book numeric; l_cost numeric; l_acc numeric;
  e_exp numeric; e_unp numeric; e_dis_c numeric; e_dis_a numeric; e_rev numeric;
  n_exp int; n_unp int; n_dis int; n_rev int; v_overdue numeric; n_overdue int;
  d_cost numeric; d_acc numeric; d_book numeric; v_causes jsonb; v_name text; v_code text;
  v_unx_c numeric; v_unx_a numeric; v_differs boolean; v_codes text; v_assets jsonb;
begin
  -- the register facts are read once (the ledger checks behind them are the slow part)
  select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) into v_assets from analytics.arl_assets(p_tenant, p_today) t;
  v_def_asset := accounting.account_by_code(p_tenant, '1500');
  v_def_accum := accounting.account_by_code(p_tenant, '1590');

  for c in
    select x.asset_account_id from (
      select distinct f.asset_account_id from accounting.fixed_assets f where f.tenant_id = p_tenant
      union
      select v_def_asset where v_def_asset is not null
         and analytics.arl_balance(p_tenant, array[v_def_asset], p_today) <> 0
    ) x order by 1
  loop
    select array_agg(distinct f.accumulated_account_id) into v_acc
      from accounting.fixed_assets f where f.tenant_id = p_tenant and f.asset_account_id = c.asset_account_id;
    if v_acc is null and v_def_accum is not null then v_acc := array[v_def_accum]; end if;
    if v_acc is null then continue; end if;

    select exists (select 1 from accounting.fixed_assets f
                    where f.tenant_id = p_tenant and f.asset_account_id <> c.asset_account_id and f.accumulated_account_id = any(v_acc))
      into v_shared;

    select a.code, a.name into v_code, v_name from accounting.accounts a where a.id = c.asset_account_id;
    select string_agg(a.code, ', ' order by a.code) into v_codes from accounting.accounts a where a.id = any(v_acc);

    -- register side (active assets)
    select coalesce(sum(t.cost), 0), coalesce(sum(t.dep_booked + t.impaired), 0) into r_cost, r_acc
      from jsonb_to_recordset(v_assets) t(name text, cost numeric, salvage numeric, life_months int, start_date date, status text, asset_account_id uuid, dep_booked numeric, dep_lines int, impaired numeric, purchase_posted boolean, disposal_posted boolean, expense_match boolean, reversed_dep numeric) where t.asset_account_id = c.asset_account_id and t.status = 'active';
    r_book := r_cost - r_acc;

    -- ledger side
    l_cost := analytics.arl_balance(p_tenant, array[c.asset_account_id], p_today);
    l_acc := case when v_shared then null else -analytics.arl_balance(p_tenant, v_acc, p_today) end;

    -- causes
    select coalesce(sum(t.cost) filter (where not t.purchase_posted and t.expense_match), 0),
           count(*) filter (where not t.purchase_posted and t.expense_match),
           coalesce(sum(t.cost) filter (where not t.purchase_posted and not t.expense_match), 0),
           count(*) filter (where not t.purchase_posted and not t.expense_match)
      into e_exp, n_exp, e_unp, n_unp
      from jsonb_to_recordset(v_assets) t(name text, cost numeric, salvage numeric, life_months int, start_date date, status text, asset_account_id uuid, dep_booked numeric, dep_lines int, impaired numeric, purchase_posted boolean, disposal_posted boolean, expense_match boolean, reversed_dep numeric) where t.asset_account_id = c.asset_account_id and t.status = 'active';

    select coalesce(sum(t.cost), 0), coalesce(sum(t.dep_booked + t.impaired), 0), count(*)
      into e_dis_c, e_dis_a, n_dis
      from jsonb_to_recordset(v_assets) t(name text, cost numeric, salvage numeric, life_months int, start_date date, status text, asset_account_id uuid, dep_booked numeric, dep_lines int, impaired numeric, purchase_posted boolean, disposal_posted boolean, expense_match boolean, reversed_dep numeric)
     where t.asset_account_id = c.asset_account_id and t.status = 'disposed' and t.purchase_posted and not t.disposal_posted;

    select coalesce(sum(t.reversed_dep), 0), count(*) filter (where t.reversed_dep > 0)
      into e_rev, n_rev
      from jsonb_to_recordset(v_assets) t(name text, cost numeric, salvage numeric, life_months int, start_date date, status text, asset_account_id uuid, dep_booked numeric, dep_lines int, impaired numeric, purchase_posted boolean, disposal_posted boolean, expense_match boolean, reversed_dep numeric) where t.asset_account_id = c.asset_account_id and t.status = 'active';

    -- depreciation due but not run, active assets, up to last month end
    select coalesce(sum(m.missing * round((m.cost - m.salvage) / m.life_months, 2)), 0), count(*) filter (where m.missing > 0)
      into v_overdue, n_overdue
      from (select t.cost, t.salvage, t.life_months,
                   greatest(least(t.life_months,
                     (extract(year from v_last_month_end) * 12 + extract(month from v_last_month_end))::int
                     - (extract(year from t.start_date) * 12 + extract(month from t.start_date))::int + 1) - t.dep_lines, 0) missing
              from jsonb_to_recordset(v_assets) t(name text, cost numeric, salvage numeric, life_months int, start_date date, status text, asset_account_id uuid, dep_booked numeric, dep_lines int, impaired numeric, purchase_posted boolean, disposal_posted boolean, expense_match boolean, reversed_dep numeric)
             where t.asset_account_id = c.asset_account_id and t.status = 'active') m;
    v_overdue_total := v_overdue_total + v_overdue;

    d_cost := round(l_cost - r_cost, 2);
    d_acc := case when l_acc is null then null else round(l_acc - r_acc, 2) end;
    d_book := case when l_acc is null then null else round((l_cost - l_acc) - r_book, 2) end;

    -- unexplained remainder after the causes above (cost effect: -expense -unposted +disposal; accumulated effect: +disposal -reversed)
    v_unx_c := round(d_cost - (-e_exp - e_unp + e_dis_c), 2);
    v_unx_a := case when d_acc is null then null else round(d_acc - (e_dis_a - e_rev), 2) end;

    v_causes := '[]'::jsonb;
    if n_exp > 0 then
      v_causes := v_causes || jsonb_build_object('code', 'bought_to_expense', 'count', n_exp, 'cost_effect', -e_exp, 'accumulated_effect', 0, 'book_effect', -e_exp,
        'label', 'Registered, but the money went to an expense account instead of the asset account',
        'assets', (select coalesce(jsonb_agg(z.name), '[]'::jsonb) from (select t.name from jsonb_to_recordset(v_assets) t(name text, cost numeric, salvage numeric, life_months int, start_date date, status text, asset_account_id uuid, dep_booked numeric, dep_lines int, impaired numeric, purchase_posted boolean, disposal_posted boolean, expense_match boolean, reversed_dep numeric)
           where t.asset_account_id = c.asset_account_id and t.status = 'active' and not t.purchase_posted and t.expense_match order by t.cost desc limit 5) z));
    end if;
    if n_unp > 0 then
      v_causes := v_causes || jsonb_build_object('code', 'purchase_not_posted', 'count', n_unp, 'cost_effect', -e_unp, 'accumulated_effect', 0, 'book_effect', -e_unp,
        'label', 'Registered, but no purchase entry was booked to the asset account',
        'assets', (select coalesce(jsonb_agg(z.name), '[]'::jsonb) from (select t.name from jsonb_to_recordset(v_assets) t(name text, cost numeric, salvage numeric, life_months int, start_date date, status text, asset_account_id uuid, dep_booked numeric, dep_lines int, impaired numeric, purchase_posted boolean, disposal_posted boolean, expense_match boolean, reversed_dep numeric)
           where t.asset_account_id = c.asset_account_id and t.status = 'active' and not t.purchase_posted and not t.expense_match order by t.cost desc limit 5) z));
    end if;
    if n_dis > 0 then
      v_causes := v_causes || jsonb_build_object('code', 'disposal_not_posted', 'count', n_dis, 'cost_effect', e_dis_c,
        'accumulated_effect', case when d_acc is null then null else e_dis_a end, 'book_effect', case when d_acc is null then null else e_dis_c - e_dis_a end,
        'label', 'Marked disposed in the register, but the disposal entry is missing from the ledger',
        'assets', (select coalesce(jsonb_agg(z.name), '[]'::jsonb) from (select t.name from jsonb_to_recordset(v_assets) t(name text, cost numeric, salvage numeric, life_months int, start_date date, status text, asset_account_id uuid, dep_booked numeric, dep_lines int, impaired numeric, purchase_posted boolean, disposal_posted boolean, expense_match boolean, reversed_dep numeric)
           where t.asset_account_id = c.asset_account_id and t.status = 'disposed' and t.purchase_posted and not t.disposal_posted order by t.cost desc limit 5) z));
    end if;
    if n_rev > 0 and d_acc is not null then
      v_causes := v_causes || jsonb_build_object('code', 'depreciation_reversed', 'count', n_rev, 'cost_effect', 0, 'accumulated_effect', -e_rev, 'book_effect', e_rev,
        'label', 'Depreciation entries were reversed in the ledger, but the register still counts them',
        'assets', (select coalesce(jsonb_agg(z.name), '[]'::jsonb) from (select t.name from jsonb_to_recordset(v_assets) t(name text, cost numeric, salvage numeric, life_months int, start_date date, status text, asset_account_id uuid, dep_booked numeric, dep_lines int, impaired numeric, purchase_posted boolean, disposal_posted boolean, expense_match boolean, reversed_dep numeric)
           where t.asset_account_id = c.asset_account_id and t.status = 'active' and t.reversed_dep > 0 order by t.reversed_dep desc limit 5) z));
    end if;

    v_differs := abs(d_cost) >= 0.5 or coalesce(abs(d_acc), 0) >= 0.5;
    if v_differs then
      v_diff := v_diff + 1;
      if greatest(abs(d_cost), coalesce(abs(d_acc), 0)) > v_worst_abs then
        v_worst_abs := greatest(abs(d_cost), coalesce(abs(d_acc), 0)); v_worst := v_code || ' ' || v_name;
      end if;
    end if;

    v_n := v_n + 1;
    v_classes := v_classes || jsonb_build_object(
      'asset_account', v_code || ' ' || v_name, 'accumulated_accounts', v_codes, 'accumulated_shared', v_shared,
      'assets', (select count(*) from accounting.fixed_assets f where f.tenant_id = p_tenant and f.asset_account_id = c.asset_account_id and f.status = 'active'),
      'status', case when v_differs then 'differs' else 'match' end,
      'register', jsonb_build_object('cost', r_cost, 'accumulated', r_acc, 'book', r_book),
      'ledger', jsonb_build_object('cost', round(l_cost, 2), 'accumulated', round(l_acc, 2),
                                   'book', case when l_acc is null then null else round(l_cost - l_acc, 2) end),
      'difference', jsonb_build_object('cost', d_cost, 'accumulated', d_acc, 'book', d_book),
      'causes', v_causes,
      'not_explained', jsonb_build_object('cost', case when v_differs then v_unx_c end, 'accumulated', case when v_differs then v_unx_a end),
      'depreciation_due', jsonb_build_object('amount', round(v_overdue, 2), 'assets', n_overdue));
  end loop;

  v_sentence := case
    when v_n = 0 then 'No fixed assets are registered or booked.'
    when v_diff = 0 then format('The asset register agrees with the ledger in all %s asset class%s.', v_n, case when v_n = 1 then '' else 'es' end)
    else format('%s of %s asset class%s differ%s between the register and the ledger. The largest gap is on %s.',
                v_diff, v_n, case when v_n = 1 then '' else 'es' end, case when v_diff = 1 then 's' else '' end, v_worst) end
    || case when v_overdue_total >= 0.5 then format(' Depreciation worth about %s is due but not yet run.', to_char(round(v_overdue_total), 'FM999,999,999,990')) else '' end;

  return jsonb_build_object('currency', v_cur, 'as_of', p_today, 'classes', v_classes, 'class_count', v_n,
    'differing_classes', v_diff, 'depreciation_due', round(v_overdue_total, 2), 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.asset_register_ledger(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.arl_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month when the register and the ledger disagree.
create or replace function analytics.arl_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner' and exists (select 1 from accounting.fixed_assets f where f.tenant_id = m.tenant_id)
  loop
    begin
      g := analytics.arl_build(t.tenant_id, current_date);
      if (g->>'differing_classes')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Asset register and ledger do not agree', g->>'sentence',
               '/dashboard/accounting/close#asset-ledger', 'asset-ledger:' || v_key, 'insights'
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

revoke all on function analytics.arl_assets(uuid, date), analytics.arl_balance(uuid, uuid[], date),
  analytics.arl_build(uuid, date), analytics.arl_notify_all() from public, anon, authenticated;
revoke all on function analytics.asset_register_ledger(uuid) from public, anon;
grant execute on function analytics.asset_register_ledger(uuid) to authenticated;

select cron.schedule('asset-ledger-daily', '57 11 * * *', 'select analytics.arl_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'asset-ledger-daily');
